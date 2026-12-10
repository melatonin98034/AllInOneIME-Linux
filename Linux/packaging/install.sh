#!/bin/bash
# The from-source install: the IBus Makefile's `make install` (this machine's route — the Swift
# toolchain and librime 1.16.1 are already built here). For a machine without them, the .deb
# (build-deb.sh) carries both; see README.md.
#
#   Linux/packaging/install.sh        build (debug) and install system-wide
#   CONFIG=release Linux/packaging/install.sh
#
# Installing writes /usr/libexec, /usr/share and /etc/xdg, so it needs root (or a DESTDIR staging
# root, which needs none): without either it stops before building, saying so, instead of building
# for minutes and then failing halfway through the install. Run it as `sudo Linux/packaging/install.sh`
# — or build as yourself first (`make -C Linux/IBus`) so the sudo run only installs.
set -eu
DIR="$(cd "$(dirname "$0")" && pwd)"
# The toolchain, only where it actually is: prepending a path that does not exist would shadow
# nothing but mislead every later "swift not found" diagnosis.
if [ -d "$HOME/swift-toolchain-6.4/usr/bin" ]; then
    export PATH="$HOME/swift-toolchain-6.4/usr/bin:$PATH"
fi
command -v swift >/dev/null || {
    echo "error: no swift on PATH and no toolchain at ~/swift-toolchain-6.4" >&2; exit 1; }
case "${CONFIG:-debug}" in
    debug|release) ;;
    *) echo "error: CONFIG must be debug or release, not '${CONFIG}'" >&2; exit 1 ;;
esac
if [ -z "${DESTDIR:-}" ] && [ "$(id -u)" != 0 ]; then
    if command -v sudo >/dev/null; then
        echo "error: installing system-wide needs root; re-run as: sudo $0" >&2
    else
        echo "error: installing system-wide needs root and sudo is not installed;" >&2
        echo "run as root, or stage with DESTDIR=<dir> $0" >&2
    fi
    exit 1
fi
make -C "$DIR/../IBus" CONFIG="${CONFIG:-debug}" install
echo "installed. Add AllInOneIME in your input sources (README.md has the steps), then switch to it."
