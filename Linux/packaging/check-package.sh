#!/bin/bash
# The packaging self-check: asserts the staged tree (or a built .deb) really carries what the product
# needs, and that install/uninstall/the package agree. build-deb.sh runs it on its staging tree before
# dpkg-deb; it can also be pointed at a built package or run bare for the source-tree checks alone:
#
#   Linux/packaging/check-package.sh                 source-tree checks (manifest ↔ Makefile ↔ xml)
#   Linux/packaging/check-package.sh <stage-dir>     + the staged tree's contents and control files
#   Linux/packaging/check-package.sh <file.deb>      + the package's contents, control and conffiles
#
# Every failure names the missing/wrong thing and exits nonzero. This exists because the .deb once
# shipped without any rime data (the Makefile's default data path was wrong and the miss was a log
# note): contents are asserted, never assumed from a build that printed no error.
set -eu
set -o pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
LINUX="$(cd "$DIR/.." && pwd)"
fail() { echo "check-package: $*" >&2; exit 1; }

# --- the version, from its one source -------------------------------------------------------------
VERSION="$(sed -n 's/.*static let string = "\([0-9][0-9.]*\)".*/\1/p' \
    "$LINUX/../Core/Sources/AllInOneIMECore/AppVersion.swift" | head -1)"
[ -n "$VERSION" ] || fail "cannot read AppVersion.string"
XML_VERSION="$(sed -n 's|.*<version>\([0-9.]*\)</version>.*|\1|p' "$LINUX/IBus/allinoneime.xml" | head -1)"
[ "$XML_VERSION" = "$VERSION" ] || fail "allinoneime.xml version $XML_VERSION != AppVersion $VERSION"
grep -q '<license>FSL-1.1-ALv2</license>' "$LINUX/IBus/allinoneime.xml" \
    || fail "allinoneime.xml license is not FSL-1.1-ALv2 (the About page's)"

# --- manifest ↔ Makefile ---------------------------------------------------------------------------
# Every path uninstall.sh will remove (from installed-files.txt) must be one the Makefile installs,
# and the Makefile must not install a system path the manifest doesn't know (that is how
# allinoneime-firstrun was stranded). Voice's prefix is the one parameterised path.
while read -r kind path; do
    case "$kind" in ''|'#'*|empty-dir) continue ;; esac
    case "$path" in
        /usr/local/share/allinoneime/voice)
            grep -q 'VOICE_PREFIX)/share/allinoneime/voice' "$LINUX/IBus/Makefile" \
                || fail "Makefile does not install the voice assets the manifest lists" ;;
        *)
            grep -qF "$path" "$LINUX/IBus/Makefile" \
                || fail "manifest path $path is not installed by IBus/Makefile" ;;
    esac
done < "$DIR/installed-files.txt"
# The reverse: install destinations in the Makefile (DESTDIR paths) must all be in the manifest.
for dest in $(grep -oE '\$\(DESTDIR\)/[A-Za-z0-9_./-]+' "$LINUX/IBus/Makefile" | sed 's|$(DESTDIR)||' | sort -u); do
    case "$dest" in
        /usr/libexec/|/usr/share/allinoneime/rime) continue ;;  # parent dirs / the rime dir itself
    esac
    grep -qE "^(file|dir|purge-dir|empty-dir) ${dest}(/|\$)" "$DIR/installed-files.txt" \
        || fail "Makefile installs $dest but installed-files.txt does not list it (uninstall would strand it)"
done
grep -q 'installed-files.txt' "$DIR/uninstall.sh" \
    || fail "uninstall.sh does not read installed-files.txt"

# The Linux code is under the core's license: the repository's LICENSE is the core's, word for word.
cmp -s "$LINUX/../LICENSE" "$LINUX/../Core/LICENSE" \
    || fail "LICENSE differs from Core/LICENSE (the Linux code is under the core's license)"

