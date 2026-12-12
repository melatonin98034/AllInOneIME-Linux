#!/bin/bash
# Builds the AllInOneIME .deb for this machine's architecture (amd64 here): the release build of the
# shell, staged by the IBus Makefile's own install, plus the two things this platform has no packages
# for — librime 1.16.1 (built from its source release, in ~/workspace/rime-build; its lua, octagram
# and predict plugins are linked into librime.so itself, so there are no plugin files to carry) and
# the Swift runtime — carried inside the package under /usr/lib/allinoneime, with every binary's and
# carried library's rpath pointed there by $ORIGIN (relative, so the staged tree resolves exactly as
# the installed one will), so the package needs nothing of the build machine but its declared Depends.
#
#   Linux/packaging/build-deb.sh            builds out/allinoneime_<version>_amd64.deb
#
# Inputs it expects (the acceptance environment's, each overridable):
#   SWIFT          the Swift toolchain's swift (PATH's, else ~/swift-toolchain-6.4's)
#   SWIFT_LIB      the toolchain's Swift runtime libraries (derived from SWIFT's real path)
#   RIME_BUILD_DIR the rime data/build root (~/workspace/rime-build: rime-ice, rime-quick,
#                  rime-cangjie, rime-essay, rime-bopomofo, rime-terra-pinyin, rime-stroke,
#                  rime-wubi, and librime's build under librime/build/lib)
#   LIBRIME        the built librime shared library ($RIME_BUILD_DIR/librime/build/lib/librime.so.1.16.1)
#   PKG_CONFIG_PATH must let pkg-config find rime (and ibus-1.0, libsecret-1); the Makefile fails
#                  the build naming whatever it cannot find.
# Voice assets (whisper.cpp's binary and model, ~490 MB) are NOT in the package: voice input then
# reports itself absent, as it does without them; the separate allinoneime-voice package
# (build-voice-deb.sh) carries them, and README.md says so.
#
# The build's output is shown, not swallowed, and check-package.sh asserts the staged tree's contents
# (rime data incl. Quick's, the install manifest, Depends, conffiles, third-party notices) before
# dpkg-deb runs: a package that types nothing must fail here, not on a user's machine.
set -eu
set -o pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
LINUX="$(cd "$DIR/.." && pwd)"
SWIFT="${SWIFT:-$(command -v swift || echo "$HOME/swift-toolchain-6.4/usr/bin/swift")}"
[ -x "$SWIFT" ] || { echo "error: no swift at SWIFT=$SWIFT" >&2; exit 1; }
# Resolve the directory, not the binary: swift is a link to swift-driver and dispatches on argv[0].
SWIFT="$(cd "$(dirname "$SWIFT")" && pwd -P)/$(basename "$SWIFT")"
export PATH="$(dirname "$SWIFT"):$PATH"   # the Makefile's glue step calls swiftc by name
# The toolchain layout is <root>/usr/bin/swift beside <root>/usr/lib/swift/linux — derived from the
# resolved binary, so a symlinked swift on PATH still finds its own runtime.
SWIFT_LIB="${SWIFT_LIB:-$(cd "$(dirname "$SWIFT")/../lib/swift/linux" 2>/dev/null && pwd || true)}"
[ -n "$SWIFT_LIB" ] && [ -e "$SWIFT_LIB/libswiftCore.so" ] || {
    echo "error: Swift runtime libraries not found (SWIFT_LIB=${SWIFT_LIB:-unset}); set SWIFT_LIB" >&2; exit 1; }
SWIFT_LICENSE="$(dirname "$SWIFT")/../share/swift/LICENSE.txt"
RIME_BUILD_DIR="${RIME_BUILD_DIR:-$HOME/workspace/rime-build}"
LIBRIME="${LIBRIME:-$RIME_BUILD_DIR/librime/build/lib/librime.so.1.16.1}"
[ -e "$LIBRIME" ] || { echo "error: no librime at LIBRIME=$LIBRIME" >&2; exit 1; }
command -v patchelf >/dev/null || { echo "error: patchelf is required to point rpaths at the carried runtime" >&2; exit 1; }
# The version from its one source (AppVersion.string), not the first quoted number in the file.
VERSION="$(sed -n 's/.*static let string = "\([0-9][0-9.]*\)".*/\1/p' \
    "$LINUX/../Core/Sources/AllInOneIMECore/AppVersion.swift" | head -1)"
