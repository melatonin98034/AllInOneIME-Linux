#!/bin/bash
# Round 7, second drive: @reminder (its parsed row is a confirmation — Return shows it, Return again
# adds it) and @agent, on a clean field. Run with session.env sourced, FAKE_LOG set.
set -u
DIR="$(cd "$(dirname "$0")" && pwd)"
export DISPLAY=:99
SHOT="$DIR/shots"

shot() { scrot "$SHOT/$1"; echo "shot $1"; }
type() { xdotool type --delay 120 "$1"; sleep 0.4; }
key() { xdotool key "$1"; sleep 0.4; }
word() { type "$1"; key space; }

gsettings set org.xfce.mousepad.preferences.file session-restore 'never' 2>/dev/null
pkill mousepad 2>/dev/null; sleep 0.5
setsid mousepad > "$DIR/mousepad-round7b.log" 2>&1 &
sleep 2
xdotool search --name "mousepad|Text Editor|Untitled" windowactivate 2>/dev/null || xdotool mousemove 640 400 click 1
sleep 0.5

echo "=== flow D2: @reminder, confirmed with a second Return ==="
( dbus-monitor --session "interface='org.freedesktop.Notifications'" > "$DIR/notify-monitor.log" 2>&1 & echo $! > "$DIR/notify-monitor.pid" )
sleep 0.5
type "@"; type "reminder"; key Return
word mingtian; word xiawu; word san; word dian; word kai; word hui
shot round7-11-reminder-typed.png
key Return; sleep 1.5
shot round7-12-reminder-preview.png
key Return; sleep 2
shot round7-13-reminder-added.png
kill "$(cat "$DIR/notify-monitor.pid")" 2>/dev/null
echo "--- reminders.json ---"
cat /root/.local/share/allinoneime/reminders.json 2>/dev/null || echo "(missing)"
echo "--- notifications seen on the bus ---"
grep -c "member=Notify" "$DIR/notify-monitor.log" 2>/dev/null || echo 0

echo "=== flow E2: @agent in a real terminal ==="
key ctrl+a; key Delete; sleep 0.3
type "@"; type "agent"; key Return
word bang; word wo; word kan; word zhege; word wenjian
shot round7-14-agent-typed.png
key Return; sleep 3
shot round7-15-agent-terminal.png
echo "--- fake agent's log ---"
cat "${FAKE_LOG:-$DIR/fake-log}/agent-terminal.log" 2>/dev/null || echo "(no agent-terminal.log)"
echo "--- fake agent process ---"
pgrep -af aioime-fake-agent || echo "(not running)"
echo "done"
