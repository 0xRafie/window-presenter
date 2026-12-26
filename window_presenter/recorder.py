"""Records what the audience sees, plus an optional microphone, to WebM."""

import gi

gi.require_version("Gst", "1.0")
gi.require_version("GstApp", "1.0")
from gi.repository import GLib, Gst, GstApp  # noqa: F401  (GstApp adds push_sample)

WIDTH, HEIGHT, FPS = 1920, 1080, 30
# VP8 + Opus: both are in Fedora's own repositories, unlike most H.264 encoders.
VIDEO = (
    "appsrc name=video is-live=true format=time do-timestamp=true max-buffers=2 leaky-type=downstream "
    "! videoconvert ! videoflip name=flip ! videoscale add-borders=true "
    f"! video/x-raw,format=I420,width={WIDTH},height={HEIGHT},pixel-aspect-ratio=1/1 "
    "! vp8enc deadline=1 cpu-used=8 threads=4 target-bitrate=6000000 keyframe-max-dist=60 "
    "! queue ! webmmux name=mux ! filesink name=file"
)

# The file only grows while sound arrives too, so silence is always mixed in: a
# microphone that stops sending must not stop the recording.
SOUND = (
    "queue name=mic ! audioconvert ! audioresample ! level interval=100000000 ! mix. "
    "audiotestsrc is-live=true wave=silence ! audio/x-raw,rate=48000 ! mix. "
    "audiomixer name=mix ! audioconvert ! opusenc ! queue name=out"
)


class Recorder:
    def __init__(self, path, view, microphone=None, on_level=None, on_done=None):
        self.path, self.view = path, view
        self.on_level, self.on_done = on_level, on_done
        self.pipeline = Gst.parse_launch(VIDEO)
        self.pipeline.get_by_name("file").props.location = path
        self.video = self.pipeline.get_by_name("video")
        self.flip = self.pipeline.get_by_name("flip")
        if microphone:
            self._add_microphone(microphone)
        size = WIDTH * HEIGHT
        self.black = Gst.Sample.new(
            Gst.Buffer.new_wrapped(bytes([16]) * size + bytes([128]) * (size // 2)),
            Gst.Caps.from_string(
                f"video/x-raw,format=I420,width={WIDTH},height={HEIGHT},framerate=0/1"
            ),
            None,
            None,
        )
        bus = self.pipeline.get_bus()
        bus.add_signal_watch()
        bus.connect("message::eos", lambda *_: self._finish(None))
        bus.connect("message::error", lambda _b, m: self._finish(m.parse_error()[0].message))
        bus.connect("message::element", self._on_element)
        self.pipeline.set_state(Gst.State.PLAYING)
        self.timer = GLib.timeout_add(1000 // FPS, self._push)
        self.deadline = 0

    def _add_microphone(self, device):
        sound = Gst.parse_bin_from_description(SOUND, False)
        sound.add_pad(Gst.GhostPad.new("src", sound.get_by_name("out").get_static_pad("src")))
        mixer_pad = sound.get_by_name("mic").get_static_pad("sink")
        sound.add_pad(Gst.GhostPad.new("sink", mixer_pad))
        element = device.create_element(None)
        self.pipeline.add(element)
        self.pipeline.add(sound)
        if not (element.link(sound) and sound.link(self.pipeline.get_by_name("mux"))):
            raise RuntimeError(f"Cannot record from {device.get_display_name()}")

    def _push(self):
        # Windows only send a frame when they change, so repeat the last one.
        sample = self.view.current_sample() or self.black
        self.flip.set_property("method", 4 if self.view.flip else 0)
        buffer = sample.get_buffer().copy()
        buffer.pts = buffer.dts = buffer.duration = Gst.CLOCK_TIME_NONE
        self.video.push_sample(Gst.Sample.new(buffer, sample.get_caps(), None, None))
        return GLib.SOURCE_CONTINUE

    def _on_element(self, _bus, message):
        structure = message.get_structure()
        if self.on_level and structure.get_name() == "level":
            peaks = structure.get_value("peak")
            self.on_level(max(0.0, min(1.0, 1 + max(peaks) / 60)))  # -60 dB..0 dB

    def stop(self):
        """Finish the file; on_done(path, error) runs once it is playable."""
        if self.deadline or not self.pipeline:
            return
        GLib.source_remove(self.timer)
        self.timer = 0
        self.deadline = GLib.timeout_add_seconds(5, self._give_up)
        self.pipeline.send_event(Gst.Event.new_eos())

    def _give_up(self):
        self.deadline = 0
        self._finish("The file did not close in time")
        return GLib.SOURCE_REMOVE

    def _finish(self, error):
        if not self.pipeline:
            return
        for source_id in (self.timer, self.deadline):
            if source_id:
                GLib.source_remove(source_id)
        self.timer = self.deadline = 0
        self.pipeline.get_bus().remove_signal_watch()
        self.pipeline.set_state(Gst.State.NULL)
        self.pipeline = None
        if self.on_done:
            self.on_done(self.path, error)
