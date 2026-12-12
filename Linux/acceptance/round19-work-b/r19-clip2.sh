#!/bin/bash
source /tmp/r19.sh
focus
xdotool key Escape; sleep 0.3
rm -f ~/.local/share/allinoneime/clipboard-history.json
xdotool key ctrl+a; xdotool key Delete; sleep 0.3
xdotool type --delay 60 "nihao"; sleep 0.8; xdotool key space; sleep 0.8
xdotool key ctrl+a; xdotool key ctrl+c; sleep 2
echo "history1:"; cat ~/.local/share/allinoneime/clipboard-history.json; echo
xdotool key End; xdotool type --delay 60 "shijie"; sleep 0.8; xdotool key space; sleep 0.8
xdotool key ctrl+a; xdotool key ctrl+c; sleep 2
echo "history2:"; cat ~/.local/share/allinoneime/clipboard-history.json; echo
xdotool key End; xdotool key ctrl+v; sleep 2; shot r19-33-clip-panel
xdotool key Down; sleep 0.5; shot r19-34-clip-older
xdotool key Return; sleep 1; shot r19-35-clip-inserted
xdotool key ctrl+a; xdotool key ctrl+c; sleep 0.5; echo "field=[$(clip)]"
