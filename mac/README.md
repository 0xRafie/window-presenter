<img src="docs/icon.png" width="128" alt="">

# Window Presenter for Mac

Shows **a single window** on a projector or HDMI screen. When you open Mission Control (four-finger swipe) to look
for something, the audience keeps seeing the last picture of that window instead of your other windows.

![The app while it shows one of four windows](docs/screenshot.png)

## Install

For a Mac with Apple silicon and macOS 14 or later.

1. Download [WindowPresenter-0.2.0-mac-arm64.dmg](https://github.com/0xRafie/window-presenter/releases/download/v0.2.0/WindowPresenter-0.2.0-mac-arm64.dmg),
   open it, and drag **WindowPresenter** onto **Applications**.
2. Open the app. macOS says it could not verify it, because it is not signed with a paid Apple developer account. Click
   **Done**, then go to System Settings → Privacy & Security and click **Open Anyway**.
3. Allow **Screen & System Audio Recording** when macOS asks, then open the app again. If macOS then asks whether the app
   may bypass the private window picker, click **Allow**.

### macOS will not let you open it?

macOS blocks every app from a browser that is not signed with a paid Apple developer account, whatever is in it. If
**Open Anyway** does not appear, install the app with Terminal instead. That download is not marked for the check, so
only do it if you trust this project:

```bash
curl -fsSL https://raw.githubusercontent.com/0xRafie/window-presenter/main/mac/install.sh | bash
```

It downloads the same file as above. You can read [the script](install.sh) first.

### Or build it yourself

This also works on an Intel Mac, though nobody has tried. It needs the Command Line Tools (`xcode-select --install`).

```bash
mac/build.sh
open mac/build/WindowPresenter.app
```

## How to use

**Choose a window and press Present now. The audience sees that window and nothing else.** The rest is optional.

![Connect HDMI, choose a window, press Present now](docs/three-steps.svg)

1. Connect HDMI. In System Settings → Displays, use it as an **extended display**, not a mirror.
2. Choose a window in the app and press **Present now**. While you are sharing, a click on another one switches at once.
3. Go on in your other apps. A small panel shows what the audience sees. **Stop** in that panel ends it.

**Rather point at the window itself?** Click **Pick on screen…**. It opens macOS's own picker, the same one as in Zoom and
Teams: point at a window and click **Share This Window**, or **Share Entire Screen** at the top. You can swipe to another
desktop first. `Esc` cancels, and the audience never sees the picker. (macOS 15.2 or later.)

**Panel in the way?** Drag it anywhere, or close it with **×**; sharing goes on. The checkbox **Small panel while
sharing** brings it back.

**No projector?** Do the same without HDMI: the app then uses a **practice projector** (**Try without a projector** in
the menu). It is only for trying things out. The Mac behaves as if a second screen is connected, so PowerPoint opens its Presenter View too.

**PowerPoint:** first share any window, then start the slide show. The slides go to the projector by
themselves, not the Presenter View with your notes. If you choose the Presenter View yourself, the app first asks whether
the audience may see your notes.

**Canva, Google Slides and other slides in a browser:** a browser stops drawing a window that you cannot see, so slides in a
full-screen window on another desktop stand still for the audience. Drag the window with the slides to the projector
screen first, then start the slide show there and keep the Presenter View on your laptop.

**From any app:** press `⌃⌥P` (Control-Option-P) and the window in front of you goes to the projector.

### The buttons

![The app window with every part named](docs/app.svg)

| Button | Key | What it does |
|---|---|---|
| Window or screen | `1`–`9` | Choose it. While you are sharing: switch to it |
| Present now | `Return` | Show the chosen one to the audience |
| Stop sharing | `Esc` | Close the projector view |
| Black | `B`, or `⌃⌥B` in any app | Black screen for a moment |
| Freeze | `F`, or `⌃⌥F` in any app | Hold the current picture |
| Flip | | Mirror left and right |

The bar at the top says whether you are sharing: green is live, blue is ready, orange needs your attention, grey is off. On your own
screen the shared window has a green frame, which the audience does not see.

### Screens and desktops

The **Screens** tab is for more than one window:

- **Whole screen** (`⌃⌥S`): everything on that monitor, also your notes, notifications and Mission Control. With an extra
  monitor, each one has its own card.
- **Desktop 1, 2, …** (`⌃⌥D` for the one you are on): only that desktop. When you go to another desktop, the audience
  keeps a still picture of the shared one. Notifications and Mission Control stay hidden.

### Without this app

macOS 15.2 and later can also show one window on a TV: connect it by HDMI or AirPlay and choose
[**Window or App**](https://support.apple.com/guide/mac-help/use-your-tv-as-a-display-mchlp1206/mac). If your projector
offers that choice and it is enough for you, you do not need this app.

## Limits

- While Mission Control is open, the audience sees a still picture. It moves again when you close it.
- While you switch desktops, the audience sees the shared desktop slide away for about half a second.
- The practice projector and the desktops use private parts of macOS, so a macOS update may break them.
- No cameras and no recording yet.

## Test

`mac/dev/test.sh` shows a test window on a practice projector and checks the audience's picture. It takes about three
minutes, opens Mission Control and switches desktops, so do not use the Mac meanwhile.
