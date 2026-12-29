//! Records what the audience sees, plus an optional microphone, to WebM.

use std::cell::RefCell;
use std::path::Path;
use std::rc::{Rc, Weak};
use std::time::Duration;

use gst::prelude::*;
use gtk::glib;

use crate::Error;
use crate::capture::missing;

const WIDTH: usize = 1920;
const HEIGHT: usize = 1080;
const FPS: u64 = 30;

// VP8 + Opus: both are in Fedora's own repositories, unlike most H.264 encoders.
const VIDEO: &str = "appsrc name=video is-live=true format=time do-timestamp=true max-buffers=2 leaky-type=downstream \
    ! videoconvert ! videoflip name=flip ! videoscale add-borders=true \
    ! video/x-raw,format=I420,width=1920,height=1080,pixel-aspect-ratio=1/1 \
    ! vp8enc deadline=1 cpu-used=8 threads=4 target-bitrate=6000000 keyframe-max-dist=60 \
    ! queue ! webmmux name=mux ! filesink name=file";

// The file only grows while sound arrives too, so silence is always mixed in: a
// microphone that stops sending must not stop the recording.
const SOUND: &str = "queue name=mic ! audioconvert ! audioresample ! level interval=100000000 ! mix. \
    audiotestsrc is-live=true wave=silence ! audio/x-raw,rate=48000 ! mix. \
    audiomixer name=mix ! audioconvert ! opusenc ! queue name=out";

/// What to record now. `None` is black.
pub struct Frame {
    pub sample: Option<gst::Sample>,
    pub flip: bool,
}

pub struct Microphone {
    pub name: String,
    pub element: gst::Element,
}

/// Keep it until `on_done` has run: dropping it cuts the recording off.
pub struct Recorder {
    pipeline: gst::Pipeline,
    state: RefCell<State>,
    on_done: Box<dyn Fn(Result<(), String>)>,
}

enum State {
    Running {
        watch: gst::bus::BusWatchGuard,
        push: glib::SourceId,
    },
    /// The file is being finished.
    Closing {
        _watch: gst::bus::BusWatchGuard,
        give_up: glib::SourceId,
    },
    Done,
}

impl Recorder {
    /// `on_level` gets the loudness of the microphone from 0 to 1. `on_done` runs once,
    /// when the file is playable or the recording has failed.
    pub fn start(
        path: &Path,
        microphone: Option<Microphone>,
        frame: impl Fn() -> Frame + 'static,
        on_level: impl Fn(f64) + 'static,
        on_done: impl Fn(Result<(), String>) + 'static,
    ) -> Result<Rc<Self>, Error> {
        let pipeline = parse(|context| {
            gst::parse::launch_full(VIDEO, Some(context), gst::ParseFlags::empty())
        })?;
        let pipeline = pipeline
            .downcast::<gst::Pipeline>()
            .expect("several elements");
        let named = |name| pipeline.by_name(name).expect("named in VIDEO");
        named("file").set_property("location", path);
        if let Some(microphone) = microphone {
            add_microphone(&pipeline, &microphone, &named("mux"))?;
        }
        let video = named("video")
            .downcast::<gst_app::AppSrc>()
            .expect("an appsrc");
        let flip = named("flip");
        let black = black_frame();

        let recorder = Rc::new_cyclic(|recorder: &Weak<Self>| {
            let bus = pipeline.bus().expect("a pipeline has a bus");
            let watch = bus.add_watch_local(glib::clone!(
                #[strong]
                recorder,
                move |_, message| {
                    let finish = |result| {
                        if let Some(recorder) = recorder.upgrade() {
                            recorder.finish(result);
                        }
                    };
                    match message.view() {
                        gst::MessageView::Eos(_) => finish(Ok(())),
                        gst::MessageView::Error(error) => {
                            finish(Err(error.error().message().to_owned()));
                        }
                        gst::MessageView::Element(message) => {
                            if let Some(level) = message.structure().and_then(loudness) {
                                on_level(level);
                            }
                        }
                        _ => {}
                    }
                    glib::ControlFlow::Continue
                }
            ));
            let push = glib::timeout_add_local(Duration::from_millis(1000 / FPS), move || {
                push_frame(&video, &flip, &black, &frame());
                glib::ControlFlow::Continue
            });
            Self {
                pipeline: pipeline.clone(),
                state: RefCell::new(State::Running {
                    watch: watch.expect("the first watch of this bus"),
                    push,
                }),
                on_done: Box::new(on_done),
            }
        });
        // A microphone brings its own clock, which stands still once it is unplugged.
        pipeline.use_clock(Some(&gst::SystemClock::obtain()));
        // If this fails, the reason arrives as an error message on the bus.
        let _ = pipeline.set_state(gst::State::Playing);
        Ok(recorder)
    }

