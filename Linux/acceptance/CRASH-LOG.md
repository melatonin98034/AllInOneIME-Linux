# RESOLVED — 2026-12-09 (see the resolution section at the end of this file)

# Engine crash log — first real-desktop acceptance, 2026-12-08 21:07–21:12 PT

Binary: `/usr/libexec/allinoneime-ibus` (built 2026-12-08 21:02 from commit 77e7edb,
installed with `make -C IBus install`). Daemon: `ibus-daemon --xim
--panel=/usr/libexec/ibus-ui-gtk3 --verbose` (foreground, kept alive by its
parent shell). Three crashes, same fault, captured in the daemon's stderr.

Fault (all three): `Signal 11: Bad pointer dereference at 0x0000000000000000`,
frame 0 in `libibus-1.0.so.5.0.529`, frame 1 `cb_candidates + 80`.
`addr2line` on the faulting libibus address resolves to `ibus_lookup_table_clear`
— i.e. `cb_candidates` (`Linux/IBus/engine.c`) dereferences a NULL
`engine->table`. The exact reason the table pointer is invalid at that moment
was not pinned down (no gdb on this machine); the two candidates are (a) the
engine's `dispose` already ran while a queued reset/focus-out was still
delivered, or (b) the table is used after the engine was disposed. A gdb
session on the engine would settle it.

## Crash 1 — focus-out after the client died

Trigger: mousepad held the focus; `pkill -x mousepad` killed it; the daemon
delivered focus-out to the engine (pid 17494).

```
Thread 0 "allinoneime-ibu" crashed:
 0  libibus-1.0.so.5.0.529
 1  cb_candidates + 80 in allinoneime-ibus
 2  closure #1 in closure #3 in CBridgeClient.updateCandidates(_:highlighted:visible:) + 901
    at Linux/Sources/AllInOneIMELinux/IBusBridgeC.swift:73:27
 8  CBridgeClient.updateCandidates(_:highlighted:visible:) + 645
    at Linux/Sources/AllInOneIMELinux/IBusBridgeC.swift:71:15
10  SessionBridge.showPanel(_:) + 1767 at SessionBridge.swift:213:20
11  SessionBridge.apply(_:) + 2781 at SessionBridge.swift:173:17
12  SessionBridge.focusOut() + 207 at SessionBridge.swift:63:9
13  aioimeEngineFocusOut(_:) + 98 at IBusBridgeC.swift:120:25
15  aioime_focus_out + 71 in allinoneime-ibus
```

## Crash 2 — reset on focus change mid-composition

Trigger: mousepad focused, typed `ni` (engine alive, keys consumed, no preedit
shown), then focus moved to xclock. Engine pid 17729, thread 17730.

```
Thread 0 "allinoneime-ibu" crashed:
 0  libibus-1.0.so.5.0.529
 1  cb_candidates + 80 in allinoneime-ibus
 2  closure #1 in closure #3 in CBridgeClient.updateCandidates(_:highlighted:visible:) + 901
    at IBusBridgeC.swift:73:27
 8  CBridgeClient.updateCandidates(_:highlighted:visible:) + 645 at IBusBridgeC.swift:71:15
10  SessionBridge.showPanel(_:) + 1767 at SessionBridge.swift:213:20
11  SessionBridge.apply(_:) + 2781 at SessionBridge.swift:173:17
12  SessionBridge.reset() + 207 at SessionBridge.swift:79:9
13  aioimeEngineReset(_:) + 98 at IBusBridgeC.swift:125:25
15  aioime_reset + 71 in allinoneime-ibus
```

Control: a bare focus change mousepad -> xclock with NO composition active did
NOT crash the engine (same engine survived). The crash needs an active
composition when the reset/focus-out arrives.

## Crash 3 — reset during composition (second instance)

Trigger: fresh engine pid 17888, typed `n` (alive, no preedit), then `ihao`
(composition `nihao` in progress); a reset arrived and crashed it the same way.
Thread 17889. Stack identical to crash 2 (frames 0–15: `aioime_reset` ->
`SessionBridge.reset()` -> `showPanel` -> `updateCandidates` ->
`cb_candidates + 80` -> `ibus_lookup_table_clear`).

