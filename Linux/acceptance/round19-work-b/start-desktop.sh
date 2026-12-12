#!/bin/bash
set -u
export HOME=/home/tester USER=tester LOGNAME=tester DISPLAY=:98
export XDG_CONFIG_HOME=/home/tester/.config XDG_DATA_HOME=/home/tester/.local/share XDG_CACHE_HOME=/home/tester/.cache
export GTK_IM_MODULE=ibus QT_IM_MODULE=ibus XMODIFIERS=@im=ibus
export LANG=C.UTF-8 LC_ALL=C.UTF-8
export LD_LIBRARY_PATH=/usr/local/lib:/tmp/r19bin/lib
export ALLINONEIME_RIME_SHARED_DIR=/tmp/r19rime
pkill -u tester -f 'ibus-daemon|openbox|mousepad|gnome-keyring-daemon' 2>/dev/null || true
# only our display's Xvfb
pkill -f 'Xvfb :98' 2>/dev/null || true
sleep 1
setsid Xvfb :98 -screen 0 1440x900x24 -ac >/tmp/round19b-xvfb.log 2>&1 &
sleep 1
eval "$(dbus-launch --sh-syntax)"
printf 'export DISPLAY=:98\nexport DBUS_SESSION_BUS_ADDRESS=%q\nexport DBUS_SESSION_BUS_PID=%s\nexport HOME=/home/tester\nexport USER=tester\nexport LOGNAME=tester\nexport XDG_CONFIG_HOME=/home/tester/.config\nexport XDG_DATA_HOME=/home/tester/.local/share\nexport XDG_CACHE_HOME=/home/tester/.cache\nexport GTK_IM_MODULE=ibus\nexport QT_IM_MODULE=ibus\nexport XMODIFIERS=@im=ibus\nexport LANG=C.UTF-8\nexport LC_ALL=C.UTF-8\nexport LD_LIBRARY_PATH=/usr/local/lib:/tmp/r19bin/lib\nexport ALLINONEIME_RIME_SHARED_DIR=/tmp/r19rime\n' "$DBUS_SESSION_BUS_ADDRESS" "$DBUS_SESSION_BUS_PID" > /tmp/round19b-session.env
chmod 600 /tmp/round19b-session.env
printf '' | gnome-keyring-daemon --unlock --components=secrets >/tmp/round19b-keyring.log 2>&1 || true
setsid openbox >/tmp/round19b-openbox.log 2>&1 &
setsid ibus-daemon --daemonize --xim --panel=/usr/libexec/ibus-ui-gtk3 >/tmp/round19b-ibus.log 2>&1
sleep 3
ibus list-engine 2>&1 | grep -i -A1 -B1 allinoneime || echo 'allinoneime NOT listed'
ibus engine allinoneime
echo "current engine: $(ibus engine)"
setsid mousepad >/tmp/round19b-mousepad.log 2>&1 &
sleep 2
xdotool search --name Mousepad windowactivate --sync windowmove 20 20 windowsize 900 700 2>/dev/null || true
xdotool getactivewindow getwindowname || true
