# AllInOneIME on Linux

A skeleton of the Linux shell, layered like the macOS shell: a thin framework process in front, the shared core
(`../Core`) behind it, and the platform filled in where the core asks for it. It builds, its bridge runs, and —
since 2026-12-09 — it types real pinyin into a real desktop application through librime (see
`acceptance/ACCEPTANCE.md`, third acceptance; "What is missing" below is what is still not there).

## Why IBus

The core's engine layer already speaks X11: `PinyinEngine` takes X11 keysyms and X11 modifier masks, and IBus
key events are X11 keyvals with the same state bits, so keys cross with a table lookup and no translation layer.
IBus also draws the candidate window and shows the preedit itself, so the shell needs no window code of its own.
Fcitx5 is a fine framework, but its plugin ABI is C++ with CMake modules; for a skeleton, IBus's C API is the
smaller step. An `IBusEngine` is a GObject subclass, which Swift cannot define, so the framework glue is a thin
C layer (`IBus/`) and everything behind it is Swift, called through a small C ABI (`IBus/aioime_bridge.h`).

## How it maps to the macOS shell

| macOS shell | Linux shell |
| --- | --- |
| `Sources/AllInOneIME/main.swift` (IMKServer, registration) | `IBus/main.c` + `aioime_shell_start` (factory, component XML registration) |
| `Resources/Info.plist` (input-method registration) | `IBus/allinoneime.xml` (IBus component) |
| `InputController.swift` (IMK events → the session, the session's answers → the field) | `Sources/AllInOneIMELinux/SessionBridge.swift` + `IBus/engine.c` |
| `CandidatePanel.swift` (the panel window) | IBus's own lookup table and preedit — no window of ours |
| `SessionServices+Mac.swift` (`SessionServices.mac`) | `Sources/AllInOneIMELinux/LinuxSessionServices.swift` (`SessionServices.linux`) |
| `MacPlatform.swift` (`Platform.mac`) | `Sources/AllInOneIMELinux/LinuxPlatform.swift` (`Platform.linux`) |
| `MacKeyCodes.swift` (Carbon key codes) | `Sources/AllInOneIMELinux/IBusKeyMapping.swift` (IBus keyvals) |
| `RimeService` (librime through `AllInOneIMERime`) | `RimeEngine.swift` + `Sources/CRimeLinux/` — librime 1.16.1 through this shell's own wrapper (the core's `AllInOneIMERime` stays macOS/Windows); `StandInEngine.swift` remains the tests' whole-word stand-in and the fallback |
| Settings app, menu, installer | `Settings/allinoneime-settings` — a GTK window over `allinoneime-config` (AI + General pages; the Mac's other pages are still missing), no menu, no installer |

Two shape differences from the Mac, both the framework's, not the product's:

- **The composition shows as preedit.** The Mac marks nothing in the field and keeps the composition in its
  panel's input line. IBus's plain path is preedit in the field, so the bridge shows the panel model's line —
  prompt and text — as the preedit, and commits only what the core says to commit. Where an application refuses
  preedit, IBus falls back to its own window with the same text.
- **No per-field client handle.** IBus gives an engine one field at a time (focus in/out), so the bridge owns one
  session per engine, as the core's model expects.

## Layout

- `Package.swift` — the shell as its own package, depending on `../Core` by path, as the Mac shell does.
- `Sources/AllInOneIMELinux/` — the Swift shell: the bridge, the key mapping, the platform, the session services,
  the C ABI the IBus side calls.
- `IBus/` — the C engine and process, the component XML, and a Makefile that builds both halves.
- `Tests/` — headless smoke tests: the bridge driven with IBus key values, no daemon or display needed.

## Build and test

```sh
export PATH=<swift-6.4-toolchain>/usr/bin:$PATH
swift build          # the Swift shell
swift test           # the bridge smoke tests
make -C IBus         # the engine binary: IBus/build/allinoneime-ibus (+ its component XML and the core's
                     # resource bundle beside it)
make -C IBus install # /usr/libexec/allinoneime-ibus, /usr/share/ibus/component/allinoneime.xml
```

Needs `libibus-1.0-dev` (pkg-config `ibus-1.0`) for the C half, and librime 1.16.1 built from the official
source release (with its lua, octagram and predict plugins) installed under `/usr/local` (pkg-config `rime`)
for level one; `make -C IBus install` also puts rime-ice's data (the root Makefile pins the release) in
`/usr/share/allinoneime/rime` when `RIME_ICE_DIR` names it unpacked.

Checked on this machine (no desktop): `swift build` and the C link pass; `swift test` passes (type `nihao`,
the preedit shows it and the candidates offer 你好； space commits 你好； Backspace and Escape behave; a clicked
candidate commits); and under `dbus-run-session` with `ibus-daemon` running, the daemon accepts the engine —
`ibus engine allinoneime` sets it as the current engine with the process standing.

## What is missing

For real typing on a real desktop, in the order it will be felt:

1. **A desktop to type into — built 2026-12-08, and the first acceptance
   failed on the engine, not the desktop.** Xvfb + openbox + mousepad +
   `ibus-daemon` now run on this machine (see `acceptance/ACCEPTANCE.md` for the
   package list and `acceptance/start-desktop.sh`); the engine registers, sets
   as current and spawns on focus. But typing never shows a preedit or a
   candidate window, and the engine segfaults three times in `cb_candidates`
   (`ibus_lookup_table_clear` on a NULL table) when the field is reset or loses
   focus mid-composition (full stacks in `acceptance/CRASH-LOG.md`). That crash is fixed and typing passes
   since the second acceptance (2026-12-09, in the same file). Two setup
   gotchas worth keeping: the GTK3 IM module lives in the separate `ibus-gtk3`
   package (without it keys bypass IBus entirely), and a non-daemonized
   `ibus-daemon` exits when its parent shell exits, so it must run
   `--daemonize`. First acceptance on a GNOME/IBus desktop is still untried; the Xvfb stack is the one
   exercised.
2. **librime's depth.** Wired 2026-12-09 (third acceptance): librime 1.16.1 + rime-ice through this shell's
   own `CRimeLinux`/`RimeEngine`, since `AllInOneIMERime` is excluded from the core's Linux build. Not yet at
   the Mac wrapper's depth: personal dictionaries, English words among the candidates, the removed-candidates
   Lua filter, redeploys as the settings change, and background deployment (the first engine waits out the
   deployment instead) are all still missing.
3. **Reading the field.** Wired 2026-12-09 (fifth acceptance): IBus surrounding text and the content type
   are read, so a command works on the selection and its result replaces the selection's range; clients
   that tell no surrounding text (the XIM bridge) keep the caret-only fallback.
4. **The rest of the services.** `SessionServices.linux` fills settings, the level-one engine, `@open`'s
   search (the desktop's apps and the home folder's files by name, sixth acceptance) and clipboard history
   (the engine records what is copied, sixth acceptance); search providers, terminal agents,
   notes/reminders/contacts/messages, voice, and the pointer/key watches are still the core's no-op
   defaults, each marked in `LinuxSessionServices.swift`.
5. **Platform pieces.** Secrets are kept since the fourth acceptance (2026-12-09): the Secret Service store
   (`SecretServiceStore.swift` over a thin C layer on libsecret) is what `Platform.linux` installs, so API
   keys live in the desktop's keyring as they live in the Mac's — and the AI main line answers end to end
   with them (see `acceptance/ACCEPTANCE.md` and `PARITY.md`). The clipboard is read as well since the
   sixth acceptance (`xclip`/`wl-paste`, answered off the engine's thread), and its history is kept
   (texts only). A settings window exists since the sixth acceptance too (`Settings/`: a GTK window over
   the `allinoneime-config` CLI, which grew the commands the window needs — per-provider model, base URL
   and key, the input languages, the clipboard-history switch); it covers the AI page and General's core
   items, not yet the Mac's other pages. Still missing here: a status menu, and notifications.
6. **Packaging.** The Makefile's install is a sketch (libexec + component + the resource bundle); a real package
   (deb/rpm/Flatpak) and the engine's restart-on-upgrade story are undecided.
