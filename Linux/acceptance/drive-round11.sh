#!/bin/bash
# Round 11 (clean-state .deb install acceptance): the packaged engine only — nihao first (after the
# cold background deployment of the rime user folder), then clipboard readback. Run with
# session.env sourced, the desktop up via start-desktop.sh.
set -u
DIR="$(cd "$(dirname "$0")" && pwd)"
export DISPLAY=:99
SHOT="$DIR/shots"
mkdir -p "$SHOT"

pkill mousepad 2>/dev/null; sleep 0.5
setsid mousepad > "$DIR/mousepad-round11.log" 2>&1 &
sleep 2
xdotool search --name "mousepad|Text Editor|Untitled" windowactivate 2>/dev/null || xdotool mousemove 640 400 click 1
sleep 0.5

echo "--- waiting for the cold rime deployment (background, ~65 s in round 9) ---"
sleep 75

xdotool type --delay 120 "nihao"; sleep 1
scrot "$SHOT/round11-01-nihao-candidates.png"; echo "shot round11-01"
xdotool key space; sleep 1
scrot "$SHOT/round11-02-nihao-committed.png"; echo "shot round11-02"
xdotool key ctrl+a; xdotool key ctrl+c; sleep 0.5
echo "clipboard after nihao+space: $(xclip -o -selection clipboard 2>/dev/null)"
echo "engine process: $(pgrep -a -f 'allinoneime-ibus --ibus' | head -1)"