[ $# -eq 0 ] && { echo "check-package: source-tree checks ok (version $VERSION)"; exit 0; }

# --- a staged tree or a .deb -----------------------------------------------------------------------
STAGE=""
CLEANUP=""
if [ -d "$1" ]; then
    STAGE="$1"
elif [ -f "$1" ]; then
    # Extract beside the package, not in a possibly-small /tmp (the tree is hundreds of MB).
    STAGE="$(mktemp -d "$(dirname "$1")/.check.XXXXXX" 2>/dev/null || mktemp -d /tmp/aioime-check.XXXXXX)"
    CLEANUP="$STAGE"
    dpkg-deb -x "$1" "$STAGE"
    mkdir -p "$STAGE/DEBIAN"
    dpkg-deb -e "$1" "$STAGE/DEBIAN"
else
    fail "not a directory or .deb: $1"
fi
trap '[ -n "$CLEANUP" ] && rm -rf "$CLEANUP"' EXIT

# Level one's data: rime-ice's schemas/dictionaries, the shell's own custom/lua, Quick's staged
# files, and Zhuyin's and Wubi 86's (`PinyinScheme.zhuyinData`/`wubiData`: essay.txt, shared with
# Quick, is already named) — the exact set whose absence made the old package type nothing, and
# whose Zhuyin/Wubi half was missing until round 19 while the settings still offered both.
for f in usr/share/allinoneime/rime/rime_ice.schema.yaml \
         usr/share/allinoneime/rime/rime_ice.dict.yaml \
         usr/share/allinoneime/rime/default.yaml \
         usr/share/allinoneime/rime/default.custom.yaml \
         usr/share/allinoneime/rime/lua/allinoneime_removed.lua \
         usr/share/allinoneime/rime/quick5.schema.yaml \
         usr/share/allinoneime/rime/quick5.dict.yaml \
         usr/share/allinoneime/rime/quick5.supplement.dict.yaml \
         usr/share/allinoneime/rime/cangjie5.base.dict.yaml \
         usr/share/allinoneime/rime/essay.txt \
         usr/share/allinoneime/rime/bopomofo.schema.yaml \
         usr/share/allinoneime/rime/zhuyin.yaml \
         usr/share/allinoneime/rime/terra_pinyin.dict.yaml \
         usr/share/allinoneime/rime/stroke.schema.yaml \
         usr/share/allinoneime/rime/stroke.dict.yaml \
         usr/share/allinoneime/rime/wubi86.schema.yaml \
         usr/share/allinoneime/rime/wubi86.dict.yaml; do
    [ -s "$STAGE/$f" ] || fail "staged package is missing rime data: $f"
done
[ -d "$STAGE/usr/share/allinoneime/rime/lua" ] || fail "staged package is missing rime lua/"
[ ! -e "$STAGE/usr/share/allinoneime/rime/.git" ] || fail "rime data carries a .git directory"
if [ -n "$(find "$STAGE/usr/share/allinoneime/rime" -type l -print -quit)" ]; then
    fail "rime data contains symlinks"
fi

# The manifest's files (voice's purge-dir excepted: its own package) are all in the tree.
while read -r kind path; do
    case "$kind" in ''|'#'*|purge-dir|empty-dir) continue ;; esac
    [ -e "$STAGE$path" ] || fail "staged package is missing manifest path $path"
done < "$DIR/installed-files.txt"

# Nothing under /usr/local (dpkg policy; the voice package owns /usr/share/allinoneime/voice and the
# main package must not carry voice assets at all).
[ ! -e "$STAGE/usr/local" ] || fail "staged package installs under /usr/local"
[ ! -e "$STAGE/usr/share/allinoneime/voice" ] \
    || fail "main package carries voice assets (allinoneime-voice owns them)"

