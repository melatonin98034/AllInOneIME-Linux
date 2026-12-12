#!/bin/bash
# Drives the AI acceptance (round 4) on the desktop start-desktop.sh brought up: mousepad, the Magic Key,
# @improve over a sentence, then @question. Screenshots land in shots/ai-*.png; the text that reached
# mousepad is read back through the clipboard after each flow. Run with session.env sourced.
set -u
DIR="$(cd "$(dirname "$0")" && pwd)"
export DISPLAY=:99
SHOT="$DIR/shots"

shot() { scrot "$SHOT/$1"; echo "shot $1"; }
type() { xdotool type --delay 120 "$1"; sleep 0.4; }
key() { xdotool key "$1"; sleep 0.4; }
word() { type "$1"; key space; }   # one pinyin word, its first candidate into the line

# A fresh mousepad on the desktop.
pkill mousepad 2>/dev/null; sleep 0.5
setsid mousepad > "$DIR/mousepad-ai.log" 2>&1 &
sleep 2
xdotool search --name "mousepad|Text Editor|Untitled" windowactivate 2>/dev/null || xdotool mousemove 640 400 click 1
sleep 0.5

echo "=== flow A: @improve ==="
type "@"
sleep 1
shot ai-01-magic-key-list.png
type "improve"
sleep 1
shot ai-02-improve-filtered.png
key Return
sleep 0.5
word jintian; word tianqi; word bucuo; word women; word chuqu; word zouzou; word ba
shot ai-03-improve-input.png
key Return
sleep 4
shot ai-04-improve-results.png
key Return
sleep 1
shot ai-05-improve-committed.png
key ctrl+a; key ctrl+c; sleep 0.5
echo "clipboard after @improve: $(xclip -o -selection clipboard 2>/dev/null)"

echo "=== flow B: @question ==="
key ctrl+a; key Delete
type "@"
word jintian; word tianqi; word zenmeyang
shot ai-06-question-input.png
key Return
sleep 4
shot ai-07-question-answer.png
echo "done"
