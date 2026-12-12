# AllInOneIME for Linux — packaging

Two ways in:

- **The .deb** (this folder's `build-deb.sh`): one package with the engine, the settings tool and
  window, rime-ice's data plus Quick's, Zhuyin's and Wubi 86's staged files (rime-quick/rime-cangjie/
  rime-essay, rime-bopomofo/rime-terra-pinyin/rime-stroke, rime-wubi, so Quick, Zhuyin and
  Wubi 86 all type from the package alone), and — because this platform has no packages for them — librime
  1.16.1 (its lua/octagram/predict plugins linked into the one `.so`) and the Swift runtime, carried
  under `/usr/lib/allinoneime` with `$ORIGIN`-relative rpaths. Its `Depends` are the distro's own
  libraries and the runtime tools the shell shells out to (`ibus-gtk3`, `alsa-utils`,
  `libsecret-tools`, `wl-clipboard`, `xdg-utils`, `xclip`, `libnotify-bin`, …); third-party
  notices ship in `/usr/share/doc/allinoneime/`. Voice assets are not in it; they are a second,
  optional package (see below). The build shows its output, fails if the rime data is missing, and
  asserts the staged tree and the finished package with `check-package.sh` before reporting
  success — a package without schemas once shipped behind a log note.
- **The voice .deb** (this folder's `build-voice-deb.sh`): a separate `allinoneime-voice` package
  carrying only the dictation assets — whisper.cpp's `whisper-cli` and the `ggml-small.bin` model —
  under `/usr/share/allinoneime/voice/`. Separate purely because of its size (~488 MB of model
  against the main package's ~64 MB).
- **From source** (`install.sh` / `uninstall.sh` here): the IBus Makefile's `make install`, for a
  machine where the toolchain and librime are already built (the acceptance machine's route).
  Run `install.sh` as yourself: it builds with your environment and asks sudo only for the install
  step. Started with sudo, it (like `sudo make -C IBus install`) installs what you already built and
  builds nothing.
  `uninstall.sh` removes exactly `installed-files.txt` — never the voice package's
  `/usr/share/allinoneime/voice`, and the from-source voice assets only with `PURGE_VOICE=1`.

## Install the .deb

```sh
sudo dpkg -i allinoneime_0.7.7_amd64.deb   # or: sudo apt install ./allinoneime_0.7.7_amd64.deb
```

Then enable it — the steps correspond to the Mac's *System Settings → Keyboard → Input Sources →
Edit… → + → AllInOneIME* (the Mac's first-run window walks through them; here they are by hand):

1. Log out and back in, so IBus picks up the new engine. (In a running session, `ibus restart`
   and re-opening the app you type in does the same.)
2. Open your desktop's input-source settings:
   - GNOME: *Settings → Keyboard → Input Sources → + → Chinese (or "Other") → AllInOneIME*.
   - Anywhere: `ibus-setup` → *Input Method* tab → *Add* → *AllInOneIME*.
   - Or from the terminal: add `allinoneime` to the `org.gnome.desktop.input-sources sources`
     list with `gsettings`, and make it current with `ibus engine allinoneime`.
3. Switch to it like any input source (the desktop's switch key, Super+Space on GNOME) and type:
   pinyin composes in the candidate panel; `@` opens the command list; the Magic Key is set in the
   settings window. Chinese and English are both on for a new install and fields start in Chinese,
   so `nihao` offers 你好 at once; if you type English only, uncheck Chinese (or set *Start input*
   to English) in *Settings → General → Input languages*.
4. First typing in Chinese compiles rime-ice's dictionaries once, in the background (about a
   minute; Latin letters go in meanwhile, as on the Mac while its level one starts).

The settings window is in the applications menu as *AllInOneIME Settings* (or
`/usr/libexec/allinoneime-settings`); `allinoneime-config` in `/usr/libexec` is its command-line
twin. Settings, learned words and the week's counts live in `~/.config/allinoneime` and
`~/.local/share/allinoneime`, and stay when the package is removed.

Remove it with `sudo dpkg -r allinoneime` (your files above stay, as a Mac's do when the app is
deleted).

## Voice assets (the separate `allinoneime-voice` .deb)

Dictation runs whisper.cpp on this machine. Its binary and the `small` model are ~488 MB, so they
are not in the main package — they ship as a second package, `allinoneime-voice`, built by
`build-voice-deb.sh` here. It installs exactly two files:

- `/usr/share/allinoneime/voice/whisper-cli` — the whisper.cpp binary, statically linked against
  whisper/ggml, so its `Depends` are only the system `libc6`, `libstdc++6` and `libgomp1`.
- `/usr/share/allinoneime/voice/ggml-small.bin` — the speech model (~488 MB; the build verifies
  its SHA-256 against the pinned value before staging — `WHISPER_MODEL_SHA256` overrides only for a
  model rebuilt on purpose — checks the 400–600 MB range, and that `whisper-cli`'s `ldd` has no
  `not found` without `LD_LIBRARY_PATH`).

```sh
sudo dpkg -i allinoneime-voice_0.7.7_amd64.deb   # enable dictation
sudo dpkg -r allinoneime-voice                   # remove the assets again
```

The two packages are independent: the main `allinoneime` package does not depend on this one.
Without it, the voice key reports dictation unavailable and everything else works in full;
installing it turns dictation on, and removing it turns dictation back off, without touching the
main package either way.

From source, the same assets can instead go in `/usr/local/share/allinoneime/voice/` — build
whisper.cpp (the shell's build lives in `~/workspace/whisper-build` on the acceptance machine) and
put `whisper-cli` and `ggml-small.bin` there; `install.sh`'s route does this for you when the build
is at hand.

## Building the .deb

```sh
Linux/packaging/build-deb.sh          # writes Linux/packaging/out/allinoneime_<version>_amd64.deb
Linux/packaging/build-voice-deb.sh    # writes Linux/packaging/out/allinoneime-voice_<version>_amd64.deb
```

`build-voice-deb.sh` expects the whisper.cpp build in `~/workspace/whisper-build` (the binary at
`src/build/bin/whisper-cli`, the model at `ggml-small.bin`; both overridable via `WHISPER_BUILD`,
`WHISPER_CLI` and `WHISPER_MODEL`). It stages under `out/`, not `/tmp` — the model alone is bigger
than a small tmpfs. Compressing ~488 MB takes a few minutes on a slow machine; that is normal.

The main package targets **Ubuntu 24.04 or newer / Debian trixie**: its `Depends` uses the 64-bit
`time_t` transition names (`libglib2.0-0t64`, `libgoogle-glog0v6t64`, `libcurl4t64`) and
`libyaml-cpp0.8`, which do not exist on Ubuntu 22.04 or Debian 12 — there the install fails with
unresolvable dependencies. Building from source is the route on older releases.

Clean-state verification status, stated exactly: the main `allinoneime` 0.7.7 package passed a
clean-state install acceptance on 2026-12-10 (acceptance rounds 13–14: install, typing,
`@improve`, uninstall residue), and the package rebuilt after the PR #1 review fixes was put
through the same acceptance again (round 15). The voice package's file-level contents were
asserted in round 12; it was not reinstalled in round 13. A `.deb` sitting in `out/` is only as
verified as the round that names its build — before a public release, re-run the clean install on
the exact file being uploaded.

It expects what the acceptance machine has: the Swift 6.4 toolchain, librime 1.16.1 built under
`~/workspace/rime-build` (the rime-ice/quick/cangjie/essay/bopomofo/terra-pinyin/stroke/wubi data beside it; `RIME_BUILD_DIR` and
friends override, and `PKG_CONFIG_PATH` must let pkg-config find `rime`), and `patchelf` (the
build stops without it). The package is built for this machine's architecture — the build checks
`uname -m` against dpkg's architecture name and refuses a mismatch — and Ubuntu's library
versions; another distro wants its `Depends` re-checked against its own.

`check-package.sh` can also be run by hand: bare for the source-tree agreements (manifest ↔
Makefile ↔ component XML), or pointed at a staged tree or a built `.deb` for the full contents
assertions.