    /// Finishes the file.
    pub fn stop(self: &Rc<Self>) {
        let state = match self.state.replace(State::Done) {
            State::Running { watch, push } => {
                push.remove();
                self.pipeline.send_event(gst::event::Eos::new());
                let recorder = Rc::downgrade(self);
                let give_up = glib::timeout_add_seconds_local_once(5, move || {
                    if let Some(recorder) = recorder.upgrade() {
                        recorder.finish(Err("The file did not close in time".to_owned()));
                    }
                });
                State::Closing {
                    _watch: watch,
                    give_up,
                }
            }
            state => state,
        };
        self.state.replace(state);
    }

    fn finish(&self, result: Result<(), String>) {
        if self.end() {
            (self.on_done)(result);
        }
    }

    /// Lets go of everything. Returns whether it was still busy.
    fn end(&self) -> bool {
        match self.state.replace(State::Done) {
            State::Running { push: timer, .. } | State::Closing { give_up: timer, .. } => {
                timer.remove();
                let _ = self.pipeline.set_state(gst::State::Null);
                true
            }
            State::Done => false,
        }
    }
}

impl Drop for Recorder {
    fn drop(&mut self) {
        self.end();
    }
}

/// Names the element that is not installed, if that is what went wrong.
fn parse(
    build: impl FnOnce(&mut gst::ParseContext) -> Result<gst::Element, glib::Error>,
) -> Result<gst::Element, Error> {
    let mut context = gst::ParseContext::new();
    build(&mut context).map_err(|error| match context.missing_elements().first() {
        Some(element) => missing(element),
        None => error.into(),
    })
}

fn add_microphone(
    pipeline: &gst::Pipeline,
    microphone: &Microphone,
    mux: &gst::Element,
) -> Result<(), Error> {
    let sound = parse(|context| {
        let flags = gst::ParseFlags::empty();
        gst::parse::bin_from_description_full(SOUND, false, Some(context), flags)
    })?;
    let sound = sound.downcast::<gst::Bin>().expect("a bin");
    for (queue, pad) in [("mic", "sink"), ("out", "src")] {
        let queue = sound.by_name(queue).expect("named in SOUND");
        let target = queue.static_pad(pad).expect("a queue has both pads");
        sound.add_pad(&gst::GhostPad::with_target(&target)?)?;
    }
    pipeline.add_many([&microphone.element, sound.upcast_ref()])?;
    microphone
        .element
        .link(&sound)
        .and_then(|()| sound.link(mux))
        .map_err(|_| format!("Cannot record from {}", microphone.name).into())
}

fn black_frame() -> gst::Sample {
    let size = WIDTH * HEIGHT;
    let mut picture = vec![16; size];
    picture.resize(size + size / 2, 128);
    let caps = gst::Caps::builder("video/x-raw")
        .field("format", "I420")
        .field("width", WIDTH as i32)
        .field("height", HEIGHT as i32)
        .field("framerate", gst::Fraction::new(0, 1))
        .build();
    let buffer = gst::Buffer::from_slice(picture);
    gst::Sample::builder().buffer(&buffer).caps(&caps).build()
}

fn push_frame(video: &gst_app::AppSrc, flip: &gst::Element, black: &gst::Sample, frame: &Frame) {
    // Windows only send a frame when they change, so repeat the last one.
    let sample = frame.sample.as_ref().unwrap_or(black);
    let method = if frame.flip {
        "horizontal-flip"
    } else {
        "none"
    };
    flip.set_property_from_str("method", method);
    let (Some(mut buffer), Some(mut caps)) = (sample.buffer_owned(), sample.caps_owned()) else {
        return;
    };
    // Every source names another rate, and the file cannot take a new one halfway.
    if let Some(format) = caps.make_mut().structure_mut(0) {
        format.set("framerate", gst::Fraction::new(0, 1));
        format.remove_field("max-framerate");
    }
    let times = buffer.make_mut();
    times.set_pts(None);
    times.set_dts(None);
    times.set_duration(None);
    // It only refuses frames when the recording is ending, and then the bus says why.
    let _ = video.push_sample(&gst::Sample::builder().buffer(&buffer).caps(&caps).build());
}

/// From a message of the `level` element: -60 dB..0 dB as 0..1.
fn loudness(message: &gst::StructureRef) -> Option<f64> {
    if message.name() != "level" {
        return None;
    }
    let peaks = message.get::<glib::ValueArray>("peak").ok()?;
    let peaks = peaks.iter().filter_map(|peak| peak.get::<f64>().ok());
    Some((1.0 + peaks.fold(f64::NEG_INFINITY, f64::max) / 60.0).clamp(0.0, 1.0))
}

#[cfg(test)]
mod tests {
    use std::process::Command;

