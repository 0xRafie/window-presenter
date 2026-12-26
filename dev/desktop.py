"""Clicks, types and takes screenshots in the headless GNOME (test helper).

usage: desktop.py STEP...   steps: click:X,Y  key:NAME  wait:SEC  shot:0:FILE  shot:1:FILE
"""
import sys
import time

import gi

gi.require_version("Gst", "1.0")
gi.require_version("Gdk", "4.0")
from gi.repository import Gdk, Gio, GLib, Gst

Gst.init(None)
bus = Gio.bus_get_sync(Gio.BusType.SESSION)
RD, SC = "org.gnome.Mutter.RemoteDesktop", "org.gnome.Mutter.ScreenCast"


def call(name, path, iface, method, args=None):
    return bus.call_sync(name, path, iface, method, args, None, 0, 10000, None)


remote = call(RD, "/org/gnome/Mutter/RemoteDesktop", RD, "CreateSession").unpack()[0]
session_id = call(
    RD, remote, "org.freedesktop.DBus.Properties", "Get",
    GLib.Variant("(ss)", (RD + ".Session", "SessionId")),
).unpack()[0]
cast = call(
    SC, "/org/gnome/Mutter/ScreenCast", SC, "CreateSession",
    GLib.Variant("(a{sv})", ({"remote-desktop-session-id": GLib.Variant("s", session_id)},)),
).unpack()[0]
streams, nodes = [], {}
for connector in ("Meta-0", "Meta-1"):
    stream = call(
        SC, cast, SC + ".Session", "RecordMonitor",
        GLib.Variant("(sa{sv})", (connector, {"cursor-mode": GLib.Variant("u", 1)})),
    ).unpack()[0]
    streams.append(stream)
    bus.signal_subscribe(
        SC, SC + ".Stream", "PipeWireStreamAdded", stream, None, 0,
        lambda _b, _s, path, _i, _n, args: nodes.__setitem__(path, args.unpack()[0]),
    )
call(RD, remote, RD + ".Session", "Start")
context = GLib.MainContext.default()


def wait(seconds):
    end = time.time() + seconds
    while time.time() < end:
        context.iteration(False)
        time.sleep(0.01)


def send(method, signature, *args):
    call(RD, remote, RD + ".Session", method, GLib.Variant(signature, args))


wait(0.5)
# The first events only create the virtual pointer and keyboard and are otherwise lost.
send("NotifyPointerMotionAbsolute", "(sdd)", streams[0], 5.0, 500.0)
for pressed in (True, False):
    send("NotifyKeyboardKeysym", "(ub)", Gdk.KEY_Shift_L, pressed)
wait(0.4)
for step in sys.argv[1:]:
    kind, _, value = step.partition(":")
    if kind == "wait":
        wait(float(value))
    elif kind == "click":
        x, y = map(float, value.split(","))
        send("NotifyPointerMotionAbsolute", "(sdd)", streams[0], x, y)
        wait(0.15)
        for down in (True, False):
            send("NotifyPointerButton", "(ib)", 272, down)
            wait(0.08)
    elif kind == "key":
        for down in (True, False):
            send("NotifyKeyboardKeysym", "(ub)", Gdk.keyval_from_name(value), down)
            wait(0.05)
    elif kind == "shot":
        index, _, path = value.partition(":")
        pipeline = Gst.parse_launch(
            f"pipewiresrc path={nodes[streams[int(index)]]} num-buffers=1 "
            f"! videoconvert ! pngenc ! filesink location={path}"
        )
        pipeline.set_state(Gst.State.PLAYING)
        wait(0.3)
        message = pipeline.get_bus().timed_pop_filtered(
            5 * Gst.SECOND, Gst.MessageType.EOS | Gst.MessageType.ERROR
        )
        print(path, message.type.first_value_nick if message else "timeout")
        pipeline.set_state(Gst.State.NULL)
    wait(0.1)
call(RD, remote, RD + ".Session", "Stop")
