//! Live sources: windows from the desktop portal, and cameras.

use std::cell::{Cell, OnceCell, RefCell};
use std::io::Write as _;
use std::sync::OnceLock;
use std::time::Duration;

use futures_util::future::abortable;
use gst::prelude::*;
use gst_video::VideoCropMeta;
use gtk::prelude::PaintableExt;
use gtk::subclass::prelude::*;
use gtk::{gdk, glib};

use crate::Error;
use crate::portal::Share;

mod imp {
    use super::*;

    #[derive(Default, glib::Properties)]
    #[properties(wrapper_type = super::Source)]
    pub struct Source {
        #[property(get, set)]
        name: RefCell<String>,
        pub sink: OnceCell<gst::Element>,
        pub running: RefCell<Option<Running>>,
        /// Why it ended, unless that was on purpose.
        pub problem: RefCell<Option<String>>,
        /// No new frames are asked for.
        pub resting: Cell<bool>,
        /// It rested, and no new picture has come since.
        pub stale: Cell<bool>,
        /// The pipeline runs. Until then, another thread sets the states of its elements.
        pub started: Cell<bool>,
    }

    #[glib::object_subclass]
    impl ObjectSubclass for Source {
        const NAME: &'static str = "WindowPresenterSource";
        type Type = super::Source;
    }

    #[glib::derived_properties]
    impl ObjectImpl for Source {
        fn signals() -> &'static [glib::subclass::Signal] {
            static SIGNALS: OnceLock<[glib::subclass::Signal; 1]> = OnceLock::new();
            SIGNALS.get_or_init(|| [glib::subclass::Signal::builder("ended").build()])
        }
    }
}

glib::wrapper! {
    /// One live picture. Its paintable can be drawn in any number of widgets.
    pub struct Source(ObjectSubclass<imp::Source>);
}

/// Everything a source gives back when it stops.
pub struct Running {
    pipeline: gst::Pipeline,
    element: gst::Element,
    _watch: gst::bus::BusWatchGuard,
    _share: Option<Share>,
}

impl Drop for Running {
    fn drop(&mut self) {
        let _ = self.pipeline.set_state(gst::State::Null);
    }
}

impl Source {
    /// Starts showing what `element` sends. Windows come with the `share` it belongs to.
    pub fn new(name: &str, element: gst::Element, share: Option<Share>) -> Result<Self, Error> {
        let queue = make("queue")?;
        queue.set_property("max-size-buffers", 1u32);
        queue.set_property_from_str("leaky", "downstream"); // drop old frames, never build up delay
        // Graphics cards send DMABuf frames, which videocrop cannot handle: copy them to
        // normal memory first. The crop is read before that copy. A frame that needs no crop,
        // like a fullscreen window, reaches GTK in that same memory, and GTK then draws
        // anything but RGBA in wrong colours.
        let rgba = caps_filter("video/x-raw(memory:GLMemory),format=RGBA")?;
        let normal_memory = caps_filter("video/x-raw")?;
        let crop = make("videocrop")?;
        let queue_src = queue.static_pad("src").expect("a queue has a src pad");
        queue_src.add_probe(gst::PadProbeType::BUFFER, {
            let crop = crop.clone();
            move |pad, info| {
                if let (Some(caps), Some(buffer)) = (pad.current_caps(), info.buffer()) {
                    crop_to_window(&caps, buffer, &crop);
                }
                gst::PadProbeReturn::Ok
            }
        });
        let sink = make("gtk4paintablesink")?;
        sink.set_property("sync", false);

        let chain = [
            element.clone(),
            queue,
            make("glupload")?,
            make("glcolorconvert")?,
            rgba,
            make("gldownload")?,
            normal_memory,
            crop,
            make("videoconvert")?,
            sink.clone(),
        ];
        let pipeline = gst::Pipeline::new();
        // Pictures are shown when they come. With a clock, a source that rested would wait for a wrong time.
        pipeline.use_clock(None::<&gst::Clock>);
        pipeline.add_many(&chain)?;
        for pair in chain.windows(2) {
            pair[0]
                .link(&pair[1])
                .map_err(|_| format!("Cannot link {} to {}", pair[0].name(), pair[1].name()))?;
        }

        let source: Self = glib::Object::builder().property("name", name).build();
        let bus = pipeline.bus().expect("a pipeline has a bus");
        let watch = bus.add_watch_local(glib::clone!(
            #[weak]
            source,
            #[upgrade_or]
            glib::ControlFlow::Break,
            move |_, message| {
                match message.view() {
                    gst::MessageView::Eos(_) => source.stop(),
                    gst::MessageView::StateChanged(change)
                        if change.current() == gst::State::Playing
                            && message.src().is_some_and(|src| src.is::<gst::Pipeline>()) =>
                    {
                        if !source.imp().started.replace(true) && source.imp().resting.get() {
                            source.apply_rest();
                        }
                    }
                    gst::MessageView::Error(error) => {
                        let debug = error.debug().unwrap_or_default();
                        // Not println, which would end the app once its terminal is closed.
                        let _ = writeln!(
                            std::io::stdout(),
                            "{}: {} ({debug})",
                            source.name(),
                            error.error()
                        );
                        let problem = format!("{} stopped: {}", source.name(), error.error());
                        source.imp().problem.replace(Some(problem));
                        source.stop();
                    }
                    _ => {}
                }
                glib::ControlFlow::Continue
            }
        ))?;
        // Starting waits for the camera or the desktop, and must not hold up what the audience sees. The sink
        // needs this thread for its first step. If starting fails, the reason arrives on the bus.
        let _ = sink.set_state(gst::State::Ready);
        pipeline.call_async(|pipeline| {
            let _ = pipeline.set_state(gst::State::Playing);
        });
        let running = Running {
            pipeline,
            element,
            _watch: watch,
            _share: share,
        };
        let picture: gdk::Paintable = sink.property("paintable");
        picture.connect_invalidate_contents(glib::clone!(
            #[weak]
            source,
            move |_| source.imp().stale.set(false)
        ));
        source.imp().sink.set(sink).expect("set only here");
        source.imp().running.replace(Some(running));
        Ok(source)
    }

