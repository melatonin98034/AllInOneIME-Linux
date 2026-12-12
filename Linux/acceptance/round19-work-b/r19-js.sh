#!/bin/bash
source /tmp/r19.sh
focus
xdotool key Escape; sleep 0.3
xdotool key ctrl+a; xdotool key Delete; sleep 0.3
xdotool type --delay 80 "@js"; sleep 1; shot r19-40-js-filter
xdotool key Return; sleep 1; shot r19-41-js-chosen
xdotool type --delay 80 "6*7+1"; sleep 1; shot r19-42-js-typed
xdotool key Return; sleep 2; shot r19-43-js-result
xdotool key Return; sleep 1; shot r19-44-js-inserted
xdotool key ctrl+a; xdotool key ctrl+c; sleep 0.5; echo "field1=[$(clip)]"
xdotool key ctrl+a; xdotool key Delete; sleep 0.3
xdotool type --delay 80 "@js"; sleep 1; xdotool key Return; sleep 1
xdotool type --delay 60 "Math.max(6,7)"; sleep 1; xdotool key Return; sleep 2; shot r19-45-js2-result
xdotool key Return; sleep 1
xdotool key ctrl+a; xdotool key ctrl+c; sleep 0.5; echo "field2=[$(clip)]"
