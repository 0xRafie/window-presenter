"""Uses the app like a person would, in the headless GNOME, and checks both screens.

usage: gui-check.py COMMAND...   for example: gui-check.py window-presenter
Every check prints ok or FAIL. Screenshots of failures go to /tmp/gui-check/.
"""
import glob
import os
import signal
import subprocess
import sys
import time

from gi.repository import GLib

from desktop import Desktop

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = "/tmp/gui-check"
RED, BLUE, GREEN, YELLOW, MAGENTA = (
    (255, 0, 0), (0, 0, 255), (0, 128, 0), (255, 255, 0), (255, 0, 255)
)
BLACK = (0, 0, 0)

# Places on the laptop screen. The app opens in the middle of it at 900x640.
ADD, ADD_SCREEN, CANCEL, SHARE = (878, 372), (1020, 372), (678, 328), (1245, 329)
PRESENT, FLIP, SCREENS, CAMERA, RECORD = (1316, 311), (755, 563), (662, 607), (662, 695), (543, 767)
STATUS, TITLE = (1150, 330), (700, 258)  # empty spots in the status bar and the title bar
STOP = PRESENT  # one takes the place of the other
CARD = [(944, 482), (1212, 482)]
CARD_3 = (944, 683)
NAME = [(880, 571), (1148, 571)]
TRASH = [(1047, 571), (1315, 571), (1047, 772)]
LAPTOP = (848, 603)  # the first screen in the dialog
# Rows in the dialog, oldest window first; by the second time the app has two windows as well.
GREEN_ROW, RED_ROW = 0, 2
# Places on the projector (1280x720).
LEFT, RIGHT, EDGE = (300, 200), (980, 200), (10, 360)
COUNTER = (540, 320, 740, 400)


def near(colour, wanted, slack=40):
    return all(abs(a - b) <= slack for a, b in zip(colour, wanted))


