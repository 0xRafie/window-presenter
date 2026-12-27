"""Clicks, types and takes screenshots in the headless GNOME (test helper).

usage: desktop.py STEP...   steps: click:X,Y  key:NAME  wait:SEC  shot:0:FILE  shot:1:FILE
"""
import sys
import time

import gi

gi.require_version("Gst", "1.0")
gi.require_version("GstApp", "1.0")
gi.require_version("Gdk", "4.0")
from gi.repository import Gdk, Gio, GLib, Gst, GstApp  # noqa: F401  (GstApp adds pull_sample)

RD, SC = "org.gnome.Mutter.RemoteDesktop", "org.gnome.Mutter.ScreenCast"


class Picture:
    def __init__(self, sample):
        size = sample.get_caps().get_structure(0)
        self.width, self.height = size.get_value("width"), size.get_value("height")
        self.data = sample.get_buffer().extract_dup(0, sample.get_buffer().get_size())

    def pixel(self, x, y):
        start = (int(y) * self.width + int(x)) * 4
        return tuple(self.data[start : start + 3])

    def region(self, left, top, right, bottom):
        """The raw bytes of a rectangle, to compare two pictures."""
        rows = (y * self.width * 4 for y in range(top, bottom))
        return b"".join(self.data[row + left * 4 : row + right * 4] for row in rows)


class Desktop:
    def __init__(self):
        Gst.init(None)
        self.bus = Gio.bus_get_sync(Gio.BusType.SESSION)
        self.context = GLib.MainContext.default()
        self.remote = self._call(
            RD, "/org/gnome/Mutter/RemoteDesktop", RD, "CreateSession"
        ).unpack()[0]
        session_id = self._call(
            RD, self.remote, "org.freedesktop.DBus.Properties", "Get",
            GLib.Variant("(ss)", (RD + ".Session", "SessionId")),
        ).unpack()[0]
        cast = self._call(
            SC, "/org/gnome/Mutter/ScreenCast", SC, "CreateSession",
            GLib.Variant(
                "(a{sv})", ({"remote-desktop-session-id": GLib.Variant("s", session_id)},)
            ),
        ).unpack()[0]
        self.streams, self.nodes = [], {}
        for connector in ("Meta-0", "Meta-1"):
            stream = self._call(
                SC, cast, SC + ".Session", "RecordMonitor",
                GLib.Variant("(sa{sv})", (connector, {"cursor-mode": GLib.Variant("u", 1)})),
            ).unpack()[0]
            self.streams.append(stream)
            self.bus.signal_subscribe(
                SC, SC + ".Stream", "PipeWireStreamAdded", stream, None, 0,
                lambda _b, _s, path, _i, _n, args: self.nodes.__setitem__(path, args.unpack()[0]),
            )
        self._call(RD, self.remote, RD + ".Session", "Start")
        self.wait(0.5)
        # The first events only create the virtual pointer and keyboard and are otherwise lost.
        self._send("NotifyPointerMotionAbsolute", "(sdd)", self.streams[0], 5.0, 500.0)
        self.key("Shift_L")
        self.wait(0.4)

    def _call(self, name, path, iface, method, args=None):
        return self.bus.call_sync(name, path, iface, method, args, None, 0, 10000, None)

    def _send(self, method, signature, *args):
        self._call(RD, self.remote, RD + ".Session", method, GLib.Variant(signature, args))

    def wait(self, seconds):
        end = time.time() + seconds
        while time.time() < end:
            self.context.iteration(False)
            time.sleep(0.01)

    def click(self, x, y, times=1):
        self._send("NotifyPointerMotionAbsolute", "(sdd)", self.streams[0], float(x), float(y))
        self.wait(0.15)
        for down in (True, False) * times:
            self._send("NotifyPointerButton", "(ib)", 272, down)
            self.wait(0.06)

    def key(self, name):
        for down in (True, False):
            self._send("NotifyKeyboardKeysym", "(ub)", Gdk.keyval_from_name(name), down)
            self.wait(0.04)

    def shot(self, screen, path=None):
        """What is on the laptop (0) or the projector (1) now, also saved as PNG if asked."""
        save = f"t. ! queue ! videoconvert ! pngenc ! filesink location={path}" if path else ""
        pipeline = Gst.parse_launch(
            f"pipewiresrc path={self.nodes[self.streams[screen]]} num-buffers=1 ! tee name=t "
            f"t. ! queue ! videoconvert ! video/x-raw,format=RGBx ! appsink name=out sync=false {save}"
        )
        pipeline.set_state(Gst.State.PLAYING)
        self.wait(0.2)
        sample = pipeline.get_by_name("out").try_pull_sample(5 * Gst.SECOND)
        pipeline.get_bus().timed_pop_filtered(
            5 * Gst.SECOND, Gst.MessageType.EOS | Gst.MessageType.ERROR
        )
        pipeline.set_state(Gst.State.NULL)
        if sample is None:
            raise RuntimeError(f"no picture from screen {screen}")
        return Picture(sample)

    def close(self):
        self._call(RD, self.remote, RD + ".Session", "Stop")


def main():
    desktop = Desktop()
    for step in sys.argv[1:]:
        kind, _, value = step.partition(":")
        if kind == "wait":
            desktop.wait(float(value))
        elif kind == "click":
            desktop.click(*value.split(","))
        elif kind == "key":
            desktop.key(value)
        elif kind == "shot":
            screen, _, path = value.partition(":")
            desktop.shot(int(screen), path)
            print(path)
        desktop.wait(0.1)
    desktop.close()


if __name__ == "__main__":
    main()
