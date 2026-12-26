#!/bin/bash
# Builds dist/*.rpm. Needs rpm-build, python3-devel and desktop-file-utils.
set -euo pipefail
cd "$(dirname "$0")/.."
version=$(sed -n 's/^Version: *//p' window-presenter.spec)
top=$(mktemp -d); trap 'rm -rf "$top"' EXIT
mkdir -p "$top/SOURCES" dist
tar czf "$top/SOURCES/window-presenter-$version.tar.gz" --exclude=__pycache__ \
  --transform "s,^,window-presenter-$version/," window_presenter data LICENSE README.md
rpmbuild -bb --define "_topdir $top" window-presenter.spec
cp "$top"/RPMS/noarch/*.rpm dist/
ls -l dist
