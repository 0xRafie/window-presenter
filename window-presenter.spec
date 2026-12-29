# cargo already strips the binary
%global debug_package %{nil}

Name:           window-presenter
Version:        0.3.0
Release:        1%{?dist}
Summary:        Show a single window on the projector
License:        MIT
URL:            https://github.com/0xRafie/window-presenter
Source0:        %{name}-%{version}.tar.gz
BuildRequires:  cargo
BuildRequires:  gcc
BuildRequires:  desktop-file-utils
BuildRequires:  pkgconfig(gtk4)
BuildRequires:  pkgconfig(libadwaita-1)
BuildRequires:  pkgconfig(gstreamer-app-1.0)
BuildRequires:  pkgconfig(gstreamer-video-1.0)
Requires:       gstreamer1-plugin-gtk4
Requires:       gstreamer1-plugins-base
Requires:       gstreamer1-plugins-good
Requires:       pipewire-gstreamer

%description
Mirrors one window onto an HDMI screen or projector, like sharing a single
window in a video call. Everything else on the laptop stays private.

%prep
%autosetup

%build
cargo build --release --locked

%install
install -Dm 755 "${CARGO_TARGET_DIR:-target}/release/window-presenter" %{buildroot}%{_bindir}/window-presenter
desktop-file-install --dir=%{buildroot}%{_datadir}/applications data/*.desktop
install -Dm 644 data/icon.png %{buildroot}%{_datadir}/icons/hicolor/512x512/apps/io.github._0xRafie.WindowPresenter.png
install -Dm 644 -t %{buildroot}%{_datadir}/gnome-shell/extensions/window-presenter@0xrafie.github.io extension/*

%files
%license LICENSE
%doc README.md
%{_bindir}/window-presenter
%{_datadir}/applications/*.desktop
%{_datadir}/icons/hicolor/512x512/apps/*.png
%{_datadir}/gnome-shell/extensions/window-presenter@0xrafie.github.io/

%changelog
* Tue Dec 29 2026 0xRafie <0xRafie@users.noreply.github.com> - 0.3.0-1
- Smoother and lighter: windows that are not shown rest, and the app opens faster
- The projector never takes the keyboard, and its pointer hides after two seconds
- The picture returns to the same projector after a loose cable, not to another monitor
- Renaming a window during a presentation does not show it

* Sun Dec 27 2026 0xRafie <0xRafie@users.noreply.github.com> - 0.2.0-1
- Choose first, then Present now: nothing is shared by accident
- Keep the projector picture in place while the GNOME overview is open
- New window: clear sharing status, a red Stop button, whole screens, and an icon

* Sat Dec 26 2026 0xRafie <0xRafie@users.noreply.github.com> - 0.2.0~rc1-1
- Rewrite in Rust, with the same features

* Sat Dec 26 2026 0xRafie <0xRafie@users.noreply.github.com> - 0.1.2-1
- Fix swapped colours in fullscreen windows and wrong colours from webcams

* Sat Dec 26 2026 0xRafie <0xRafie@users.noreply.github.com> - 0.1.1-1
- Fix window capture on real graphics cards (DMABuf frames), by anindtz

* Sat Dec 26 2026 0xRafie <0xRafie@users.noreply.github.com> - 0.1.0-1
- First release
