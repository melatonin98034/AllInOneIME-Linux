#!/bin/bash
source /tmp/round19b-session.env
shot(){ scrot -o "/tmp/$1.png" 2>/dev/null; echo "shot $1"; }
focus(){ for W in $(xdotool search --name Mousepad); do xdotool windowmove $W 20 20 windowsize $W 900 700 windowfocus $W 2>/dev/null; done; sleep 0.5; xdotool mousemove 200 200 click 1; sleep 0.3; }
clip(){ xclip -o -selection clipboard 2>/dev/null; echo; }
