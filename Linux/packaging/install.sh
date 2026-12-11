#!/bin/bash
# The from-source install: the IBus Makefile's `make install` (this machine's route — the Swift
# toolchain and librime 1.16.1 are already built here). For a machine without them, the .deb
# (build-deb.sh) carries both; see README.md.
#
#   Linux/packaging/install.sh        build (debug) as yourself, then install system-wide with sudo
#   CONFIG=release Linux/packaging/install.sh
#   DESTDIR=<dir> Linux/packaging/install.sh    build and stage, no root needed
#
# Run it as yourself: it builds with your toolchain, your PKG_CONFIG_PATH and your librime data, and asks
# sudo only for the install step. Run with sudo instead, it installs what you already built and builds
# nothing: sudo resets HOME, PATH and PKG_CONFIG_PATH, so a build as root finds neither the toolchain nor
# librime, and leaves build folders owned by root behind.
set -eu
DIR="$(cd "$(dirname "$0")" && pwd)"
IBUS="$DIR/../IBus"
CONFIG="${CONFIG:-debug}"
case "$CONFIG" in
    debug|release) ;;
    *) echo "error: CONFIG must be debug or release, not '${CONFIG}'" >&2; exit 1 ;;
esac

if [ "$(id -u)" = 0 ] && [ -n "${SUDO_USER:-}" ]; then
    # Started with sudo: install only (the Makefile checks the build is there and says how to make it).
    make -C "$IBUS" CONFIG="$CONFIG" install
    echo "installed. Add AllInOneIME in your input sources (README.md has the steps), then switch to it."
    exit 0
fi

# The toolchain, only where it actually is: prepending a path that does not exist would shadow
# nothing but mislead every later "swift not found" diagnosis.
if [ -d "$HOME/swift-toolchain-6.4/usr/bin" ]; then
    export PATH="$HOME/swift-toolchain-6.4/usr/bin:$PATH"
fi
command -v swift >/dev/null || {
    echo "error: no swift on PATH and no toolchain at ~/swift-toolchain-6.4" >&2; exit 1; }

if [ -z "${DESTDIR:-}" ] && [ "$(id -u)" != 0 ] && ! command -v sudo >/dev/null; then
    # Stop before building for minutes only to fail at the install.
    echo "error: installing system-wide needs root and sudo is not installed;" >&2
    echo "run as root, or stage with DESTDIR=<dir> $0" >&2
    exit 1
fi

make -C "$IBUS" CONFIG="$CONFIG"

if [ -n "${DESTDIR:-}" ] || [ "$(id -u)" = 0 ]; then
    make -C "$IBUS" CONFIG="$CONFIG" install
else
    # sudo drops the environment, so the data locations the Makefile reads from it go on the command
    # line (only those that are set; the Makefile's defaults already follow the user's home under sudo).
    pass=()
    for name in RIME_BUILD_DIR RIME_ICE_DIR RIME_QUICK_DIR RIME_CANGJIE_DIR RIME_ESSAY_DIR \
                REQUIRE_RIME_DATA WHISPER_BUILD VOICE_PREFIX REQUIRE_VOICE; do
        if [ -n "${!name:-}" ]; then pass+=("$name=${!name}"); fi
    done
    sudo make -C "$IBUS" CONFIG="$CONFIG" "${pass[@]}" install
fi
echo "installed. Add AllInOneIME in your input sources (README.md has the steps), then switch to it."