    fn sink(&self) -> &gst::Element {
        self.imp().sink.get().expect("set in new")
    }

    pub fn paintable(&self) -> gdk::Paintable {
        self.sink().property("paintable")
    }

    pub fn last_sample(&self) -> Option<gst::Sample> {
        self.sink().property("last-sample")
    }

    /// Asks the desktop for new frames, or tells it not to make any. The last picture stays.
    pub fn set_live(&self, live: bool) {
        let state = self.imp();
        if state.resting.replace(!live) != live {
            return;
        }
        state.stale.set(true);
        if state.started.get() {
            self.apply_rest();
        }
    }

    fn apply_rest(&self) {
        if let Some(Running { element, .. }) = &*self.imp().running.borrow() {
            // Only the element: a pipeline that pauses would keep a frame and show it again later.
            let _ = element.set_state(if self.imp().resting.get() {
                gst::State::Paused
            } else {
                gst::State::Playing
            });
        }
    }

    /// Whether its picture is not from before it rested.
    pub fn is_fresh(&self) -> bool {
        !self.imp().stale.get()
    }

    /// Waits for a new picture, but not for long: some windows send none until they change.
    pub async fn next_picture(&self) {
        let (wait, arrived) = abortable(glib::timeout_future(Duration::from_millis(500)));
        let changes = glib::SignalGroup::new::<gdk::Paintable>();
        changes.connect_local("invalidate-contents", false, move |_| {
            arrived.abort();
            None
        });
        changes.set_target(Some(&self.paintable()));
        let _ = wait.await;
        self.imp().stale.set(false);
    }

    pub fn stop(&self) {
        let running = self.imp().running.take();
        if running.is_some() {
            drop(running);
            self.emit_by_name::<()>("ended", &[]);
        }
    }

    pub fn problem(&self) -> Option<String> {
        self.imp().problem.borrow().clone()
    }

    pub fn connect_ended(&self, run: impl Fn(&Self) + 'static) {
        self.connect_closure(
            "ended",
            false,
            glib::closure_local!(move |source: &Self| run(source)),
        );
    }
}

pub fn make(name: &str) -> Result<gst::Element, Error> {
    let element = gst::ElementFactory::make(name).build();
    element.map_err(|_| missing(name))
}

pub fn missing(element: &str) -> Error {
    format!("GStreamer plugin {element} is missing").into()
}

fn caps_filter(caps: &str) -> Result<gst::Element, Error> {
    let filter = make("capsfilter")?;
    filter.set_property_from_str("caps", caps);
    Ok(filter)
}

