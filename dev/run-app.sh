#!/bin/bash
# Starts two demo windows and the app (cargo build --release) inside the session made by session.sh.
. /tmp/session.env
cd /src
mkdir -p ~/Videos
echo "Secret notes for the presenter" > /tmp/notes.txt
gnome-text-editor --standalone /tmp/notes.txt > /tmp/logs/editor.log 2>&1 &
gst-launch-1.0 -q videotestsrc is-live=true pattern=ball ! video/x-raw,width=640,height=360 ! gtk4paintablesink > /tmp/logs/ball.log 2>&1 &
sleep 3
# Only real laptop screens are called eDP, so here the app takes Meta-0 (the "laptop") for a
# projector too. Choose Meta-1 in its screen list before you share something.
exec target/release/window-presenter > /tmp/logs/app.log 2>&1
