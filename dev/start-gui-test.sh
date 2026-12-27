#!/bin/bash
# (Re)starts the headless desktop with the app open, in a container named wp-gui.
# Then drive it, for example:
#   docker exec -u tester wp-gui bash -c '. /tmp/session.env; python3 dev/desktop.py shot:0:/src/tmp/a.png'
set -e
cd "$(dirname "$0")/.."
mkdir -p tmp && chmod 777 tmp
docker rm -f wp-gui > /dev/null 2>&1 || true
docker run -d --pull never --name wp-gui --shm-size 512m -v "$PWD":/src -w /src \
  -e PYTHONDONTWRITEBYTECODE=1 -e CARGO_HOME=/src/target/cargo-home window-presenter-test sleep infinity > /dev/null
docker exec wp-gui cargo build --release
docker exec wp-gui bash -c 'mkdir -p /run/dbus && dbus-daemon --system --fork'
docker exec -d wp-gui python3 -m dbusmock --system --template logind
sleep 1
docker exec -d -u tester wp-gui dev/session.sh
for _ in $(seq 30); do
  docker exec wp-gui grep -q "GNOME Shell started" /tmp/logs/shell.log 2> /dev/null && break
  sleep 0.5
done
docker exec -d -u tester wp-gui dev/run-app.sh
sleep 7
