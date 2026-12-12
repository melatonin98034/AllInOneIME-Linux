#!/bin/bash
# Round 8 desktop drive: voice input (file-fed sample through whisper.cpp), autocomplete's grey
# suggestion, and type-out on and off. Run with session.env sourced, the round-8 stub on
# 127.0.0.1:18099, the desktop up via start-desktop.sh with AIOIME_VOICE_FILE exported (the daemon
# passes it to the engine), and the config's voiceInputOn and autocomplete on.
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
    setsid mousepad > "$DIR/mousepad-round8.log" 2>&1 &
    sleep 2
    xdotool search --name "mousepad|Text Editor|Untitled" windowactivate 2>/dev/null || xdotool mousemove 640 400 click 1
    sleep 0.5
}

restart_engine
fresh_mousepad

echo "=== flow V: voice input, the file-fed sample (hold right Ctrl) ==="
xdotool keydown Control_R
sleep 2
shot round8-01-voice-listening.png
xdotool keyup Control_R
echo "released; waiting for whisper (small model, ~12 s for this clip on this VM)"
sleep 20
shot round8-02-voice-text-in.png
key ctrl+a; key ctrl+c; sleep 0.5
echo "document after voice: $(clip)"

echo "=== flow G: autocomplete's grey suggestion ==="
clear_doc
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
