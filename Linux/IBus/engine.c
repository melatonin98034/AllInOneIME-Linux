/* The IBus engine: a GObject subclass, so C — Swift cannot define one. It holds no input logic; every event goes
 * to the Swift bridge (aioime_bridge.h) and every answer comes back through the callbacks at the bottom, which
 * turn the bridge's plain calls into IBus calls. The candidate window and the composition display are IBus's own:
 * the panel draws the lookup table, the application shows the preedit. */
#include <ibus.h>
#include <string.h>
#include <stdlib.h>
#include <X11/Xlib.h>
#include <X11/Xatom.h>
#include <X11/Xutil.h>

#include "aioime_bridge.h"

/* The app the focused field is in, as X11 can tell it: IBus tells an engine nothing of its client, but the
 * engine lives in the session's X server, whose active window (the window manager's _NET_ACTIVE_WINDOW)
 * is the app being typed into, and its WM_CLASS names it. The bridge is told it at focus-in, for what the
 * core keys on the app (its own settings, the week's counts — as hashes, never the name). One connection,
 * opened lazily and kept; none (a Wayland session, no X) answers NULL, and the field is an unnamed one,
 * as it was before this was asked. The string is the caller's to free. */
static char *aioime_active_app(void) {
    static Display *display = NULL;
    if (!display) {
        display = XOpenDisplay(NULL);
        if (!display)
            return NULL;
    }
    Window root = DefaultRootWindow(display);
    Atom type = None;
    int format = 0;
    unsigned long count = 0, after = 0;
    unsigned char *data = NULL;
    Atom active = XInternAtom(display, "_NET_ACTIVE_WINDOW", True);
    if (active == None)
        return NULL;
    if (XGetWindowProperty(display, root, active, 0, 1, False, XA_WINDOW, &type, &format, &count, &after,
                           &data) != Success)
        return NULL;
    Window window = None;
    if (data) {
        if (count > 0)
            window = *(Window *)data;
        XFree(data);
    }
    if (window == None)
        return NULL;
    XClassHint hint = {0};
    if (!XGetClassHint(display, window, &hint))
        return NULL;
    const char *name = hint.res_class ? hint.res_class : hint.res_name;
    char *copy = name ? strdup(name) : NULL;
    if (hint.res_name)
        XFree(hint.res_name);
    if (hint.res_class)
        XFree(hint.res_class);
    return copy;
}

/* Declared by hand rather than G_DECLARE_FINAL_TYPE: that macro chains the type's autoptr cleanup to the
 * parent's, and IBus declares none for IBusEngine. */
typedef struct _AioimeEngine AioimeEngine;
typedef struct _AioimeEngineClass AioimeEngineClass;
struct _AioimeEngineClass {
    IBusEngineClass parent;
};

#define AIOIME_TYPE_ENGINE (aioime_engine_get_type())
#define AIOIME_ENGINE(obj) (G_TYPE_CHECK_INSTANCE_CAST((obj), AIOIME_TYPE_ENGINE, AioimeEngine))

struct _AioimeEngine {
    IBusEngine parent;
    void *bridge; /* the Swift engine from aioime_engine_create */
    IBusLookupTable *table;
};

G_DEFINE_TYPE(AioimeEngine, aioime_engine, IBUS_TYPE_ENGINE)

/* The engine reads the field's text around the caret (the selection a command works on, the range a
 * result replaces), so it is built with IBusEngine's `active-surrounding-text` on: the daemon then asks
 * the client for the surrounding text itself on every focus change. The older way — the engine calling
 * `ibus_engine_get_surrounding_text` in its enable handler — does not survive on this stack: the client
 * library takes the "Enabled" signal, which the daemon sends after the enable, as clearing that request
 * again (libibus's IBusInputContext sets `needs_surrounding_text` back to false on it), so no client ever
 * sent any text. The property is construct-only; the factory passes it in the construction parameters
 * already, but as false, so the value is turned on here (and the parameter added where a factory does
 * not pass it). */
