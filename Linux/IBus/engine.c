/* The IBus engine: a GObject subclass, so C — Swift cannot define one. It holds no input logic; every event goes
 * to the Swift bridge (aioime_bridge.h) and every answer comes back through the callbacks at the bottom, which
 * turn the bridge's plain calls into IBus calls. The candidate window and the composition display are IBus's own:
 * the panel draws the lookup table, the application shows the preedit. */
#include <ibus.h>
#include <string.h>
#include <stdlib.h>
#include <setjmp.h>
#include <signal.h>
#include <X11/Xlib.h>
#include <X11/Xatom.h>
#include <X11/Xutil.h>

#include "aioime_bridge.h"

/* The live engines, so a disconnect can take them down before the shell stops (`aioime_engines_destroy_all`,
 * called from main.c): the factory keeps its own references and offers no way to enumerate them.
 *
 * The list is also what makes the wake callback safe from the session work's threads, and its entries are
 * wake *tokens*, not engines: `cb_wake` is handed a token pointer and looks it up by pointer value alone —
 * it dereferences nothing until the registry, under its lock, has confirmed that token is still live and
 * taken a reference on its engine. (Casting the userdata to an engine first, as an earlier version did,
 * read the GType of an object that might already be finalized: a use-after-free before the check that was
 * meant to prevent it.) A token also settles pointer ABA: an engine freed and a new one allocated at the
 * same address is a different token, so a stale wake for the old engine finds no entry instead of pumping
 * the new field. Tokens are never freed (a retired token stays allocated, ~16 bytes an engine): freeing
 * one would let a later token reuse its address and reopen exactly that ABA hole for a wake still in
 * flight. Engines are per-field, so the retired list grows with fields focused over the process's life —
 * bounded, tiny, and the price of a wake that can arrive at any moment from any thread. */
typedef struct {
    void *engine; /* the AioimeEngine, while the token is in the live list */
} AioimeWakeToken;
static GList *aioime_live_tokens = NULL;
static GList *aioime_retired_tokens = NULL; /* allocated forever, see above */
static GMutex aioime_live_engines_lock;

/* What an X error during the read below is told through: the handler records it instead of Xlib's
 * default, which prints and exits the process — a window that closed between the property read and
 * the class read (BadWindow) must cost the app's name, not the engine. The IO handler is the same
 * for a dead connection (the X server went away under the kept Display): Xlib exits if it returns,
 * so it jumps back to the read, which drops the connection and answers NULL; the next focus opens
 * a fresh one. The dead Display itself is leaked, deliberately: closing it would take the same IO
 * error again. */
static int aioime_x_error = 0;
static sigjmp_buf aioime_x_io_jump;
static volatile sig_atomic_t aioime_x_io_armed = 0;
static XErrorHandler aioime_x_old_error = NULL;
static XIOErrorHandler aioime_x_old_io = NULL;

static int aioime_x_error_handler(Display *display, XErrorEvent *event) {
    (void)display;
    aioime_x_error = event->error_code;
    return 0;
}

static int aioime_x_io_error_handler(Display *display) {
    (void)display;
    if (aioime_x_io_armed)
        siglongjmp(aioime_x_io_jump, 1);
    return 0;
}

/* The app the focused field is in, as X11 can tell it: IBus tells an engine nothing of its client, but the
 * engine lives in the session's X server, whose active window (the window manager's _NET_ACTIVE_WINDOW)
 * is the app being typed into, and its WM_CLASS names it. The bridge is told it at focus-in, for what the
 * core keys on the app (its own settings, the week's counts — as hashes, never the name). One connection,
 * opened lazily and kept; none (a Wayland session, no X) answers NULL, and the field is an unnamed one,
 * as it was before this was asked. The string is the caller's to free.
 *
 * Every read is checked as it lands: the property's type, format and count before its bytes are
 * taken as a window, and the error flag after a sync — X errors are asynchronous, so without the
 * sync a BadWindow would surface inside some later, unrelated X call. Any failure answers NULL
 * and drops the connection, so a stale Display is never read from twice. */
/* Whether an X window carries `_NET_WM_STATE_FOCUSED`: in a Wayland session, what tells an
 * XWayland window actually being typed into from the stale `_NET_ACTIVE_WINDOW` a native Wayland
 * focus leaves behind (`aioime_active_window_trusted`). Read under the caller's error handlers. */
