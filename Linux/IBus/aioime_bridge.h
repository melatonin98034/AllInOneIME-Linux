/* The C ABI of the Linux shell's Swift library (Linux/Sources/AllInOneIMELinux/IBusBridgeC.swift declares the
 * same): the IBus engine in this folder is a GObject subclass, a thing Swift cannot define, so it forwards key
 * events and focus changes to the Swift bridge behind these calls, and does what the bridge answers through the
 * callbacks it registers at `aioime_engine_create`. Strings are UTF-8; a string a callback is handed is valid only
 * for the call. All calls happen on the engine's main thread. A NULL engine pointer is tolerated by every call
 * (it does nothing; `aioime_engine_key` answers 0). Candidate indexes — the highlighted row handed to the
 * candidates callback, and the index handed back by a click — are absolute indexes into the rows last shown
 * (the same index space on both sides): the lookup table is built from those rows in order and its cursor is
 * set to the highlighted index. IBus panels report a click relative to the page they show, so engine.c turns
 * that page-relative index into the absolute one before calling `aioime_engine_candidate_clicked`. */
#ifndef AIOIME_BRIDGE_H
#define AIOIME_BRIDGE_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef void (*AioimeCommitFn)(void *userdata, const char *text);
/* `ghost` nonzero: autocomplete's suggestion, drawn grey after the caret instead of underlined. */
typedef void (*AioimePreeditFn)(void *userdata, const char *text, int32_t cursor, int32_t visible, int32_t ghost);
/* `horizontal` nonzero: the rows side by side (the panel's decision, `PanelModel.horizontal` in the
 * core: the engine's candidates in a row where the settings say so, every other list in a column). */
typedef void (*AioimeCandidatesFn)(void *userdata, const char *const *texts, const char *const *comments,
                                   int32_t count, int32_t highlighted, int32_t visible, int32_t horizontal);
typedef void (*AioimeAuxiliaryFn)(void *userdata, const char *text, int32_t visible);
typedef void (*AioimeDeleteSurroundingFn)(void *userdata, int32_t offset, int32_t count);
typedef void (*AioimeWakeFn)(void *userdata);

/* What main does first: the shell's platform, installed before anything reads it. */
void aioime_shell_start(void);

/* `@js`'s child process (`--run-js`): the code on standard input, evaluated in the platform's
 * JavaScript (QuickJS-ng), its printed result on standard output; the exit status. Main answers
 * the option with this alone, before the shell or IBus starts. */
int32_t aioime_run_js(void);

/* What main does as it ends (its bus disconnected): the question sessions' processes end with it. */
void aioime_shell_stop(void);

/* librime ended before the process does (its deployment joined, its sessions dropped, `finalize`):
 * main calls it once the engines are down, on every way out. A no-op where librime never started,
 * and only ever done once. */
void aioime_rime_finalize(void);

/* The row a panel click means, as an absolute index into the rows last shown, or -1 for a click
 * past the end. Panels report the click relative to the page they show, and the page shown is the
 * one holding the lookup table's cursor (the highlighted row), so the page's first row is added
 * back. An index at or past the page size cannot be page-relative and is taken as absolute already.
 * Pure arithmetic, kept here so it can be checked without a daemon: page size 10, cursor on row 15,
 * click 0 is row 10 — a 20-row clipboard history's second page — never row 0. */
static inline int32_t aioime_candidate_absolute_row(uint32_t index, uint32_t page_size, uint32_t cursor,
                                                    uint32_t rows) {
    uint32_t absolute = index;
    if (page_size > 0 && index < page_size)
        absolute = (cursor / page_size) * page_size + index;
    return absolute < rows ? (int32_t)absolute : -1;
}

/* Whether a `ibus_bus_request_name` reply says this process owns the name: 1 is the primary owner.
 * With `IBUS_BUS_NAME_FLAG_DO_NOT_QUEUE` a second engine process is told so at once (3, the name
 * exists) instead of being queued (2) behind the first, unreachable in its main loop. */
static inline int aioime_name_reply_is_primary(uint32_t reply) { return reply == 1; }

/* Whether `_NET_ACTIVE_WINDOW` may be trusted to name the app being typed into. On a plain X11
 * session it may. In a Wayland session it names X11 windows only: while a native Wayland app is
 * focused it can still name the last X11 app, so there the window must also carry the focused
 * state (`_NET_WM_STATE_FOCUSED`) — an XWayland app actually being typed into does, and keeps its
 * identity; a stale name without it answers unnamed rather than the wrong app. */
static inline int aioime_active_window_trusted(int wayland_session, int window_focused) {
    return !wayland_session || window_focused;
}

/* Makes an engine: the pointer to hand back to every other call here. `userdata` goes to every callback
 * except `wake`, which gets `wake_userdata`: the wake may arrive from any thread at any moment, including
 * after the engine is gone, so it is handed an opaque token the C side can look up by pointer value alone
 * without dereferencing anything first. */
void *aioime_engine_create(void *userdata, void *wake_userdata, AioimeCommitFn commit, AioimePreeditFn preedit,
                           AioimeCandidatesFn candidates, AioimeAuxiliaryFn auxiliary,
                           AioimeDeleteSurroundingFn delete_surrounding, AioimeWakeFn wake);
/* Takes an engine down: its session ends, then it is let go. */
void aioime_engine_destroy(void *engine);

void aioime_engine_focus_in(void *engine);
/* Focus, with the app the field is in as the engine could learn it (its window's class on X11);
   NULL: not learned (a Wayland session, no window active). */
void aioime_engine_focus_in_app(void *engine, const char *app);
void aioime_engine_focus_out(void *engine);
void aioime_engine_reset(void *engine);

/* A key in the field: 1 when the session took it (IBus then keeps it from the application), else 0. `characters`
 * is what the key types (ibus_keyval_to_unicode); NULL for no character. */
int32_t aioime_engine_key(void *engine, uint32_t keyval, uint32_t keycode, uint32_t state, const char *characters);

/* What was to go in once the key being answered was done, done now: called as the key callback returns. */
void aioime_engine_flush_after_key(void *engine);

/* A row of the candidate table clicked, by its index. */
void aioime_engine_candidate_clicked(void *engine, int32_t index);

/* A row of the candidate table right-clicked, by its index: the candidate on it is the one to
   delete (the Mac's right-click on a row), where a click picks it. */
void aioime_engine_candidate_deleted(void *engine, int32_t index);

/* The field's text around the caret, as the client told it (`IBusEngine::set-surrounding-text`): `cursor`
 * and `anchor` are its positions in `text`, in characters; `text` NULL: the client tells none now. */
void aioime_engine_surrounding_text(void *engine, const char *text, int32_t cursor, int32_t anchor);

/* What the field is for, as the client actually set it (`IBusEngine::set-content-type` as it
 * arrives, and told again at focus-in and reset where the client set one for this focus): an
 * IBusInputPurpose and its IBusInputHints, as they came. Never called for a field whose client
 * set no type — the engine's cached default purpose is not a telling. */
void aioime_engine_content_type(void *engine, uint32_t purpose, uint32_t hints);

/* The session's work's answers, handed in: called from the idle callback `wake` arranged. */
void aioime_engine_pump(void *engine);

#ifdef __cplusplus
}
#endif

#endif /* AIOIME_BRIDGE_H */
