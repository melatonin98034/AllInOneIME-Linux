#!/bin/bash
# Drives the settings acceptance (round 6, task 1) on the desktop start-desktop.sh brought up. The
# settings window has already been used (by hand, with screenshots settings-04…09) to: save an API key
# for the openai provider, set its model to stub-2, and set the Magic Key to "~" — each written through
# allinoneime-config (the core's Config.change / APIKeys), as `dump` showed after each save. This drive
# proves the engine picks those values up after a restart: "~" (not "@") opens the command list, and
# the @improve request that follows carries model stub-2 and the keyring's key (the stub logs both).
# Run with session.env sourced.
set -u
DIR="$(cd "$(dirname "$0")" && pwd)"
export DISPLAY=:99
SHOT="$DIR/shots"
mkdir -p "$SHOT"
rm -f "$SHOT"/settings2-*.png

shot() { scrot "$SHOT/$1"; echo "shot $1"; }
type() { xdotool type --delay 120 "$1"; sleep 0.4; }
key() { xdotool key "$1"; sleep 0.4; }
word() { type "$1"; key space; }

# The engine restarts: a fresh process reads the config the window wrote.
pkill -f 'allinoneime-''ibus' 2>/dev/null; sleep 1
ibus engine allinoneime 2>/dev/null; sleep 0.5

gsettings set org.xfce.mousepad.preferences.file session-restore 'never' 2>/dev/null
pkill mousepad 2>/dev/null; sleep 0.5
setsid mousepad > "$DIR/mousepad-settings.log" 2>&1 &
sleep 2
xdotool search --name "mousepad|Text Editor|Untitled" windowactivate 2>/dev/null || xdotool mousemove 640 400 click 1
sleep 0.5

echo "=== the new Magic Key: ~ opens the list ==="
type "~"
sleep 1
shot settings2-01-tilde-list.png
key Escape; sleep 0.5

echo "=== @improve under the new key, answered by the stub as stub-2 ==="
type "~"
sleep 1
type "improve"
sleep 1
key Return
sleep 0.5
word jintian; word tianqi; word bucuo
shot settings2-02-improve-input.png
key Return
sleep 4
shot settings2-03-improve-results.png
key Return
sleep 1
shot settings2-04-improve-committed.png
key ctrl+a; key ctrl+c; sleep 0.5
echo "clipboard after @improve: $(xclip -o -selection clipboard 2>/dev/null)"
echo "--- the stub's last request ---"
tail -1 "$DIR/stub-openai.log"
echo "done"
