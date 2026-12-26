Name:           window-presenter
Version:        0.1.2
Release:        1%{?dist}
Summary:        Show a single window on the projector
License:        MIT
URL:            https://github.com/0xRafie/window-presenter
Source0:        %{name}-%{version}.tar.gz
BuildArch:      noarch
BuildRequires:  python3-devel
BuildRequires:  desktop-file-utils
Requires:       python3-gobject
Requires:       gobject-introspection
Requires:       graphene
Requires:       gtk4
Requires:       libadwaita
Requires:       libportal
Requires:       libportal-gtk4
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

%install
install -d %{buildroot}%{python3_sitelib}/window_presenter
install -m 644 window_presenter/*.py %{buildroot}%{python3_sitelib}/window_presenter/
install -d %{buildroot}%{_bindir}
printf '#!/bin/sh\nexec /usr/bin/python3 -m window_presenter "$@"\n' > %{buildroot}%{_bindir}/window-presenter
chmod 755 %{buildroot}%{_bindir}/window-presenter
desktop-file-install --dir=%{buildroot}%{_datadir}/applications data/*.desktop

%files
%license LICENSE
%doc README.md
%{_bindir}/window-presenter
%{python3_sitelib}/window_presenter/
%{_datadir}/applications/*.desktop

%changelog
* Sat Dec 26 2026 0xRafie <0xRafie@users.noreply.github.com> - 0.1.2-1
- Fix swapped colours in fullscreen windows and wrong colours from webcams

* Sat Dec 26 2026 0xRafie <0xRafie@users.noreply.github.com> - 0.1.1-1
- Fix window capture on real graphics cards (DMABuf frames), by anindtz

* Sat Dec 26 2026 0xRafie <0xRafie@users.noreply.github.com> - 0.1.0-1
- First release
