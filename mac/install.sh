#!/bin/bash
# Downloads the latest release and puts it in /Applications, or in the folder given as the argument.
# The app is not signed with a paid Apple developer account, so macOS blocks it when a browser downloads it. A download
# with curl is not marked for that check, so whoever runs this trusts the app instead of Apple having looked at it.
set -euo pipefail
folder=${1:-/Applications}
releases=https://github.com/0xRafie/window-presenter/releases
[ "$(sw_vers -productVersion | cut -d. -f1)" -ge 14 ] || { echo "Window Presenter needs macOS 14 or later."; exit 1; }
[ "$(sysctl -in hw.optional.arm64)" = 1 ] || { echo "This download is only for a Mac with Apple silicon (M1 or later). See 'build it yourself' in the README."; exit 1; }
! pgrep -xq WindowPresenter || { echo "Close Window Presenter first, then run this again."; exit 1; }
version=$(curl -fsSLI -o /dev/null -w '%{url_effective}' "$releases/latest")
version=${version##*/v}
work=$(mktemp -d)
trap 'hdiutil detach -quiet "$work/disk" 2> /dev/null || true; rm -rf "$work"' EXIT
curl -fL --progress-bar -o "$work/app.dmg" "$releases/download/v$version/WindowPresenter-$version-mac-arm64.dmg"
hdiutil attach -quiet -nobrowse -readonly -mountpoint "$work/disk" "$work/app.dmg"
codesign --verify --strict "$work/disk/WindowPresenter.app"
rm -rf "$folder/WindowPresenter.app"
ditto "$work/disk/WindowPresenter.app" "$folder/WindowPresenter.app"
echo "Window Presenter $version is in $folder. Open it, then allow Screen & System Audio Recording when macOS asks."
