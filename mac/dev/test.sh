#!/bin/bash
# Checks the built app on a practice projector; `dev/test.sh picker` checks only picking on the screen. Pictures of both screens go to mac/build/pictures.
set -euo pipefail
cd "$(dirname "$0")/.."
rm -rf build/pictures
mkdir -p build/pictures
swiftc dev/test.swift -o build/test
build/test "$PWD/build/WindowPresenter.app/Contents/MacOS/WindowPresenter" "$PWD/build/pictures" "$@"
