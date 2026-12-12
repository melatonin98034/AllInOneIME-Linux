# AllInOneIME on Linux

The Linux shell, layered like the macOS shell: a thin framework process in front, the shared core
(`../Core`) behind it, and the platform filled in where the core asks for it. It types real pinyin
(and shuangpin, Zhuyin, Wubi 86 and Quick) into real desktop applications through librime, runs the
Magic Key and the `@` commands, keeps keys in the Secret Service, and ships as a `.deb`
(`packaging/`). `PARITY.md` is the honest one-to-one ledger against the Mac — what is aligned, what
is partial and why, and what is unverified (a real GNOME/KDE session, Wayland, Qt clients, a cloud
AI endpoint, signed-in CLI sessions); `acceptance/ACCEPTANCE.md` records the desktop acceptances
(rounds 1–12, on Xvfb + openbox + GTK) and the five-batch review-fix pass that followed them.

## Why IBus

The core's engine layer already speaks X11: `PinyinEngine` takes X11 keysyms and X11 modifier masks, and IBus
key events are X11 keyvals with the same state bits, so keys cross with a table lookup and no translation layer.
IBus also draws the candidate window and shows the preedit itself, so the shell needs no window code of its own.
Fcitx5 is a fine framework, but its plugin ABI is C++ with CMake modules; for this shell, IBus's C API is the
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
| `RimeService` (librime through `AllInOneIMERime`) | `RimeServiceLinux.swift` + `RimeEngine.swift` + `Sources/CRimeLinux/` — librime 1.16.1 (lua/octagram/predict plugins linked into the one `.so`) through this shell's own wrapper; the core's `AllInOneIMERime` stays macOS/Windows. The tests' stand-in engine lives in the test target; no production fallback ships |
| Settings app, menu, installer | `Settings/allinoneime-settings` — a GTK window (all six pages plus Dictionary) over `allinoneime-config`, a first-run window (`Settings/allinoneime-firstrun`), and the `.deb` in `packaging/` |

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
- `Sources/AllInOneIMEConfig/` — `allinoneime-config`, the settings window's command-line twin.
- `IBus/` — the C engine and process, the component XML, and a Makefile that builds both halves.
- `Settings/` — the GTK settings window and first-run window (Python over the CLI).
- `packaging/` — the `.deb` builds, the install manifest, and `check-package.sh`, which asserts a
  staged tree / built package really carries the rime data (Quick's included), the manifest's
  files, the declared Depends, conffiles and third-party notices.
- `Tests/` — headless tests: the bridge driven with IBus key values, no daemon or display needed,
  plus the packaging contract tests.
- `changes/linux-port.md` — the changelog fragment for the Linux port, to move to the repository's
  `changes/` on merge (this work is confined to `Linux/`).

## Build and test

```sh
export PATH=<swift-6.4-toolchain>/usr/bin:$PATH
export PKG_CONFIG_PATH=<librime-build>/rime-pc   # where rime.pc lives, if not installed system-wide
swift build          # the Swift shell
swift test           # the headless suite (227 tests at round 14)
make -C IBus         # the engine binary: IBus/build/allinoneime-ibus (+ its component XML and the core's
                     # resource bundle beside it)
sudo make -C IBus install   # /usr/libexec/allinoneime-ibus, /usr/share/ibus/component/allinoneime.xml,
                            # the settings tool/window, and level one's data in /usr/share/allinoneime/rime
Linux/packaging/build-deb.sh         # the .deb (asserts its own contents before reporting success)
Linux/packaging/build-voice-deb.sh   # the separate voice-assets .deb (model hash-pinned)
```

Needs `libibus-1.0-dev` (pkg-config `ibus-1.0`), `libsecret-1-dev` and `libglib2.0-dev`
(pkg-config `gio-2.0`, for the D-Bus notification glue) for the C half — the
Makefile fails naming whatever pkg-config cannot find — and librime 1.16.1 built from the official
source release (with its lua, octagram and predict plugins) for level one. `make -C IBus install`
also puts the data in `/usr/share/allinoneime/rime`: rime-ice's release plus Quick's, Zhuyin's and
Wubi 86's staged files (rime-quick, rime-cangjie, rime-essay, rime-bopomofo, rime-terra-pinyin,
rime-stroke, rime-wubi), from `~/workspace/rime-build/<name>` by default
(`RIME_BUILD_DIR` / `RIME_ICE_DIR` / … override). Missing data fails the install;
`REQUIRE_RIME_DATA=0` is the explicit data-less development opt-out. Voice assets install to
`/usr/local/share/allinoneime/voice` from a whisper.cpp build when one is at hand
(`WHISPER_BUILD`); the packages split them out (`packaging/README.md`). The search order is
deliberate — that from-source copy first, then the voice package's `/usr/share/allinoneime/voice`,
then a `voice` folder in the data directory — so removing the `allinoneime-voice` package turns
dictation back off only where no from-source copy (or data-directory one) is present; where one
is, it is what keeps being used, ahead of the package's copy.

The `.deb` targets **Ubuntu 24.04 or newer / Debian trixie** (its `Depends` uses the 64-bit
`time_t` transition package names); on Ubuntu 22.04 or Debian 12, build from source instead.

Setup gotchas worth keeping: the GTK3 IM module lives in the separate `ibus-gtk3` package (without
it keys bypass IBus entirely — it is in the `.deb`'s Depends), and a non-daemonized `ibus-daemon`
exits when its parent shell exits, so it must run `--daemonize`.

## What is partial, in one place

`PARITY.md`'s ledger is the record (148 items: ✓ 82 · ◐ 60 · eco 5 · ✗ 1).
The differences a user is most likely to feel:

1. **Selection reading needs a told content type.** A field whose client never set one is unknown
   and is not read (the password rule's safe side), so `@improve` on a selection degrades to
   caret-only in such fields; XIM clients tell no surrounding text at all.
2. **Voice**: recognition is verified through a file source; the microphone path is unverified on
   the acceptance VM (no sound device), partials are periodic re-recognition rather than streaming,
   and there is no hands-free.
3. **AI**: verified against a stub and a local model endpoint; a cloud provider endpoint and
   signed-in CLI sessions (Claude Code / Codex / Antigravity / Kiro) are unverified — the real
   tools were driven to their sign-in demands.
4. **Per-app identity** is the X11 `WM_CLASS`, not a bundle ID, and is unavailable on Wayland.
5. **Updates** are checked against the signed manifest; a new version arrives as a new package.
6. **Icons on `@open` rows** cannot be done: IBus's lookup table carries text only.

## License

Under the same license as the core it builds on: FSL-1.1-ALv2 (`../LICENSE`, the same text as
`../Core/LICENSE`). The `.deb` lists the third-party licenses it carries in
`/usr/share/doc/allinoneime/copyright`.
