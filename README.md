<img src="data/icon.png" width="128" alt="">

# Window Presenter

Show **a single window** on a projector or HDMI screen on Linux, like sharing one window in Teams or Zoom.
Your other windows, notes and notifications stay on the laptop.

![Window Presenter while it shares one of two windows](docs/screenshot.png)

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
2. Click **Add window…**, pick a window, then click **Share**. The audience does not see it yet.
3. Press **Present now**. The window appears on the projector.
4. Add any other window you may want to show. While you are sharing, a click on a card switches to it at once.
5. Click the red **Stop sharing** when you are done. The cards stay, so **Present now** starts again.

The bar at the top says whether you are sharing: green is live, blue is ready, orange needs your attention, grey is off.
Below it you see exactly what the audience sees.

Other windows on the laptop may cover the one you are showing. You can also open the overview (Super key or
three-finger swipe) to look for something: on GNOME the projector keeps showing only your window.

**No projector?** Choose **Try without a projector** in the list of screens. The audience view then opens in a window.

**Slide shows:** start the slide show first, then add the window with the slides, not the one with your notes.

| Button | Key | What it does |
|---|---|---|
| Card | `1`–`9` | Choose it. While you are sharing: switch to it |
| Present now | `Return` | Show the chosen card to the audience |
| Stop sharing | `Esc` | Close the projector view |
| Black | `B` | Black screen for a moment |
| Freeze | `F` | Hold the current picture |
| Flip | | Mirror left and right |
| Add screen… | | Show a whole screen, also your notes and notifications on it |
| Cameras | | Show a USB camera |
| Recording (●) | | Save what the audience sees, plus a microphone, to your Videos folder (`.webm`) |

## Limits

- Tested on Fedora 44 with GNOME and two virtual screens. Not tested on KDE yet.
- Wayland does not let apps list windows. You pick them one at a time in the desktop's own dialog, and they are
  named "Window 1" and so on (double-click a name to change it).
- Do not minimize the window you are showing, because its picture may stop updating.
- On GNOME the mouse pointer only moves on the projector when the window itself changes too, so pointing at a still
  slide does not show. Use the laser pointer of the slide show instead.
- If you move a window to a larger screen, add it again. GNOME keeps the size of the screen it was on, and cuts off
  the rest.

## Development

```bash
docker build -t window-presenter-test -f dev/Containerfile dev
docker run --rm -v "$PWD":/src -w /src window-presenter-test xvfb-run -a cargo test
dev/start-gui-test.sh   # virtual GNOME with two screens; dev/gui-check.py then clicks through the whole app
```

Pushing a `v*` tag makes GitHub Actions publish a release with the `.rpm`.
