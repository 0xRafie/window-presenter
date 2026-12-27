#!/bin/bash
# Builds dist/*.rpm. Needs rpm-build and: dnf builddep window-presenter.spec
set -euo pipefail
cd "$(dirname "$0")/.."
version=$(sed -n 's/^Version: *//p' window-presenter.spec)
top=$(mktemp -d); trap 'rm -rf "$top"' EXIT
mkdir -p "$top/SOURCES" dist
tar czf "$top/SOURCES/window-presenter-$version.tar.gz" \
  --transform "s,^,window-presenter-$version/," Cargo.toml Cargo.lock src data extension LICENSE README.md
# Outside the temporary directory, so that the next build reuses the compiled dependencies.
export CARGO_TARGET_DIR="$PWD/target"
rpmbuild -bb --define "_topdir $top" window-presenter.spec
cp "$top"/RPMS/*/*.rpm dist/
ls -l dist
