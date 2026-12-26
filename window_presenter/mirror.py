"""What the audience sees."""

import gi

gi.require_version("Gdk", "4.0")
gi.require_version("Graphene", "1.0")
gi.require_version("Gtk", "4.0")
from gi.repository import Gdk, Graphene, Gtk

BLACK = Gdk.RGBA(red=0, green=0, blue=0, alpha=1)
GREY = Gdk.RGBA(red=0.6, green=0.6, blue=0.6, alpha=1)


def fit(width, height, content_width, content_height):
    """Largest centred rectangle with the content's shape: (x, y, width, height)."""
    if min(width, height, content_width, content_height) <= 0:
        return 0, 0, 0, 0
    scale = min(width / content_width, height / content_height)
    w, h = content_width * scale, content_height * scale
    return (width - w) / 2, (height - h) / 2, w, h


class MirrorView(Gtk.Widget):
    def __init__(self):
        super().__init__(hexpand=True, vexpand=True, overflow=Gtk.Overflow.HIDDEN)
        self.source = None
        self.blank = False
        self.flip = False
        self._handlers = []
        self._frozen = None  # (picture, sample)

    def show_source(self, source):
        if self.source:
            for handler in self._handlers:
                self.source.paintable.disconnect(handler)
        self.source = source
        self._handlers = []
        self._frozen = None
        if source:
            self._handlers = [
                source.paintable.connect(signal, lambda *_: self.queue_draw())
                for signal in ("invalidate-contents", "invalidate-size")
            ]
        self.queue_draw()

    @property
    def frozen(self):
        return self._frozen is not None

    def set_frozen(self, frozen):
        self._frozen = None
        if frozen and self.source:
            picture = self.source.paintable.get_current_image()
            self._frozen = (picture, self.source.last_sample())
        self.queue_draw()

    def set_blank(self, blank):
        self.blank = blank
        self.queue_draw()

    def set_flip(self, flip):
        self.flip = flip
        self.queue_draw()

    def current_sample(self):
        """The frame on screen for the recorder, or None when it is black."""
        if self.blank or not self.source:
            return None
        return self._frozen[1] if self._frozen else self.source.last_sample()

    def do_snapshot(self, snapshot):
        width, height = self.get_width(), self.get_height()
        snapshot.append_color(BLACK, Graphene.Rect().init(0, 0, width, height))
        if self.blank:
            return
        if not self.source:
            text = self.create_pango_layout("Sharing stopped")
            text_width, text_height = text.get_pixel_size()
            snapshot.translate(
                Graphene.Point().init((width - text_width) / 2, (height - text_height) / 2)
            )
            snapshot.append_layout(text, GREY)
            return
        picture = self._frozen[0] if self._frozen else self.source.paintable
        x, y, w, h = fit(
            width, height, picture.get_intrinsic_width(), picture.get_intrinsic_height()
        )
        if not w:
            return
        if self.flip:
            snapshot.translate(Graphene.Point().init(width, 0))
            snapshot.scale(-1, 1)
        snapshot.translate(Graphene.Point().init(x, y))
        picture.snapshot(snapshot, w, h)


class MirrorWindow(Gtk.Window):
    def __init__(self, view, **kwargs):
        super().__init__(
            title="Presented window", default_width=960, default_height=540, child=view, **kwargs
        )
        self.connect("notify::fullscreened", self._on_fullscreen)
        click = Gtk.GestureClick()
        click.connect("pressed", self._on_click)
        self.add_controller(click)

    def _on_fullscreen(self, *_):
        self.set_cursor_from_name("none" if self.is_fullscreen() else None)

    def _on_click(self, _gesture, presses, *_):
        if presses == 2:
            self.unfullscreen() if self.is_fullscreen() else self.fullscreen()