static GObject *aioime_engine_constructor(GType type, guint n_params, GObjectConstructParam *params) {
    GObjectClass *parent = G_OBJECT_CLASS(aioime_engine_parent_class);
    for (guint i = 0; i < n_params; i++)
        if (g_strcmp0(params[i].pspec->name, "active-surrounding-text") == 0) {
            g_value_set_boolean(params[i].value, TRUE);
            return parent->constructor(type, n_params, params);
        }
    GParamSpec *pspec = g_object_class_find_property(parent, "active-surrounding-text");
    if (!pspec)
        return parent->constructor(type, n_params, params);
    GObjectConstructParam *with = g_newa(GObjectConstructParam, n_params + 1);
    memcpy(with, params, sizeof(GObjectConstructParam) * n_params);
    GValue value = G_VALUE_INIT;
    g_value_init(&value, G_TYPE_BOOLEAN);
    g_value_set_boolean(&value, TRUE);
    with[n_params].pspec = pspec;
    with[n_params].value = &value;
    GObject *object = parent->constructor(type, n_params + 1, with);
    g_value_unset(&value);
    return object;
}

/* What the bridge answers, as IBus calls. `userdata` is the engine itself. */

static void cb_commit(void *userdata, const char *text) {
    AioimeEngine *engine = AIOIME_ENGINE(userdata);
    ibus_engine_commit_text(IBUS_ENGINE(engine), ibus_text_new_from_string(text ? text : ""));
}

static void cb_preedit(void *userdata, const char *text, int32_t cursor, int32_t visible, int32_t ghost) {
    AioimeEngine *engine = AIOIME_ENGINE(userdata);
    IBusText *preedit = ibus_text_new_from_string(text ? text : "");
    if (text && text[0]) {
        if (ghost)
            /* Autocomplete's ghost: grey, not underlined — the Mac draws the same words greyed. */
            ibus_text_append_attribute(preedit, IBUS_ATTR_TYPE_FOREGROUND, 0x8a8a8a, 0, -1);
        else
            ibus_text_append_attribute(preedit, IBUS_ATTR_TYPE_UNDERLINE, IBUS_ATTR_UNDERLINE_SINGLE, 0, -1);
    }
    ibus_engine_update_preedit_text(IBUS_ENGINE(engine), preedit, (guint)cursor, visible != 0);
}

static void cb_candidates(void *userdata, const char *const *texts, const char *const *comments, int32_t count,
                          int32_t highlighted, int32_t visible) {
    AioimeEngine *engine = AIOIME_ENGINE(userdata);
    (void)comments; /* IBus candidates are one text; the bridge's comments have nowhere to go in the panel */
    if (!engine->table)
        return; /* the engine is being taken down (its dispose ran first): no panel is left to update */
    ibus_lookup_table_clear(engine->table);
    for (int32_t index = 0; index < count; index++)
        ibus_lookup_table_append_candidate(engine->table, ibus_text_new_from_string(texts[index]));
    if (highlighted >= 0 && highlighted < count)
        ibus_lookup_table_set_cursor_pos(engine->table, (guint)highlighted);
    ibus_engine_update_lookup_table(IBUS_ENGINE(engine), engine->table, visible != 0);
}

static void cb_auxiliary(void *userdata, const char *text, int32_t visible) {
    AioimeEngine *engine = AIOIME_ENGINE(userdata);
    ibus_engine_update_auxiliary_text(IBUS_ENGINE(engine), ibus_text_new_from_string(text ? text : ""),
                                      visible != 0);
}

static void cb_delete_surrounding(void *userdata, int32_t offset, int32_t count) {
    AioimeEngine *engine = AIOIME_ENGINE(userdata);
    if (count > 0)
        ibus_engine_delete_surrounding_text(IBUS_ENGINE(engine), (gint)offset, (guint)count);
}

