#!/bin/bash
# Starts two demo windows and the app inside the session made by session.sh.
. /tmp/session.env
cd /src
mkdir -p ~/Videos
echo "Secret notes for the presenter" > /tmp/notes.txt
gnome-text-editor --standalone /tmp/notes.txt > /tmp/logs/editor.log 2>&1 &
gst-launch-1.0 -q videotestsrc is-live=true pattern=ball ! video/x-raw,width=640,height=360 ! gtk4paintablesink > /tmp/logs/ball.log 2>&1 &
sleep 3
# Meta-0 plays the laptop screen here; real laptops use eDP.
exec python3 -c '
import window_presenter.app as app
app.BUILT_IN += ("Meta-0",)
raise SystemExit(app.main())' > /tmp/logs/app.log 2>&1
