#!/bin/bash
# Foreground-daemon variant of start-desktop.sh: ibus-daemon stays in this
# shell (daemonized daemons swallow the engine's stderr; a foreground one's
# stderr — including the engine processes it spawns — lands in the caller's log).
set -u
DIR="$(cd "$(dirname "$0")" && pwd)"
export DISPLAY=:99
pkill -f 'Xvfb :99' 2>/dev/null; pkill -x allinoneime-ibu 2>/dev/null
pkill ibus-daemon 2>/dev/null; pkill openbox 2>/dev/null; pkill -x mousepad 2>/dev/null; pkill -x xclock 2>/dev/null
sleep 1
Xvfb :99 -screen 0 1280x800x24 -ac > "$DIR/xvfb.log" 2>&1 &
eval "$(dbus-launch --sh-syntax)"
cat > "$DIR/session.env" <<ENV
export DISPLAY=:99
export DBUS_SESSION_BUS_ADDRESS='$DBUS_SESSION_BUS_ADDRESS'
export DBUS_SESSION_BUS_PID=$DBUS_SESSION_BUS_PID
export GTK_IM_MODULE=ibus
export QT_IM_MODULE=ibus
export XMODIFIERS=@im=ibus
ENV
export GTK_IM_MODULE=ibus QT_IM_MODULE=ibus XMODIFIERS=@im=ibus
openbox > "$DIR/openbox.log" 2>&1 &
ibus-daemon --xim --panel=/usr/libexec/ibus-ui-gtk3 > "$DIR/ibus-daemon-fg.log" 2>&1 &
sleep 3
ibus engine allinoneime
echo "desktop-fg up: $(ibus engine)"
sleep infinity