static gboolean aioime_window_focused(Display *display, Window window) {
    Atom state = XInternAtom(display, "_NET_WM_STATE", True);
    Atom focused = XInternAtom(display, "_NET_WM_STATE_FOCUSED", True);
    XSync(display, False);
    if (state == None || focused == None || aioime_x_error)
        return FALSE;
    Atom type = None;
    int format = 0;
    unsigned long count = 0, after = 0;
    unsigned char *property = NULL;
    Status status = XGetWindowProperty(display, window, state, 0, 64, False, XA_ATOM, &type, &format,
                                       &count, &after, &property);
    XSync(display, False);
    gboolean found = FALSE;
    if (status == Success && !aioime_x_error && type == XA_ATOM && format == 32 && property) {
        Atom *atoms = (Atom *)property;
        for (unsigned long index = 0; index < count; index++)
            if (atoms[index] == focused)
                found = TRUE;
    }
    if (property)
        XFree(property);
    return found;
}

static char *aioime_active_app(void) {
    static Display *display = NULL;
    /* Volatile: these are assigned after the setjmp and read on the longjmp path,
     * where a plain local's value would be indeterminate — the leak that left
     * `data` and the class hint's strings behind on a dead connection. */
    char *volatile copy = NULL;
    unsigned char *volatile data = NULL;
    char *volatile hint_name = NULL;
    char *volatile hint_class = NULL;
    if (sigsetjmp(aioime_x_io_jump, 1) != 0) {
        /* The connection died under the read (or under the close below): drop it
         * (leaked, see above), free what the read had taken, answer unnamed. The
         * handlers are still ours here — they are restored only now, so no X
         * call in this function ever runs under Xlib's default handlers, whose
         * answer to an error is to exit the process. That includes XOpenDisplay
         * and XCloseDisplay, the two calls an earlier version made outside the
         * handlers' cover. */
        aioime_x_io_armed = 0;
        XSetErrorHandler(aioime_x_old_error);
        XSetIOErrorHandler(aioime_x_old_io);
        if (data)
            XFree(data);
        if (hint_name)
            XFree(hint_name);
        if (hint_class)
            XFree(hint_class);
        free(copy);
        display = NULL;
        return NULL;
    }
    aioime_x_old_error = XSetErrorHandler(aioime_x_error_handler);
    aioime_x_old_io = XSetIOErrorHandler(aioime_x_io_error_handler);
    aioime_x_io_armed = 1;
    aioime_x_error = 0;
    if (!display) {
        display = XOpenDisplay(NULL);
        if (!display) {
            aioime_x_io_armed = 0;
            XSetErrorHandler(aioime_x_old_error);
            XSetIOErrorHandler(aioime_x_old_io);
            return NULL;
        }
    }
    Atom active = XInternAtom(display, "_NET_ACTIVE_WINDOW", True);
    XSync(display, False);
    if (active != None && !aioime_x_error) {
        Atom type = None;
        int format = 0;
        unsigned long count = 0, after = 0;
        Window root = DefaultRootWindow(display);
        unsigned char *property = NULL;
        Status status = XGetWindowProperty(display, root, active, 0, 1, False, XA_WINDOW, &type, &format,
                                           &count, &after, &property);
        data = property;
        XSync(display, False);
        Window window = None;
        if (status == Success && !aioime_x_error && type == XA_WINDOW && format == 32 && count >= 1 && data)
            window = *(Window *)data;
        /* In a Wayland session the active window names an X11 window only, and may be stale
         * while a native Wayland app is focused: trusted there only with the focused state, so
         * an XWayland app keeps its identity and a stale name answers unnamed (the wrong app's
         * per-app settings are worse than none). Plain X11 is trusted as before. */
        const char *wayland = getenv("WAYLAND_DISPLAY");
        gboolean wayland_session = wayland && wayland[0];
        if (window != None &&
            aioime_active_window_trusted(wayland_session,
                                         wayland_session && aioime_window_focused(display, window))) {
            XClassHint hint = {0};
            if (XGetClassHint(display, window, &hint)) {
                /* Taken into the volatile holders at once: a jump in the sync
                 * below frees them through those, not through `hint`. (A jump
                 * inside XGetClassHint itself can still strand its allocations;
                 * nothing here can name them yet.) */
                hint_name = hint.res_name;
                hint_class = hint.res_class;
                XSync(display, False);
                if (!aioime_x_error) {
                    const char *name = hint_class ? hint_class : hint_name;
                    copy = name ? strdup(name) : NULL;
                }
            } else {
                XSync(display, False);
            }
        } else {
            XSync(display, False);
        }
    }
    if (data)
        XFree(data);
    if (hint_name)
        XFree(hint_name);
    if (hint_class)
        XFree(hint_class);
    if (aioime_x_error) {
        /* Whatever went wrong, the connection is not trusted again: closed here,
         * reopened at the next focus — closed while our handlers are still
         * installed and armed, so an IO error in the close jumps back above
         * instead of exiting. (A plain BadWindow closes a healthy connection
         * too — one reopen per focus that races a closing window, against
         * reading from a connection in an unknown state.) */
        XCloseDisplay(display);
        display = NULL;
        aioime_x_io_armed = 0;
        XSetErrorHandler(aioime_x_old_error);
        XSetIOErrorHandler(aioime_x_old_io);
        free(copy);
        return NULL;
    }
    aioime_x_io_armed = 0;
    XSetErrorHandler(aioime_x_old_error);
    XSetIOErrorHandler(aioime_x_old_io);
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
    /* The engine is being taken down: every callback and event handler answers nothing from here
     * on, however it is reached (a queued wake, a key the daemon had in flight, the bridge's own
     * close outputs). Atomic: the wake callback reads it from the session work's threads. */
    volatile gint disposing;
    /* A wake's idle callback is already queued: further wakes merge into it instead of queueing
     * without bound behind a busy main loop. Atomic, as `disposing` is. */
    volatile gint wake_pending;
    /* The content type the client actually set for this focus (`set_content_type` as it arrived,
     * before the focus or during it), and whether it set one at all. The engine's own cached copy
     * starts at purpose 0 whether a client set it or not, so the cache alone cannot tell a field
     * told ordinary from a field never told — this flag is that difference, and only a set type
     * is ever told to the bridge. Cleared at focus-out: the next field's client sets its own. */
    gboolean content_type_known;
    guint content_purpose;
    guint content_hints;
    /* This engine's wake token (in the live list from init to dispose), and the
     * focus bookkeeping the content type's freshness needs: `focused` while a
     * field holds the focus, `content_type_fresh` where the type was set while
     * unfocused — the GTK order, set-then-focus, which is the next field's
     * telling. A type set during a focus is that field's own and is never
     * carried into a following focus-in that arrives with no focus-out between
     * (the next field then starts unknown, as it should). */
    AioimeWakeToken *wake_token;
    /* Autocomplete's ghost is the preedit now: taken down before a focus-out or reset is
     * forwarded, so nothing of it is left for the client to commit as the field goes. */
    gboolean ghost_shown;
    gboolean focused;
    gboolean content_type_fresh;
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

/* What the bridge answers, as IBus calls. `userdata` is the engine itself. Every one of them is
 * silent once the engine is disposing: the bridge's close outputs, a wake queued before the
 * teardown, a key the daemon had in flight — none of them puts text or a panel into a field whose
 * engine is going away. */

static gboolean aioime_disposing(AioimeEngine *engine) {
    return g_atomic_int_get(&engine->disposing) != 0;
}

static void cb_commit(void *userdata, const char *text) {
    AioimeEngine *engine = AIOIME_ENGINE(userdata);
    if (aioime_disposing(engine))
        return;
    ibus_engine_commit_text(IBUS_ENGINE(engine), ibus_text_new_from_string(text ? text : ""));
}

static void cb_preedit(void *userdata, const char *text, int32_t cursor, int32_t visible, int32_t ghost) {
    AioimeEngine *engine = AIOIME_ENGINE(userdata);
    if (aioime_disposing(engine))
        return;
    IBusText *preedit = ibus_text_new_from_string(text ? text : "");
    if (text && text[0]) {
        if (ghost)
            /* Autocomplete's ghost: grey, not underlined — the Mac draws the same words greyed. */
            ibus_text_append_attribute(preedit, IBUS_ATTR_TYPE_FOREGROUND, 0x8a8a8a, 0, -1);
        else
            ibus_text_append_attribute(preedit, IBUS_ATTR_TYPE_UNDERLINE, IBUS_ATTR_UNDERLINE_SINGLE, 0, -1);
    }
    engine->ghost_shown = ghost && visible && text && text[0];
    /* Every preedit is `IBUS_ENGINE_PREEDIT_CLEAR`, the mode `ibus_engine_update_preedit_text`
     * always used: a client that settles its composition as the field loses focus or is reset
     * (GTK, Firefox, Chromium, and ibus-daemon on focus-out) then clears it instead of committing
     * it into the field. The ghost is a suggestion the user never accepted, and the panel's
     * preedit is a prompt and its input ("filter › abc") or a draft the core keeps and shows
     * again on return: committing either would put text in the field the user never chose, or
     * put it there twice. The bridge commits what should land, itself. */
    ibus_engine_update_preedit_text_with_mode(IBUS_ENGINE(engine), preedit,
                                              cursor > 0 ? (guint)cursor : 0, visible != 0,
                                              IBUS_ENGINE_PREEDIT_CLEAR);
}

static void cb_candidates(void *userdata, const char *const *texts, const char *const *comments, int32_t count,
                          int32_t highlighted, int32_t visible, int32_t horizontal) {
    AioimeEngine *engine = AIOIME_ENGINE(userdata);
    (void)comments; /* IBus candidates are one text; the bridge's comments have nowhere to go in the panel */
    if (aioime_disposing(engine) || !engine->table)
        return; /* the engine is being taken down: no panel is left to update */
    if (count < 0 || (count > 0 && !texts))
        count = 0;
    /* The orientation is the panel's decision each update (horizontal: the engine's candidates in a
     * row; vertical: every other list), not this engine's to fix at birth. */
    ibus_lookup_table_set_orientation(engine->table,
                                      horizontal ? IBUS_ORIENTATION_HORIZONTAL : IBUS_ORIENTATION_VERTICAL);
    ibus_lookup_table_clear(engine->table);
    for (int32_t index = 0; index < count; index++)
        /* A NULL row is a copy that failed on the Swift side (`strdup`): an empty row, never a
         * dereference of NULL in `ibus_text_new_from_string`. */
        ibus_lookup_table_append_candidate(engine->table,
                                           ibus_text_new_from_string(texts[index] ? texts[index] : ""));
    /* The cursor is the highlighted row, reset every update: left where a longer list put it, it
     * would name the wrong page for the next click (`on_candidate_clicked` reads the page from
     * it). No highlighted row: the first page, as a panel with no choice shows. */
    if (count > 0) /* libibus asserts cursor_pos < len: an empty table takes no cursor */
        ibus_lookup_table_set_cursor_pos(engine->table,
                                         highlighted >= 0 && highlighted < count ? (guint)highlighted : 0);
    ibus_engine_update_lookup_table(IBUS_ENGINE(engine), engine->table, visible != 0);
}

static void cb_auxiliary(void *userdata, const char *text, int32_t visible) {
    AioimeEngine *engine = AIOIME_ENGINE(userdata);
    if (aioime_disposing(engine))
        return;
    ibus_engine_update_auxiliary_text(IBUS_ENGINE(engine), ibus_text_new_from_string(text ? text : ""),
                                      visible != 0);
}

static void cb_delete_surrounding(void *userdata, int32_t offset, int32_t count) {
    AioimeEngine *engine = AIOIME_ENGINE(userdata);
    if (aioime_disposing(engine))
        return;
    if (count > 0)
        ibus_engine_delete_surrounding_text(IBUS_ENGINE(engine), (gint)offset, (guint)count);
}

/* The wake's idle callback. It holds a reference of its own from `cb_wake` to here, so the engine
 * it pumps is alive however the teardown raced it; a disposing engine (or one whose bridge is
 * already destroyed) is let go unpumped. The pending flag clears before the pump, so a wake the
 * pump itself provokes queues the next idle instead of merging into this one and being lost. */
static gboolean pump_on_idle(gpointer data) {
    AioimeEngine *engine = AIOIME_ENGINE(data);
    g_atomic_int_set(&engine->wake_pending, 0);
    if (!aioime_disposing(engine) && engine->bridge)
        aioime_engine_pump(engine->bridge);
    g_object_unref(engine);
    return G_SOURCE_REMOVE;
}

/* Called from any thread (the session's work answering). One idle at a time: a wake while one is
 * already queued merges into it — the pump drains everything queued by then — instead of piling
 * idle callbacks up behind a busy main loop. */
static void cb_wake(void *userdata) {
    /* `userdata` is a wake token. Nothing is dereferenced until the registry,
     * under its lock, confirms the token is live: the lookup compares pointer
     * values only, so a wake racing the engine's finalize touches no freed
     * memory. The reference is taken under the same lock dispose removes the
     * token under, so the engine cannot be finalized between the check and
     * the ref. */
    g_mutex_lock(&aioime_live_engines_lock);
    GList *entry = g_list_find(aioime_live_tokens, userdata);
    if (!entry) {
        g_mutex_unlock(&aioime_live_engines_lock);
        return;
    }
    AioimeEngine *engine = AIOIME_ENGINE(((AioimeWakeToken *)entry->data)->engine);
    if (aioime_disposing(engine) ||
        !g_atomic_int_compare_and_exchange(&engine->wake_pending, 0, 1)) {
        g_mutex_unlock(&aioime_live_engines_lock);
        return;
    }
    g_object_ref(engine);
    g_mutex_unlock(&aioime_live_engines_lock);
    g_idle_add(pump_on_idle, engine);
}

/* The engine's events, forwarded to the bridge. Each holds a reference across the bridge call and
 * re-checks the bridge after it: the call can re-enter (a commit that moves the focus, a panel
 * answer that ends the field), and where the engine was disposed under it, nothing further is
 * forwarded — in particular the after-key flush, which would commit into whatever field is next. */

static void *aioime_bridge_if_live(AioimeEngine *engine) {
    return aioime_disposing(engine) ? NULL : engine->bridge;
}

static gboolean aioime_bridge_still(AioimeEngine *engine, void *bridge) {
    return !aioime_disposing(engine) && engine->bridge == bridge;
}

static gboolean aioime_process_key_event(IBusEngine *ibus_engine, guint keyval, guint keycode, guint state) {
    AioimeEngine *engine = AIOIME_ENGINE(ibus_engine);
    void *bridge = aioime_bridge_if_live(engine);
    if (!bridge)
        return FALSE;
    gchar characters[8] = {0};
    gunichar unicode = ibus_keyval_to_unicode(keyval);
    if (unicode)
        g_unichar_to_utf8(unicode, characters);
    g_object_ref(engine);
    int32_t taken = aioime_engine_key(bridge, keyval, keycode, state, characters);
    if (aioime_bridge_still(engine, bridge))
        aioime_engine_flush_after_key(bridge);
    g_object_unref(engine);
    return taken != 0;
}

static void aioime_focus_in(IBusEngine *ibus_engine) {
    AioimeEngine *engine = AIOIME_ENGINE(ibus_engine);
    void *bridge = aioime_bridge_if_live(engine);
    if (bridge) {
        g_object_ref(engine);
        /* The field's content type, told to the bridge before the focus is — where the client
         * actually set one for this focus. The GTK client sets the type before it focuses the
         * field (verified in the client source, in that order), so a password or PIN purpose
         * arrives through `set_content_type` ahead of this and is known here; an ordinary purpose
         * set the same way is the context's starting value, which the daemon does not forward, so
         * it is not known — and it is not invented from the engine's cached default, which reads
         * purpose 0 for a field never told exactly as for a field told ordinary. An untold field
         * stays unknown to the bridge, and unknown is unread: the core's rule for a field that
         * might be a password field. A client that sets a type that differs — a password purpose,
         * a hint — is heard, before the focus or during it. */
        /* Only a fresh telling (set while unfocused, for this field) is told
         * here. A focus-in with no focus-out before it, and no fresh telling,
         * is a new field whose client set nothing: the last field's type is
         * cleared, never carried over — a password purpose must not brand the
         * next field, nor an ordinary one clear it. */
        if (engine->content_type_known && engine->content_type_fresh)
            aioime_engine_content_type(bridge, engine->content_purpose, engine->content_hints);
        else if (engine->focused) {
            engine->content_type_known = FALSE;
        }
        engine->content_type_fresh = FALSE;
        engine->focused = TRUE;
        if (aioime_bridge_still(engine, bridge)) {
            char *app = aioime_active_app();
            if (aioime_bridge_still(engine, bridge))
                aioime_engine_focus_in_app(bridge, app);
            free(app);
        }
        g_object_unref(engine);
    } else {
        engine->focused = TRUE;
        engine->content_type_fresh = FALSE;
    }
    IBUS_ENGINE_CLASS(aioime_engine_parent_class)->focus_in(ibus_engine);
    /* The surrounding text asked for anew: switching back to a field whose text and caret never
     * changed, the client library and daemon dedup their telling, so without asking, the bridge
     * starts the focus with no selection to read. The client answers with the field it has now —
     * never the previous field's text, which is why this asks instead of re-forwarding a cache.
     * (The content type has no such asking: an untold field stays untold, as it must.) */
    if (!aioime_disposing(engine))
        ibus_engine_get_surrounding_text(ibus_engine, NULL, NULL, NULL);
}

/* The ghost taken down before the bridge hears of the focus going or the reset: its preedit is
 * cleared (never committed) first, so no client settles it into the field while the bridge's own
 * answers to the blur or cancel are still going in. The bridge clears it again in its own state;
 * a second empty preedit is nothing. */
static void aioime_clear_ghost(AioimeEngine *engine) {
    if (!engine->ghost_shown)
        return;
    engine->ghost_shown = FALSE;
    ibus_engine_update_preedit_text_with_mode(IBUS_ENGINE(engine), ibus_text_new_from_string(""), 0, FALSE,
                                              IBUS_ENGINE_PREEDIT_CLEAR);
}

static void aioime_focus_out(IBusEngine *ibus_engine) {
    AioimeEngine *engine = AIOIME_ENGINE(ibus_engine);
    aioime_clear_ghost(engine);
    void *bridge = aioime_bridge_if_live(engine);
    if (bridge) {
        g_object_ref(engine);
        aioime_engine_focus_out(bridge);
        g_object_unref(engine);
    }
    /* The next field's client sets its own type: what this field's set is not carried over. */
    engine->content_type_known = FALSE;
    engine->content_type_fresh = FALSE;
    engine->focused = FALSE;
    IBUS_ENGINE_CLASS(aioime_engine_parent_class)->focus_out(ibus_engine);
}

static void aioime_reset(IBusEngine *ibus_engine) {
    AioimeEngine *engine = AIOIME_ENGINE(ibus_engine);
    aioime_clear_ghost(engine);
    void *bridge = aioime_bridge_if_live(engine);
    if (bridge) {
        g_object_ref(engine);
        aioime_engine_reset(bridge);
        /* The bridge drops what the field told with the composition; the type the client set for
         * this focus is told again, so the field is not left unknown by a reset alone. */
        if (aioime_bridge_still(engine, bridge) && engine->content_type_known)
            aioime_engine_content_type(bridge, engine->content_purpose, engine->content_hints);
        g_object_unref(engine);
    }
    IBUS_ENGINE_CLASS(aioime_engine_parent_class)->reset(ibus_engine);
    /* And the surrounding text asked for anew, as at a focus: a reset that moved the caret is
     * told of it by the answer, and one that changed nothing still leaves the bridge the text
     * it kept across the reset (the same field, the same selection). */
    if (!aioime_disposing(engine))
        ibus_engine_get_surrounding_text(ibus_engine, NULL, NULL, NULL);
}

/* The engine will use surrounding text. The asking is the construct-time `active-surrounding-text`
 * property (see `aioime_engine_constructor`); the get here, with nothing to fill, asks once more, for
 * stacks where the enable-time request is the one that holds. The parent's enable runs first, as the
 * other handlers run theirs. */
static void aioime_enable(IBusEngine *ibus_engine) {
    AioimeEngine *engine = AIOIME_ENGINE(ibus_engine);
    IBusEngineClass *parent = IBUS_ENGINE_CLASS(aioime_engine_parent_class);
    if (parent->enable)
        parent->enable(ibus_engine);
    if (!aioime_disposing(engine))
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
    void *bridge = aioime_bridge_if_live(engine);
    if (bridge) {
        g_object_ref(engine);
        aioime_engine_surrounding_text(bridge, text ? ibus_text_get_text(text) : NULL,
                                       cursor_index > INT32_MAX ? INT32_MAX : (int32_t)cursor_index,
                                       anchor_pos > INT32_MAX ? INT32_MAX : (int32_t)anchor_pos);
        g_object_unref(engine);
    }
}

/* What the field is for (a password field among the purposes), as the client set it: recorded as
 * known for this focus and forwarded to the bridge; the parent's handler keeps the engine's own
 * copy. This handler firing is the only proof a client set a type at all (`content_type_known`). */
static void aioime_set_content_type(IBusEngine *ibus_engine, guint purpose, guint hints) {
    AioimeEngine *engine = AIOIME_ENGINE(ibus_engine);
    IBusEngineClass *parent = IBUS_ENGINE_CLASS(aioime_engine_parent_class);
    if (parent->set_content_type)
        parent->set_content_type(ibus_engine, purpose, hints);
    engine->content_type_known = TRUE;
    engine->content_purpose = purpose;
    engine->content_hints = hints;
    /* Set while unfocused: the next field's telling (the GTK order), fresh for
     * the focus-in that follows. Set during a focus: this field's own, told
     * below at once and never fresh for a later focus. */
    engine->content_type_fresh = !engine->focused;
    void *bridge = aioime_bridge_if_live(engine);
    if (bridge) {
        g_object_ref(engine);
        aioime_engine_content_type(bridge, purpose, hints);
        g_object_unref(engine);
    }
}

static void on_candidate_clicked(IBusEngine *ibus_engine, guint index, guint button, guint state) {
    AioimeEngine *engine = AIOIME_ENGINE(ibus_engine);
    (void)state;
    void *bridge = aioime_bridge_if_live(engine);
    if (!bridge)
        return;
    g_object_ref(engine);
    /* IBus panels (ibus-ui-gtk3, GNOME Shell) report the clicked row relative to the page they show, and
     * the page shown is the one holding the table's cursor (set to the highlighted row in cb_candidates).
     * The bridge numbers rows across the whole list, so the page's first row is added back here; without
     * it a click on page 2 (clipboard history past 10 rows) picked a row from page 1. */
    int32_t row = (int32_t)index;
    if (engine->table) {
        row = aioime_candidate_absolute_row(index, ibus_lookup_table_get_page_size(engine->table),
                                            ibus_lookup_table_get_cursor_pos(engine->table),
                                            ibus_lookup_table_get_number_of_candidates(engine->table));
        if (row < 0) {
            g_object_unref(engine);
            return; /* a click past the end of the list: nothing to pick */
        }
    }
    /* Button 3 is a right-click: on the Mac it deletes the row's candidate where a click picks it. */
    if (button == 3)
        aioime_engine_candidate_deleted(bridge, row);
    else
        aioime_engine_candidate_clicked(bridge, row);
    if (aioime_bridge_still(engine, bridge))
        aioime_engine_flush_after_key(bridge);
    g_object_unref(engine);
}

/* The panel's page and cursor buttons. They are the keyboard's own keys sent to the session —
 * Page Up/Down, ↑, ↓ — so the core moves its highlighted row exactly as it does for those keys,
 * and the next candidate update puts the table's cursor (and the page shown, and the page a
 * click is read against) where the core put it. Moving the lookup table's cursor alone, as the
 * parent class would, would be overwritten by that update and leave the click's page a guess.
 * The parent handlers are therefore not called. */
static void aioime_panel_key(IBusEngine *ibus_engine, guint keyval) {
    AioimeEngine *engine = AIOIME_ENGINE(ibus_engine);
    void *bridge = aioime_bridge_if_live(engine);
    if (!bridge)
        return;
    g_object_ref(engine);
    aioime_engine_key(bridge, keyval, 0, 0, "");
    if (aioime_bridge_still(engine, bridge))
        aioime_engine_flush_after_key(bridge);
    g_object_unref(engine);
}

static void aioime_page_up(IBusEngine *ibus_engine) { aioime_panel_key(ibus_engine, 0xFF55); }     /* Prior */
static void aioime_page_down(IBusEngine *ibus_engine) { aioime_panel_key(ibus_engine, 0xFF56); }   /* Next */
static void aioime_cursor_up(IBusEngine *ibus_engine) { aioime_panel_key(ibus_engine, 0xFF52); }   /* Up */
static void aioime_cursor_down(IBusEngine *ibus_engine) { aioime_panel_key(ibus_engine, 0xFF54); } /* Down */

static void aioime_engine_dispose(GObject *object) {
    AioimeEngine *engine = AIOIME_ENGINE(object);
    /* Out of the live list first, so a wake already in flight on a work thread finds no entry and
     * dereferences nothing; disposing next, so every callback the bridge's close provokes is
     * silent; then the bridge itself. */
    g_mutex_lock(&aioime_live_engines_lock);
    /* Dispose may run more than once (GObject's contract): only the run that
     * finds the token still live retires it, so the retired list never gains
     * a duplicate node for one token (batch 7). */
    if (g_list_find(aioime_live_tokens, engine->wake_token)) {
        aioime_live_tokens = g_list_remove(aioime_live_tokens, engine->wake_token);
        aioime_retired_tokens = g_list_prepend(aioime_retired_tokens, engine->wake_token);
    }
    g_mutex_unlock(&aioime_live_engines_lock);
    g_atomic_int_set(&engine->disposing, 1);
    if (engine->bridge) {
        aioime_engine_destroy(engine->bridge);
        engine->bridge = NULL;
    }
    g_clear_object(&engine->table);
    G_OBJECT_CLASS(aioime_engine_parent_class)->dispose(object);
}

/* Every live engine taken down, for main.c's disconnect: the bridges close (their sessions end,
 * their queued wakes drop) before the shell stops, instead of the process quitting under them.
 * Disposing is enough — the factory's references let the objects go in their own time, and a
 * disposed engine answers nothing further. */
void aioime_engines_destroy_all(void) {
    g_mutex_lock(&aioime_live_engines_lock);
    GList *engines = NULL;
    for (GList *item = aioime_live_tokens; item; item = item->next) {
        engines = g_list_prepend(engines, ((AioimeWakeToken *)item->data)->engine);
        g_object_ref(((AioimeWakeToken *)item->data)->engine);
    }
    g_mutex_unlock(&aioime_live_engines_lock);
    for (GList *item = engines; item; item = item->next) {
        g_object_run_dispose(G_OBJECT(item->data));
        g_object_unref(item->data);
    }
    g_list_free(engines);
}

static void aioime_engine_init(AioimeEngine *engine) {
    /* In the live list before the bridge is made, so a wake the bridge provokes while it is being
     * made already finds its engine. */
    engine->wake_token = g_new0(AioimeWakeToken, 1);
    engine->wake_token->engine = engine;
    g_mutex_lock(&aioime_live_engines_lock);
    aioime_live_tokens = g_list_prepend(aioime_live_tokens, engine->wake_token);
    g_mutex_unlock(&aioime_live_engines_lock);
    /* The table is this engine's, reused for every update — so its floating reference is sunk here and the
     * engine owns it outright until dispose. IBusSerializable objects (the lookup table, each IBusText) are
     * born floating, and libibus's update calls (ibus_engine_update_lookup_table among them) unref a floating
     * object they are handed, as their way of taking it: a fresh text per call is right, but the one table
     * handed over again and again was destroyed by the first update that carried it, and every later call
     * (a reset, a focus-out, the next key's candidates) dereferenced the freed table and segfaulted. The
     * per-candidate texts in cb_candidates are created fresh each call, as that contract expects. */
    engine->table = g_object_ref_sink(ibus_lookup_table_new(10, 0, TRUE, FALSE));
    ibus_lookup_table_set_orientation(engine->table, IBUS_ORIENTATION_VERTICAL);
    engine->bridge = aioime_engine_create(engine, engine->wake_token, cb_commit, cb_preedit, cb_candidates,
                                          cb_auxiliary, cb_delete_surrounding, cb_wake);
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
    IBUS_ENGINE_CLASS(klass)->page_up = aioime_page_up;
    IBUS_ENGINE_CLASS(klass)->page_down = aioime_page_down;
    IBUS_ENGINE_CLASS(klass)->cursor_up = aioime_cursor_up;
    IBUS_ENGINE_CLASS(klass)->cursor_down = aioime_cursor_down;
}
