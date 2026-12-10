# AllInOneIME for Linux — packaging

Two ways in:

- **The .deb** (this folder's `build-deb.sh`): one package with the engine, the settings tool and
  window, rime-ice's data, and — because this platform has no packages for them — librime 1.16.1 and
  the Swift runtime, carried under `/usr/lib/allinoneime`. Its `Depends` are the distro's own
  libraries. Voice assets are not in it; they are a second, optional package (see below).
- **The voice .deb** (this folder's `build-voice-deb.sh`): a separate `allinoneime-voice` package
  carrying only the dictation assets — whisper.cpp's `whisper-cli` and the `ggml-small.bin` model —
  under `/usr/share/allinoneime/voice/`. Separate purely because of its size (~488 MB of model
  against the main package's ~64 MB).
- **From source** (`install.sh` / `uninstall.sh` here): the IBus Makefile's `make install`, for a
  machine where the toolchain and librime are already built (the acceptance machine's route).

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
   settings window.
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
- `/usr/share/allinoneime/voice/ggml-small.bin` — the speech model (~488 MB; the build checks the
  staged file is in the 400–600 MB range, that `whisper-cli`'s `ldd` has no `not found`, and prints
  both files' sha256).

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

It expects what the acceptance machine has: the Swift 6.4 toolchain, librime 1.16.1 built and
installed under `/usr/local`, the rime-ice release unpacked at the IBus Makefile's `RIME_ICE_DIR`,
and `patchelf`. The package is built for this machine's architecture and Ubuntu's library
versions; another distro wants its `Depends` re-checked against its own.
