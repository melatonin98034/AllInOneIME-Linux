#!/bin/bash
# The from-source install: the IBus Makefile's `make install` (this machine's route — the Swift
# toolchain and librime 1.16.1 are already built here). For a machine without them, the .deb
# (build-deb.sh) carries both; see README.md.
#
#   Linux/packaging/install.sh        build (debug) and install system-wide
#   CONFIG=release Linux/packaging/install.sh
set -eu
DIR="$(cd "$(dirname "$0")" && pwd)"
export PATH="$HOME/swift-toolchain-6.4/usr/bin:$PATH"
make -C "$DIR/../IBus" CONFIG="${CONFIG:-debug}" install
echo "installed. Add AllInOneIME in your input sources (README.md has the steps), then switch to it."