/// GNOME sends a screen-sized picture with the window in a corner, and says in each frame
/// how large the window really is. Sets the crop to match.
fn crop_to_window(caps: &gst::Caps, buffer: &gst::BufferRef, crop: &gst::Element) {
    let (Some(meta), Some(frame)) = (buffer.meta::<VideoCropMeta>(), caps.structure(0)) else {
        return;
    };
    let (Ok(frame_width), Ok(frame_height)) =
        (frame.get::<i32>("width"), frame.get::<i32>("height"))
    else {
        return;
    };
    let (x, y, width, height) = meta.rect();
    let [x, y, width, height] = [x, y, width, height].map(|side| side as i32);
    let sides = [
        ("left", x),
        ("top", y),
        ("right", frame_width - x - width),
        ("bottom", frame_height - y - height),
    ];
    if width > 0 && height > 0 && sides.iter().all(|(_, value)| *value >= 0) {
        for (side, value) in sides {
            if crop.property::<i32>(side) != value {
                crop.set_property(side, value);
            }
        }
    }
}

pub struct Devices {
    pub cameras: Vec<gst::Device>,
    pub microphones: Vec<gst::Device>,
}

/// Looks at everything that is connected, which can take a while.
pub fn list_devices() -> Devices {
    let monitor = gst::DeviceMonitor::new();
    let kinds = ["Video/Source", "Audio/Source"];
    for kind in kinds {
        monitor.add_filter(Some(kind), None);
    }
    let _ = monitor.start(); // without device providers the list is just empty
    let devices = monitor.devices();
    monitor.stop();
    let [cameras, microphones] = kinds.map(|kind| {
        let mut found: Vec<gst::Device> = Vec::new();
        for device in devices.iter().filter(|device| device.has_classes(kind)) {
            if can_record(device) && !found.iter().any(|other| is_same(other, device)) {
                found.push(device.clone());
            }
        }
        found
    });
    Devices {
        cameras,
        microphones,
    }
}

fn can_record(device: &gst::Device) -> bool {
    let class = device
        .properties()
        .and_then(|p| p.get::<String>("device.class").ok());
    if class.as_deref() == Some("monitor") {
        return false; // speaker loopback, not a microphone
    }
    // Some virtual devices are outputs in disguise.
    device
        .create_element(None)
        .is_ok_and(|element| !element.src_pads().is_empty())
}

/// One camera can be found in two ways, and two equal cameras share a display name. Only PipeWire tells those apart.
fn is_same(one: &gst::Device, other: &gst::Device) -> bool {
    let node = |device: &gst::Device| device.properties()?.get::<String>("node.name").ok();
    match (node(one), node(other)) {
        (Some(one), Some(other)) => one == other,
        _ => one.display_name() == other.display_name(),
    }
}

/// What to call each device: equal names get a number.
pub fn device_names(devices: &[gst::Device]) -> Vec<String> {
    number_equal(devices.iter().map(|device| device.display_name().into()))
}

