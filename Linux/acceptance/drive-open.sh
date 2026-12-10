#!/bin/bash
# Drives the @open acceptance (round 6, task 3) on the desktop start-desktop.sh brought up: @open in
# mousepad, three queries — an app by its entry's name (mousepad), a file deep in the home folder by
# name (ACCEPTANCE.md), and the settings app, which is then opened with Return: the settings window
# launches (the .desktop entry, through gio launch). Screenshots land in shots/open-*.png. The first
# query also builds the file index, so it is given time. Run with session.env sourced.
set -u
DIR="$(cd "$(dirname "$0")" && pwd)"
export DISPLAY=:99
SHOT="$DIR/shots"
mkdir -p "$SHOT"
rm -f "$SHOT"/open-*.png

shot() { scrot "$SHOT/$1"; echo "shot $1"; }
type() { xdotool type --delay 120 "$1"; sleep 0.4; }
key() { xdotool key "$1"; sleep 0.4; }

pkill -f 'allinoneime-''settings' 2>/dev/null  # the settings window, if the settings drive left it
pkill -f 'allinoneime-''ibus' 2>/dev/null; sleep 1
ibus engine allinoneime 2>/dev/null; sleep 0.5
gsettings set org.xfce.mousepad.preferences.file session-restore 'never' 2>/dev/null
pkill mousepad 2>/dev/null; sleep 0.5
setsid mousepad > "$DIR/mousepad-open.log" 2>&1 &
sleep 2
xdotool search --name "mousepad|Text Editor|Untitled" windowactivate 2>/dev/null || xdotool mousemove 640 400 click 1
sleep 0.5

open_query() {  # @open, then the query text
    type "@"; sleep 1
    type "open"; sleep 1
    key Return; sleep 0.5
    type "$1"
}

echo "=== @open mousepad (an app, by its entry's name) ==="
open_query "mousepad"
sleep 6  # the first query builds the file index in the engine
shot open-01-app.png
key Escape; sleep 0.5; key Escape; sleep 0.5

echo "=== @open acceptance (a file, by name) ==="
open_query "acceptance"
sleep 3
shot open-02-file.png
key Escape; sleep 0.5; key Escape; sleep 0.5

echo "=== @open settings, and open it ==="
open_query "settings"
sleep 3
shot open-03-settings-rows.png
key Return
sleep 3
shot open-04-settings-launched.png
echo "settings window: $(xdotool search --name 'AllInOneIME Settings' | wc -l)"
echo "done"
