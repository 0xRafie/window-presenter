"""The control window on the presenter's own screen."""

import datetime
import os
import signal
import sys

import gi

gi.require_version("Adw", "1")
gi.require_version("Gdk", "4.0")
gi.require_version("Gst", "1.0")
gi.require_version("Gtk", "4.0")
gi.require_version("XdpGtk4", "1.0")
from gi.repository import Adw, Gdk, Gio, GLib, Gst, Gtk, XdpGtk4

from .capture import Source, WindowPicker, list_devices
from .mirror import MirrorView, MirrorWindow
from .recorder import Recorder

APP_ID = "io.github._0xRafie.WindowPresenter"
BUILT_IN = ("eDP", "LVDS", "DSI")
CSS = """
.source { padding: 8px; border-radius: 12px; border: 3px solid transparent; }
.source.live { border-color: @accent_color; }
.source picture { background: black; border-radius: 6px; }
"""


def is_external(monitor):
    return not (monitor.get_connector() or "").startswith(BUILT_IN)


def short(name):
    return name if len(name) <= 24 else name[:23] + "…"


class Card(Gtk.FlowBoxChild):
    """One shared window: live preview, editable name, remove button."""

    def __init__(self, source, on_remove):
        super().__init__(tooltip_text="Click to show this to the audience")
        self.source = source
        picture = Gtk.Picture(
            paintable=source.paintable, width_request=240, height_request=135, can_shrink=True
        )
        name = Gtk.EditableLabel(hexpand=True, tooltip_text="Double-click to rename")
        source.bind_property("name", name, "text", 1 | 2)  # both ways, synced now
        remove = Gtk.Button(
            icon_name="user-trash-symbolic", has_frame=False, tooltip_text="Stop sharing"
        )
        remove.connect("clicked", lambda *_: on_remove(source))
        row = Gtk.Box()
        row.append(name)
        row.append(remove)
        self.box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=4, css_classes=["source"])
        self.box.append(picture)
        self.box.append(row)
        self.set_child(self.box)

    def set_live(self, live):
        (self.box.add_css_class if live else self.box.remove_css_class)("live")


