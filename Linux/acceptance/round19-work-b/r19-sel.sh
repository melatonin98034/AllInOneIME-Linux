#!/bin/bash
source /tmp/r19.sh
focus
xdotool key ctrl+a; xdotool key Delete; sleep 0.3
xdotool type --delay 60 "jintian"; sleep 0.8; xdotool key space; sleep 0.8
xdotool type --delay 60 "tianqi"; sleep 0.8; xdotool key space; sleep 0.8
xdotool type --delay 60 "bucuo"; sleep 0.8; xdotool key space; sleep 0.8
shot r19-10-field
xdotool key ctrl+a; sleep 0.5; shot r19-11-selected
xdotool type --delay 80 "@improve"; sleep 1; shot r19-12-filter
xdotool key Return; sleep 1; shot r19-13-chosen
xdotool key Return; sleep 2; shot r19-14-sent
echo "clipboard=[$(clip)]"
