# Window Presenter for Mac

Shows **a single window** on a projector or HDMI screen. When you open Mission Control (four-finger swipe) to look
for something, the audience keeps seeing the last picture of that window instead of your other windows.

## Build

Needs macOS 14 or later and the Command Line Tools (`xcode-select --install`).

```bash
mac/build.sh
open mac/build/WindowPresenter.app
```

macOS asks once for **Screen & System Audio Recording**. Allow it, then open the app again. After a new build it asks again.

## How to use

1. Connect HDMI. In System Settings → Displays, use it as an **extended display**, not a mirror.
2. Click a window. It appears on the projector right away. Click another one to switch.
3. Or stay in the app you are using and press `⌃⌥P`: the window in front of you goes to the projector.

With PowerPoint the slides are shown, never the Presenter View with your notes. A slide show that starts while the
projector view is open appears by itself.

**Show the whole Mac screen** (`⌃⌥S`) shows everything instead, also your notes, notifications and Mission Control.

A small panel on the Mac shows what the audience sees while you work in other apps.

| Button | Key | What it does |
|---|---|---|
| Window | `1`–`9` | Show that window |
| Present | `Esc` closes | Open or close the projector view |
| Black | `B`, or `⌃⌥B` in any app | Black screen for a moment |
| Freeze | `F`, or `⌃⌥F` in any app | Hold the current picture |
| Flip | | Mirror left and right |

**No projector?** Choose **Practice projector**. The Mac then behaves as if a second screen is connected, so PowerPoint
opens its Presenter View too, and the app shows what the audience would see.

## Limits

- While Mission Control is open, the audience sees a still picture. It moves again when you close it.
- The practice projector uses a private part of macOS, so a macOS update may break it.
- No cameras and no recording yet.

## Test

`mac/dev/test.sh` shows a test window on a practice projector and checks the audience's picture. It takes about a
minute and opens Mission Control, so do not use the Mac meanwhile.