    use super::*;

    /// `rate` is a field that only some sources have.
    fn frame(width: usize, height: usize, bgrx: [u8; 4], rate: (&str, i32)) -> gst::Sample {
        let caps = gst::Caps::builder("video/x-raw")
            .field("format", "BGRx")
            .field("width", width as i32)
            .field("height", height as i32)
            .field("framerate", gst::Fraction::new(0, 1))
            .field(rate.0, gst::Fraction::new(rate.1, 1))
            .build();
        let buffer = gst::Buffer::from_slice(bgrx.repeat(width * height));
        gst::Sample::builder().buffer(&buffer).caps(&caps).build()
    }

    fn output(program: &str, arguments: &[&str]) -> Vec<u8> {
        let output = Command::new(program).args(arguments).output().unwrap();
        assert!(output.status.success(), "{program}: {output:?}");
        output.stdout
    }

    /// Black, then a window, then one of another size: one playable 1080p file.
    fn survives_source_changes(test: &str, microphone: Option<&str>, hears_something: bool) {
        gst::init().unwrap();
        let file = format!("window-presenter-{test}-{}.webm", std::process::id());
        let path = std::env::temp_dir().join(file);
        let main_loop = glib::MainLoop::new(None, false);
        let sample = Rc::new(RefCell::new(None));
        let done = Rc::new(RefCell::new(Vec::new()));
        let levels = Rc::new(RefCell::new(Vec::new()));

        let recorder = Recorder::start(
            &path,
            microphone.map(|description| Microphone {
                name: test.to_owned(),
                element: gst::parse::bin_from_description(description, true)
                    .unwrap()
                    .upcast(),
            }),
            glib::clone!(
                #[strong]
                sample,
                move || Frame {
                    sample: sample.borrow().clone(),
                    flip: false
                }
            ),
            glib::clone!(
                #[strong]
                levels,
                move |level| levels.borrow_mut().push(level)
            ),
            glib::clone!(
                #[strong]
                done,
                #[strong]
                main_loop,
                move |result| {
                    done.borrow_mut().push(result);
                    main_loop.quit();
                }
            ),
        );
        let recorder = recorder.unwrap();
        for (time, next) in [
            (700, frame(640, 480, [0, 0, 255, 0], ("max-framerate", 60))),
            (1400, frame(501, 903, [0, 255, 0, 0], ("framerate", 30))),
        ] {
            let sample = sample.clone();
            glib::timeout_add_local_once(Duration::from_millis(time), move || {
                sample.replace(Some(next));
            });
        }
        glib::timeout_add_local_once(Duration::from_millis(2200), {
            let recorder = recorder.clone();
            move || recorder.stop()
        });
        let too_long = glib::timeout_add_seconds_local_once(15, {
            let main_loop = main_loop.clone();
            move || main_loop.quit()
        });
        main_loop.run();
        assert_eq!(*done.borrow(), [Ok(())]);
        too_long.remove();
        assert_eq!(!levels.borrow().is_empty(), hears_something);

        let path = path.to_str().unwrap();
        let streams = output(
            "ffprobe",
            &[
                "-v",
                "error",
                "-show_entries",
                "stream=codec_name,width,height",
                "-of",
                "csv=p=0",
                path,
            ],
        );
        let streams = String::from_utf8(streams).unwrap();
        assert!(streams.contains("vp8,1920,1080"), "{streams}");
        assert_eq!(streams.contains("opus"), microphone.is_some(), "{streams}");

        // The colour in the middle of every frame, repeats removed. Order, not exact times:
        // a busy machine shifts those.
        let middle = "crop=2:2:960:540,scale=1:1";
        let raw = output(
            "ffmpeg",
            &[
                "-v", "error", "-i", path, "-vf", middle, "-pix_fmt", "rgb24", "-f", "rawvideo",
                "-",
            ],
        );
        let mut colours: Vec<_> = raw
            .as_chunks::<3>()
            .0
            .iter()
            .map(|pixel| pixel.map(|value| value > 100))
            .collect();
        colours.dedup();
        let (black, red, green) = ([false; 3], [true, false, false], [false, true, false]);
        assert_eq!(colours, [black, red, green]);
        std::fs::remove_file(path).unwrap();
    }

    #[gtk::test]
    fn records_without_a_microphone() {
        survives_source_changes("none", None, false);
    }

    #[gtk::test]
    fn records_a_microphone() {
        let tone = "audiotestsrc is-live=true volume=0.5";
        survives_source_changes("tone", Some(tone), true);
    }

    #[gtk::test]
    fn records_when_the_microphone_never_sends_anything() {
        let dead = "appsrc is-live=true format=time";
        survives_source_changes("dead", Some(dead), false);
    }
}