static gboolean pump_on_idle(gpointer data) {
    AioimeEngine *engine = AIOIME_ENGINE(data);
    if (engine->bridge)
        aioime_engine_pump(engine->bridge);
    return G_SOURCE_REMOVE;
}

static void cb_wake(void *userdata) {
    g_idle_add(pump_on_idle, userdata);
}

/* The engine's events, forwarded to the bridge. */

static gboolean aioime_process_key_event(IBusEngine *ibus_engine, guint keyval, guint keycode, guint state) {
    AioimeEngine *engine = AIOIME_ENGINE(ibus_engine);
    if (!engine->bridge)
        return FALSE;
    gchar characters[8] = {0};
    gunichar unicode = ibus_keyval_to_unicode(keyval);
    if (unicode)
        g_unichar_to_utf8(unicode, characters);
    int32_t taken = aioime_engine_key(engine->bridge, keyval, keycode, state, characters);
    aioime_engine_flush_after_key(engine->bridge);
    return taken != 0;
}

static void aioime_focus_in(IBusEngine *ibus_engine) {
    AioimeEngine *engine = AIOIME_ENGINE(ibus_engine);
    if (engine->bridge) {
        /* The field's content type, from the engine's own copy, told to the bridge before the focus is:
         * the client sets its content type before it focuses the field (the GTK module does, in that
         * order) and the daemon keeps the engine's copy current, so reading it here answers for every
         * field — a password or PIN purpose where the field is one, the plain purpose everywhere else.
         * The `set_content_type` handler alone hears only of a type that changes while a field holds the
         * focus, which an ordinary field's never does (it is the type the context starts with), so
         * without this every ordinary field stays untold — and an untold field is one the session will
         * not read, the core's rule for a field that might be a password field. */
        guint purpose = 0, hints = 0;
        ibus_engine_get_content_type(ibus_engine, &purpose, &hints);
        aioime_engine_content_type(engine->bridge, purpose, hints);
        char *app = aioime_active_app();
        aioime_engine_focus_in_app(engine->bridge, app);
        free(app);
    }
    IBUS_ENGINE_CLASS(aioime_engine_parent_class)->focus_in(ibus_engine);
}

static void aioime_focus_out(IBusEngine *ibus_engine) {
    AioimeEngine *engine = AIOIME_ENGINE(ibus_engine);
    if (engine->bridge)
        aioime_engine_focus_out(engine->bridge);
    IBUS_ENGINE_CLASS(aioime_engine_parent_class)->focus_out(ibus_engine);
}

static void aioime_reset(IBusEngine *ibus_engine) {
    AioimeEngine *engine = AIOIME_ENGINE(ibus_engine);
    if (engine->bridge)
        aioime_engine_reset(engine->bridge);
    IBUS_ENGINE_CLASS(aioime_engine_parent_class)->reset(ibus_engine);
}

/* The engine will use surrounding text. The asking is the construct-time `active-surrounding-text`
 * property (see `aioime_engine_constructor`); the get here, with nothing to fill, asks once more, for
 * stacks where the enable-time request is the one that holds. The parent's enable runs first, as the
 * other handlers run theirs. */
static void aioime_enable(IBusEngine *ibus_engine) {
    IBusEngineClass *parent = IBUS_ENGINE_CLASS(aioime_engine_parent_class);
    if (parent->enable)
        parent->enable(ibus_engine);
    ibus_engine_get_surrounding_text(ibus_engine, NULL, NULL, NULL);
}

/* The field's text around the caret, as the client tells it (and tells it anew as it changes): forwarded
 * to the bridge, which reads the field from it. The parent's handler keeps the engine's own copy, the one
 * `ibus_engine_get_surrounding_text` answers from. */
static void aioime_set_surrounding_text(IBusEngine *ibus_engine, IBusText *text, guint cursor_index,
                                        guint anchor_pos) {
    AioimeEngine *engine = AIOIME_ENGINE(ibus_engine);
    IBusEngineClass *parent = IBUS_ENGINE_CLASS(aioime_engine_parent_class);
    if (parent->set_surrounding_text)
        parent->set_surrounding_text(ibus_engine, text, cursor_index, anchor_pos);
    if (engine->bridge)
        aioime_engine_surrounding_text(engine->bridge, text ? ibus_text_get_text(text) : NULL,
                                       (int32_t)cursor_index, (int32_t)anchor_pos);
}

