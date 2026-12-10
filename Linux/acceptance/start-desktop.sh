#!/bin/bash
# Minimal desktop acceptance environment for the AllInOneIME Linux IBus shell.
# Xvfb + openbox + dbus + ibus-daemon + mousepad. Run once, then source session.env
# in every later shell that talks to this desktop.
set -u
DIR="$(cd "$(dirname "$0")" && pwd)"
export DISPLAY=:99

pkill -f 'Xvfb :99' 2>/dev/null; pkill -f allinoneime-ibus 2>/dev/null
pkill ibus-daemon 2>/dev/null; pkill openbox 2>/dev/null; pkill mousepad 2>/dev/null
sleep 1

Xvfb :99 -screen 0 1280x800x24 -ac > "$DIR/xvfb.log" 2>&1 &
echo $! > "$DIR/xvfb.pid"
sleep 1

eval "$(dbus-launch --sh-syntax)"
cat > "$DIR/session.env" <<ENV
export DISPLAY=:99
export DBUS_SESSION_BUS_ADDRESS='$DBUS_SESSION_BUS_ADDRESS'
export DBUS_SESSION_BUS_PID=$DBUS_SESSION_BUS_PID
export GTK_IM_MODULE=ibus
export QT_IM_MODULE=ibus
export XMODIFIERS=@im=ibus
ENV

openbox > "$DIR/openbox.log" 2>&1 &
echo $! > "$DIR/openbox.pid"

# Daemonized: a foreground ibus-daemon watches its parent process and exits
# ("The parent process died.") a few seconds after the launching shell exits.
# --daemonize detaches properly and survives. (Daemonized --verbose output
# goes nowhere; for crash diagnostics run one foreground daemon under a
# long-lived shell instead.)
setsid ibus-daemon --daemonize --xim --panel=/usr/libexec/ibus-ui-gtk3 > "$DIR/ibus-daemon.log" 2>&1
sleep 3

echo "--- ibus engines known (allinoneime?) ---"
ibus list-engine 2>&1 | grep -i -A1 allinoneime || echo "allinoneime NOT listed"
echo "--- set current engine ---"
ibus engine allinoneime
echo "current engine: $(ibus engine)"
