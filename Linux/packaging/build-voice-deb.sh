#!/bin/bash
# Builds the separate voice-assets .deb for AllInOneIME on Linux: whisper.cpp's whisper-cli binary
# and its ggml-small.bin model (~488 MB together), installed under /usr/share/allinoneime/voice/,
# where the shell's recogniser also looks for them. They are a separate package from the main
# allinoneime .deb (build-deb.sh) purely because of their size: the main package stays ~64 MB, and
# a machine that never dictates does not have to carry the model. Without this package the main
# package works in full except voice input, which reports itself absent — as it already does when
# the assets are missing.
#
#   Linux/packaging/build-voice-deb.sh      builds out/allinoneime-voice_<version>_amd64.deb
#
# Inputs it expects (the acceptance environment's, each overridable):
#   WHISPER_BUILD  the whisper.cpp build tree (~/workspace/whisper-build)
#   WHISPER_CLI    the built whisper-cli binary ($WHISPER_BUILD/src/build/bin/whisper-cli)
#   WHISPER_MODEL  the small model file ($WHISPER_BUILD/ggml-small.bin)
# whisper-cli is statically linked against whisper/ggml, so its only runtime dependencies are the
# system libc, libstdc++ and libgomp — the package's Depends names exactly those, nothing more.
set -eu
DIR="$(cd "$(dirname "$0")" && pwd)"
LINUX="$(cd "$DIR/.." && pwd)"
WHISPER_BUILD="${WHISPER_BUILD:-$HOME/workspace/whisper-build}"
WHISPER_CLI="${WHISPER_CLI:-$WHISPER_BUILD/src/build/bin/whisper-cli}"
WHISPER_MODEL="${WHISPER_MODEL:-$WHISPER_BUILD/ggml-small.bin}"
VERSION="$(grep -o '"[0-9.]*"' "$LINUX/../Core/Sources/AllInOneIMECore/AppVersion.swift" | head -1 | tr -d '"')"
ARCH="$(dpkg --print-architecture)"
OUT="$DIR/out"
DEB="$OUT/allinoneime-voice_${VERSION}_${ARCH}.deb"
# The staging area sits under $OUT, not /tmp: the model alone is ~488 MB and /tmp may be a small
# tmpfs (it is 512 MB on the acceptance machine, where staging there ran dpkg-deb out of space).
mkdir -p "$OUT"
STAGE="$(mktemp -d "$OUT/.stage.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT

echo "== stage =="
VOICEDIR="$STAGE/usr/share/allinoneime/voice"
mkdir -p "$VOICEDIR"
install -m 755 "$WHISPER_CLI" "$VOICEDIR/whisper-cli"
install -m 644 "$WHISPER_MODEL" "$VOICEDIR/ggml-small.bin"

echo "== verify the staged assets =="
# whisper-cli must resolve every library it asks for on a stock system (no "not found").
missing="$(ldd "$VOICEDIR/whisper-cli" | grep 'not found' || true)"
if [ -n "$missing" ]; then
    echo "unresolved libraries in the staged whisper-cli:" >&2
    echo "$missing" >&2
    exit 1
fi
# The small model is ~488 MB; anything far outside 400–600 MB is the wrong file (e.g. ggml-base.bin).
model_bytes="$(stat -c %s "$VOICEDIR/ggml-small.bin")"
if [ "$model_bytes" -lt 419430400 ] || [ "$model_bytes" -gt 629145600 ]; then
    echo "staged ggml-small.bin is $model_bytes bytes, outside the expected 400–600 MB range" >&2
    exit 1
fi
echo "whisper-cli: $(stat -c %s "$VOICEDIR/whisper-cli") bytes, ldd clean"
echo "ggml-small.bin: $model_bytes bytes (400–600 MB range, ok)"
echo "sha256:"
sha256sum "$VOICEDIR/whisper-cli" "$VOICEDIR/ggml-small.bin"

echo "== control =="
mkdir -p "$STAGE/DEBIAN"
cat > "$STAGE/DEBIAN/control" <<CONTROL
Package: allinoneime-voice
Version: $VERSION
Section: utils
Priority: optional
Architecture: $ARCH
Maintainer: MicroZ LLC <support@allinoneime.com>
Depends: libc6, libstdc++6, libgomp1
Recommends: allinoneime
Description: AllInOneIME for Linux — voice assets (whisper.cpp)
 On-device dictation assets for the allinoneime package: the whisper.cpp
 whisper-cli binary (statically linked against whisper/ggml, so it needs only
 the system libc, libstdc++ and libgomp) and the ggml-small.bin speech model,
 installed under /usr/share/allinoneime/voice/.
 .
 This is a separate package because the model is ~488 MB. Without it the main
 allinoneime package works in full except voice input, which reports itself
 unavailable; installing this package enables dictation, and removing it
 (dpkg -r allinoneime-voice) turns dictation back off without touching the
 main package.
CONTROL

chmod 755 "$STAGE" "$STAGE/DEBIAN"   # mktemp's are tighter than dpkg-deb allows the control dir
dpkg-deb --build --root-owner-group "$STAGE" "$DEB" >/dev/null
echo "built: $DEB ($(du -h "$DEB" | cut -f1))"