fn number_equal(names: impl Iterator<Item = String>) -> Vec<String> {
    let mut plain: Vec<String> = Vec::new();
    names
        .map(|name| {
            let before = plain.iter().filter(|other| **other == name).count();
            plain.push(name.clone());
            match before {
                0 => name,
                _ => format!("{name} ({})", before + 1),
            }
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use std::rc::Rc;
    use std::time::Instant;

    use gtk::prelude::*;

    use super::*;

    #[test]
    fn equal_devices_get_a_number() {
        let names = ["Cam", "Mic", "Cam", "Cam"].map(str::to_owned);
        let numbered = number_equal(names.into_iter());
        assert_eq!(numbered, ["Cam", "Mic", "Cam (2)", "Cam (3)"]);
    }

    const RED: [u8; 3] = [255, 0, 0];
    const BLUE: [u8; 3] = [0, 0, 255];

    fn element(description: &str) -> gst::Bin {
        gst::init().unwrap();
        gst::parse::bin_from_description(description, true).unwrap()
    }

    /// Waits for the first frame and draws it at its own size, as the audience would see it.
    /// Returns that size and the colours in the picture.
    fn drawn(source: &Source) -> ((i32, i32), Vec<[u8; 3]>) {
        let paintable = source.paintable();
        let end = Instant::now() + Duration::from_secs(10);
        while paintable.intrinsic_width() == 0 {
            assert!(Instant::now() < end, "no frame arrived");
            glib::MainContext::default().iteration(false);
            std::thread::sleep(Duration::from_millis(5));
        }
        let (width, height) = (paintable.intrinsic_width(), paintable.intrinsic_height());
        let snapshot = gtk::Snapshot::new();
        paintable.snapshot(&snapshot, width.into(), height.into());
        let renderer = gtk::gsk::GLRenderer::new();
        renderer.realize(gdk::Surface::NONE).unwrap();
        let texture = renderer.render_texture(snapshot.to_node().unwrap(), None);
        let mut downloader = gdk::TextureDownloader::new(&texture);
        downloader.set_format(gdk::MemoryFormat::R8g8b8);
        let (bytes, stride) = downloader.download_bytes();
        renderer.unrealize();
        let rows = bytes.chunks(stride).map(|row| &row[..width as usize * 3]);
        let mut colours: Vec<_> = rows
            .flat_map(|row| row.as_chunks::<3>().0.to_vec())
            .collect();
        colours.sort();
        colours.dedup();
        ((width, height), colours)
    }

    /// A red window of 64x40 in the corner of a blue screen, like GNOME sends it.
    fn window_in_screen(memory: &str) -> gst::Element {
        let bin = element(&format!(
            "appsrc name=screen format=time caps=video/x-raw,format=RGBA,width=160,height=120,framerate=0/1 \
             ! {memory} ! identity name=out"
        ));
        let mut screen = Vec::new();
        for (row, column) in (0..120).flat_map(|row| (0..160).map(move |column| (row, column))) {
            screen.extend(if row < 40 && column < 64 { RED } else { BLUE });
            screen.push(255);
        }
        let out = bin.by_name("out").unwrap().static_pad("src").unwrap();
        out.add_probe(gst::PadProbeType::BUFFER, |_, info| {
            VideoCropMeta::add(info.buffer_mut().unwrap().make_mut(), (0, 0, 64, 40));
            gst::PadProbeReturn::Ok
        });
        let appsrc = bin.by_name("screen").unwrap();
        let buffer = gst::Buffer::from_slice(screen);
        appsrc.connect_closure(
            "need-data",
            false,
            glib::closure!(move |appsrc: &gst::Element, _: u32| {
                let _ = appsrc.emit_by_name::<gst::FlowReturn>("push-buffer", &[&buffer]);
            }),
        );
        bin.upcast()
    }

    fn shows_only_the_window(memory: &str) {
        let source = Source::new("Window", window_in_screen(memory), None).unwrap();
        let (size, colours) = drawn(&source);
        source.stop();
        assert_eq!(size, (64, 40));
        assert_eq!(colours, [RED]);
    }

    #[gtk::test]
    fn a_window_is_cut_out_of_the_screen() {
        shows_only_the_window("identity");
    }

    /// Real cards send DMABuf frames. Software GL cannot make those, but its own frames
    /// cannot be cropped before the same copy to normal memory either.
    #[gtk::test]
    fn a_window_is_cut_out_of_a_screen_in_graphics_memory() {
        shows_only_the_window("glupload ! glcolorconvert");
    }

    /// The colours the audience sees when a source sends nothing but `argb`.
    fn colours_of(format: &str, argb: &str) -> Vec<[u8; 3]> {
        let picture = element(&format!(
            "videotestsrc is-live=true pattern=solid-color foreground-color={argb} \
             ! video/x-raw,format={format},width=160,height=120 ! identity"
        ));
        let source = Source::new("Picture", picture.upcast(), None).unwrap();
        let (_, colours) = drawn(&source);
        source.stop();
        colours
    }

    #[gtk::test]
    fn a_fullscreen_window_keeps_its_colours() {
        assert_eq!(colours_of("BGRx", "0xffff0000"), [RED]);
    }

    #[gtk::test]
    fn a_yuv_camera_keeps_its_colours() {
        let colours = colours_of("YUY2", "0xffff00ff");
        let magenta = |[red, green, blue]: &[u8; 3]| *red > 245 && *green < 10 && *blue > 245;
        assert!(colours.iter().all(magenta), "{colours:?}");
    }

    #[gtk::test]
    fn a_source_ends_once() {
        let source = Source::new(
            "Camera",
            element("videotestsrc is-live=true").upcast(),
            None,
        )
        .unwrap();
        let ended = Rc::new(Cell::new(0));
        source.connect_ended(glib::clone!(
            #[strong]
            ended,
            move |_| ended.set(ended.get() + 1)
        ));
        source.stop();
        source.stop();
        assert_eq!(ended.get(), 1);
    }
}
