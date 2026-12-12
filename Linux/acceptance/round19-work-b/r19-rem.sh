#!/bin/bash
source /tmp/r19.sh
focus
xdotool key Escape; sleep 0.3
xdotool key ctrl+a; xdotool key Delete; sleep 0.3
rm -f ~/.local/share/allinoneime/reminders.json
xdotool type --delay 80 "@reminder"; sleep 1; shot r19-20-rem-filter
xdotool key Return; sleep 1; shot r19-21-rem-chosen
for w in mingtian sandian tixing wo heshui; do xdotool type --delay 60 "$w"; sleep 0.7; xdotool key space; sleep 0.7; done
shot r19-22-rem-typed
xdotool key Return; sleep 1; shot r19-23-rem-check
echo "reminders after 1st Return:"; cat ~/.local/share/allinoneime/reminders.json 2>/dev/null; echo
xdotool key Return; sleep 2; shot r19-24-rem-added
echo "reminders after 2nd Return:"; cat ~/.local/share/allinoneime/reminders.json 2>/dev/null; echo
ls -la ~/.local/share/allinoneime/ ~/.config/systemd/user/ 2>/dev/null
