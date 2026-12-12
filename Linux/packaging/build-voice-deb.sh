#!/bin/bash
# Builds the separate voice-assets .deb for AllInOneIME on Linux: whisper.cpp's whisper-cli binary
# and its ggml-small.bin model (~488 MB together), installed under /usr/share/allinoneime/voice/,
# where the shell's recogniser also looks for them. They are a separate package from the main
# allinoneime .deb (build-deb.sh) purely because of their size: the main package stays tens of MB,
# and a machine that never dictates does not have to carry the model. Without this package the main
# package works in full except voice input, which reports itself absent — as it already does when
# the assets are missing.
#
#   Linux/packaging/build-voice-deb.sh      builds out/allinoneime-voice_<version>_amd64.deb
#
# Inputs it expects (the acceptance environment's, each overridable):
#   WHISPER_BUILD  the whisper.cpp build tree (~/workspace/whisper-build)
#   WHISPER_CLI    the built whisper-cli binary
#                  ($WHISPER_BUILD/src/build-portable/bin/whisper-cli — the portable build:
#                  cmake -B build-portable -DGGML_NATIVE=OFF -DGGML_AVX512=OFF
#                  -DGGML_AVX512_VBMI=OFF -DGGML_AVX512_VNNI=OFF -DGGML_AVX512_BF16=OFF
#                  -DGGML_AMX_TILE=OFF -DGGML_AMX_INT8=OFF -DGGML_AMX_BF16=OFF
#                  -DBUILD_SHARED_LIBS=OFF; a -march=native build carries AVX-512 and
#                  SIGILLs on CPUs without it, so the checks below refuse one)
#   WHISPER_MODEL  the small model file ($WHISPER_BUILD/ggml-small.bin)
#   WHISPER_MODEL_SHA256  the model's expected SHA-256 (pinned below; override only for a model
#                  rebuilt on purpose — the size check alone once let any 400–600 MB file ship)
# whisper-cli is statically linked against whisper/ggml, so its only runtime dependencies are the
# system libc, libstdc++ and libgomp — the package's Depends names exactly those, nothing more.
set -eu
set -o pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
LINUX="$(cd "$DIR/.." && pwd)"
WHISPER_BUILD="${WHISPER_BUILD:-$HOME/workspace/whisper-build}"
WHISPER_CLI="${WHISPER_CLI:-$WHISPER_BUILD/src/build-portable/bin/whisper-cli}"
WHISPER_MODEL="${WHISPER_MODEL:-$WHISPER_BUILD/ggml-small.bin}"
# ggml-small.bin as whisper.cpp distributes it (the acceptance machine's copy, hashed 2026-12-10).
WHISPER_MODEL_SHA256="${WHISPER_MODEL_SHA256:-1be3a9b2063867b937e64e2ec7483364a79917e157fa98c5d94b5c1fffea987b}"
[ -x "$WHISPER_CLI" ] || { echo "error: no whisper-cli at WHISPER_CLI=$WHISPER_CLI" >&2; exit 1; }
[ -f "$WHISPER_MODEL" ] || { echo "error: no model at WHISPER_MODEL=$WHISPER_MODEL" >&2; exit 1; }
VERSION="$(sed -n 's/.*static let string = "\([0-9][0-9.]*\)".*/\1/p' \
    "$LINUX/../Core/Sources/AllInOneIMECore/AppVersion.swift" | head -1)"
[ -n "$VERSION" ] || { echo "error: cannot read AppVersion.string" >&2; exit 1; }
case "$(uname -m)" in
    x86_64)  EXPECTED_ARCH=amd64 ;;
    aarch64) EXPECTED_ARCH=arm64 ;;
    *) echo "error: unsupported build architecture $(uname -m)" >&2; exit 1 ;;
esac
ARCH="$(dpkg --print-architecture)"
[ "$ARCH" = "$EXPECTED_ARCH" ] || {
    echo "error: dpkg architecture $ARCH does not match this machine's $(uname -m) ($EXPECTED_ARCH)" >&2; exit 1; }
