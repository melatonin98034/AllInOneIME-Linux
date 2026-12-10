#!/bin/bash
# Round 7 desktop drive: the engine side of the settings window's new pages (the @sig snippet the
# window saved, @improve under the More page's new styles), then @note, @reminder and @agent's
# terminal. Run with session.env sourced, the stub on 127.0.0.1:18099, the desktop up via
# restart-desktop.sh (fake-bin on PATH, FAKE_LOG set).
set -u
DIR="$(cd "$(dirname "$0")" && pwd)"
export DISPLAY=:99
SHOT="$DIR/shots"
mkdir -p "$SHOT"

shot() { scrot "$SHOT/$1"; echo "shot $1"; }
type() { xdotool type --delay 120 "$1"; sleep 0.4; }
key() { xdotool key "$1"; sleep 0.4; }
word() { type "$1"; key space; }
clear_doc() { key ctrl+a; key Delete; sleep 0.3; }

# The engine restarts on the config the window and the CLI wrote.
pkill -f 'allinoneime-''ibus' 2>/dev/null; sleep 1
ibus engine allinoneime 2>/dev/null; sleep 0.5

gsettings set org.xfce.mousepad.preferences.file session-restore 'never' 2>/dev/null
pkill mousepad 2>/dev/null; sleep 0.5
setsid mousepad > "$DIR/mousepad-round7.log" 2>&1 &
sleep 2
xdotool search --name "mousepad|Text Editor|Untitled" windowactivate 2>/dev/null || xdotool mousemove 640 400 click 1
sleep 0.5

echo "=== flow A: @sig, the snippet the settings window saved ==="
type "@"; type "sig"; sleep 1
shot round7-01-sig-panel.png
key Return; sleep 1
shot round7-02-sig-inserted.png
key ctrl+a; key ctrl+c; sleep 0.5
echo "clipboard after @sig: $(xclip -o -selection clipboard 2>/dev/null)"

echo "=== flow B: @improve under the More page's styles (口语 on, also-translates on) ==="
clear_doc
type "@"; type "improve"; key Return
word jintian; word tianqi; word bucuo
shot round7-03-improve-input.png
key Return; sleep 4
shot round7-04-improve-results.png
key Return; sleep 1
key ctrl+a; key ctrl+c; sleep 0.5
echo "clipboard after @improve: $(xclip -o -selection clipboard 2>/dev/null)"
echo "--- the stub's last request ---"
tail -1 "$DIR/stub-openai.log"

echo "=== flow C: @note to the Linux Markdown folder ==="
clear_doc
type "@"; type "note"; key Return
word jintian; word tianqi; word bucuo
shot round7-05-note-input.png
key Return; sleep 2
shot round7-06-note-saved.png

echo "=== flow D: @reminder to the local store (notifications monitored) ==="
( dbus-monitor --session "interface='org.freedesktop.Notifications'" > "$DIR/notify-monitor.log" 2>&1 & echo $! > "$DIR/notify-monitor.pid" )
sleep 0.5
clear_doc
type "@"; type "reminder"; key Return
word mingtian; word xiawu; word san; word dian; word da; word dianhua
shot round7-07-reminder-input.png
key Return; sleep 2
shot round7-08-reminder-saved.png
kill "$(cat "$DIR/notify-monitor.pid")" 2>/dev/null

echo "=== flow E: @agent in a real terminal ==="
clear_doc
type "@"; type "agent"; key Return
word bang; word wo; word xie; word yi; word ge; word jiaoben
shot round7-09-agent-input.png
key Return; sleep 3
shot round7-10-agent-terminal.png
echo "--- fake agent's log ---"
cat "${FAKE_LOG:-$DIR/fake-log}/agent-terminal.log" 2>/dev/null || echo "(no agent-terminal.log)"
echo "--- fake agent process ---"
pgrep -af aioime-fake-agent || echo "(not running)"
echo "done"
