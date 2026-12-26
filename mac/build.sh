#!/bin/bash
# Builds mac/build/WindowPresenter.app. Needs only the Command Line Tools (xcode-select --install).
set -euo pipefail
cd "$(dirname "$0")"
app=build/WindowPresenter.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Info.plist "$app/Contents/"
cp AppIcon.icns "$app/Contents/Resources/"
swiftc -O -target "$(uname -m)-apple-macos14.0" -import-objc-header PrivateAPI.h ./*.swift -o "$app/Contents/MacOS/WindowPresenter"
codesign --force --sign - "$app"
echo "mac/$app"
