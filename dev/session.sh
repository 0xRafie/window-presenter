#!/bin/bash
# Starts a headless GNOME with a "laptop" (Meta-0) and a "projector" (Meta-1).
# Run inside the test container as user tester; logs go to /tmp/logs.
export XDG_RUNTIME_DIR=/tmp/runtime XDG_CURRENT_DESKTOP=GNOME XDG_SESSION_TYPE=wayland
export LIBGL_ALWAYS_SOFTWARE=1 NO_AT_BRIDGE=1 WAYLAND_DISPLAY=wayland-0
mkdir -p -m 700 "$XDG_RUNTIME_DIR"; mkdir -p /tmp/logs
exec dbus-run-session -- bash -c '
  echo "export DBUS_SESSION_BUS_ADDRESS=$DBUS_SESSION_BUS_ADDRESS" > /tmp/session.env
  env | grep -E "^(XDG_|LIBGL|WAYLAND|NO_AT)" | sed "s/^/export /" >> /tmp/session.env
  dbus-update-activation-environment --all
  gsettings set org.gnome.desktop.interface enable-animations false
  pipewire > /tmp/logs/pipewire.log 2>&1 &
  sleep 1
  wireplumber > /tmp/logs/wireplumber.log 2>&1 &
  pipewire-pulse > /tmp/logs/pulse.log 2>&1 &
  sleep 1
  exec gnome-shell --headless --wayland-display wayland-0 \
    --virtual-monitor 1920x1080 --virtual-monitor 1280x720 > /tmp/logs/shell.log 2>&1
'
