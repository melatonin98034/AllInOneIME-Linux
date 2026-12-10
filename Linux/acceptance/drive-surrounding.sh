#!/bin/bash
# Drives the surrounding-text acceptance (round 5, task 2) on the desktop start-desktop.sh brought up:
# a preset text in mousepad, a word of it selected, @improve over the selection (the round-4 stub
# provider answers), and the result taking the selection's place in the document — read back through the
# clipboard. Then the degradation probe: mousepad over the XIM bridge, whose client tells no
# surrounding text. Screenshots land in shots/surround-*.png. Run with session.env sourced.
set -u
DIR="$(cd "$(dirname "$0")" && pwd)"
export DISPLAY=:99
SHOT="$DIR/shots"
mkdir -p "$SHOT"
rm -f "$SHOT"/surround-*.png  # scrot does not overwrite: a stale shot would be read as this run's

shot() { scrot "$SHOT/$1"; echo "shot $1"; }
type() { xdotool type --delay 120 "$1"; sleep 0.4; }
key() { xdotool key "$1"; sleep 0.4; }

printf 'world peace and quiet in the fields' > /tmp/aioime-note.txt

# No session-restore dialog: mousepad asks after every unclean exit (and the drives kill it), so its
# preference is set to never restore. (Earlier drives clicked the dialog away; it stacks and races.)
gsettings set org.xfce.mousepad.preferences.file session-restore 'never' 2>/dev/null
pkill mousepad 2>/dev/null; sleep 0.5
setsid mousepad /tmp/aioime-note.txt > "$DIR/mousepad-surround.log" 2>&1 &
sleep 2
xdotool search --name "mousepad|Text Editor|aioime-note" windowactivate 2>/dev/null || xdotool mousemove 640 400 click 1
sleep 0.5

echo "=== select the first word ==="
key ctrl+Home
key ctrl+shift+Right
sleep 0.5
shot surround-01-selected.png

echo "=== @ over the selection ==="
type "@"
sleep 1
shot surround-02-magic-key.png
type "improve"
sleep 1
key Return
sleep 1
shot surround-03-improve-chosen.png
key Return
sleep 4
shot surround-04-improve-results.png
key Return
sleep 1
shot surround-05-replaced.png
key ctrl+a; key ctrl+c; sleep 0.5
echo "document after @improve over the selection: [$(xclip -o -selection clipboard 2>/dev/null)]"

echo "=== degradation: mousepad over the XIM bridge (no surrounding text) ==="
# The no-surrounding client is mousepad itself with GTK_IM_MODULE=xim (it reaches the engine through
# the daemon's XIM server, which tells no surrounding text); xedit never opens an XIM connection in
# this VM at all, so it probes nothing. Kill every mousepad first: a second launch would be handed to
# the running (IBus-module) process as a tab and silently keep the IBus path.
pkill mousepad 2>/dev/null; sleep 0.5
printf 'alpha beta gamma delta' > /tmp/aioime-xim-probe.txt
GTK_IM_MODULE=xim setsid mousepad /tmp/aioime-xim-probe.txt > "$DIR/mousepad-xim.log" 2>&1 &
sleep 2
xdotool search --name "aioime-xim-probe" windowactivate 2>/dev/null || true
sleep 0.5
key ctrl+Home
key ctrl+shift+Right
key ctrl+shift+Right
sleep 0.5
shot surround-06-xim-selected.png
type "@"
sleep 1
shot surround-07-xim-magic-key.png
key Escape
sleep 0.5
echo "engine after the XIM probe: $(ibus engine 2>/dev/null)"
pgrep -x allinoneime-ibu > /dev/null && echo "engine process: alive" || echo "engine process: GONE"
echo "done"
