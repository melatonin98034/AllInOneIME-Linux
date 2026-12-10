#!/bin/bash
# Removes what install.sh (the Makefile's install) put down. The user's own files stay, as a Mac's
# do when the app is deleted: ~/.config/allinoneime (settings, Rime's user data, the week's
# counts) and the voice assets under /usr/local/share/allinoneime are NOT touched unless
# PURGE_VOICE=1 is given for the latter.
set -eu
rm -f /usr/libexec/allinoneime-ibus /usr/libexec/allinoneime-config /usr/libexec/allinoneime-settings
rm -rf /usr/libexec/AllInOneIME-Core_AllInOneIMECore.bundle
rm -f /usr/share/ibus/component/allinoneime.xml
rm -f /usr/share/applications/allinoneime-settings.desktop
rm -f /etc/xdg/autostart/allinoneime-reminders.desktop
rm -rf /usr/share/allinoneime
if [ "${PURGE_VOICE:-0}" = 1 ]; then rm -rf /usr/local/share/allinoneime; fi
echo "removed. Restart IBus (ibus restart, or log out and back in) so it forgets the engine."
