#!/bin/bash
# Round 19 group A desktop harness: fresh user r19a, Xvfb :96 + Openbox +
# IBus + Mousepad, C locale (the fresh English/C-locale user of round 18).
# Usage: harness.sh start|stop|shot <name>|clip|type <text>|key <keys...>
set -u
WORK="$(cd "$(dirname "$0")" && pwd)"
ENVF=/home/r19a/.round19a-session.env
case "${1:-}" in
start)
  # Fresh home for the test user (the caller decides when: a fresh install
  # means no ~/.config/allinoneime at all).
  if [ "${FRESH_HOME:-0}" = 1 ]; then
    pkill -u r19a -f 'allinoneime|ibus-daemon|openbox|mousepad|gnome-keyring' 2>/dev/null || true
    sleep 1
    rm -rf /home/r19a/.config /home/r19a/.local /home/r19a/.cache
    install -d -o r19a -g r19a /home/r19a/.config /home/r19a/.local/share /home/r19a/.cache
  fi
  cat > /home/r19a/.round19a-start.sh <<'EOS'
#!/bin/bash
export HOME=/home/r19a USER=r19a LOGNAME=r19a DISPLAY=:96
export XDG_CONFIG_HOME=/home/r19a/.config XDG_DATA_HOME=/home/r19a/.local/share XDG_CACHE_HOME=/home/r19a/.cache
export GTK_IM_MODULE=ibus QT_IM_MODULE=ibus XMODIFIERS=@im=ibus
export LANG=C.UTF-8 LC_ALL=C.UTF-8
pkill -f 'allinoneime-ibus|ibus-daemon|openbox|mousepad|gnome-keyring-daemon' 2>/dev/null || true
sleep 1
if ! xdpyinfo -display :96 >/dev/null 2>&1; then
  setsid Xvfb :96 -screen 0 1440x900x24 -ac >/home/r19a/.round19a-xvfb.log 2>&1 &
  sleep 1
fi
eval "$(dbus-launch --sh-syntax)"
printf 'export DISPLAY=:96\nexport DBUS_SESSION_BUS_ADDRESS=%q\nexport HOME=/home/r19a\nexport USER=r19a\nexport LOGNAME=r19a\nexport XDG_CONFIG_HOME=/home/r19a/.config\nexport XDG_DATA_HOME=/home/r19a/.local/share\nexport XDG_CACHE_HOME=/home/r19a/.cache\nexport GTK_IM_MODULE=ibus\nexport QT_IM_MODULE=ibus\nexport XMODIFIERS=@im=ibus\nexport LANG=C.UTF-8\nexport LC_ALL=C.UTF-8\n' "$DBUS_SESSION_BUS_ADDRESS" > /home/r19a/.round19a-session.env
chmod 600 /home/r19a/.round19a-session.env
printf '' | gnome-keyring-daemon --unlock --components=secrets >/home/r19a/.round19a-keyring.log 2>&1 || true
setsid openbox >/home/r19a/.round19a-openbox.log 2>&1 &
setsid ibus-daemon --daemonize --xim --panel=/usr/libexec/ibus-ui-gtk3 >/home/r19a/.round19a-ibus.log 2>&1
sleep 3
ibus list-engine 2>&1 | grep -i -A1 -B1 allinoneime || echo 'allinoneime NOT listed'
ibus engine allinoneime
echo "current engine: $(ibus engine)"
setsid mousepad >/home/r19a/.round19a-mousepad.log 2>&1 &
sleep 2
wmctrl -lG
EOS
  chmod 755 /home/r19a/.round19a-start.sh
  runuser -u r19a -- /home/r19a/.round19a-start.sh
  ;;
stop)
  pkill -u r19a -f 'allinoneime|ibus-daemon|openbox|mousepad|gnome-keyring|Xvfb :96' 2>/dev/null || true
  echo stopped
  ;;
shot)
  runuser -u r19a -- bash -c "source $ENVF; import -window root /home/r19a/.round19a-shot.png"
  cp /home/r19a/.round19a-shot.png "$WORK/shots/$2.png"; echo "shot $2"
  ;;
clip)
  runuser -u r19a -- bash -c "source $ENVF; xdotool key ctrl+a ctrl+c; sleep .5; echo \"clipboard=\$(xclip -o -selection clipboard 2>/dev/null)\""
  ;;
focus)
  runuser -u r19a -- bash -c "source $ENVF; wmctrl -a Mousepad; sleep .5; xdotool mousemove 700 450 click 1; sleep .5; wmctrl -lG"
  ;;
type)
  runuser -u r19a -- bash -c "source $ENVF; xdotool type --delay 120 \"\$1\"" _ "$2"
  ;;
key)
  shift
  runuser -u r19a -- bash -c "source $ENVF; xdotool key \"\$@\"" _ "$@"
  ;;
run)
  shift
  runuser -u r19a -- bash -c "source $ENVF; \"\$@\"" _ "$@"
  ;;
esac