[ -n "$VERSION" ] || { echo "error: cannot read AppVersion.string" >&2; exit 1; }
# Architecture: the binaries are this machine's, so dpkg's name for it must match uname's — a package
# labelled for another architecture than its binaries is worse than no package.
case "$(uname -m)" in
    x86_64)  EXPECTED_ARCH=amd64 ;;
    aarch64) EXPECTED_ARCH=arm64 ;;
    *) echo "error: unsupported build architecture $(uname -m)" >&2; exit 1 ;;
esac
ARCH="$(dpkg --print-architecture)"
[ "$ARCH" = "$EXPECTED_ARCH" ] || {
    echo "error: dpkg architecture $ARCH does not match this machine's $(uname -m) ($EXPECTED_ARCH)" >&2; exit 1; }
OUT="$DIR/out"
DEB="$OUT/allinoneime_${VERSION}_${ARCH}.deb"
# The staging area sits under $OUT, not /tmp: binaries + carried runtime + rime data exceed a
# small tmpfs (512 MB on the acceptance machine, where staging there ran out of space).
mkdir -p "$OUT"
# Scratch a previous build left in $OUT (swiftpm's TemporaryDirectory.* and
# its lock files, where TMPDIR pointed here) is swept, and this build cleans
# its own staging and dpkg-deb temp dir on exit, success or failure: $OUT
# holds the built packages and nothing else.
rm -rf "$OUT"/TemporaryDirectory.* "$OUT"/*.lock "$OUT/.tmp"
STAGE="$(mktemp -d "$OUT/.stage.XXXXXX")"
trap 'rm -rf "$STAGE" "$OUT/.tmp"' EXIT

echo "== build (release) =="
make -C "$LINUX/IBus" CONFIG=release SWIFT="$SWIFT"

echo "== stage (the Makefile's install, DESTDIR; rime data required, voice excluded) =="
make -C "$LINUX/IBus" CONFIG=release SWIFT="$SWIFT" install DESTDIR="$STAGE" \
    WHISPER_BUILD=/nonexistent REQUIRE_RIME_DATA=1 RIME_BUILD_DIR="$RIME_BUILD_DIR"

echo "== the runtime the distro has no package for =="
LIBDIR="$STAGE/usr/lib/allinoneime"
mkdir -p "$LIBDIR/swift"
# librime, with the soname links its loaders ask for. Its lua/octagram/predict plugins are object
# libraries linked into this one .so (rime_require_module_lua/_octagram/_predict are its symbols),
# which the check below verifies — there is no separate plugin file a package could forget.
install -m 644 "$LIBRIME" "$LIBDIR/librime.so.1.16.1"
ln -s librime.so.1.16.1 "$LIBDIR/librime.so.1"
ln -s librime.so.1.16.1 "$LIBDIR/librime.so"
LIBRIME_SYMBOLS="$(nm -D "$LIBDIR/librime.so.1.16.1")"
for module in lua octagram predict; do
    case "$LIBRIME_SYMBOLS" in *"rime_require_module_$module"*) ;; *)
        echo "error: carried librime lacks its $module plugin (rime_require_module_$module)" >&2; exit 1 ;;
    esac
done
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
# Point every binary and carried library at the package's own libraries by $ORIGIN-relative rpath
# (they were linked against the toolchain's): the staged tree then resolves exactly as / will, and
# the ldd check below needs no LD_LIBRARY_PATH to mask a missing library.
for bin in "$STAGE/usr/libexec/allinoneime-ibus" "$STAGE/usr/libexec/allinoneime-config"; do
    patchelf --set-rpath '$ORIGIN/../lib/allinoneime:$ORIGIN/../lib/allinoneime/swift' "$bin"
done
patchelf --set-rpath '$ORIGIN:$ORIGIN/swift' "$LIBDIR/librime.so.1.16.1"
for so in "$LIBDIR"/swift/*.so; do
    patchelf --set-rpath '$ORIGIN:$ORIGIN/..' "$so"
done

echo "== verify the carried runtime is complete (no LD_LIBRARY_PATH) =="
LDD_OUT="$(mktemp /tmp/aioime-ldd.XXXXXX)"
trap 'rm -rf "$STAGE" "$LDD_OUT" "$OUT/.tmp"' EXIT
env -u LD_LIBRARY_PATH ldd "$STAGE/usr/libexec/allinoneime-ibus" \
    "$STAGE/usr/libexec/allinoneime-config" "$LIBDIR/librime.so.1.16.1" "$LIBDIR"/swift/*.so \
    > "$LDD_OUT" 2>&1 || { cat "$LDD_OUT" >&2; echo "error: ldd failed on the staged binaries" >&2; exit 1; }
if grep -q 'not found' "$LDD_OUT"; then
    grep 'not found' "$LDD_OUT" | sort -u >&2
    echo "error: unresolved libraries in the staged package" >&2
    exit 1
fi
# Nothing may resolve to the build machine's own trees (the toolchain, the rime build, /usr/local):
# on a user's machine those paths do not exist, which is the failure this check exists to catch.
if grep -E 'swift-toolchain|rime-build|/usr/local/lib' "$LDD_OUT" >/dev/null; then
    grep -E 'swift-toolchain|rime-build|/usr/local/lib' "$LDD_OUT" | sort -u >&2
    echo "error: staged binaries resolve libraries from the build machine" >&2
    exit 1
fi

echo "== third-party notices =="
DOCDIR="$STAGE/usr/share/doc/allinoneime"
mkdir -p "$DOCDIR/licenses"
cp "$DIR/README.md" "$DOCDIR/README.md"
install -m 644 "$RIME_BUILD_DIR/rime-ice/LICENSE" "$DOCDIR/licenses/rime-ice-LICENSE"
install -m 644 "$RIME_BUILD_DIR/rime-quick/LICENSE" "$DOCDIR/licenses/rime-quick-LICENSE"
install -m 644 "$RIME_BUILD_DIR/rime-cangjie/LICENSE" "$DOCDIR/licenses/rime-cangjie-LICENSE"
install -m 644 "$RIME_BUILD_DIR/rime-essay/LICENSE" "$DOCDIR/licenses/rime-essay-LICENSE"
install -m 644 "$RIME_BUILD_DIR/rime-bopomofo/LICENSE" "$DOCDIR/licenses/rime-bopomofo-LICENSE"
install -m 644 "$RIME_BUILD_DIR/rime-terra-pinyin/LICENSE" "$DOCDIR/licenses/rime-terra-pinyin-LICENSE"
install -m 644 "$RIME_BUILD_DIR/rime-stroke/LICENSE" "$DOCDIR/licenses/rime-stroke-LICENSE"
install -m 644 "$RIME_BUILD_DIR/rime-wubi/LICENSE" "$DOCDIR/licenses/rime-wubi-LICENSE"
install -m 644 "$RIME_BUILD_DIR/librime/LICENSE" "$DOCDIR/licenses/librime-LICENSE"
install -m 644 "$RIME_BUILD_DIR/librime/plugins/lua/LICENSE" "$DOCDIR/licenses/librime-lua-LICENSE"
install -m 644 "$RIME_BUILD_DIR/librime/plugins/octagram/LICENSE" "$DOCDIR/licenses/librime-octagram-LICENSE"
install -m 644 "$RIME_BUILD_DIR/librime/plugins/predict/LICENSE" "$DOCDIR/licenses/librime-predict-LICENSE"
install -m 644 "$SWIFT_LICENSE" "$DOCDIR/licenses/swift-LICENSE.txt"
# The product's own license, and the third-party code compiled into allinoneime-ibus and
# allinoneime-config themselves (no library file of its own to carry a notice): QuickJS, the core's
# script engine, and swift-crypto with the BoringSSL and XKCP sources it bundles. Apache-2.0 asks for
# swift-crypto's NOTICE to travel with the binary.
install -m 644 "$LINUX/../Core/LICENSE" "$DOCDIR/licenses/AllInOneIME-LICENSE"
install -m 644 "$LINUX/../Core/Sources/CQuickJS/LICENSE" "$DOCDIR/licenses/quickjs-LICENSE"
CRYPTO_CHECKOUT="$LINUX/.build/checkouts/swift-crypto"
install -m 644 "$CRYPTO_CHECKOUT/LICENSE.txt" "$DOCDIR/licenses/swift-crypto-LICENSE.txt"
install -m 644 "$CRYPTO_CHECKOUT/NOTICE.txt" "$DOCDIR/licenses/swift-crypto-NOTICE.txt"
# swift-crypto vendors BoringSSL and XKCP without their LICENSE files. BoringSSL (and the Fiat
# Cryptography code under its third_party/fiat) is under Apache-2.0, the license already shipped as
# swift-crypto-LICENSE.txt; XKCP's Keccak code is dedicated to the public domain under CC0 1.0. Ship
# the record of which upstream revisions were vendored, and a notice that says so.
install -m 644 "$CRYPTO_CHECKOUT/Sources/CCryptoBoringSSL/hash.txt" "$DOCDIR/licenses/swift-crypto-CCryptoBoringSSL-revision.txt"
install -m 644 "$CRYPTO_CHECKOUT/Sources/CXKCP/vendored-sources.txt" "$DOCDIR/licenses/swift-crypto-CXKCP-vendored-sources.txt"
grep -q 'Licensed under the Apache License, Version 2.0' "$CRYPTO_CHECKOUT/Sources/CCryptoBoringSSL/crypto/mem.cc" \
    || { echo "error: swift-crypto's BoringSSL is no longer marked Apache-2.0; recheck its license" >&2; exit 1; }
grep -q 'publicdomain/zero/1.0' "$CRYPTO_CHECKOUT/Sources/CXKCP/FIPS202-opt64/KeccakHash.c" \
    || { echo "error: swift-crypto's XKCP is no longer marked CC0; recheck its license" >&2; exit 1; }
cat > "$DOCDIR/licenses/swift-crypto-bundled-NOTICE" <<'BUNDLED'
swift-crypto bundles two third-party C libraries, compiled into allinoneime-ibus and
allinoneime-config.

BoringSSL (https://boringssl.googlesource.com/boringssl), at the revision named in
swift-crypto-CCryptoBoringSSL-revision.txt.
Copyright The BoringSSL Authors and The OpenSSL Project Authors.
Licensed under the Apache License, Version 2.0; the license text is swift-crypto-LICENSE.txt.
This includes code generated from Fiat Cryptography (third_party/fiat), which upstream offers
under the MIT, Apache-2.0 or BSD-1-Clause license, here used under Apache-2.0.

XKCP, the eXtended Keccak Code Package (https://github.com/XKCP/XKCP), the files listed in
swift-crypto-CXKCP-vendored-sources.txt.
Keccak designed by Guido Bertoni, Joan Daemen, Michael Peeters and Gilles Van Assche.
The implementers have waived all copyright and related or neighboring rights to this code
under CC0 1.0 (https://creativecommons.org/publicdomain/zero/1.0/).
BUNDLED
# ICU, inside the Swift runtime's lib_FoundationICU (swift-foundation-icu, built from ICU's own
# sources): the toolchain's own copy of its license where the toolchain carries one; otherwise the
# official ICU license kept in this repo (packaging/notices/icu-76.1-LICENSE, the LICENSE file of
# unicode-org/icu at tag release-76-1), but only when the library carried is that ICU — a toolchain
# with another ICU stops the build rather than ship a notice for the wrong version.
ICU_LICENSE="$(find "$(dirname "$SWIFT")/../share" -iname 'LICENSE*' -ipath '*icu*' -print -quit 2>/dev/null || true)"
if [ -z "$ICU_LICENSE" ]; then
    ICU_MAJOR="$( (grep -aoE 'icudt[0-9]+' "$SWIFT_LIB/lib_FoundationICU.so" || true) | sort -u | sed -n 's/^icudt//p' | head -1 || true)"
    [ "$ICU_MAJOR" = "76" ] || {
        echo "error: lib_FoundationICU carries ICU ${ICU_MAJOR:-unknown}, but packaging/notices has the ICU 76.1 license; add that ICU's LICENSE" >&2
        exit 1; }
    ICU_LICENSE="$DIR/notices/icu-76.1-LICENSE"
fi
install -m 644 "$ICU_LICENSE" "$DOCDIR/licenses/icu-LICENSE"
cat > "$DOCDIR/copyright" <<'COPYRIGHT'
Format: https://www.debian.org/doc/packaging-manuals/copyright-format/1.0/
Upstream-Name: AllInOneIME
Source: https://github.com/MicroZ-LLC/AllInOneIME

Files: *
Copyright: 2026 MicroZ LLC
License: FSL-1.1-ALv2 (see licenses/AllInOneIME-LICENSE)

Files: usr/share/allinoneime/rime/*
Copyright: the rime-ice, rime-quick, rime-cangjie, rime-essay, rime-bopomofo,
 rime-terra-pinyin, rime-stroke and rime-wubi projects
License: GPL-3.0 / LGPL-3.0 (see licenses/rime-ice-LICENSE, licenses/rime-quick-LICENSE,
 licenses/rime-cangjie-LICENSE, licenses/rime-essay-LICENSE, licenses/rime-bopomofo-LICENSE,
 licenses/rime-terra-pinyin-LICENSE, licenses/rime-stroke-LICENSE and licenses/rime-wubi-LICENSE
 in this directory)

Files: usr/libexec/allinoneime-ibus usr/libexec/allinoneime-config
Copyright: 2026 MicroZ LLC; and the third-party code compiled into them:
 QuickJS (Fabrice Bellard, Charlie Gordon, Ben Noordhuis, Saúl Ibarra Corretgé),
 swift-crypto (Apple Inc. and the SwiftCrypto project authors), BoringSSL and XKCP (bundled by
 swift-crypto)
License: FSL-1.1-ALv2 (see licenses/AllInOneIME-LICENSE) for MicroZ LLC's code; MIT for QuickJS
 (licenses/quickjs-LICENSE); Apache-2.0 for swift-crypto (licenses/swift-crypto-LICENSE.txt and
 licenses/swift-crypto-NOTICE.txt); BoringSSL under Apache-2.0 and XKCP under CC0 1.0, as set out
 in licenses/swift-crypto-bundled-NOTICE

Files: usr/lib/allinoneime/librime.so.1.16.1
Copyright: RIME Developers, and the authors of the librime-lua, librime-octagram and
 librime-predict plugins linked into it
License: BSD-3-Clause for librime itself (licenses/librime-LICENSE); each plugin linked in under
 its own license: licenses/librime-lua-LICENSE, licenses/librime-octagram-LICENSE,
 licenses/librime-predict-LICENSE

Files: usr/lib/allinoneime/swift/*
Copyright: the Swift project contributors; ICU (in lib_FoundationICU) by Unicode, Inc. and others
License: Apache-2.0 WITH Swift-exception (see licenses/swift-LICENSE.txt); ICU under the Unicode
 License V3 and the third-party terms in licenses/icu-LICENSE
COPYRIGHT

echo "== control =="
mkdir -p "$STAGE/DEBIAN"
cat > "$STAGE/DEBIAN/control" <<CONTROL
Package: allinoneime
Version: $VERSION
Section: utils
Priority: optional
Architecture: $ARCH
Maintainer: MicroZ LLC <support@allinoneime.com>
Depends: ibus, ibus-gtk3, libibus-1.0-5, libsecret-1-0, libsecret-tools, libglib2.0-0t64, libglib2.0-bin, libstdc++6, libx11-6, libxml2, libgoogle-glog0v6t64, libyaml-cpp0.8, libleveldb1d, libmarisa0, libopencc1.1, liblua5.4-0, libsnappy1v5, libcurl4t64, python3-gi, gir1.2-gtk-3.0, alsa-utils, wl-clipboard, xdg-utils, xclip, libnotify-bin
Recommends: gnome-keyring, ibus-gtk4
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
# The one file under /etc: a conffile, so a user's edit of the autostart entry survives upgrades.
echo "/etc/xdg/autostart/allinoneime-reminders.desktop" > "$STAGE/DEBIAN/conffiles"
cat > "$STAGE/DEBIAN/postinst" <<'POSTINST'
#!/bin/sh
set -e
if [ "$1" = configure ]; then
    # Refresh the caches that name this package's files: IBus's component registry (so the engine
    # is selectable without a re-login where the daemon re-reads it) and the desktop database
    # (the settings window's menu entry). Best-effort: a machine without the tools still installs.
    if command -v ibus >/dev/null 2>&1; then ibus write-cache --system >/dev/null 2>&1 || true; fi
    if command -v update-desktop-database >/dev/null 2>&1; then
        update-desktop-database -q /usr/share/applications >/dev/null 2>&1 || true
    fi
    echo "AllInOneIME installed. Log out and back in (or run: ibus restart), then add"
    echo "AllInOneIME under your desktop's input sources — /usr/share/doc/allinoneime/README.md"
    echo "has the steps. Chinese and English are on for a new install and fields start in"
    echo "Chinese, so pinyin types at once (Settings -> General changes that). Your settings"
    echo "and words stay in ~/.config/allinoneime either way."
fi
POSTINST
chmod 755 "$STAGE/DEBIAN/postinst"
cat > "$STAGE/DEBIAN/postrm" <<'POSTRM'
#!/bin/sh
set -e
if [ "$1" = remove ] || [ "$1" = purge ]; then
    if command -v ibus >/dev/null 2>&1; then ibus write-cache --system >/dev/null 2>&1 || true; fi
    if command -v update-desktop-database >/dev/null 2>&1; then
        update-desktop-database -q /usr/share/applications >/dev/null 2>&1 || true
    fi
fi
POSTRM
chmod 755 "$STAGE/DEBIAN/postrm"

# Normal permissions throughout: staging under a restrictive umask must not ship 2770 directories
# a non-root user cannot read the rime data through.
find "$STAGE" -type d -exec chmod 755 {} +
find "$STAGE" -type f -exec chmod a+r,go-w {} +

echo "== assert the staged package =="
"$DIR/check-package.sh" "$STAGE"
mkdir -p "$OUT"
mkdir -p "$OUT/.tmp"
TMPDIR="$OUT/.tmp" dpkg-deb --build --root-owner-group "$STAGE" "$DEB"
echo "built: $DEB ($(du -h "$DEB" | cut -f1))"
"$DIR/check-package.sh" "$DEB"
