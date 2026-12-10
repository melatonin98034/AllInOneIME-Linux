# AllInOneIME for Linux

The Linux (IBus) port of [AllInOneIME](https://github.com/MicroZ-LLC/AllInOneIME) — the macOS
input method with AI inside every text field. This repository holds the Linux shell;
the macOS product lives in the main repository and stays macOS-only.

## Layout

- `Linux/` — the IBus shell (thin C glue + Swift), settings window, packaging and the
  acceptance/parity records (`Linux/PARITY.md`, `Linux/acceptance/ACCEPTANCE.md`).
- `Core/` — a vendored snapshot of the shared Core from MicroZ-LLC/AllInOneIME at
  commit `77e7edb` (v0.7.7). The Linux package builds against `../Core` exactly like
  the macOS shell does. Syncing Core is a manual step: replace `Core/` with a newer
  snapshot of the main repository's `Core/` and re-run the acceptance suite.

## What works

Rime pinyin input (librime 1.16.1 + rime-ice), the Magic Key and @ commands, AI
providers (API key in the desktop keyring) and CLI sessions (Claude Code, Codex,
Antigravity, Kiro), selection/surrounding-text reading, a seven-page settings window,
clipboard history, @open search, notes and reminders, terminal @agent, on-device
voice input (whisper.cpp) and a `.deb` package. Parity ledger: 92 of 148 macOS
feature points aligned, 34 partial, 5 Apple-ecosystem-only, 17 not yet done — the
itemised ledger is in `Linux/PARITY.md`.

## Build and install

See `Linux/packaging/README.md` (build the `.deb`, install, enable the IBus source,
uninstall). Voice resources (~490 MB) are a separate optional package.