/* What the field is for (a password field among the purposes): forwarded to the bridge; the parent's
 * handler keeps the engine's own copy. */
static void aioime_set_content_type(IBusEngine *ibus_engine, guint purpose, guint hints) {
    AioimeEngine *engine = AIOIME_ENGINE(ibus_engine);
    IBusEngineClass *parent = IBUS_ENGINE_CLASS(aioime_engine_parent_class);
    if (parent->set_content_type)
        parent->set_content_type(ibus_engine, purpose, hints);
    if (engine->bridge)
        aioime_engine_content_type(engine->bridge, purpose, hints);
}

static void on_candidate_clicked(IBusEngine *ibus_engine, guint index, guint button, guint state) {
    AioimeEngine *engine = AIOIME_ENGINE(ibus_engine);
    (void)state;
    if (!engine->bridge)
        return;
    /* Button 3 is a right-click: on the Mac it deletes the row's candidate where a click picks it. */
    if (button == 3)
        aioime_engine_candidate_deleted(engine->bridge, (int32_t)index);
    else
        aioime_engine_candidate_clicked(engine->bridge, (int32_t)index);
    aioime_engine_flush_after_key(engine->bridge);
}

static void aioime_engine_dispose(GObject *object) {
    AioimeEngine *engine = AIOIME_ENGINE(object);
    if (engine->bridge) {
        aioime_engine_destroy(engine->bridge);
        engine->bridge = NULL;
    }
    g_clear_object(&engine->table);
    G_OBJECT_CLASS(aioime_engine_parent_class)->dispose(object);
}

static void aioime_engine_init(AioimeEngine *engine) {
    /* The table is this engine's, reused for every update — so its floating reference is sunk here and the
     * engine owns it outright until dispose. IBusSerializable objects (the lookup table, each IBusText) are
     * born floating, and libibus's update calls (ibus_engine_update_lookup_table among them) unref a floating
     * object they are handed, as their way of taking it: a fresh text per call is right, but the one table
     * handed over again and again was destroyed by the first update that carried it, and every later call
     * (a reset, a focus-out, the next key's candidates) dereferenced the freed table and segfaulted. The
     * per-candidate texts in cb_candidates are created fresh each call, as that contract expects. */
    engine->table = g_object_ref_sink(ibus_lookup_table_new(10, 0, TRUE, FALSE));
    ibus_lookup_table_set_orientation(engine->table, IBUS_ORIENTATION_VERTICAL);
    engine->bridge = aioime_engine_create(engine, cb_commit, cb_preedit, cb_candidates, cb_auxiliary,
                                          cb_delete_surrounding, cb_wake);
    g_signal_connect(engine, "candidate_clicked", G_CALLBACK(on_candidate_clicked), NULL);
}

static void aioime_engine_class_init(AioimeEngineClass *klass) {
    G_OBJECT_CLASS(klass)->dispose = aioime_engine_dispose;
    G_OBJECT_CLASS(klass)->constructor = aioime_engine_constructor;
    IBUS_ENGINE_CLASS(klass)->process_key_event = aioime_process_key_event;
    IBUS_ENGINE_CLASS(klass)->focus_in = aioime_focus_in;
    IBUS_ENGINE_CLASS(klass)->focus_out = aioime_focus_out;
    IBUS_ENGINE_CLASS(klass)->reset = aioime_reset;
    IBUS_ENGINE_CLASS(klass)->enable = aioime_enable;
    IBUS_ENGINE_CLASS(klass)->set_surrounding_text = aioime_set_surrounding_text;
    IBUS_ENGINE_CLASS(klass)->set_content_type = aioime_set_content_type;
}
