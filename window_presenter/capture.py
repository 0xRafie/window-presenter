"""Live sources: windows/screens from the desktop portal, and cameras."""

import ctypes
import os

import gi

gi.require_version("Gst", "1.0")
gi.require_version("GstVideo", "1.0")
gi.require_version("Xdp", "1.0")
from gi.repository import Gio, GLib, GObject, Gst, GstVideo, Xdp


class CropMeta(ctypes.Structure):
    """GstVideoCropMeta. Its fields are not reachable through GObject introspection."""

    _fields_ = [("flags", ctypes.c_uint), ("info", ctypes.c_void_p)] + [
        (name, ctypes.c_uint) for name in ("x", "y", "width", "height")
    ]


def crop_to_window(pad, info, crop):
    """GNOME sends a screen-sized picture with the window in a corner, and says in
    each frame how large the window really is. Set the crop to match."""
    meta = info.get_buffer().get_meta(GstVideo.video_crop_meta_api_get_type())
    if meta is None:
        return Gst.PadProbeReturn.OK
    window = CropMeta.from_address(hash(meta))  # a boxed value's hash is its pointer
    frame = pad.get_current_caps().get_structure(0)
    right = frame.get_value("width") - window.x - window.width
    bottom = frame.get_value("height") - window.y - window.height
    wanted = {"left": window.x, "top": window.y, "right": right, "bottom": bottom}
    if window.width and window.height and min(wanted.values()) >= 0:
        for side, value in wanted.items():
            if crop.get_property(side) != value:
                crop.set_property(side, value)
    return Gst.PadProbeReturn.OK


class Source(GObject.Object):
    """One live picture. `paintable` can be drawn in any number of widgets."""

    __gsignals__ = {"ended": (GObject.SignalFlags.RUN_FIRST, None, ())}
    name = GObject.Property(type=str)

    def __init__(self, name, element):
        super().__init__(name=name)
        self.pipeline = Gst.Pipeline()
        queue = Gst.ElementFactory.make("queue")
        queue.props.max_size_buffers = 1
        queue.set_property("leaky", 2)  # drop old frames, never build up delay
        convert = Gst.ElementFactory.make("videoconvert")
        self.sink = Gst.ElementFactory.make("gtk4paintablesink")
        if not (convert and self.sink):
            raise RuntimeError("GStreamer plugin gtk4paintablesink is missing")
        self.sink.props.sync = False
        crop = Gst.ElementFactory.make("videocrop")
        # Graphics cards send DMABuf frames, which videocrop cannot handle: copy them to
        # normal memory first. The crop is read before that copy.
        # It must be RGBA: a frame that needs no crop goes to GTK as it is, and GTK then draws
        # other formats with wrong colours (red and blue swapped in a fullscreen window).
        download = [
            Gst.ElementFactory.make(name)
            for name in ("glupload", "glcolorconvert", "capsfilter", "gldownload", "capsfilter")
        ]
        download[2].props.caps = Gst.Caps.from_string("video/x-raw(memory:GLMemory),format=RGBA")
        download[-1].props.caps = Gst.Caps.from_string("video/x-raw")
        queue.get_static_pad("src").add_probe(Gst.PadProbeType.BUFFER, crop_to_window, crop)
        chain = [element, queue, *download, crop, convert, self.sink]
        for item in chain:
            self.pipeline.add(item)
        for left, right in zip(chain, chain[1:]):
            if not left.link(right):
                raise RuntimeError(f"Cannot link {left.name} to {right.name}")
        self.paintable = self.sink.props.paintable
        bus = self.pipeline.get_bus()
        bus.add_signal_watch()
        bus.connect("message::eos", lambda *_: self.stop())
        bus.connect("message::error", self._on_error)
        self.pipeline.set_state(Gst.State.PLAYING)

    def _on_error(self, _bus, message):
        error, debug = message.parse_error()
        print(f"{self.name}: {error.message} ({debug})", flush=True)
        self.stop()

    def last_sample(self):
        return self.sink.props.last_sample

    def stop(self):
        if self.pipeline is None:
            return
        self.pipeline.get_bus().remove_signal_watch()
        self.pipeline.set_state(Gst.State.NULL)
        self.pipeline = None
        self.emit("ended")


class WindowPicker:
    """Asks the desktop which window to share. Wayland apps cannot list windows
    themselves, so the desktop's own dialog always does the choosing.

    One window per session: GNOME ends a whole session when any of its windows closes,
    so sharing several in one go would make them all disappear together."""

    def __init__(self):
        self.portal = Xdp.Portal()
        self.count = 0

    def pick(self, parent, on_source, on_error):
        def created(portal, result):
            try:
                session = portal.create_screencast_session_finish(result)
            except Exception as error:
                on_error(error)
                return
            session.start(parent, None, started)

        def started(session, result):
            try:
                if not session.start_finish(result):
                    return
                source = self._source(session, *session.get_streams().unpack()[0])
            except Exception as error:
                session.close()
                cancelled = isinstance(error, GLib.Error) and error.matches(
                    Gio.io_error_quark(), Gio.IOErrorEnum.CANCELLED
                )
                if not cancelled:
                    on_error(error)
                return
            session.connect("closed", lambda *_: source.stop())
            on_source(source)

        self.portal.create_screencast_session(
            Xdp.OutputType.WINDOW,  # no whole screens: the point is to keep them private
            Xdp.ScreencastFlags.NONE,
            Xdp.CursorMode.EMBEDDED,
            Xdp.PersistMode.NONE,
            None,
            None,
            created,
        )

    def _source(self, session, node_id, props):
        src = Gst.ElementFactory.make("pipewiresrc")
        if src is None:
            raise RuntimeError("GStreamer plugin pipewiresrc is missing")
        fd = session.open_pipewire_remote()
        src.set_property("fd", fd)
        serial = props.get("pipewire-serial")
        if serial is not None:
            src.set_property("target-object", str(serial))
        else:
            src.set_property("path", str(node_id))
        self.count += 1
        source = Source(f"Window {self.count}", src)

        def ended(_source):
            os.close(fd)  # pipewiresrc uses its own copy
            session.close()

        source.connect("ended", ended)
        return source


def list_devices(device_class):
    """Cameras ("Video/Source") or microphones ("Audio/Source")."""
    monitor = Gst.DeviceMonitor()
    monitor.add_filter(device_class, None)
    monitor.start()
    devices = monitor.get_devices() or []
    monitor.stop()
    seen = {}
    for device in devices:
        props = device.get_properties()
        if props and props.get_string("device.class") == "monitor":
            continue  # speaker loopback, not a microphone
        element = device.create_element(None)
        if element is None or not element.srcpads:
            continue  # some virtual devices are outputs in disguise
        seen.setdefault(device.get_display_name(), device)
    return list(seen.values())