class Check:
    def __init__(self, command):
        self.command, self.failed, self.helpers = command, [], []
        self.log = open(f"{OUT}/app.log", "wb")

    def expect(self, name, passed, detail=""):
        print("ok  " if passed else "FAIL", name, "" if passed else detail, flush=True)
        if not passed:
            self.failed.append(name)
            for screen in (0, 1):
                self.desktop.shot(screen, f"{OUT}/{len(self.failed)}-screen{screen}.png")

    def until(self, test, seconds=4):
        """Screens need a moment to follow, so retry until it holds or time is up."""
        end = time.time() + seconds
        while True:
            result = test()
            if result or time.time() > end:
                return result
            self.desktop.wait(0.2)

    def audience_sees(self, name, left, right=None):
        seen = []

        def test():
            picture = self.desktop.shot(1)
            seen[:] = [picture.pixel(*LEFT), picture.pixel(*RIGHT)]
            return near(seen[0], left) and near(seen[1], right or left)

        self.expect(name, self.until(test), f"left and right are {seen}")

    def status(self, name, wanted):
        """The colour of the status bar: green is sharing, blue is ready, orange needs attention, grey is off."""
        seen = []

        def test():
            red, green, blue = seen[:] = self.desktop.shot(0).pixel(*STATUS)
            now = ("ready" if blue > green + 10 else "sharing" if green > red + 10
                   else "attention" if red > blue + 10 else "off")
            return now == wanted

        self.expect(name, self.until(test), f"the bar is {seen}")

    def overview(self, is_open):
        subprocess.run(["gdbus", "call", "--session", "-d", "org.gnome.Shell", "-o", "/org/gnome/Shell",
                        "-m", "org.freedesktop.DBus.Properties.Set", "org.gnome.Shell", "OverviewActive",
                        f"<{str(is_open).lower()}>"], check=True, stdout=subprocess.DEVNULL)
        self.desktop.wait(1.5)

    def helper(self, *command, **options):
        process = subprocess.Popen(command, **options)
        self.helpers.append(process)
        return process

    def device(self, kind, name, picture_or_sound):
        self.helper("gst-launch-1.0", "-q", *picture_or_sound.split(), "!", "pipewiresink",
                    "mode=provide", "sync=false",
                    f"stream-properties=props,media.class={kind},node.description={name}")

    def colour_window(self, title, left, right):
        return self.helper(sys.executable, f"{HERE}/colour-window.py", title, left, right)

    def start_app(self):
        self.app = subprocess.Popen(self.command, stdout=self.log, stderr=self.log)
        self.desktop.wait(4)

    def pick(self, row):
        """Shares the window in this row of GNOME's own dialog (0 is the first window)."""
        self.desktop.click(*ADD)
        self.desktop.wait(1.5)
        self.desktop.click(960, 506 + 55 * row)
        self.desktop.wait(0.4)
        self.desktop.click(*SHARE)
        self.desktop.wait(1)

    def recording(self, name, path, seconds):
        info = subprocess.run(
            ["ffprobe", "-v", "error", "-show_entries",
             "stream=codec_name,width,height:format=duration", "-of", "csv=p=0", path],
            capture_output=True, text=True).stdout.split()
        sound = subprocess.run(
            ["ffmpeg", "-i", path, "-af", "volumedetect", "-vn", "-f", "null", "-"],
            capture_output=True, text=True).stderr
        loudest = [line.split(": ")[1] for line in sound.splitlines() if "max_volume" in line]
        colour = subprocess.run(
            ["ffmpeg", "-v", "error", "-sseof", "-0.5", "-i", path, "-frames:v", "1",
             "-vf", "crop=2:2:450:300", "-pix_fmt", "rgb24", "-f", "rawvideo", "-"],
            capture_output=True).stdout[:3]
        passed = (
            any(line.startswith("vp8,1920,1080") for line in info)
            and "opus" in "".join(info)
            and info[-1] != "N/A" and float(info[-1]) >= seconds
            and bool(loudest) and float(loudest[0].split()[0]) > -40
            and near(tuple(colour), RED)
        )
        self.expect(name, passed, f"{info} {loudest} {tuple(colour)}")

    def run(self):
        self.device("Video/Source", "TestCam",
                    "videotestsrc is-live=true pattern=solid-color foreground-color=0xffff00ff "
                    "! video/x-raw,format=YUY2,width=640,height=400,framerate=30/1")
        self.device("Audio/Source", "TestMic",
                    "audiotestsrc is-live=true volume=0.3 ! audio/x-raw,format=S16LE,rate=48000,channels=1")
        green = self.colour_window("Green", "#008000", "#ffff00")
        time.sleep(1.5)
        red = self.colour_window("Red", "#ff0000", "#0000ff")
        time.sleep(1.5)
        self.desktop = Desktop()
        desktop = self.desktop
        for _ in range(2):  # a desktop that has just started loses the first click
            desktop.click(960, 900)
            desktop.wait(1)
        wallpaper = desktop.shot(1).pixel(*LEFT)
        self.start_app()

        desktop.click(*SCREENS)  # the projector is the second screen in the list
        desktop.wait(0.5)
        for key in ("Home", "Down", "Return"):
            desktop.key(key)
        desktop.click(*ADD)
        desktop.wait(1.5)
        desktop.click(*CANCEL)
        desktop.wait(0.7)
        self.expect("cancelling the dialog changes nothing",
                    self.app.poll() is None and near(desktop.shot(1).pixel(*LEFT), wallpaper))
        self.status("the status bar says not sharing", "off")

        self.pick(GREEN_ROW)
        self.status("a picked window is only ready", "ready")
        self.expect("the audience does not see it yet", near(desktop.shot(1).pixel(*LEFT), wallpaper))
        desktop.key("Return")  # works right after the dialog
        self.audience_sees("a shared window fills the projector", GREEN, YELLOW)
        self.status("the status bar turns green", "sharing")
        self.expect("it keeps its shape, with black at the sides",
                    near(desktop.shot(1).pixel(*EDGE), BLACK, 5))
        self.pick(RED_ROW)
        self.audience_sees("adding a second window changes nothing for the audience", GREEN, YELLOW)
        desktop.click(*CARD[1])
        self.audience_sees("a click on it switches at once", RED, BLUE)
        desktop.key("1")
        self.audience_sees("key 1 shows the first window", GREEN, YELLOW)
        desktop.click(*CARD[1])
        self.audience_sees("a click shows the second window", RED, BLUE)

        self.overview(True)
        self.audience_sees("the overview does not disturb the projector", RED, BLUE)
        self.expect("not even at the sides", near(desktop.shot(1).pixel(*EDGE), BLACK, 5))
        self.overview(False)
        self.audience_sees("closing the overview changes nothing", RED, BLUE)

        desktop.key("b")
        self.audience_sees("Black hides everything", BLACK)
        self.status("the status bar warns about it", "attention")
        desktop.key("b")
        self.audience_sees("Black again brings it back", RED, BLUE)
        moving = lambda: desktop.shot(1).region(*COUNTER) != (
            desktop.wait(0.5), desktop.shot(1).region(*COUNTER))[1]
        self.expect("the picture is live", moving())
        for key, colours in (("1", (GREEN, YELLOW)), ("2", (RED, BLUE)), ("1", (GREEN, YELLOW)), ("2", (RED, BLUE))):
            desktop.key(key)
            self.audience_sees(f"key {key} wakes a window that rested", *colours)
            self.expect("and it is live", moving())
        desktop.key("f")
        desktop.wait(0.4)
        self.expect("Freeze holds the picture", not moving())
        self.status("the status bar warns about that too", "attention")
        desktop.key("f")
        desktop.wait(0.4)
        self.expect("Freeze again lets it run", moving())
        desktop.click(*FLIP)
        self.audience_sees("Flip swaps left and right", BLUE, RED)
        desktop.click(*FLIP)
        self.audience_sees("Flip again swaps back", RED, BLUE)

        desktop.click(*STOP, times=2)
        desktop.wait(1)
        self.audience_sees("Stop sharing, even with a double click, closes the projector view", wallpaper)
        self.status("and the window stays ready", "ready")
        desktop.key("b")
        desktop.click(*CARD[0])
        desktop.wait(0.5)
        self.expect("a click on a card only chooses it", near(desktop.shot(1).pixel(*LEFT), wallpaper))
        desktop.click(*PRESENT)
        self.audience_sees("Present now shows it, also after B while nothing was shared", GREEN, YELLOW)
        desktop.click(*CARD[1])
        self.audience_sees("and a click switches again", RED, BLUE)
        desktop.wait(0.5)
        desktop.key("Escape")
        self.audience_sees("Esc stops as well", wallpaper)
        desktop.click(*PRESENT)
        self.audience_sees("and Present now still works after Esc", RED, BLUE)
        desktop.click(*TITLE)
        desktop.key("Escape")
        self.audience_sees("Esc works in the control window too", wallpaper)
        desktop.key("Return")
        self.audience_sees("and Return presents", RED, BLUE)

        red.send_signal(signal.SIGUSR1)
        self.expect("a window that turns tall stays whole", self.until(
            lambda: near(desktop.shot(1).pixel(*LEFT), BLACK, 5)
            and near(desktop.shot(1).pixel(500, 100), RED)))
        red.send_signal(signal.SIGUSR1)
        self.audience_sees("and wide again", RED, BLUE)
        red.send_signal(signal.SIGUSR2)  # now it covers the control window too
        self.expect("a window that goes full screen fills the projector", self.until(
            lambda: not near(desktop.shot(1).pixel(*EDGE), BLACK, 5)))
        self.audience_sees("in the right colours", RED, BLUE)
        red.send_signal(signal.SIGUSR2)
        self.expect("and small again", self.until(
            lambda: near(desktop.shot(1).pixel(*EDGE), BLACK, 5)))
        self.audience_sees("in the right colours as well", RED, BLUE)
        desktop.click(*TITLE)  # brings the control window back to the front

        name = (NAME[1][0] - 60, NAME[1][1] - 12, NAME[1][0] + 100, NAME[1][1] + 12)
        before = desktop.shot(0).region(*name)
        desktop.click(*NAME[1], times=2)
        for key in ("b", "f", "1", "Return"):
            desktop.key(key)
        desktop.wait(0.5)
        self.expect("a window can be renamed", desktop.shot(0).region(*name) != before)
        self.audience_sees("typing a name triggers no shortcut", RED, BLUE)

        desktop.click(*NAME[0], times=2)
        desktop.wait(0.8)
        self.expect("renaming a private window does not show it", near(desktop.shot(1).pixel(*LEFT), RED))
        desktop.key("Escape")
        desktop.click(*NAME[0])
        self.audience_sees("but one click on its name does", GREEN, YELLOW)
        for key in ("2", "2"):
            desktop.key(key)
        self.audience_sees("pressing a key twice switches as well", RED, BLUE)
        self.expect("and that is live", moving())

        desktop.click(*ADD_SCREEN)
        desktop.wait(1.5)
        desktop.click(*LAPTOP)
        desktop.wait(0.4)
        desktop.click(*SHARE)
        desktop.wait(1)
        desktop.click(*CARD_3)
        whole = (TITLE[0] * 2 / 3, TITLE[1] * 2 / 3)  # the same spot on the smaller projector
        self.expect("a whole screen can be shown", self.until(
            lambda: near(desktop.shot(1).pixel(*whole), desktop.shot(0).pixel(*TITLE), 10)
            and near(desktop.shot(1).pixel(*LEFT), wallpaper)))
        desktop.click(*TRASH[2])
        self.audience_sees("and removed", BLACK)

        desktop.click(*CARD[0])
        self.audience_sees("back to the first window", GREEN, YELLOW)
        green.terminate()
        self.audience_sees("a closed window leaves a black screen", BLACK)
        self.status("the status bar asks for another one", "attention")
        text = desktop.shot(1)
        self.expect("that says sharing stopped",
                    any(max(text.pixel(x, y)) > 90 for x in range(560, 720) for y in range(345, 375)))
        desktop.click(*CARD[0])
        self.audience_sees("the other window is still there", RED, BLUE)

        desktop.click(*CAMERA)
        desktop.wait(1)
        desktop.click(*CARD[1])
        self.audience_sees("a camera can be shown", MAGENTA)
        desktop.click(*TRASH[1])
        self.audience_sees("the trash button stops it", BLACK)
        desktop.click(*CARD[0])
        self.audience_sees("and the window comes back", RED, BLUE)

        videos = GLib.get_user_special_dir(GLib.UserDirectory.DIRECTORY_VIDEOS) or os.path.expanduser("~")
        for old in glob.glob(f"{videos}/presentation_*.webm"):
            os.remove(old)
        files = lambda: sorted(glob.glob(f"{videos}/presentation_*.webm"))
        desktop.click(*RECORD)
        desktop.wait(3)
        desktop.click(*RECORD)
        desktop.wait(2)
        found = files()
        self.expect("recording saves one file", len(found) == 1, str(found))
        if found:
            self.recording("with picture and sound", found[0], 2)
        desktop.click(*RECORD)
        desktop.wait(3)
        self.app.terminate()
        try:
            code = self.app.wait(8)
        except subprocess.TimeoutExpired:
            code = "still running"
        self.expect("quitting while recording ends the app", code == 0, str(code))
        found = files()
        self.expect("and saves that file too", len(found) == 2, str(found))
        if len(found) == 2:
            self.recording("which plays as well", found[1], 2)
        self.audience_sees("the projector is free again", wallpaper)
        self.log.flush()
        messages = open(self.log.name).read()
        self.expect("the app printed no warnings",
                    not any(word in messages for word in ("CRITICAL", "WARNING", "Traceback", "panicked")),
                    messages[-1500:])


def main():
    os.makedirs(OUT, exist_ok=True)
    for old in glob.glob(f"{OUT}/*.png"):
        os.remove(old)
    check = Check(sys.argv[1:])
    try:
        check.run()
    finally:
        for process in [*check.helpers, getattr(check, "app", None)]:
            if process and process.poll() is None:
                process.kill()
    print(f"{len(check.failed)} failed")
    return bool(check.failed)


if __name__ == "__main__":
    sys.exit(main())
