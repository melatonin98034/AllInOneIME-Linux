#!/bin/bash
# Round 8 drive, second pass: flows G/G2/T/T2 only (flow V passed in drive-round8.sh). The first
# pass failed these because the fresh desktop session's keyring held no provider key — the key has
# since been put back (`key-for openai set` against this session's bus, an obviously fake key).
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
clip() { xclip -o -selection clipboard 2>/dev/null; }

restart_engine() {
    pkill -f 'allinoneime-''ibus' 2>/dev/null; sleep 1
    ibus engine allinoneime 2>/dev/null; sleep 0.5
}
fresh_mousepad() {
    gsettings set org.xfce.mousepad.preferences.file session-restore 'never' 2>/dev/null
    pkill mousepad 2>/dev/null; sleep 0.5
    setsid mousepad > "$DIR/mousepad-round8b.log" 2>&1 &
    sleep 2
    xdotool search --name "mousepad|Text Editor|Untitled" windowactivate 2>/dev/null || xdotool mousemove 640 400 click 1
    sleep 0.5
}

restart_engine
fresh_mousepad

echo "=== flow G: autocomplete's grey suggestion ==="
word jintian; word tianqi; word bucuo
sleep 5
shot round8-03-ghost-shown.png
key Tab; sleep 1
shot round8-04-ghost-accepted.png
key ctrl+a; key ctrl+c; sleep 0.5
echo "document after Tab: $(clip)"
tail -2 "$DIR/stub-openai-round8.log"

echo "=== flow G2: typing on dismisses the suggestion ==="
clear_doc
word jintian; word tianqi; word bucuo
sleep 5
shot round8-05-ghost-again.png
type "w"
sleep 1
shot round8-06-ghost-dismissed.png
key Escape; sleep 0.5
clear_doc

echo "=== flow T: type-out on (3 chars/s, no varies, no mistakes) ==="
sudo /usr/libexec/allinoneime-config type-out on >/dev/null
sudo /usr/libexec/allinoneime-config type-out-rate 3 >/dev/null
sudo /usr/libexec/allinoneime-config type-out-varies off >/dev/null
sudo /usr/libexec/allinoneime-config type-out-mistakes off >/dev/null
restart_engine
fresh_mousepad
type "@"; type "improve"; key Return
word jintian; word tianqi; word bucuo
key Return; sleep 4
shot round8-07-typeout-results.png
key Return; sleep 2.5
shot round8-08-typeout-mid.png
sleep 7
key ctrl+a; key ctrl+c; sleep 0.5
echo "document after type-out finished: $(clip)"

echo "=== flow T2: type-out off lands at once ==="
sudo /usr/libexec/allinoneime-config type-out off >/dev/null
restart_engine
fresh_mousepad
type "@"; type "improve"; key Return
word jintian; word tianqi; word bucuo
key Return; sleep 4
key Return; sleep 1
shot round8-09-no-typeout.png
key ctrl+a; key ctrl+c; sleep 0.5
echo "document with type-out off: $(clip)"
