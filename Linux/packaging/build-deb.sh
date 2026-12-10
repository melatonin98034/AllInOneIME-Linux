#!/bin/bash
# Builds the AllInOneIME .deb for this machine's architecture (amd64 here): the release build of the
# shell, staged by the IBus Makefile's own install, plus the two things this platform has no packages
# for — librime 1.16.1 (built from its source release, in ~/workspace/rime-build) and the Swift
# runtime — carried inside the package under /usr/lib/allinoneime, with the binaries' rpath pointed
# there, so the package needs nothing of the build machine but its declared Depends.
#
#   Linux/packaging/build-deb.sh            builds out/allinoneime_<version>_amd64.deb
#
# Inputs it expects (the acceptance environment's, each overridable):
#   SWIFT          the Swift toolchain's swift (PATH's, else ~/swift-toolchain-6.4's)
#   RIME_ICE_DIR   the unpacked rime-ice release (the IBus Makefile's default: /tmp/rime-build/rime-ice)
#   LIBRIME        the built librime shared library (/usr/local/lib/librime.so.1.16.1)
# Voice assets (whisper.cpp's binary and model, ~490 MB) are NOT in the package: voice input then
# reports itself absent, as it does without them; install.sh's route installs them where the shell
# looks, and README.md says so.
set -eu
DIR="$(cd "$(dirname "$0")" && pwd)"
LINUX="$(cd "$DIR/.." && pwd)"
SWIFT="${SWIFT:-$(command -v swift || echo "$HOME/swift-toolchain-6.4/usr/bin/swift")}"
export PATH="$(dirname "$SWIFT"):$PATH"   # the Makefile's glue step calls swiftc by name
SWIFT_LIB="$(cd "$(dirname "$SWIFT")/../usr/lib/swift/linux" 2>/dev/null && pwd || echo "$HOME/swift-toolchain-6.4/usr/lib/swift/linux")"
LIBRIME="${LIBRIME:-/usr/local/lib/librime.so.1.16.1}"
VERSION="$(grep -o '"[0-9.]*"' "$LINUX/../Core/Sources/AllInOneIMECore/AppVersion.swift" | head -1 | tr -d '"')"
ARCH="$(dpkg --print-architecture)"
OUT="$DIR/out"
DEB="$OUT/allinoneime_${VERSION}_${ARCH}.deb"
STAGE="$(mktemp -d /tmp/aioime-deb.XXXXXX)"
trap 'rm -rf "$STAGE"' EXIT

echo "== build (release) =="
make -C "$LINUX/IBus" CONFIG=release SWIFT="$SWIFT" >/dev/null

echo "== stage (the Makefile's install, DESTDIR) =="
make -C "$LINUX/IBus" CONFIG=release SWIFT="$SWIFT" install DESTDIR="$STAGE" WHISPER_BUILD=/nonexistent >/dev/null

echo "== the runtime the distro has no package for =="
LIBDIR="$STAGE/usr/lib/allinoneime"
mkdir -p "$LIBDIR/swift"
# librime, with the soname links its loaders ask for.
install -m 644 "$LIBRIME" "$LIBDIR/librime.so.1.16.1"
ln -s librime.so.1.16.1 "$LIBDIR/librime.so.1"
ln -s librime.so.1.16.1 "$LIBDIR/librime.so"
# The Swift runtime libraries the two binaries load, directly and through each other (the
# toolchain's copies). The list is the closure, not just the binaries' own ldd: the Foundation
# libraries need libswift_Builtin_float, lib_FoundationICU and libswiftSynchronization, which a
# direct ldd of the binaries on the build machine never shows as missing — the toolchain's
# copies resolve there. (Round 11's clean install caught exactly that: the first .deb's
# binaries could not start at all.) The carried libraries find each other by $ORIGIN, so the
# closure only has to share this one folder; the check below proves it does.
for so in libswiftSwiftOnoneSupport libswiftCore libswiftObservation libswift_Concurrency \
          libswift_StringProcessing libswift_RegexParser libswiftGlibc libBlocksRuntime \
          libdispatch libswiftDispatch libFoundation libFoundationEssentials \
          libFoundationInternationalization libFoundationNetworking libFoundationXML \
          libswift_Builtin_float lib_FoundationICU libswiftSynchronization; do
    install -m 644 "$SWIFT_LIB/$so.so" "$LIBDIR/swift/$so.so"
done
# Point the binaries at the package's own libraries (they were linked against the toolchain's).
for bin in "$STAGE/usr/libexec/allinoneime-ibus" "$STAGE/usr/libexec/allinoneime-config"; do
    patchelf --set-rpath "/usr/lib/allinoneime:/usr/lib/allinoneime/swift" "$bin"
done

echo "== verify the carried runtime is complete =="
missing="$(LD_LIBRARY_PATH="$LIBDIR:$LIBDIR/swift" ldd "$STAGE/usr/libexec/allinoneime-ibus" \
    "$STAGE/usr/libexec/allinoneime-config" "$LIBDIR"/*.so "$LIBDIR"/swift/*.so 2>/dev/null \
    | grep 'not found' | sort -u || true)"
if [ -n "$missing" ]; then
    echo "unresolved libraries in the staged package:" >&2
    echo "$missing" >&2
    exit 1
fi

echo "== control =="
mkdir -p "$STAGE/DEBIAN"
cat > "$STAGE/DEBIAN/control" <<CONTROL
Package: allinoneime
Version: $VERSION
Section: utils
Priority: optional
Architecture: $ARCH
Maintainer: MicroZ LLC <support@allinoneime.com>
Depends: ibus, libibus-1.0-5, libsecret-1-0, libglib2.0-0t64, libstdc++6, libgoogle-glog0v6t64, libyaml-cpp0.8, libleveldb1d, libmarisa0, libopencc1.1, liblua5.4-0, libsnappy1v5, libcurl4t64, python3-gi, gir1.2-gtk-3.0
Recommends: gnome-keyring, xclip, libnotify-bin
Description: AllInOneIME for Linux (IBus)
 An input method that puts AI inside every text field: press the user-defined
 Magic Key and type to translate, polish or ask AI without switching apps, plus
 full pinyin, shuangpin, Zhuyin, Wubi 86 and Quick input through librime with
 rime-ice's data — the macOS product's core, in an IBus shell.
 .
 After installing, log out and back in (or restart IBus), then add AllInOneIME
 in your desktop's input-source settings: see
 /usr/share/doc/allinoneime/README.md.
CONTROL
mkdir -p "$STAGE/usr/share/doc/allinoneime"
cp "$DIR/README.md" "$STAGE/usr/share/doc/allinoneime/README.md"
cat > "$STAGE/DEBIAN/postinst" <<'POSTINST'
#!/bin/sh
set -e
if [ "$1" = configure ]; then
    echo "AllInOneIME installed. Log out and back in (or run: ibus restart), then add"
    echo "AllInOneIME under your desktop's input sources — /usr/share/doc/allinoneime/README.md"
    echo "has the steps. Your settings and words stay in ~/.config/allinoneime either way."
fi
POSTINST
chmod 755 "$STAGE/DEBIAN/postinst"

chmod 755 "$STAGE" "$STAGE/DEBIAN"   # mktemp's are tighter than dpkg-deb allows the control dir
mkdir -p "$OUT"
dpkg-deb --build --root-owner-group "$STAGE" "$DEB" >/dev/null
echo "built: $DEB ($(du -h "$DEB" | cut -f1))"