class ControlWindow(Adw.ApplicationWindow):
    def __init__(self, app):
        super().__init__(
            application=app, title="Window Presenter", default_width=900, default_height=600
        )
        self.picker = WindowPicker()
        self.view = MirrorView()
        self.mirror = None
        self.recorder = None
        self.closing = False
        self.inhibit_cookie = 0
        self.cards = []

        add = Gtk.Button(label="Add Window…", css_classes=["suggested-action"])
        add.connect("clicked", self._choose_window)
        header = Adw.HeaderBar()
        header.pack_start(add)

        self.flow = Gtk.FlowBox(
            selection_mode=Gtk.SelectionMode.NONE,
            valign=Gtk.Align.START,
            min_children_per_line=2,
            max_children_per_line=4,
            margin_top=12,
            margin_bottom=12,
            margin_start=12,
            margin_end=12,
        )
        self.flow.connect("child-activated", lambda _f, card: self.present_source(card.source))
        empty = Adw.StatusPage(
            icon_name="video-display-symbolic",
            title="Nothing shared yet",
            description="Add each window you may want to show, then click one to switch. "
            "Everything else on this laptop stays private.",
        )
        self.stack = Gtk.Stack(hexpand=True)
        self.stack.add_named(empty, "empty")
        self.stack.add_named(
            Gtk.ScrolledWindow(child=self.flow, hscrollbar_policy=Gtk.PolicyType.NEVER), "sources"
        )

        body = Gtk.Box()
        body.append(self._device_list())
        body.append(Gtk.Separator())
        body.append(self.stack)
        self.toasts = Adw.ToastOverlay(child=body, vexpand=True)

        view = Adw.ToolbarView(content=self.toasts)
        view.add_top_bar(header)
        view.add_bottom_bar(self._controls())
        self.set_content(view)

        self._add_shortcuts(self)
        self.monitors = Gdk.Display.get_default().get_monitors()
        self.monitors.connect("items-changed", lambda *_: self._refresh_screens())
        self._refresh_screens()
        self._refresh_state()
        self.connect("close-request", self._on_close)

    # --- layout -----------------------------------------------------------

    def _device_list(self):
        self.devices = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=6)
        refresh = Gtk.Button(
            icon_name="view-refresh-symbolic", has_frame=False, tooltip_text="Look for cameras again"
        )
        refresh.connect("clicked", lambda *_: self._refresh_devices())
        title = Gtk.Box()
        title.append(Gtk.Label(label="Cameras", css_classes=["heading"], xalign=0, hexpand=True))
        title.append(refresh)
        side = Gtk.Box(
            orientation=Gtk.Orientation.VERTICAL,
            spacing=6,
            width_request=190,
            hexpand=False,  # the title's hexpand would widen the whole panel
            margin_top=12,
            margin_start=12,
            margin_end=12,
        )
        side.append(title)
        side.append(self.devices)
        self.microphones = []
        self.mic_choice = Gtk.DropDown(tooltip_text="Microphone for the recording")
        self._refresh_devices()
        return side

    def _controls(self):
        self.screen_choice = Gtk.DropDown(tooltip_text="Screen the audience sees")
        self.screen_handler = self.screen_choice.connect(
            "notify::selected", lambda *_: self._place_mirror()
        )
        self.present_button = Gtk.ToggleButton(label="Present")
        self.present_button.connect("toggled", self._on_present)
        self.blank = Gtk.ToggleButton(label="Black", tooltip_text="Hide everything (B)")
        self.blank.connect("toggled", lambda b: self.view.set_blank(b.get_active()))
        self.freeze = Gtk.ToggleButton(label="Freeze", tooltip_text="Hold this picture (F)")
        self.freeze.connect("toggled", lambda b: self.view.set_frozen(b.get_active()))
        self.flip = Gtk.ToggleButton(label="Flip", tooltip_text="Mirror left and right")
        self.flip.connect("toggled", lambda b: self.view.set_flip(b.get_active()))
        self.record = Gtk.ToggleButton(icon_name="media-record-symbolic")
        self.record.connect("toggled", self._on_record)
        self.level = Gtk.LevelBar(width_request=70, valign=Gtk.Align.CENTER)

        bar = Gtk.ActionBar()
        left = (self.screen_choice, self.present_button, self.blank, self.freeze, self.flip)
        for widget in left:
            bar.pack_start(widget)
        for widget in (self.record, self.mic_choice, self.level):
            bar.pack_end(widget)
        return bar

    def _add_shortcuts(self, window):
        """Same keys in both windows, since either one may have the focus."""
        controller = Gtk.ShortcutController(scope=Gtk.ShortcutScope.GLOBAL)

        def add(keys, action):
            controller.add_shortcut(
                Gtk.Shortcut.new(
                    Gtk.ShortcutTrigger.parse_string(keys),
                    Gtk.CallbackAction.new(lambda *_: action() or True),
                )
            )

        def when_not_typing(action):
            def run():
                if not isinstance(window.get_focus(), Gtk.Text):
                    action()

            return run

        add("b", when_not_typing(lambda: self.blank.set_active(not self.blank.get_active())))
        add("f", when_not_typing(lambda: self.freeze.activate()))
        for number in range(1, 10):
            add(str(number), when_not_typing(lambda n=number: self._present_number(n)))
        if window is not self:  # a quick way out if it covers the wrong screen
            add("Escape", lambda: self.present_button.set_active(False))
        window.add_controller(controller)

    def _refresh_devices(self):
        while child := self.devices.get_first_child():
            self.devices.remove(child)
        cameras = list_devices("Video/Source")
        for device in cameras:
            button = Gtk.Button(label=device.get_display_name())
            button.get_child().set_ellipsize(3)
            button.connect("clicked", lambda _b, d=device: self._add_camera(d))
            self.devices.append(button)
        if not cameras:
            self.devices.append(Gtk.Label(label="None found", css_classes=["dim-label"], xalign=0))
        self.microphones = list_devices("Audio/Source")
        names = [short(m.get_display_name()) for m in self.microphones] + ["No microphone"]
        self.mic_choice.set_model(Gtk.StringList.new(names))

    def _refresh_screens(self):
        chosen = self._screen()
        self.screens = list(self.monitors)
        names = [
            short(f"{m.get_connector()} · {m.get_model() or 'Screen'}")
            if is_external(m)
            else "This laptop"
            for m in self.screens
        ]
        # A new list briefly selects its first entry, often the laptop itself.
        self.screen_choice.handler_block(self.screen_handler)
        self.screen_choice.set_model(Gtk.StringList.new(names + ["In a window"]))
        if chosen in self.screens:
            index = self.screens.index(chosen)
        elif len(self.screens) > 1:
            index = next((i for i, m in enumerate(self.screens) if is_external(m)), len(names))
        else:
            index = len(names)  # never cover the presenter's only screen by default
        self.screen_choice.set_selected(index)
        self.screen_choice.handler_unblock(self.screen_handler)
        self._place_mirror()

    def _screen(self):
        index = self.screen_choice.get_selected()
        screens = getattr(self, "screens", [])
        return screens[index] if index < len(screens) else None

    # --- sources ----------------------------------------------------------

    def _choose_window(self, *_):
        self.picker.pick(XdpGtk4.parent_new_gtk(self), self.add_source, self._show_error)

    def _add_camera(self, device):
        name = device.get_display_name()
        try:
            self.add_source(Source(name, device.create_element(None)))
        except RuntimeError as error:
            self._show_error(error)

    def add_source(self, source):
        card = Card(source, lambda s: s.stop())
        self.cards.append(card)
        self.flow.append(card)
        source.connect("ended", self._on_source_ended)
        self.present_source(source)

    def _on_source_ended(self, source):
        card = next(c for c in self.cards if c.source is source)
        self.cards.remove(card)
        self.flow.remove(card)
        if self.view.source is source:
            self.freeze.set_active(False)
            self.view.show_source(None)
        self._refresh_state()

    def _present_number(self, number):
        if number <= len(self.cards):
            self.present_source(self.cards[number - 1].source)

    def present_source(self, source):
        self.freeze.set_active(False)
        self.view.show_source(source)
        self.present_button.set_active(True)
        self._refresh_state()

    def _refresh_state(self):
        self.stack.set_visible_child_name("sources" if self.cards else "empty")
        for card in self.cards:
            card.set_live(card.source is self.view.source)
        live = self.view.source is not None
        self.freeze.set_sensitive(live)
        self.record.set_sensitive(live or self.recorder is not None)
        self.record.set_tooltip_text("Record what the audience sees" if live else "Share first")

    # --- audience window --------------------------------------------------

    def _on_present(self, button):
        if button.get_active() and not self.mirror:
            self.mirror = MirrorWindow(self.view)
            self._add_shortcuts(self.mirror)
            self.mirror.connect("close-request", lambda *_: self.present_button.set_active(False))
            app = self.get_application()
            self.inhibit_cookie = app.inhibit(
                self, Gtk.ApplicationInhibitFlags.IDLE, "Presenting a window"
            )
            self._place_mirror()
            self.mirror.present()
        elif not button.get_active() and self.mirror:
            self.record.set_active(False)
            self.get_application().uninhibit(self.inhibit_cookie)
            mirror, self.mirror = self.mirror, None
            mirror.set_child(None)
            mirror.destroy()

    def _place_mirror(self):
        if not self.mirror:
            return
        screen = self._screen()
        if screen:
            self.mirror.fullscreen_on_monitor(screen)
        else:
            self.mirror.unfullscreen()

    # --- recording --------------------------------------------------------

    def _on_record(self, button):
        if not button.get_active():
            if self.recorder:
                self.recorder.stop()
            return
        folder = GLib.get_user_special_dir(GLib.UserDirectory.DIRECTORY_VIDEOS) or GLib.get_home_dir()
        os.makedirs(folder, exist_ok=True)
        stamp = datetime.datetime.now().strftime("%Y-%m-%d_%H-%M-%S")
        path = os.path.join(folder, f"presentation_{stamp}.webm")
        index = self.mic_choice.get_selected()
        microphone = self.microphones[index] if index < len(self.microphones) else None
        try:
            self.recorder = Recorder(
                path, self.view, microphone, self.level.set_value, self._on_recorded
            )
        except (GLib.Error, RuntimeError) as error:
            button.set_active(False)
            self._show_error(error)
            return
        button.add_css_class("destructive-action")
        self.mic_choice.set_sensitive(False)

    def _on_recorded(self, path, error):
        self.recorder = None
        self.level.set_value(0)
        self.mic_choice.set_sensitive(True)
        self.record.remove_css_class("destructive-action")
        self.record.set_active(False)
        self._refresh_state()
        if error:
            self._show_error(f"Recording problem: {error}")
        else:
            toast = Adw.Toast(title=f"Saved {os.path.basename(path)}", button_label="Open")
            toast.connect(
                "button-clicked",
                lambda *_: Gtk.FileLauncher.new(Gio.File.new_for_path(path)).launch(self),
            )
            self.toasts.add_toast(toast)
        if self.closing:
            self.close()

    # --- closing ----------------------------------------------------------

    def _on_close(self, *_):
        if self.recorder:  # finish the file first, then close for real
            self.closing = True
            self.recorder.stop()
            return True
        self.present_button.set_active(False)
        for card in list(self.cards):
            card.source.stop()
        return False

    def _show_error(self, error):
        message = getattr(error, "message", None) or str(error)
        print(message, file=sys.stderr, flush=True)
        self.toasts.add_toast(Adw.Toast(title=GLib.markup_escape_text(message), timeout=8))


class App(Adw.Application):
    def __init__(self):
        super().__init__(application_id=APP_ID)

    def do_activate(self):
        window = self.get_active_window()
        if not window:
            css = Gtk.CssProvider()
            css.load_from_string(CSS)
            Gtk.StyleContext.add_provider_for_display(
                Gdk.Display.get_default(), css, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION
            )
            window = self.window = ControlWindow(self)
        window.present()


def main():
    Gst.init(None)
    app = App()
    for number in (signal.SIGINT, signal.SIGTERM):
        GLib.unix_signal_add(GLib.PRIORITY_DEFAULT, number, lambda: app.window.close() or True)
    return app.run(sys.argv)
