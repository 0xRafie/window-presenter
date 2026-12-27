"""A plain window for the GUI check: two colours side by side and a running counter.

usage: colour-window.py TITLE LEFT RIGHT   (CSS colours). SIGUSR1 switches wide <-> tall,
SIGUSR2 full screen on and off.
"""
import signal
import sys

import gi

gi.require_version("Gdk", "4.0")
gi.require_version("Gtk", "4.0")
from gi.repository import Gdk, GLib, GLibUnix, Gtk

TITLE, LEFT, RIGHT = sys.argv[1:]
CSS = f"""
.left {{ background: {LEFT}; }} .right {{ background: {RIGHT}; }}
label {{ background: black; color: white; font: bold 40px monospace; }}
"""


def activate(app):
    css = Gtk.CssProvider()
    css.load_from_string(CSS)
    Gtk.StyleContext.add_provider_for_display(Gdk.Display.get_default(), css, 600)
    halves = Gtk.Box(homogeneous=True)
    for side in ("left", "right"):
        halves.append(Gtk.Box(css_classes=[side], hexpand=True, vexpand=True))
    counter = Gtk.Label(label="0000", halign=Gtk.Align.CENTER, valign=Gtk.Align.CENTER)
    overlay = Gtk.Overlay(child=halves)
    overlay.add_overlay(counter)
    window = Gtk.ApplicationWindow(
        application=app, title=TITLE, decorated=False, child=overlay,
        default_width=640, default_height=400,
    )

    def tick():
        counter.set_label(f"{(int(counter.get_label()) + 1) % 10000:04}")
        return True

    def turn():
        width, height = window.get_default_size()
        window.set_default_size(height, width)
        return True

    def fill():
        window.unfullscreen() if window.is_fullscreen() else window.fullscreen()
        return True

    GLib.timeout_add(100, tick)
    GLibUnix.signal_add(GLib.PRIORITY_DEFAULT, signal.SIGUSR1, turn)
    GLibUnix.signal_add(GLib.PRIORITY_DEFAULT, signal.SIGUSR2, fill)
    window.present()


app = Gtk.Application(application_id=f"io.github.test.{TITLE}")
app.connect("activate", activate)
app.run([])
