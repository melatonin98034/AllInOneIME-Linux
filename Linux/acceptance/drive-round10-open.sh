#!/bin/bash
# Drives the round-10 @open acceptance: an app found by its Chinese name's pinyin spelling and by its
# initials, and a file found by what it contains. Fixtures: ~/.local/share/applications'
# round10-settings.desktop (Name=Round10 Settings, Name[zh_CN]=设置） and ~/round10-notes.txt, whose
# text holds "zebraunicorn" and whose name doesn't. Run with session.env sourced.
set -u
DIR="$(cd "$(dirname "$0")" && pwd)"
export DISPLAY=:99
SHOT="$DIR/shots"
mkdir -p "$SHOT"
rm -f "$SHOT"/round10-open-*.png

shot() { scrot "$SHOT/$1"; echo "shot $1"; }
type() { xdotool type --delay 120 "$1"; sleep 0.4; }
key() { xdotool key "$1"; sleep 0.4; }

pkill -f 'allinoneime-''settings' 2>/dev/null
pkill -f 'allinoneime-''ibus' 2>/dev/null; sleep 1
ibus engine allinoneime 2>/dev/null; sleep 0.5
gsettings set org.xfce.mousepad.preferences.file session-restore 'never' 2>/dev/null
pkill mousepad 2>/dev/null; sleep 0.5
setsid mousepad > "$DIR/mousepad-round10-open.log" 2>&1 &
sleep 2
xdotool search --name "mousepad|Text Editor|Untitled" windowactivate 2>/dev/null || xdotool mousemove 640 400 click 1
sleep 0.5

open_query() {  # @open, then the query text
    type "@"; sleep 1
    type "open"; sleep 1
    key Return; sleep 0.5
    type "$1"
}

echo "=== @open shezhi (the app 设置， by its pinyin) ==="
open_query "shezhi"
sleep 10  # the first query builds the file and content indexes in the engine
shot round10-open-01-shezhi.png
key Escape; sleep 0.5; key Escape; sleep 0.5

echo "=== @open sz (the same app, by its initials) ==="
open_query "sz"
sleep 4
shot round10-open-02-sz.png
key Escape; sleep 0.5; key Escape; sleep 0.5

echo "=== @open zebraunicorn (a file, by what it contains) ==="
open_query "zebraunicorn"
sleep 4
shot round10-open-03-content.png
key Escape; sleep 0.5; key Escape; sleep 0.5
echo "done"
