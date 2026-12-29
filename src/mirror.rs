//! What the audience sees.

use std::cell::{Cell, OnceCell, RefCell};
use std::rc::Rc;
use std::time::Duration;

use gtk::prelude::*;
use gtk::subclass::prelude::*;
use gtk::{gdk, glib, graphene};

use crate::capture::Source;

const GREY: gdk::RGBA = gdk::RGBA::new(0.6, 0.6, 0.6, 1.0);

#[derive(Default)]
pub enum Shown {
    #[default]
    Nothing,
    Live(Source),
    Frozen {
        source: Source,
        picture: gdk::Paintable,
        /// The same frame for the recorder, if one had arrived.
        sample: Option<gst::Sample>,
    },
}

/// Largest centred rectangle with the content's shape: (x, y, width, height).
fn fit(area: (i32, i32), content: (i32, i32)) -> Option<(f64, f64, f64, f64)> {
    if [area.0, area.1, content.0, content.1]
        .into_iter()
        .any(|side| side <= 0)
    {
        return None;
    }
    let (width, height) = (f64::from(area.0), f64::from(area.1));
    let (content_width, content_height) = (f64::from(content.0), f64::from(content.1));
    let scale = (width / content_width).min(height / content_height);
    let (w, h) = (content_width * scale, content_height * scale);
    Some(((width - w) / 2.0, (height - h) / 2.0, w, h))
}

mod imp {
    use super::*;

    #[derive(Default)]
    pub struct MirrorView {
        pub shown: RefCell<Shown>,
        pub blank: Cell<bool>,
        pub flip: Cell<bool>,
        /// Follows the picture of the shown source, to redraw when it changes.
        pub changes: OnceCell<glib::SignalGroup>,
    }

    #[glib::object_subclass]
    impl ObjectSubclass for MirrorView {
        const NAME: &'static str = "WindowPresenterMirrorView";
        type Type = super::MirrorView;
        type ParentType = gtk::Widget;
    }

    impl ObjectImpl for MirrorView {
        fn constructed(&self) {
            self.parent_constructed();
            let view = self.obj();
            view.set_hexpand(true);
            view.set_vexpand(true);
            view.set_overflow(gtk::Overflow::Hidden);
            let changes = glib::SignalGroup::new::<gdk::Paintable>();
            for signal in ["invalidate-contents", "invalidate-size"] {
                let view = view.downgrade();
                changes.connect_local(signal, false, move |_| {
                    if let Some(view) = view.upgrade() {
                        view.queue_draw();
                    }
                    None
                });
            }
            self.changes.set(changes).expect("constructed runs once");
        }
    }

    impl WidgetImpl for MirrorView {
        fn snapshot(&self, snapshot: &gtk::Snapshot) {
            let view = self.obj();
            let (width, height) = (view.width(), view.height());
            let all = graphene::Rect::new(0.0, 0.0, width as f32, height as f32);
            snapshot.append_color(&gdk::RGBA::BLACK, &all);
            if self.blank.get() {
                return;
            }
            let picture = match &*self.shown.borrow() {
                Shown::Nothing => {
                    let text = view.create_pango_layout(Some("Sharing stopped"));
                    let (text_width, text_height) = text.pixel_size();
                    snapshot.translate(&graphene::Point::new(
                        (width - text_width) as f32 / 2.0,
                        (height - text_height) as f32 / 2.0,
                    ));
                    snapshot.append_layout(&text, &GREY);
                    return;
                }
                Shown::Live(source) => source.paintable(),
                Shown::Frozen { picture, .. } => picture.clone(),
            };
            let content = (picture.intrinsic_width(), picture.intrinsic_height());
            let Some((x, y, w, h)) = fit((width, height), content) else {
                return;
            };
            if self.flip.get() {
                snapshot.translate(&graphene::Point::new(width as f32, 0.0));
                snapshot.scale(-1.0, 1.0);
            }
            snapshot.translate(&graphene::Point::new(x as f32, y as f32));
            picture.snapshot(snapshot, w, h);
        }
    }
}

glib::wrapper! {
    pub struct MirrorView(ObjectSubclass<imp::MirrorView>)
        @extends gtk::Widget,
        @implements gtk::Accessible, gtk::Buildable, gtk::ConstraintTarget;
}