# The carried runtime and the third-party notices.
[ -e "$STAGE/usr/lib/allinoneime/librime.so.1" ] || fail "carried librime missing"
[ -e "$STAGE/usr/lib/allinoneime/swift/libswiftCore.so" ] || fail "carried Swift runtime missing"
for f in usr/share/doc/allinoneime/copyright \
         usr/share/doc/allinoneime/licenses/rime-ice-LICENSE \
         usr/share/doc/allinoneime/licenses/rime-quick-LICENSE \
         usr/share/doc/allinoneime/licenses/rime-cangjie-LICENSE \
         usr/share/doc/allinoneime/licenses/rime-essay-LICENSE \
         usr/share/doc/allinoneime/licenses/rime-bopomofo-LICENSE \
         usr/share/doc/allinoneime/licenses/rime-terra-pinyin-LICENSE \
         usr/share/doc/allinoneime/licenses/rime-stroke-LICENSE \
         usr/share/doc/allinoneime/licenses/rime-wubi-LICENSE \
         usr/share/doc/allinoneime/licenses/librime-LICENSE \
         usr/share/doc/allinoneime/licenses/librime-lua-LICENSE \
         usr/share/doc/allinoneime/licenses/librime-octagram-LICENSE \
         usr/share/doc/allinoneime/licenses/librime-predict-LICENSE \
         usr/share/doc/allinoneime/licenses/swift-LICENSE.txt \
         usr/share/doc/allinoneime/licenses/AllInOneIME-LICENSE \
         usr/share/doc/allinoneime/licenses/quickjs-LICENSE \
         usr/share/doc/allinoneime/licenses/swift-crypto-LICENSE.txt \
         usr/share/doc/allinoneime/licenses/swift-crypto-NOTICE.txt \
         usr/share/doc/allinoneime/licenses/swift-crypto-bundled-NOTICE \
         usr/share/doc/allinoneime/licenses/icu-LICENSE; do
    [ -s "$STAGE/$f" ] || fail "staged package is missing third-party notice: $f"
done

# Control: the runtime tools the shell shells out to are Depends, not hopes.
CONTROL="$STAGE/DEBIAN/control"
[ -f "$CONTROL" ] || fail "no DEBIAN/control in the staged tree"
# Exact names, split on commas: `grep -w` would let `ibus` match inside `ibus-gtk3`
# (a hyphen is a word boundary), so dropping ibus itself would still pass.
depends="$(sed -n 's/^Depends:[[:space:]]*//p' "$CONTROL" | head -1)"
for dep in ibus ibus-gtk3 libx11-6 alsa-utils libsecret-tools wl-clipboard xdg-utils xclip \
           libnotify-bin libglib2.0-bin python3-gi gir1.2-gtk-3.0; do
    found=0
    old_ifs="$IFS"; IFS=','
    for entry in $depends; do
        IFS="$old_ifs"
        # One entry may name alternatives (a | b) and carry a version (name (>= 1)):
        # the package name is each alternative's first word.
        for alternative in $(echo "$entry" | tr '|' ' '); do
            case "$alternative" in '('*) continue ;; esac
            [ "$alternative" = "$dep" ] && found=1
        done
        IFS=','
    done
    IFS="$old_ifs"
    [ "$found" = 1 ] || fail "control Depends does not name $dep"
done
grep -q "^Version: $VERSION\$" "$CONTROL" || fail "control Version is not $VERSION"
# The autostart desktop file under /etc is a conffile, so dpkg preserves a user's edit of it.
grep -qx '/etc/xdg/autostart/allinoneime-reminders.desktop' "$STAGE/DEBIAN/conffiles" 2>/dev/null \
    || fail "DEBIAN/conffiles does not declare the autostart desktop file"

# Permissions: every directory world-traversable, every file world-readable (a restrictive build
# umask must not ship data only root can read).
bad_perms="$(find "$STAGE" -type d ! -perm -o+x -print -quit)"
[ -z "$bad_perms" ] || fail "staged directory is not world-traversable: $bad_perms"
bad_perms="$(find "$STAGE" -type f ! -perm -o+r -print -quit)"
[ -z "$bad_perms" ] || fail "staged file is not world-readable: $bad_perms"

echo "check-package: $1 ok (rime data incl. Quick, Zhuyin and Wubi, manifest, Depends, conffiles, notices; version $VERSION)"
