import itertools
import subprocess

import gi
import pytest

gi.require_version("Gst", "1.0")
gi.require_version("Gtk", "4.0")
from gi.repository import GLib, Gst

from window_presenter.mirror import fit
from window_presenter.recorder import Recorder

Gst.init(None)


def test_fit_keeps_shape_and_centres():
    assert fit(1920, 1080, 1920, 1080) == (0, 0, 1920, 1080)
    assert fit(1920, 1080, 500, 1000) == (690, 0, 540, 1080)
    assert fit(1920, 1080, 0, 0) == (0, 0, 0, 0)


def frame(width, height, colour):
    caps = Gst.Caps.from_string(f"video/x-raw,format=BGRx,width={width},height={height},framerate=0/1")
    return Gst.Sample.new(Gst.Buffer.new_wrapped(bytes(colour) * (width * height)), caps, None, None)


class FakeView:
    flip = False
    sample = None

    def current_sample(self):
        return self.sample


class FakeMicrophone:
    def __init__(self, element):
        self.element = element

    def create_element(self, _name):
        return Gst.parse_bin_from_description(self.element, True)


TONE = FakeMicrophone("audiotestsrc is-live=true volume=0.5")
DEAD = FakeMicrophone("appsrc is-live=true format=time")  # connected but never sends anything


@pytest.mark.parametrize("microphone", [None, TONE, DEAD], ids=["none", "tone", "dead"])
def test_recording_survives_source_changes(tmp_path, microphone):
    """Black, then a window, then one of another size: one playable 1080p file."""
    path = str(tmp_path / "out.webm")
    view, loop, done, levels = FakeView(), GLib.MainLoop(), [], []

    def finished(*result):
        done.append(result)
        loop.quit()

    recorder = Recorder(path, view, microphone, levels.append, finished)
    GLib.timeout_add(700, lambda: setattr(view, "sample", frame(640, 480, (0, 0, 255, 0))))
    GLib.timeout_add(1400, lambda: setattr(view, "sample", frame(501, 903, (0, 255, 0, 0))))
    GLib.timeout_add(2200, lambda: recorder.stop())
    GLib.timeout_add_seconds(15, loop.quit)
    loop.run()
    assert done == [(path, None)]
    assert bool(levels) == (microphone is TONE)

    probe = subprocess.check_output(
        ["ffprobe", "-v", "error", "-count_frames", "-show_entries",
         "stream=codec_name,width,height,nb_read_frames", "-of", "csv=p=0", path], text=True)
    assert "vp8,1920,1080" in probe
    assert ("opus" in probe) == bool(microphone)

    # The colour in the middle of every frame, repeats removed. Order, not exact times:
    # a busy machine shifts those.
    raw = subprocess.check_output(
        ["ffmpeg", "-v", "error", "-i", path, "-vf", "crop=2:2:960:540,scale=1:1",
         "-pix_fmt", "rgb24", "-f", "rawvideo", "-"])
    colours = [tuple(value > 100 for value in raw[i:i + 3]) for i in range(0, len(raw), 3)]
    black, red, green = (False, False, False), (True, False, False), (False, True, False)
    assert [key for key, _ in itertools.groupby(colours)] == [black, red, green]