impl MirrorView {
    pub fn new() -> Self {
        glib::Object::new()
    }

    pub fn show_source(&self, source: Option<&Source>) {
        let changes = self.imp().changes.get().expect("set in constructed");
        changes.set_target(source.map(Source::paintable).as_ref());
        let shown = source.map_or(Shown::Nothing, |source| Shown::Live(source.clone()));
        self.imp().shown.replace(shown);
        self.queue_draw();
    }

    pub fn source(&self) -> Option<Source> {
        match &*self.imp().shown.borrow() {
            Shown::Nothing => None,
            Shown::Live(source) | Shown::Frozen { source, .. } => Some(source.clone()),
        }
    }

    pub fn set_frozen(&self, frozen: bool) {
        let shown = match (self.imp().shown.take(), frozen) {
            (Shown::Live(source), true) => Shown::Frozen {
                picture: source.paintable().current_image(),
                sample: source.last_sample(),
                source,
            },
            (Shown::Frozen { source, .. }, false) => Shown::Live(source),
            (shown, _) => shown,
        };
        self.imp().shown.replace(shown);
        self.queue_draw();
    }

    pub fn set_blank(&self, blank: bool) {
        self.imp().blank.set(blank);
        self.queue_draw();
    }

    pub fn is_flipped(&self) -> bool {
        self.imp().flip.get()
    }

    pub fn set_flip(&self, flip: bool) {
        self.imp().flip.set(flip);
        self.queue_draw();
    }

    /// The frame on screen for the recorder, or `None` when it is black.
    pub fn current_sample(&self) -> Option<gst::Sample> {
        if self.imp().blank.get() {
            return None;
        }
        match &*self.imp().shown.borrow() {
            Shown::Nothing => None,
            Shown::Live(source) => source.last_sample(),
            Shown::Frozen { sample, .. } => sample.clone(),
        }
    }
}

/// The window on the projector. A double click switches full screen on and off.
pub fn mirror_window(view: &MirrorView) -> gtk::Window {
    let window = gtk::Window::builder()
        .title("Presented window")
        .default_width(960)
        .default_height(540)
        .child(view)
        .build();
    hide_resting_cursor(&window);
    let click = gtk::GestureClick::new();
    click.connect_pressed(glib::clone!(
        #[weak]
        window,
        move |_, presses, _, _| {
            if presses == 2 {
                if window.is_fullscreen() {
                    window.unfullscreen();
                } else {
                    window.fullscreen();
                }
            }
        }
    ));
    window.add_controller(click);
    window
}

/// The arrow only disappears once it rests, so that a presenter who strays onto the projector sees where it is.
fn hide_resting_cursor(window: &gtk::Window) {
    let resting: Rc<RefCell<Option<glib::SourceId>>> = Rc::default();
    let place = Cell::new((-1.0, -1.0));
    let motion = gtk::EventControllerMotion::new();
    let moved = Rc::new(glib::clone!(
        #[weak]
        window,
        move |x: f64, y: f64| {
            if place.replace((x, y)) == (x, y) {
                return; // GTK also reports a still pointer when the picture under it changes
            }
            window.set_cursor(None);
            if let Some(timer) = resting.take() {
                timer.remove();
            }
            let hide = glib::clone!(
                #[strong]
                resting,
                #[weak]
                window,
                move || {
                    resting.take();
                    if window.is_fullscreen() {
                        window.set_cursor_from_name(Some("none"));
                    }
                }
            );
            let timer = glib::timeout_add_local_once(Duration::from_secs(2), hide);
            resting.replace(Some(timer));
        }
    ));
    let entered = moved.clone();
    motion.connect_enter(move |_, x, y| entered(x, y));
    motion.connect_motion(move |_, x, y| moved(x, y));
    window.add_controller(motion);
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_picture_keeps_its_shape_and_is_centred() {
        let screen = (1920, 1080);
        assert_eq!(fit(screen, screen), Some((0.0, 0.0, 1920.0, 1080.0)));
        assert_eq!(fit(screen, (500, 1000)), Some((690.0, 0.0, 540.0, 1080.0)));
        assert_eq!(fit(screen, (0, 0)), None);
    }
}
