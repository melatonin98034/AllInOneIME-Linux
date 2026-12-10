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
#   Linux/packaging/uninstall.sh            remove the from-source install
#   PURGE_VOICE=1 Linux/packaging/uninstall.sh
#   DESTDIR=<dir> Linux/packaging/uninstall.sh   remove a staged install under <dir> (testing)
set -eu
DIR="$(cd "$(dirname "$0")" && pwd)"
MANIFEST="$DIR/installed-files.txt"
[ -f "$MANIFEST" ] || { echo "error: $MANIFEST not found; uninstall needs its manifest" >&2; exit 1; }
if [ -z "${DESTDIR:-}" ] && [ "$(id -u)" != 0 ]; then
    echo "error: removing a system-wide install needs root; re-run as: sudo $0" >&2
    exit 1
fi
while read -r kind path; do
    case "$kind" in
        ''|'#'*) continue ;;
        file) rm -f "${DESTDIR:-}$path" ;;
        dir) rm -rf "${DESTDIR:-}$path" ;;
        purge-dir)
            if [ "${PURGE_VOICE:-0}" = 1 ]; then rm -rf "${DESTDIR:-}$path"; fi ;;
        *) echo "error: unknown kind '$kind' in $MANIFEST" >&2; exit 1 ;;
    esac
done < "$MANIFEST"
echo "removed. Restart IBus (ibus restart, or log out and back in) so it forgets the engine."
