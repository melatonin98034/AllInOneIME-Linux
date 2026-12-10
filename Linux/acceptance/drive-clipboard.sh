#!/bin/bash
# Drives the clipboard-history acceptance (round 6, task 2) on the desktop start-desktop.sh brought
# up: three texts are put in a mousepad document one at a time and copied (Ctrl+A, Ctrl+C) — the
# engine's recorder polls the clipboard and keeps them — then, in a cleared document, Ctrl+V opens
# the history panel (the core's panel, the IBus table), ↓↓ chooses the oldest of the three, and
# Return puts it in; the document is read back through the clipboard. Run with session.env sourced.
set -u
DIR="$(cd "$(dirname "$0")" && pwd)"
export DISPLAY=:99
SHOT="$DIR/shots"
mkdir -p "$SHOT"
rm -f "$SHOT"/clip-*.png

shot() { scrot "$SHOT/$1"; echo "shot $1"; }
type() { xdotool type --delay 120 "$1"; sleep 0.4; }
key() { xdotool key "$1"; sleep 0.4; }
word() { type "$1"; key space; }

# A fresh engine (it hosts the recorder) and a fresh mousepad.
pkill -f 'allinoneime-''ibus' 2>/dev/null; sleep 1
ibus engine allinoneime 2>/dev/null; sleep 0.5
gsettings set org.xfce.mousepad.preferences.file session-restore 'never' 2>/dev/null
pkill mousepad 2>/dev/null; sleep 0.5
setsid mousepad > "$DIR/mousepad-clip.log" 2>&1 &
sleep 2
xdotool search --name "mousepad|Text Editor|Untitled" windowactivate 2>/dev/null || xdotool mousemove 640 400 click 1
sleep 0.5

copy_word() {  # compose a word, copy it, clear the document for the next
    word "$1"
    key ctrl+a; key ctrl+c; sleep 0.3
    key Delete; sleep 0.3
}

echo "=== three copies: 今天, 天气, 不错 ==="
copy_word jintian
copy_word tianqi
copy_word bucuo
sleep 2  # the recorder polls every 0.6s; give the last copy time to land
echo "the store now:"
python3 -c "import json; print([i['text'] for i in json.load(open('/root/.local/share/allinoneime/clipboard-history.json'))])"

echo "=== Ctrl+V: the history panel ==="
key ctrl+v
sleep 1.5
shot clip-01-panel.png
key Down; key Down
sleep 0.5
shot clip-02-oldest-chosen.png
key Return
sleep 1
shot clip-03-inserted.png
key ctrl+a; key ctrl+c; sleep 0.5
echo "document after choosing the oldest copy: [$(xclip -o -selection clipboard 2>/dev/null)]"
echo "done"