## Aftermath (all three)

- The engine process is gone; `ibus engine` then reports `No engine is set`
  (the daemon loses the global engine when its process dies).
- Keystrokes typed after the crash bypass the engine and land in the document
  directly — and out of order: typing `nihao` + Space produced `hiona `, and a
  later run produced `nahio` (verified from the clipboard with
  `xclip -o -selection clipboard`). The reordering is a downstream symptom of
  the engine dying mid-keystroke-stream, not a separate bug (no reordering was
  seen while the engine stayed alive).

---

# Resolution — 2026-12-09

**Root cause found, with a debugger on the engine (the gdb session this file
asked for). It is not a torn-down engine and not a dispose-ordering race: it is
libibus's floating-reference contract.**

`IBusSerializable` objects — the lookup table included — are born with a
*floating* reference, and libibus's update calls take ownership of one:
`ibus_engine_update_lookup_table` (ibusengine.c, 1.5.29) ends with

```c
if (g_object_is_floating (table)) {
    g_object_unref (table);
}
```

and `ibus_engine_commit_text` / `ibus_engine_update_preedit_text` /
`ibus_engine_update_auxiliary_text` do the same to their `IBusText`. That
contract is right for the per-call texts (cb_commit / cb_preedit /
cb_auxiliary create a fresh one each call, and `ibus_lookup_table_append_candidate`
ref-sinks each candidate). But `engine->table` was created once in
`aioime_engine_init` and handed over on *every* `cb_candidates`: the first
update that carried it — usually a focus-in/focus-out hide with zero rows —
unreffed the floating reference and **finalized the table on the spot**. The
engine kept a dangling pointer, and the *next* candidate update called
`ibus_lookup_table_clear` on freed memory: `table->g_class` is garbage, the
type check at the top of `ibus_lookup_table_clear` dereferences it, SIGSEGV
at a null-ish address — the three stacks above (reset and focus-out are
simply the most common *second* updates during a composition).

Reproduction before the fix (2026-12-09, gdb on the engine, Chinese config
present): the very first composing key (`n`) crashed in
`ibus_lookup_table_clear` from `cb_candidates` (count=1, visible=1), one call
after a count=0 hide had silently destroyed the table; `engine->table` read
`0x55555709cfc0`, non-NULL and dangling.

**Fix** (`Linux/IBus/engine.c`, the only file changed):

- `aioime_engine_init` now sinks the reference:
  `engine->table = g_object_ref_sink(ibus_lookup_table_new(...))` — the
  engine owns the table outright, `g_object_is_floating` is false forever,
  no update call can take it, and dispose's `g_clear_object` releases the
  owned reference (after the bridge is destroyed, as before).
- `cb_candidates` returns early when `engine->table` is NULL (a panel update
  racing dispose has no panel left to update).

**Verified** by the same desktop run that crashed before (see ACCEPTANCE.md,
"Second acceptance"): preedit and candidates show, Space commits, focus
changes and an app kill mid-composition no longer crash; the engine process
and the daemon's global engine survive all of it.

One more finding from the same session, unrelated to the crash: on this VM
(running as root with `HOME=/home/hatch`) the engine found **no config at
all** — `CorePaths.home` is `homeDirectoryForCurrentUser` (the passwd entry,
`/root`), so the config it reads is `/root/.config/allinoneime/config.json`.
With no file there, `Config.fresh` follows the system language (English) and
the session never enters Chinese mode: keys pass through as plain text, which
is the "no preedit, no candidates" half of the first acceptance. A config
with Chinese first (`{"inputLanguages": ["zh", "en"], "defaultInput": "zh"}`)
at the passwd-home path makes composition work. On a normal user install
HOME and the passwd home agree, so this is an artifact of this VM's
root-with-foreign-HOME setup — but any future acceptance here must write the
config to `/root/.config/allinoneime/`.
