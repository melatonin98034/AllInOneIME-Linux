#!/bin/bash
source /tmp/r19.sh
pkill -u tester -f 'allinoneime-ibus'; sleep 1
setsid env LD_LIBRARY_PATH=/usr/local/lib:/tmp/r19bin/lib /tmp/r19bin/allinoneime-ibus --ibus >/tmp/r19-engine.log 2>&1 &
sleep 3
ibus engine allinoneime; echo "engine=$(ibus engine)"
focus
xdotool key ctrl+a; xdotool key Delete; sleep 0.3
xdotool type --delay 60 "nihao"; sleep 0.8; xdotool key space; sleep 0.8
xdotool key ctrl+a; xdotool key ctrl+c; sleep 2.5
echo "clipboard=[$(clip)]"
xdotool key End; xdotool key ctrl+v; sleep 2; shot r19-07-debug-ctrlv
ls ~/.local/share/allinoneime/clipboard-history.json 2>&1; cat ~/.local/share/allinoneime/clipboard-history.json 2>/dev/null; echo
