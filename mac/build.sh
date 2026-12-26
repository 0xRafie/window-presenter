#!/bin/bash
# Builds mac/build/WindowPresenter.app. Needs only the Command Line Tools (xcode-select --install).
set -euo pipefail
cd "$(dirname "$0")"
app=build/WindowPresenter.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
cp Info.plist "$app/Contents/"
swiftc -O -target "$(uname -m)-apple-macos14.0" -import-objc-header VirtualDisplay.h ./*.swift -o "$app/Contents/MacOS/WindowPresenter"
codesign --force --sign - "$app"
echo "mac/$app"
