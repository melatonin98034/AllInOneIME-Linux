#!/bin/bash
# Removes what install.sh (the Makefile's install) put down — exactly the paths in
# installed-files.txt beside this script, which check-package.sh keeps in agreement with the
# Makefile and the .deb, so nothing the install added is stranded (allinoneime-firstrun once was).
# The user's own files stay, as a Mac's do when the app is deleted: ~/.config/allinoneime
# (settings, Rime's user data, the week's counts) is never touched, and neither is
# /usr/share/allinoneime/voice — that belongs to the allinoneime-voice package (remove it with
# dpkg), not to the from-source install. The from-source voice assets under
# /usr/local/share/allinoneime/voice go only with PURGE_VOICE=1.
#
# A .deb install is dpkg's, not this script's: where the allinoneime package is installed,
# this refuses rather than rm -rf files dpkg owns (its database would be left out of step
# with the disk) and says to remove it with dpkg instead. A staged DESTDIR tree is the
# caller's own, so the check is for the real system only.
#
#   Linux/packaging/uninstall.sh            remove the from-source install
#   PURGE_VOICE=1 Linux/packaging/uninstall.sh
#   DESTDIR=<dir> Linux/packaging/uninstall.sh   remove a staged install under <dir> (testing)
set -eu
DIR="$(cd "$(dirname "$0")" && pwd)"
MANIFEST="$DIR/installed-files.txt"
[ -f "$MANIFEST" ] || { echo "error: $MANIFEST not found; uninstall needs its manifest" >&2; exit 1; }
if [ -z "${DESTDIR:-}" ]; then
    if command -v dpkg-query >/dev/null 2>&1; then
        status="$(dpkg-query -W -f='${Status}' allinoneime 2>/dev/null || true)"
        case "$status" in
            *"install ok installed"*)
                echo "error: the allinoneime .deb package is installed; its files are dpkg's to remove." >&2
                echo "       Remove it with: sudo dpkg -r allinoneime   (add allinoneime-voice for the voice package)" >&2
                exit 1 ;;
        esac
    fi
    if [ "$(id -u)" != 0 ]; then
        echo "error: removing a system-wide install needs root; re-run as: sudo $0" >&2
        exit 1
    fi
fi
while read -r kind path; do
    case "$kind" in
        ''|'#'*) continue ;;
        file) rm -f "${DESTDIR:-}$path" ;;
        dir) rm -rf "${DESTDIR:-}$path" ;;
        empty-dir)
            # A parent the install created for its own tree (/usr/share/allinoneime
            # over rime/): removed only where it is now empty — rmdir refuses a
            # folder anything else still stands in (the voice package's tree,
            # say), and that refusal is the intended keep, not an error.
            rmdir "${DESTDIR:-}$path" 2>/dev/null || true ;;
        purge-dir)
            if [ "${PURGE_VOICE:-0}" = 1 ]; then rm -rf "${DESTDIR:-}$path"; fi ;;
        *) echo "error: unknown kind '$kind' in $MANIFEST" >&2; exit 1 ;;
    esac
done < "$MANIFEST"
echo "removed. Restart IBus (ibus restart, or log out and back in) so it forgets the engine."