OUT="$DIR/out"
DEB="$OUT/allinoneime-voice_${VERSION}_${ARCH}.deb"
# The staging area sits under $OUT, not /tmp: the model alone is ~488 MB and /tmp may be a small
# tmpfs (it is 512 MB on the acceptance machine, where staging there ran dpkg-deb out of space).
mkdir -p "$OUT"
# Scratch a previous build left in $OUT (swiftpm's TemporaryDirectory.* and
# its lock files, where TMPDIR pointed here) is swept, and this build cleans
# its own staging and dpkg-deb temp dir on exit, success or failure: $OUT
# holds the built packages and nothing else.
rm -rf "$OUT"/TemporaryDirectory.* "$OUT"/*.lock "$OUT/.tmp"
STAGE="$(mktemp -d "$OUT/.stage.XXXXXX")"
trap 'rm -rf "$STAGE" "$OUT/.tmp"' EXIT

echo "== verify the model before staging it =="
model_sha="$(sha256sum "$WHISPER_MODEL" | cut -d' ' -f1)"
if [ "$model_sha" != "$WHISPER_MODEL_SHA256" ]; then
    echo "error: $WHISPER_MODEL sha256 is $model_sha, expected $WHISPER_MODEL_SHA256" >&2
    echo "the wrong or a corrupted model must not ship; set WHISPER_MODEL_SHA256 only for a model" >&2
    echo "rebuilt on purpose." >&2
    exit 1
fi
echo "ggml-small.bin sha256 ok: $model_sha"

echo "== stage =="
VOICEDIR="$STAGE/usr/share/allinoneime/voice"
mkdir -p "$VOICEDIR"
install -m 755 "$WHISPER_CLI" "$VOICEDIR/whisper-cli"
install -m 644 "$WHISPER_MODEL" "$VOICEDIR/ggml-small.bin"

echo "== verify the staged assets =="
# whisper-cli must resolve every library it asks for on a stock system (no "not found"), checked
# without LD_LIBRARY_PATH so the build machine cannot mask a missing one.
LDD_OUT="$(mktemp /tmp/aioime-voice-ldd.XXXXXX)"
trap 'rm -rf "$STAGE" "$LDD_OUT" "$OUT/.tmp"' EXIT
env -u LD_LIBRARY_PATH ldd "$VOICEDIR/whisper-cli" > "$LDD_OUT" 2>&1 \
    || { cat "$LDD_OUT" >&2; echo "error: ldd failed on the staged whisper-cli" >&2; exit 1; }
if grep -q 'not found' "$LDD_OUT"; then
    grep 'not found' "$LDD_OUT" >&2
    echo "error: unresolved libraries in the staged whisper-cli" >&2
    exit 1
fi
# Portability, checked not assumed (a default whisper.cpp build is -march=native and may carry a
# RUNPATH into the build tree; both pass ldd on the build machine and break elsewhere):
# 1. no RUNPATH/RPATH pointing into a home or build directory;
# 2. DT_NEEDED only the system libraries the Depends line names;
# 3. no AVX-512 instructions (%zmm registers / EVEX-only mnemonics in the disassembly) — the
#    binary must run on CPUs without AVX-512 instead of dying with SIGILL.
# Each tool's output is taken whole before it is searched: with `pipefail`, `tool | grep -q`
# is false exactly when grep finds a match early and the tool dies of SIGPIPE, which would pass
# the very binary the check is for.
runpaths="$(readelf -d "$VOICEDIR/whisper-cli" | grep -iE 'rpath|runpath' || true)"
if [ -n "$runpaths" ] && printf '%s\n' "$runpaths" | grep -qE "$HOME|whisper-build|/home/"; then
    printf '%s\n' "$runpaths" >&2
    echo "error: whisper-cli carries a build-machine RUNPATH; rebuild with BUILD_SHARED_LIBS=OFF" >&2
    exit 1
fi
needed="$(readelf -d "$VOICEDIR/whisper-cli" | sed -n 's/.*Shared library: \[\(.*\)\]/\1/p')"
for lib in $needed; do
    case "$lib" in
        libc.so.6|libstdc++.so.6|libgomp.so.1|libm.so.6|libgcc_s.so.1|libpthread.so.0|libdl.so.2) ;;
        *) echo "error: whisper-cli needs $lib, which the package Depends does not name" >&2; exit 1 ;;
    esac
done
DISASM="$(mktemp)"
trap 'rm -rf "$STAGE" "$LDD_OUT" "$OUT/.tmp" "$DISASM"' EXIT
objdump -d "$VOICEDIR/whisper-cli" > "$DISASM"
if grep -qE '%zmm|%k[0-7][,)]' "$DISASM"; then
    rm -f "$DISASM"
    echo "error: whisper-cli contains AVX-512 instructions (a -march=native build);" >&2
    echo "rebuild portable: cmake -B build-portable -DGGML_NATIVE=OFF -DGGML_AVX512=OFF" >&2
    echo "  -DGGML_AVX512_VBMI=OFF -DGGML_AVX512_VNNI=OFF -DGGML_AVX512_BF16=OFF" >&2
    echo "  -DGGML_AMX_TILE=OFF -DGGML_AMX_INT8=OFF -DGGML_AMX_BF16=OFF -DBUILD_SHARED_LIBS=OFF" >&2
    exit 1
fi
rm -f "$DISASM"
echo "whisper-cli portability ok: no build RUNPATH, DT_NEEDED within Depends, no AVX-512"
# The small model is ~488 MB; anything far outside 400–600 MB is the wrong file (e.g. ggml-base.bin).
# (The hash above is the real check; this catches a mis-pinned hash for a wrong-sized file early.)
model_bytes="$(stat -c %s "$VOICEDIR/ggml-small.bin")"
if [ "$model_bytes" -lt 419430400 ] || [ "$model_bytes" -gt 629145600 ]; then
    echo "staged ggml-small.bin is $model_bytes bytes, outside the expected 400–600 MB range" >&2
    exit 1
fi
echo "whisper-cli: $(stat -c %s "$VOICEDIR/whisper-cli") bytes, ldd clean"
echo "ggml-small.bin: $model_bytes bytes, sha256 verified"
sha256sum "$VOICEDIR/whisper-cli"

echo "== notices =="
DOCDIR="$STAGE/usr/share/doc/allinoneime-voice"
mkdir -p "$DOCDIR/licenses"
install -m 644 "$WHISPER_BUILD/src/LICENSE" "$DOCDIR/licenses/whisper.cpp-LICENSE"
cat > "$DOCDIR/copyright" <<COPYRIGHT
Format: https://www.debian.org/doc/packaging-manuals/copyright-format/1.0/
Upstream-Name: AllInOneIME voice assets
Source: https://github.com/MicroZ-LLC/AllInOneIME

Files: usr/share/allinoneime/voice/whisper-cli
Copyright: the ggml authors
License: MIT (see licenses/whisper.cpp-LICENSE in this directory)

Files: usr/share/allinoneime/voice/ggml-small.bin
Copyright: OpenAI (the Whisper small model, converted to ggml format by whisper.cpp)
License: MIT
Comment: SHA-256 $WHISPER_MODEL_SHA256, verified at package build time.
COPYRIGHT

echo "== control =="
mkdir -p "$STAGE/DEBIAN"
cat > "$STAGE/DEBIAN/control" <<CONTROL
Package: allinoneime-voice
Version: $VERSION
Section: utils
Priority: optional
Architecture: $ARCH
Maintainer: MicroZ LLC <support@allinoneime.com>
Depends: libc6, libstdc++6, libgomp1, alsa-utils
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

find "$STAGE" -type d -exec chmod 755 {} +
find "$STAGE" -type f -exec chmod a+r,go-w {} +
mkdir -p "$OUT/.tmp"
TMPDIR="$OUT/.tmp" dpkg-deb --build --root-owner-group "$STAGE" "$DEB"
echo "built: $DEB ($(du -h "$DEB" | cut -f1))"
