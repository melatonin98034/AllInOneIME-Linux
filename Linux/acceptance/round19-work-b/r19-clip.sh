#!/bin/bash
source /tmp/r19.sh
focus
xdotool key Escape; sleep 0.3
xdotool key ctrl+a; xdotool key Delete; sleep 0.3
xdotool type --delay 60 "nihao"; sleep 0.8; xdotool key space; sleep 0.8
xdotool key ctrl+a; xdotool key ctrl+c; sleep 2.5
echo "clipboard=[$(clip)]"
cat ~/.local/share/allinoneime/clipboard-history.json; echo
xdotool key End; xdotool key ctrl+v; sleep 2; shot r19-30-clip-panel
xdotool key Down; sleep 0.5; shot r19-31-clip-down
xdotool key Return; sleep 1; shot r19-32-clip-pasted
xdotool key ctrl+a; xdotool key ctrl+c; sleep 0.5; echo "field clipboard=[$(clip)]"
