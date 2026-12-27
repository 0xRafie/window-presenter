#!/bin/bash
# Packs mac/build/WindowPresenter.app into the disk image given as the argument. Run mac/build.sh first.
set -euo pipefail
stage=$(mktemp -d); trap 'rm -rf "$stage"' EXIT
ditto "$(dirname "$0")/build/WindowPresenter.app" "$stage/WindowPresenter.app"
ln -s /Applications "$stage/Applications"
hdiutil create -quiet -ov -format UDZO -volname "Window Presenter" -srcfolder "$stage" "$1"
