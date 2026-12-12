#!/bin/bash
set -u
DIR="$(cd "$(dirname "$0")" && pwd)"
export DISPLAY=:99
type() { xdotool type --delay 120 "$1"; sleep 0.4; }
key() { xdotool key "$1"; sleep 0.4; }
word() { type "$1"; key space; }
pkill -f 'allinoneime-''ibus' 2>/dev/null; sleep 1
ibus engine allinoneime 2>/dev/null; sleep 0.5
gsettings set org.xfce.mousepad.preferences.file session-restore 'never' 2>/dev/null
pkill mousepad 2>/dev/null; sleep 0.5
setsid mousepad > "$DIR/mousepad-round7c.log" 2>&1 &
sleep 2
xdotool search --name "mousepad|Text Editor|Untitled" windowactivate 2>/dev/null || xdotool mousemove 640 400 click 1
sleep 0.5
type "@"; type "improve"; key Return
word jintian; word tianqi; word bucuo
key Return; sleep 4
scrot "$DIR/shots/round7-16-improve-ab.png"
key Return; sleep 1
echo "--- the stub's last request (A/B control: 3 styles, translate off) ---"
tail -1 "$DIR/stub-openai.log"
