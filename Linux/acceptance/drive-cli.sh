#!/bin/bash
# Drives the CLI-session acceptance (round 5, task 1) on the desktop start-desktop.sh brought up (with
# acceptance/fake-bin first on PATH and FAKE_LOG set): @question with the question backend set to each
# CLI in turn — the fake `claude` (stream-json), the fake `codex` (app-server), the fake `kiro-cli`
# (ACP) — each answering in mousepad's panel, its protocol traffic in fake-log/<program>.jsonl. The
# backend is restored to the provider at the end. Screenshots land in shots/cli-*.png.
# Run with session.env sourced.
set -u
DIR="$(cd "$(dirname "$0")" && pwd)"
export DISPLAY=:99
SHOT="$DIR/shots"
mkdir -p "$SHOT"
rm -f "$SHOT"/cli-*.png  # scrot does not overwrite: a stale shot would be read as this run's
CONFIG=../.build/debug/allinoneime-config

shot() { scrot "$SHOT/$1"; echo "shot $1"; }
type() { xdotool type --delay 120 "$1"; sleep 0.4; }
key() { xdotool key "$1"; sleep 0.4; }
word() { type "$1"; key space; }   # one pinyin word, its first candidate into the line

# No session-restore dialog: mousepad asks after every unclean exit (and the drives kill it), so its
# preference is set to never restore. (Earlier drives clicked the dialog away; it stacks and races.)
gsettings set org.xfce.mousepad.preferences.file session-restore 'never' 2>/dev/null
pkill mousepad 2>/dev/null
for i in 1 2 3 4 5 6 7 8 9 10; do pgrep -x mousepad > /dev/null || break; sleep 0.5; done
# A named empty file, not a bare launch: a lingering mousepad would take a bare launch over as a tab
# in its own (possibly dirty) document, and the drive's keys would land in the wrong text.
: > /tmp/aioime-cli.txt
setsid mousepad /tmp/aioime-cli.txt > "$DIR/mousepad-cli.log" 2>&1 &
sleep 2
xdotool search --name "aioime-cli" windowactivate 2>/dev/null || xdotool mousemove 640 400 click 1
sleep 0.5

ask() {  # a fresh @question on an empty document: the round-4 flow
    key ctrl+a; key Delete
    type "@"
    for w in $1; do word "$w"; done
    key Return
    sleep "$2"
}

echo "=== backend: claude (fake, stream-json) ==="
$CONFIG backend claude
ask "jintian tianqi zenmeyang" 8
shot cli-01-claude-answer.png
echo "--- follow-up in the same conversation ---"
word jintian; word leng; word bu; word leng
key Return
sleep 6
shot cli-02-claude-followup.png
key Escape

echo "=== backend: codex (fake, app-server) ==="
$CONFIG backend codex
ask "jintian tianqi zenmeyang" 10
shot cli-03-codex-answer.png
key Escape

echo "=== backend: kiro (fake, ACP) ==="
$CONFIG backend kiro
ask "jintian tianqi zenmeyang" 10
shot cli-04-kiro-answer.png
key Escape

echo "=== restore: the provider ==="
$CONFIG backend provider
$CONFIG show
echo "done"
