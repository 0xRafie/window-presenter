# Window Presenter

Show **a single window** on a projector or HDMI screen on Linux, like sharing one window in Teams or Zoom.
Your other windows, notes and notifications stay on the laptop.

![Window Presenter with two shared windows](docs/screenshot.png)

Inspired by [Presenter Mode](https://github.com/benjones/presenterMode) for macOS by Ben Jones.
Written from scratch for Linux with GTK4 and PipeWire.

## Install (Fedora 44)

```bash
sudo dnf install https://github.com/0xRafie/window-presenter/releases/download/v0.2.0/window-presenter-0.2.0-1.fc44.$(uname -m).rpm
```

Log out and back in once, so that GNOME finds the part that protects the projector from the overview. Then open
**Window Presenter** from the app menu. To remove it: `sudo dnf remove window-presenter`.

## How to use

1. Connect HDMI. In Settings → Displays, choose **Join** (GNOME) or **Extend** (KDE), not Mirror.
2. Click **Add Window…**, pick a window, then click **Share**. It appears on the projector right away.
3. Repeat for any other window you may want to show. After that, click a preview to switch.

Other windows on the laptop may cover the one you are showing. You can also open the overview (Super key or
three-finger swipe) to look for something: on GNOME the projector keeps showing only your window.

| Button | Key | What it does |
|---|---|---|
| Window preview | `1`–`9` | Show that window |
| Present | `Esc` closes | Open or close the projector view |
| Black | `B` | Black screen for a moment |
| Freeze | `F` | Hold the current picture |
| Flip | | Mirror left and right |
| Record (●) | | Save what the audience sees, plus a microphone, to your Videos folder (`.webm`) |

USB cameras are listed on the left and can be shown too.

## Limits

- Tested on Fedora 44 with GNOME and two virtual screens. Not tested on KDE yet.
- Wayland does not let apps list windows. You pick them one at a time in the desktop's own dialog, and they are
  named "Window 1" and so on (double-click a name to change it).
- Do not minimize the window you are showing, because its picture may stop updating.

## Development

```bash
docker build -t window-presenter-test -f dev/Containerfile dev
docker run --rm -v "$PWD":/src -w /src window-presenter-test xvfb-run -a cargo test
dev/start-gui-test.sh   # virtual GNOME with two screens; dev/gui-check.py then clicks through the whole app
```

Pushing a `v*` tag makes GitHub Actions publish a release with the `.rpm`.
