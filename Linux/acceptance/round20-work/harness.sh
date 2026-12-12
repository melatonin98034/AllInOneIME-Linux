#!/bin/bash
# Round 20 harness: user ${R20USER:-r20}, Xvfb :95 + Openbox + IBus + Mousepad.
# Usage: harness.sh start|stop|shot <name>|clip|focus|type <text> [delay]|key <keys...>|run <cmd...>
set -u
WORK="$(cd "$(dirname "$0")" && pwd)"
U="${R20USER:-r20}"
ENVF=/home/$U/.round20-session.env
case "${1:-}" in
start)
  if ! id "$U" >/dev/null 2>&1; then useradd -m -s /bin/bash "$U"; fi
  if [ "${FRESH_HOME:-0}" = 1 ]; then
    pkill -u "$U" -f 'allinoneime|ibus-daemon|openbox|mousepad|gnome-keyring' 2>/dev/null || true
    sleep 1
    rm -rf /home/$U/.config /home/$U/.local /home/$U/.cache /home/$U/Documents
    install -d -o "$U" -g "$U" /home/$U/.config /home/$U/.local/share /home/$U/.cache /home/$U/Documents
  fi
  cat > /home/$U/.round20-start.sh <<EOS
#!/bin/bash
export HOME=/home/$U USER=$U LOGNAME=$U DISPLAY=:95
export XDG_CONFIG_HOME=/home/$U/.config XDG_DATA_HOME=/home/$U/.local/share XDG_CACHE_HOME=/home/$U/.cache
export GTK_IM_MODULE=ibus QT_IM_MODULE=ibus XMODIFIERS=@im=ibus
export LANG=C.UTF-8 LC_ALL=C.UTF-8
pkill -f 'allinoneime-ibus|ibus-daemon|openbox|mousepad|gnome-keyring-daemon|allinoneime-settings|allinoneime-firstrun' 2>/dev/null || true
sleep 1
if ! xdpyinfo -display :95 >/dev/null 2>&1; then
  setsid Xvfb :95 -screen 0 1440x900x24 -ac >/home/$U/.round20-xvfb.log 2>&1 &
  sleep 1
fi
eval "\$(dbus-launch --sh-syntax)"
printf 'export DISPLAY=:95\nexport DBUS_SESSION_BUS_ADDRESS=%q\nexport DBUS_SESSION_BUS_PID=%s\nexport HOME=/home/$U\nexport USER=$U\nexport LOGNAME=$U\nexport XDG_CONFIG_HOME=/home/$U/.config\nexport XDG_DATA_HOME=/home/$U/.local/share\nexport XDG_CACHE_HOME=/home/$U/.cache\nexport GTK_IM_MODULE=ibus\nexport QT_IM_MODULE=ibus\nexport XMODIFIERS=@im=ibus\nexport LANG=C.UTF-8\nexport LC_ALL=C.UTF-8\n' "\$DBUS_SESSION_BUS_ADDRESS" "\$DBUS_SESSION_BUS_PID" > /home/$U/.round20-session.env
chmod 600 /home/$U/.round20-session.env
if [ "\${NO_KEYRING_UNLOCK:-0}" != 1 ]; then
  printf '' | gnome-keyring-daemon --unlock --components=secrets >/home/$U/.round20-keyring.log 2>&1 || true
fi
setsid openbox >/home/$U/.round20-openbox.log 2>&1 &
setsid ibus-daemon --daemonize --xim --panel=/usr/libexec/ibus-ui-gtk3 >/home/$U/.round20-ibus.log 2>&1
sleep 3
ibus list-engine 2>&1 | grep -i -A1 -B1 allinoneime || echo 'allinoneime NOT listed'
ibus engine allinoneime
echo "current engine: \$(ibus engine)"
if [ "\${NO_MOUSEPAD:-0}" != 1 ]; then
  setsid mousepad >/home/$U/.round20-mousepad.log 2>&1 &
  sleep 2
  xdotool search --name Mousepad windowactivate --sync windowmove 720 40 windowsize 700 800 2>/dev/null || true
fi
wmctrl -lG
EOS
  chmod 755 /home/$U/.round20-start.sh
  chown "$U:$U" /home/$U/.round20-start.sh
  runuser -u "$U" -- env NO_KEYRING_UNLOCK="${NO_KEYRING_UNLOCK:-0}" NO_MOUSEPAD="${NO_MOUSEPAD:-0}" /home/$U/.round20-start.sh
  ;;
stop)
  pkill -u "$U" -f 'allinoneime|ibus-daemon|openbox|mousepad|gnome-keyring' 2>/dev/null || true
  echo stopped
  ;;
shot)
  runuser -u "$U" -- bash -c "source $ENVF; import -window root /home/$U/.round20-shot.png"
  cp /home/$U/.round20-shot.png "$WORK/shots/$2.png"; echo "shot $2"
  ;;
clip)
  runuser -u "$U" -- bash -c "source $ENVF; wmctrl -a Mousepad; sleep .4; xdotool mousemove 1000 400 click 1; sleep .3; xdotool key ctrl+a ctrl+c; sleep .5; echo \"clipboard=\$(xclip -o -selection clipboard 2>/dev/null)\""
  ;;
clipraw)
  runuser -u "$U" -- bash -c "source $ENVF; echo \"clipboard=\$(xclip -o -selection clipboard 2>/dev/null)\""
  ;;
focus)
  runuser -u "$U" -- bash -c "source $ENVF; wmctrl -a Mousepad; sleep .4; xdotool mousemove 1000 400 click 1; sleep .4; wmctrl -lG; xdotool getactivewindow getwindowname"
  ;;
clear)
  runuser -u "$U" -- bash -c "source $ENVF; wmctrl -a Mousepad; sleep .4; xdotool mousemove 1000 400 click 1; sleep .3; xdotool key ctrl+a Delete; sleep .3"
  ;;
type)
  runuser -u "$U" -- bash -c "source $ENVF; xdotool type --delay ${3:-120} \"\$1\"" _ "$2"
  ;;
key)
  shift
  runuser -u "$U" -- bash -c "source $ENVF; xdotool key \"\$@\"" _ "$@"
  ;;
run)
  shift
  runuser -u "$U" -- bash -c "source $ENVF; \"\$@\"" _ "$@"
  ;;
esac
