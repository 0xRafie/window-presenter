//! The control window on the presenter's own screen.

use std::cell::{Cell, OnceCell, RefCell};
use std::io::Write as _;
use std::path::Path;
use std::rc::Rc;
use std::time::{Duration, Instant};

use adw::prelude::*;
use gst::prelude::DeviceExt as _;
use gtk::{gdk, gio, glib};

use crate::Error;
use crate::capture::{Devices, Source, device_names, list_devices};
use crate::mirror::{MirrorView, mirror_window};
use crate::portal::Picker;
use crate::recorder::{Frame, Microphone, Recorder};

const BUILT_IN: [&str; 3] = ["eDP", "LVDS", "DSI"];
/// Keeps the projector picture in place while the GNOME overview is open. The RPM installs it, see extension/.
const EXTENSION: &str = "window-presenter@0xrafie.github.io";
const CSS: &str = "
.source { padding: 8px; border-radius: 12px; border: 3px solid transparent; }
.source.chosen { border-color: @accent_color; }
.source.live { border-color: @success_color; }
.source picture, .preview { background: black; border-radius: 6px; }
.preview.off picture { opacity: 0; }
.preview label { color: white; font-weight: bold; }
.banner { padding: 10px 14px; border-radius: 12px; background: alpha(@window_fg_color, 0.08); }
.banner .light { min-width: 12px; min-height: 12px; border-radius: 6px; background: alpha(@window_fg_color, 0.5); }
.banner.live { background: alpha(@success_color, 0.25); }
.banner.live .light { background: @success_color; }
.banner.ready { background: alpha(@accent_color, 0.2); }
.banner.ready .light { background: @accent_color; }
.banner.attention { background: alpha(@warning_color, 0.25); }
.banner.attention .light { background: @warning_color; }
.present, .stop { padding: 6px 18px; border-radius: 99px; color: white; }
.present { background: #3584e4; }
.present:hover { background: #62a0ea; }
.stop { background: #e01b24; }
.stop:hover { background: #ed333b; }
";

/// What a card stands for.
#[derive(Clone, Copy, PartialEq)]
enum Kind {
    Window,
    Screen,
    Camera,
}

impl Kind {
    fn icon(self) -> &'static str {
        match self {
            Self::Window => "focus-windows-symbolic",
            Self::Screen => "video-display-symbolic",
            Self::Camera => "camera-web-symbolic",
        }
    }

    fn promise(self) -> &'static str {
        match self {
            Self::Window => "The audience sees only this window. Click another one to switch.",
            Self::Screen => {
                "Careful: the audience sees everything on it, also your notes and notifications."
            }
            Self::Camera => "The audience sees only this camera. Click another card to switch.",
        }
    }
}

fn is_external(connector: &str) -> bool {
    !BUILT_IN.iter().any(|name| connector.starts_with(name))
}

fn short(name: &str) -> String {
    if name.chars().count() <= 24 {
        name.to_owned()
    } else {
        name.chars().take(23).chain(['…']).collect()
    }
}

/// A live picture that keeps this size, whatever the size of what it shows.
fn picture(paintable: &impl IsA<gdk::Paintable>, (width, height): (i32, i32)) -> gtk::Overlay {
    let space = gtk::Box::builder()
        .width_request(width)
        .height_request(height)
        .build();
    let overlay = gtk::Overlay::builder().child(&space).build();
    overlay.add_overlay(&gtk::Picture::for_paintable(paintable));
    overlay
}

/// What a screen is called. It keeps this when it is unplugged and comes back, unlike its `gdk::Monitor`.
type Name = (String, String);

fn name_of(screen: &gdk::Monitor) -> Option<Name> {
    let model = screen.model().unwrap_or_default();
    Some((screen.connector()?.into(), model.into()))
}

/// The projector that went away, or one that was never there before. Not the presenter's own screen, which may come
/// back first when both hang on one dock. `None` in `screens` has no name yet.
fn returning<T: PartialEq>(
    screens: &[Option<T>],
    projector: &T,
    known: &[T],
    external: impl Fn(&T) -> bool,
) -> Option<usize> {
    let find = |wanted: &dyn Fn(&T) -> bool| {
        let mut names = screens.iter();
        names.position(|name| name.as_ref().is_some_and(wanted))
    };
    find(&|name| name == projector)
        .or_else(|| find(&|name| external(name) && !known.contains(name)))
}

/// Which screen the audience gets, or `None` for an ordinary window. `chosen` was picked by hand, and `own` has the
/// control window on it.
fn default_screen<T: PartialEq>(
    screens: &[T],
    chosen: Option<&T>,
    own: Option<&T>,
    external: impl Fn(&T) -> bool,
) -> Option<usize> {
    let still_there = chosen.and_then(|chosen| screens.iter().position(|s| s == chosen));
    if still_there.is_some() || screens.len() < 2 {
        return still_there; // never cover the presenter's only screen by default
    }
    let mut others: Vec<usize> = (0..screens.len())
        .filter(|&index| external(&screens[index]))
        .collect();
    if others.len() > 1 {
        others.retain(|&index| Some(&screens[index]) != own);
    }
    // With several left, any choice could be the wrong one, so the presenter makes it.
    match others[..] {
        [only] => Some(only),
        _ => None,
    }
}

/// Something to show: live preview, editable name, its number key, remove button.
struct Card {
    source: Source,
    kind: Kind,
    number: gtk::Label,
    child: gtk::FlowBoxChild,
    frame: gtk::Box,
}

impl Card {
    fn new(source: &Source, kind: Kind) -> Self {
        let picture = picture(&source.paintable(), (240, 135));
        let name = gtk::EditableLabel::builder()
            .hexpand(true)
            .tooltip_text("Double-click to rename")
            .build();
        source
            .bind_property("name", &name, "text")
            .bidirectional()
            .sync_create()
            .build();
        let remove = gtk::Button::builder()
            .icon_name("user-trash-symbolic")
            .has_frame(false)
            .tooltip_text("Remove")
            .build();
        remove.connect_clicked(glib::clone!(
            #[weak]
            source,
            move |_| source.stop()
        ));
        let number = gtk::Label::builder().css_classes(["dim-label"]).build();
        let row = gtk::Box::builder().spacing(6).build();
        row.append(&gtk::Image::from_icon_name(kind.icon()));
        row.append(&name);
        row.append(&number);
        row.append(&remove);
        let frame = gtk::Box::builder()
            .orientation(gtk::Orientation::Vertical)
            .spacing(4)
            .css_classes(["source"])
            .build();
        frame.append(&picture);
        frame.append(&row);
        let child = gtk::FlowBoxChild::builder()
            .child(&frame)
            .tooltip_text("Click to show this to the audience")
            .build();
        // The label alone would start renaming at the first click. A card is only chosen once no second click can
        // follow: during a presentation, renaming a private window must not show it.
        let single = Rc::new(Cell::new(false));
        let click = gtk::GestureClick::new();
        click.set_propagation_phase(gtk::PropagationPhase::Capture);
        click.connect_pressed(glib::clone!(
            #[strong]
            single,
            #[weak]
            name,
            move |click, presses, _, _| {
                single.set(presses == 1 && !name.is_editing());
                if single.get() {
                    click.set_state(gtk::EventSequenceState::Claimed);
                }
            }
        ));
        click.connect_stopped(glib::clone!(
            #[weak]
            child,
            move |_| {
                if single.take() {
                    child.activate();
                }
            }
        ));
        name.add_controller(click);
        Self {
            source: source.clone(),
            kind,
            number,
            child,
            frame,
        }
    }
}

/// The open audience window.
struct Mirror {
    window: gtk::Window,
    inhibitor: u32,
}

pub struct Control {
    app: adw::Application,
    pub window: adw::ApplicationWindow,
    windows: Picker,
    whole_screens: Picker,
    view: MirrorView,
    /// Picked while nothing is shared. The audience sees it after "Present now".
    chosen: RefCell<Option<Source>>,
    mirror: RefCell<Option<Mirror>>,
    /// Shown as soon as it has a new picture.
    coming: RefCell<Option<(Source, glib::JoinHandle<()>)>>,
    /// The desktop's dialog is open. A second one at the same time can lose the choice.
    picking: Cell<bool>,
    recorder: RefCell<Option<Rc<Recorder>>>,
    /// When Present now or Stop was last clicked.
    switched: Cell<Option<Instant>>,
    /// The projector that went away while it was in use.
    dropped: RefCell<Option<Name>>,
    /// Every screen that was ever connected.
    known: RefCell<Vec<Name>>,
    /// The presenter picked the screen, so another one that is plugged in changes nothing.
    by_hand: Cell<bool>,
    /// The window waits for the recording to be finished.
    closing: Cell<bool>,
    cards: RefCell<Vec<Card>>,
    microphones: RefCell<Vec<gst::Device>>,
    monitors: gio::ListModel,
    screens: RefCell<Vec<gdk::Monitor>>,

    flow: gtk::FlowBox,
    stack: gtk::Stack,
    toasts: adw::ToastOverlay,
    devices: gtk::Box,
    mic_choice: gtk::DropDown,
    screen_choice: gtk::DropDown,
    screen_handler: OnceCell<glib::SignalHandlerId>,
    banner: gtk::Box,
    headline: gtk::Label,
    detail: gtk::Label,
    present: gtk::Button,
    stop: gtk::Button,
    preview: gtk::Overlay,
    not_sharing: gtk::Label,
    blank: gtk::ToggleButton,
    freeze: gtk::ToggleButton,
    record: gtk::ToggleButton,
    level: gtk::LevelBar,
}

impl Control {
    pub fn new(app: &adw::Application) -> Rc<Self> {
        let display = gdk::Display::default().expect("GTK has a display");
        let css = gtk::CssProvider::new();
        css.load_from_string(CSS);
        gtk::style_context_add_provider_for_display(
            &display,
            &css,
            gtk::STYLE_PROVIDER_PRIORITY_APPLICATION,
        );

        let control = Rc::new(Self {
            app: app.clone(),
            window: adw::ApplicationWindow::builder()
                .application(app)
                .title("Window Presenter")
                .default_width(900)
                .default_height(640)
                .build(),
            windows: Picker::windows(),
            whole_screens: Picker::screens(),
            view: MirrorView::new(),
            chosen: RefCell::default(),
            mirror: RefCell::default(),
            coming: RefCell::default(),
            picking: Cell::default(),
            recorder: RefCell::default(),
            switched: Cell::default(),
            dropped: RefCell::default(),
            known: RefCell::default(),
            by_hand: Cell::default(),
            closing: Cell::default(),
            cards: RefCell::default(),
            microphones: RefCell::default(),
            monitors: display.monitors(),
            screens: RefCell::default(),
            flow: gtk::FlowBox::builder()
                .selection_mode(gtk::SelectionMode::None)
                .halign(gtk::Align::Start)
                .valign(gtk::Align::Start)
                .min_children_per_line(2)
                .max_children_per_line(4)
                .margin_top(12)
                .margin_bottom(12)
                .margin_start(12)
                .margin_end(12)
                .build(),
            stack: gtk::Stack::builder().hexpand(true).build(),
            toasts: adw::ToastOverlay::new(),
            devices: gtk::Box::new(gtk::Orientation::Vertical, 6),
            mic_choice: gtk::DropDown::builder()
                .tooltip_text("Microphone for the recording")
                .build(),
            screen_choice: gtk::DropDown::builder()
                .tooltip_text("Screen the audience sees")
                .build(),
            screen_handler: OnceCell::new(),
            banner: gtk::Box::builder()
                .spacing(12)
                .css_classes(["banner"])
                .build(),
            headline: gtk::Label::builder()
                .css_classes(["title-4"])
                .ellipsize(gtk::pango::EllipsizeMode::End)
                .xalign(0.0)
                .build(),
            detail: gtk::Label::builder()
                .css_classes(["dim-label"])
                .ellipsize(gtk::pango::EllipsizeMode::End)
                .xalign(0.0)
                .build(),
            present: gtk::Button::builder()
                .label("Present now")
                .css_classes(["present"])
                .valign(gtk::Align::Center)
                .tooltip_text("Show it to the audience (Return)")
                .build(),
            stop: gtk::Button::builder()
                .label("Stop sharing")
                .css_classes(["stop"])
                .valign(gtk::Align::Center)
                .tooltip_text("Close the projector view (Esc)")
                .build(),
            preview: gtk::Overlay::builder()
                .css_classes(["preview"])
                .overflow(gtk::Overflow::Hidden)
                .build(),
            not_sharing: gtk::Label::new(Some("Not sharing")),
            blank: gtk::ToggleButton::builder()
                .label("Black")
                .tooltip_text("Hide everything (B)")
                .build(),
            freeze: gtk::ToggleButton::builder()
                .label("Freeze")
                .tooltip_text("Hold this picture (F)")
                .build(),
            record: gtk::ToggleButton::builder()
                .icon_name("media-record-symbolic")
                .build(),
            level: gtk::LevelBar::new(),
        });
        control.window.set_content(Some(&control.content()));
        control.add_shortcuts(control.window.upcast_ref());
        control.add_return_key();
        control.monitors.connect_items_changed(glib::clone!(
            #[weak]
            control,
            move |monitors, position, _, added| {
                // The name of a new screen arrives a moment after the screen.
                let new = monitors.iter::<gdk::Monitor>().flatten();
                for screen in new.skip(position as usize).take(added as usize) {
                    for detail in ["connector", "model"] {
                        let refresh = glib::clone!(
                            #[weak]
                            control,
                            move |_: &gdk::Monitor, _: &glib::ParamSpec| control.refresh_screens()
                        );
                        screen.connect_notify_local(Some(detail), refresh);
                    }
                }
                control.refresh_screens();
            }
        ));
        // Only now it is known which screen is the presenter's own.
        control.window.connect_map(glib::clone!(
            #[weak]
            control,
            move |window| {
                let Some(surface) = window.surface() else {
                    return;
                };
                let first = Cell::new(true);
                surface.connect_enter_monitor(glib::clone!(
                    #[weak]
                    control,
                    move |_, _| {
                        if first.replace(false) {
                            control.refresh_screens();
                        }
                    }
                ));
            }
        ));
        // Once the window is there: looking for devices would hold it up.
        control.window.add_tick_callback(glib::clone!(
            #[weak]
            control,
            #[upgrade_or]
            glib::ControlFlow::Break,
            move |_, _| {
                glib::idle_add_local_once(move || control.refresh_devices());
                glib::ControlFlow::Break
            }
        ));
        control.refresh_screens();
        control.refresh_state();
        control.window.connect_close_request(glib::clone!(
            #[weak]
            control,
            #[upgrade_or]
            glib::Propagation::Proceed,
            move |_| control.on_close()
        ));
        control.enable_extension();
        control
    }

    // --- layout -----------------------------------------------------------

    fn content(self: &Rc<Self>) -> adw::ToolbarView {
        self.flow.connect_child_activated(glib::clone!(
            #[weak(rename_to = control)]
            self,
            move |_, child| control.choose_card(child.index() as usize)
        ));
        let empty = adw::StatusPage::builder()
            .icon_name("video-display-symbolic")
            .title("Nothing to show yet")
            .description(
                "Add each window you may want to show, then press Present now. \
                 Everything else on this laptop stays private.",
            )
            .build();
        self.stack.add_named(&empty, Some("empty"));
        let sources = gtk::ScrolledWindow::builder()
            .child(&self.flow)
            .hscrollbar_policy(gtk::PolicyType::Never)
            .build();
        self.stack.add_named(&sources, Some("sources"));
        self.stack.set_vexpand(true);

        let add = gtk::Box::builder().spacing(8).margin_start(12).build();
        for (label, style, kind) in [
            ("Add window…", Some("suggested-action"), Kind::Window),
            ("Add screen…", None, Kind::Screen),
        ] {
            let button = gtk::Button::with_label(label);
            style.inspect(|style| button.add_css_class(style));
            button.connect_clicked(glib::clone!(
                #[weak(rename_to = control)]
                self,
                move |_| control.pick(kind)
            ));
            add.append(&button);
        }
        let right = gtk::Box::new(gtk::Orientation::Vertical, 0);
        right.append(&add);
        right.append(&self.stack);

        let columns = gtk::Box::builder().vexpand(true).build();
        columns.append(&self.side());
        columns.append(&right);
        let body = gtk::Box::builder()
            .orientation(gtk::Orientation::Vertical)
            .spacing(14)
            .margin_start(16)
            .margin_end(16)
            .margin_bottom(16)
            .build();
        body.append(self.status_bar());
        body.append(&columns);
        self.toasts.set_child(Some(&body));

        let view = adw::ToolbarView::builder().content(&self.toasts).build();
        view.add_top_bar(&adw::HeaderBar::new());
        view
    }

    /// Always tells whether the audience sees something, and what to do or expect.
    fn status_bar(self: &Rc<Self>) -> &gtk::Box {
        let light = gtk::Box::builder()
            .css_classes(["light"])
            .valign(gtk::Align::Center)
            .build();
        let text = gtk::Box::builder()
            .orientation(gtk::Orientation::Vertical)
            .hexpand(true)
            .build();
        text.append(&self.headline);
        text.append(&self.detail);
        self.stop.connect_clicked(glib::clone!(
            #[weak(rename_to = control)]
            self,
            move |_| {
                if !control.is_double_click() {
                    control.stop_sharing();
                }
            }
        ));
        self.banner.append(&light);
        self.banner.append(&text);
        self.present.connect_clicked(glib::clone!(
            #[weak(rename_to = control)]
            self,
            move |_| {
                if !control.is_double_click() {
                    control.present_chosen();
                }
            }
        ));
        self.banner.append(&self.present);
        self.banner.append(&self.stop);
        &self.banner
    }

    /// Present now and Stop take each other's place, so the second half of a double click would undo the first.
    fn is_double_click(&self) -> bool {
        let last = self.switched.replace(Some(Instant::now()));
        last.is_some_and(|last| last.elapsed() < Duration::from_millis(500))
    }

    /// The left column: what the audience sees and everything that changes it.
    fn side(self: &Rc<Self>) -> gtk::Box {
        let heading = |text: &str| {
            gtk::Label::builder()
                .label(text)
                .css_classes(["heading"])
                .xalign(0.0)
                .hexpand(true)
                .build()
        };
        let audience = gtk::WidgetPaintable::new(Some(&self.view));
        self.preview
            .set_child(Some(&picture(&audience, (272, 153))));
        self.preview.add_overlay(&self.not_sharing);

        let handler = self.screen_choice.connect_selected_notify(glib::clone!(
            #[weak(rename_to = control)]
            self,
            move |_| {
                control.dropped.take();
                control.by_hand.set(true);
                control.place_mirror();
                control.refresh_state();
            }
        ));
        self.screen_handler.set(handler).expect("set only here");
        let flip = gtk::ToggleButton::builder()
            .label("Flip")
            .tooltip_text("Mirror left and right")
            .build();
        for (button, run) in [
            (
                &self.blank,
                (|control, active| {
                    control.view.set_blank(active);
                    control.refresh_state();
                }) as fn(&Rc<Self>, bool),
            ),
            (&self.freeze, |control, active| {
                control.view.set_frozen(active);
                control.refresh_state();
            }),
            (&flip, |control, active| control.view.set_flip(active)),
            (&self.record, Self::on_record),
        ] {
            button.connect_toggled(glib::clone!(
                #[weak(rename_to = control)]
                self,
                move |button| run(&control, button.is_active())
            ));
        }
        let buttons = gtk::Box::builder().spacing(8).homogeneous(true).build();
        for button in [&self.blank, &self.freeze, &flip] {
            buttons.append(button);
        }

        let refresh = gtk::Button::builder()
            .icon_name("view-refresh-symbolic")
            .has_frame(false)
            .tooltip_text("Look for cameras again")
            .build();
        refresh.connect_clicked(glib::clone!(
            #[weak(rename_to = control)]
            self,
            move |_| control.refresh_devices()
        ));
        let cameras = gtk::Box::default();
        cameras.append(&heading("Cameras"));
        cameras.append(&refresh);

        self.mic_choice.set_hexpand(true);
        let recording = gtk::Box::builder().spacing(8).build();
        recording.append(&self.record);
        recording.append(&self.mic_choice);

        let side = gtk::Box::builder()
            .orientation(gtk::Orientation::Vertical)
            .spacing(10)
            .hexpand(false) // the headings' hexpand would widen the whole column
            .build();
        side.append(&heading("What the audience sees"));
        side.append(&self.preview);
        side.append(&buttons);
        side.append(&self.screen_choice);
        side.append(&cameras);
        side.append(&self.devices);
        side.append(&heading("Recording"));
        side.append(&recording);
        side.append(&self.level);
        side
    }

    /// Same keys in both windows, since either one may have the focus.
    fn add_shortcuts(self: &Rc<Self>, window: &gtk::Window) {
        let keys = gtk::ShortcutController::new();
        keys.set_scope(gtk::ShortcutScope::Global);
        let black = unless_typing(|control| {
            if control.blank.is_sensitive() {
                control.blank.set_active(!control.blank.is_active());
            }
        });
        keys.add_shortcut(self.shortcut("b", black));
        let freeze = unless_typing(|control| {
            control.freeze.activate();
        });
        keys.add_shortcut(self.shortcut("f", freeze));
        for number in 1..=9 {
            let show = unless_typing(move |control| control.choose_card(number - 1));
            keys.add_shortcut(self.shortcut(&number.to_string(), show));
        }
        keys.add_shortcut(self.shortcut("Escape", unless_typing(|control| control.stop_sharing())));
        window.add_controller(keys);
    }

    /// Return is Present now, also on a card, which would otherwise only choose itself again.
    fn add_return_key(self: &Rc<Self>) {
        let action = gtk::CallbackAction::new(glib::clone!(
            #[weak(rename_to = control)]
            self,
            #[upgrade_or]
            glib::Propagation::Proceed,
            move |_, _| {
                let focus = gtk::prelude::GtkWindowExt::focus(&control.window);
                let card = control.chosen_card();
                // On another card, Return chooses that one first.
                let elsewhere = focus.is_some_and(|widget| card.is_none_or(|card| widget != card));
                if elsewhere || !control.present.is_sensitive() || !control.present.is_visible() {
                    return glib::Propagation::Proceed;
                }
                control.present_chosen();
                glib::Propagation::Stop
            }
        ));
        let keys = gtk::ShortcutController::new();
        keys.set_propagation_phase(gtk::PropagationPhase::Capture);
        keys.add_shortcut(gtk::Shortcut::new(
            gtk::ShortcutTrigger::parse_string("Return"),
            Some(action),
        ));
        self.window.add_controller(keys);
    }

    fn shortcut(
        self: &Rc<Self>,
        key: &str,
        run: impl Fn(&Rc<Self>, &gtk::Widget) + 'static,
    ) -> gtk::Shortcut {
        let action = gtk::CallbackAction::new(glib::clone!(
            #[weak(rename_to = control)]
            self,
            #[upgrade_or]
            glib::Propagation::Proceed,
            move |window, _| {
                run(&control, window);
                glib::Propagation::Stop
            }
        ));
        gtk::Shortcut::new(gtk::ShortcutTrigger::parse_string(key), Some(action))
    }

    fn refresh_devices(self: &Rc<Self>) {
        while let Some(child) = self.devices.first_child() {
            self.devices.remove(&child);
        }
        let Devices {
            cameras,
            microphones,
        } = list_devices();
        if cameras.is_empty() {
            let none = gtk::Label::builder()
                .label("None found")
                .css_classes(["dim-label"])
                .xalign(0.0)
                .build();
            self.devices.append(&none);
        }
        for (camera, name) in cameras.iter().cloned().zip(device_names(&cameras)) {
            let button = gtk::Button::with_label(&name);
            if let Some(label) = button.child().and_downcast::<gtk::Label>() {
                label.set_ellipsize(gtk::pango::EllipsizeMode::End);
            }
            button.connect_clicked(glib::clone!(
                #[weak(rename_to = control)]
                self,
                move |_| control.add_camera(&camera, &name)
            ));
            self.devices.append(&button);
        }
        let mut names: Vec<_> = device_names(&microphones)
            .iter()
            .map(|name| short(name))
            .collect();
        names.push("No microphone".to_owned());
        self.microphones.replace(microphones);
        self.mic_choice
            .set_model(Some(&gtk::StringList::from_iter(names)));
    }

    fn refresh_screens(&self) {
        let chosen = self.screen();
        let screens: Vec<gdk::Monitor> = self.monitors.iter().flatten().collect();
        let external =
            |screen: &gdk::Monitor| screen.connector().is_some_and(|name| is_external(&name));
        let mut names: Vec<_> = screens
            .iter()
            .map(|screen| {
                if screen.connector().is_some() && !external(screen) {
                    return "This laptop".to_owned();
                }
                let model = screen.model().filter(|model| !model.is_empty());
                let model = model.as_deref().unwrap_or("Screen");
                // A screen that was only just plugged in has no name yet.
                match screen.connector() {
                    Some(connector) => short(&format!("{connector} · {model}")),
                    None => short(model),
                }
            })
            .collect();
        names.push("Try without a projector".to_owned());
        let in_a_window = screens.len();
        let sharing = self.mirror.borrow().is_some();
        let found: Vec<Option<Name>> = screens.iter().map(name_of).collect();
        let position = |chosen: &gdk::Monitor| screens.iter().position(|screen| screen == chosen);
        let there = chosen.as_ref().and_then(position);
        if there.is_none() {
            self.by_hand.set(false);
        }
        let selected = if sharing {
            let gone = chosen.as_ref().filter(|_| there.is_none());
            if let Some(name) = gone.and_then(name_of) {
                self.dropped.replace(Some(name));
            }
            // Another screen could be the presenter's own, so this waits for the projector. Without one, trying it
            // out must not turn into the real thing just because a projector is plugged in.
            there.or_else(|| {
                let dropped = self.dropped.borrow();
                let known = self.known.borrow();
                returning(&found, dropped.as_ref()?, &known, |name| {
                    is_external(&name.0)
                })
            })
        } else {
            let own = self.window.surface();
            let own = own.and_then(|own| own.display().monitor_at_surface(&own));
            let chosen = chosen.filter(|_| self.by_hand.get());
            default_screen(&screens, chosen.as_ref(), own.as_ref(), external)
        };
        if selected.is_some() {
            self.dropped.take();
        }
        let mut known = self.known.borrow_mut();
        for name in found.into_iter().flatten() {
            if !known.contains(&name) {
                known.push(name);
            }
        }
        drop(known);
        let selected = selected.unwrap_or(in_a_window);
        self.screens.replace(screens);

        // A new list briefly selects its first entry, often the laptop itself.
        let handler = self.screen_handler.get().expect("set in controls");
        self.screen_choice.block_signal(handler);
        self.screen_choice
            .set_model(Some(&gtk::StringList::from_iter(names)));
        self.screen_choice.set_selected(selected as u32);
        self.screen_choice.unblock_signal(handler);
        self.place_mirror();
        self.refresh_state();
    }

    /// The chosen screen, or `None` for an ordinary window.
    fn screen(&self) -> Option<gdk::Monitor> {
        self.screens
            .borrow()
            .get(self.screen_choice.selected() as usize)
            .cloned()
    }

    // --- sources ----------------------------------------------------------

    fn pick(self: &Rc<Self>, kind: Kind) {
        if self.picking.replace(true) {
            return;
        }
        let control = self.clone();
        glib::spawn_future_local(async move {
            let picker = match kind {
                Kind::Screen => &control.whole_screens,
                _ => &control.windows,
            };
            let choosing = Cell::new(true);
            let add = |source: &Source| {
                choosing.set(false);
                control.picking.set(false);
                control.add_source(source, kind);
            };
            let shared = picker.share(&control.window, add).await;
            // This is long after a choice, and by then another dialog can be open.
            if choosing.get() {
                control.picking.set(false);
            }
            if let Err(error) = shared {
                control.show_error(&error.to_string());
            }
        });
    }

    fn add_camera(self: &Rc<Self>, camera: &gst::Device, name: &str) {
        let element = camera.create_element(None).map_err(Error::from);
        match element.and_then(|element| Source::new(name, element, None)) {
            Ok(source) => self.add_source(&source, Kind::Camera),
            Err(error) => self.show_error(&error.to_string()),
        }
    }

    fn add_source(self: &Rc<Self>, source: &Source, kind: Kind) {
        let card = Card::new(source, kind);
        self.flow.append(&card.child);
        self.cards.borrow_mut().push(card);
        source.connect_ended(glib::clone!(
            #[weak(rename_to = control)]
            self,
            move |source| control.on_source_ended(source)
        ));
        source.connect_name_notify(glib::clone!(
            #[weak(rename_to = control)]
            self,
            move |_| control.refresh_state()
        ));
        // The audience only sees something new when the presenter clicks a card.
        if self.mirror.borrow().is_none() {
            self.choose(source);
        } else {
            self.refresh_state();
        }
    }

    fn on_source_ended(&self, source: &Source) {
        if let Some(problem) = source.problem() {
            self.show_error(&problem);
        }
        let position = self
            .cards
            .borrow()
            .iter()
            .position(|card| card.source == *source);
        let card = self
            .cards
            .borrow_mut()
            .remove(position.expect("every source has a card"));
        self.flow.remove(&card.child);
        if self
            .coming
            .borrow()
            .as_ref()
            .is_some_and(|(coming, _)| coming == source)
        {
            self.forget_coming();
        }
        if self.view.source().as_ref() == Some(source) {
            self.freeze.set_active(false);
            self.view.show_source(None);
        }
        self.chosen
            .replace_with(|chosen| chosen.take().filter(|chosen| chosen != source));
        self.refresh_state();
    }

    fn choose_card(self: &Rc<Self>, index: usize) {
        let source = self
            .cards
            .borrow()
            .get(index)
            .map(|card| card.source.clone());
        if let Some(source) = source {
            self.choose(&source);
        }
    }

    /// A click never starts sharing by itself. Once the audience is watching, it switches at once.
    fn choose(self: &Rc<Self>, source: &Source) {
        if self.mirror.borrow().is_some() {
            return self.present_source(source);
        }
        self.chosen.replace(Some(source.clone()));
        self.refresh_state();
        if let Some(card) = self.chosen_card() {
            card.grab_focus(); // so that Return is Present now, not the last clicked button
        }
    }

    fn chosen_card(&self) -> Option<gtk::FlowBoxChild> {
        let chosen = self.chosen.borrow();
        let cards = self.cards.borrow();
        let mut cards = cards.iter();
        let card = cards.find(|card| chosen.as_ref() == Some(&card.source))?;
        Some(card.child.clone())
    }

    fn present_chosen(self: &Rc<Self>) {
        let chosen = self.chosen.borrow().clone();
        if let Some(source) = chosen {
            self.present_source(&source);
        }
    }

    fn present_source(self: &Rc<Self>, source: &Source) {
        let is_coming = |coming: &(Source, _)| coming.0 == *source;
        if self.coming.borrow().as_ref().is_some_and(is_coming) {
            return; // the second half of a double click
        }
        self.forget_coming();
        source.set_live(true);
        if source.is_fresh() {
            return self.show(source);
        }
        // Its last picture may be old, and hold something that the window no longer shows.
        let show = glib::spawn_future_local(glib::clone!(
            #[weak(rename_to = control)]
            self,
            #[strong]
            source,
            async move {
                source.next_picture().await;
                control.coming.take();
                control.show(&source);
            }
        ));
        self.coming.replace(Some((source.clone(), show)));
    }

    fn forget_coming(&self) {
        if let Some((_, show)) = self.coming.take() {
            show.abort();
        }
    }

    fn show(self: &Rc<Self>, source: &Source) {
        self.freeze.set_active(false);
        self.view.show_source(Some(source));
        self.open_mirror();
        self.refresh_state();
    }

    fn refresh_state(&self) {
        let shown = self.view.source();
        let chosen = self.chosen.borrow();
        let sharing = self.mirror.borrow().is_some();
        let cards = self.cards.borrow();
        let coming = self.coming.borrow();
        let coming = coming.as_ref().map(|(source, _)| source);
        self.stack
            .set_visible_child_name(if cards.is_empty() { "empty" } else { "sources" });
        for (index, card) in cards.iter().enumerate() {
            card.number.set_label(&match index {
                0..9 => (index + 1).to_string(),
                _ => String::new(),
            });
            let look: &[&str] = if shown.as_ref() == Some(&card.source) {
                &["source", "live"]
            } else if !sharing && chosen.as_ref() == Some(&card.source) {
                &["source", "chosen"]
            } else {
                &["source"]
            };
            card.frame.set_css_classes(look);
            // Each live window is copied again for every change in it, so the others rest during a presentation.
            let needed = [shown.as_ref(), coming].contains(&Some(&card.source));
            card.source.set_live(!sharing || needed);
        }
        let live = shown.is_some();
        self.freeze.set_sensitive(live);
        self.record
            .set_sensitive(live || self.recorder.borrow().is_some());
        let hint = if live {
            "Record what the audience sees"
        } else {
            "Share first"
        };
        self.record.set_tooltip_text(Some(hint));

        self.blank.set_sensitive(sharing);
        self.stop.set_visible(sharing);
        self.present.set_visible(!sharing);
        self.present.set_sensitive(chosen.is_some());
        self.not_sharing.set_visible(!sharing);
        let off: &[&str] = if sharing {
            &["preview"]
        } else {
            &["preview", "off"]
        };
        self.preview.set_css_classes(off);
        let card = cards
            .iter()
            .find(|card| shown.as_ref() == Some(&card.source));
        let name = card.map(|card| card.source.name()).unwrap_or_default();
        let (look, headline, detail) = match card {
            _ if !sharing => match (chosen.as_ref(), self.screen().is_some()) {
                (Some(chosen), true) => (
                    "ready",
                    format!("Ready: {}", chosen.name()),
                    "The audience sees nothing yet. Press Present now.",
                ),
                (Some(chosen), false) => (
                    "ready",
                    format!("Ready: {}", chosen.name()),
                    "Press Present now. No projector is chosen, so this is only a try.",
                ),
                (None, _) => (
                    "idle",
                    "Not sharing".to_owned(),
                    if cards.is_empty() {
                        "Add a window, then press Present now."
                    } else {
                        "Click a card, then press Present now."
                    },
                ),
            },
            None => (
                "attention",
                "Nothing to show".to_owned(),
                "It was closed or removed, so the projector is black. Click another card.",
            ),
            _ if self.screen().is_none() && self.dropped.borrow().is_some() => (
                "attention",
                "The projector is disconnected".to_owned(),
                "The picture returns when you connect it.",
            ),
            _ if self.blank.is_active() => (
                "attention",
                "The projector is black".to_owned(),
                "Press Black again to go on.",
            ),
            _ if self.freeze.is_active() => (
                "attention",
                format!("Frozen: {name}"),
                "The audience sees a still picture. Press Freeze again to go on.",
            ),
            _ if self.screen().is_none() => (
                "ready",
                format!("Trying it out: {name}"),
                "No projector is chosen, so nobody else sees this.",
            ),
            Some(card) => ("live", format!("Sharing {name}"), card.kind.promise()),
        };
        self.banner.set_css_classes(&["banner", look]);
        self.headline.set_label(&headline);
        self.detail.set_label(detail);
        self.detail.set_tooltip_text(Some(detail));
    }

    // --- audience window --------------------------------------------------

    fn open_mirror(self: &Rc<Self>) {
        if self.mirror.borrow().is_some() {
            return;
        }
        let window = mirror_window(&self.view);
        window.set_application(Some(&self.app));
        self.add_shortcuts(&window);
        window.connect_close_request(glib::clone!(
            #[weak(rename_to = control)]
            self,
            #[upgrade_or]
            glib::Propagation::Proceed,
            move |_| {
                control.stop_sharing();
                glib::Propagation::Proceed
            }
        ));
        self.mirror.replace(Some(Mirror {
            window: window.clone(),
            inhibitor: 0,
        }));
        self.place_mirror();
        window.present();
        // For this window: GNOME forgets about it once the window is covered, as the control window often is. The
        // screen would then lock, and that ends all sharing.
        let inhibitor = self.app.inhibit(
            Some(&window),
            gtk::ApplicationInhibitFlags::IDLE,
            Some("Presenting a window"),
        );
        if let Some(mirror) = &mut *self.mirror.borrow_mut() {
            mirror.inhibitor = inhibitor;
        }
    }

    /// Closes the projector view. The last card stays chosen, so Present now starts again.
    fn stop_sharing(&self) {
        let Some(mirror) = self.mirror.take() else {
            return;
        };
        self.forget_coming();
        self.dropped.take();
        self.record.set_active(false);
        self.app.uninhibit(mirror.inhibitor);
        mirror.window.set_child(gtk::Widget::NONE);
        mirror.window.destroy();
        self.freeze.set_active(false);
        self.blank.set_active(false);
        self.chosen.replace(self.view.source());
        self.view.show_source(None);
        self.refresh_state();
    }

    /// Once: whoever switches it off later wants it off. Other desktops, and a GNOME that has not restarted
    /// since the install, refuse. Presenting works anyway, and the next start tries again.
    fn enable_extension(&self) {
        let done = glib::user_state_dir().join("window-presenter/extension-enabled");
        if done.exists() {
            return;
        }
        if let Some(session) = self.app.dbus_connection() {
            session.call(
                Some("org.gnome.Shell.Extensions"),
                "/org/gnome/Shell/Extensions",
                "org.gnome.Shell.Extensions",
                "EnableExtension",
                Some(&(EXTENSION,).to_variant()),
                None,
                gio::DBusCallFlags::NONE,
                -1,
                gio::Cancellable::NONE,
                move |answer| {
                    if answer.is_ok_and(|answer| answer.get() == Some((true,))) {
                        let _ = done.parent().map(std::fs::create_dir_all);
                        let _ = std::fs::write(&done, "");
                    }
                },
            );
        }
    }

    fn place_mirror(&self) {
        let window = self
            .mirror
            .borrow()
            .as_ref()
            .map(|mirror| mirror.window.clone());
        if let Some(window) = window {
            match self.screen() {
                Some(screen) => window.fullscreen_on_monitor(&screen),
                None => window.unfullscreen(),
            }
        }
    }

    // --- recording --------------------------------------------------------

    fn on_record(self: &Rc<Self>, active: bool) {
        let recorder = self.recorder.borrow().clone();
        match (active, recorder) {
            (true, None) => match self.start_recording() {
                Ok(recorder) => {
                    self.recorder.replace(Some(recorder));
                    self.record.add_css_class("destructive-action");
                    self.mic_choice.set_sensitive(false);
                }
                Err(error) => {
                    self.record.set_active(false);
                    self.show_error(&error.to_string());
                }
            },
            // The last file is still being finished. Its end resets this button.
            (true, Some(_)) => self.record.set_active(false),
            (false, Some(recorder)) => recorder.stop(),
            (false, None) => {}
        }
    }

    fn start_recording(self: &Rc<Self>) -> Result<Rc<Recorder>, Error> {
        let folder =
            glib::user_special_dir(glib::UserDirectory::Videos).unwrap_or_else(glib::home_dir);
        std::fs::create_dir_all(&folder)?;
        let stamp = glib::DateTime::now_local()?.format("%Y-%m-%d_%H-%M-%S")?;
        let path = folder.join(format!("presentation_{stamp}.webm"));
        let microphone = match self
            .microphones
            .borrow()
            .get(self.mic_choice.selected() as usize)
        {
            Some(device) => Some(Microphone {
                name: device.display_name().into(),
                element: device.create_element(None)?,
            }),
            None => None,
        };
        let view = self.view.clone();
        let level = self.level.clone();
        Recorder::start(
            &path,
            microphone,
            move || Frame {
                sample: view.current_sample(),
                flip: view.is_flipped(),
            },
            move |loudness| level.set_value(loudness),
            glib::clone!(
                #[weak(rename_to = control)]
                self,
                #[strong]
                path,
                move |result| control.on_recorded(&path, result)
            ),
        )
    }

    fn on_recorded(self: &Rc<Self>, path: &Path, result: Result<(), String>) {
        self.recorder.take();
        self.level.set_value(0.0);
        self.mic_choice.set_sensitive(true);
        self.record.remove_css_class("destructive-action");
        self.record.set_active(false);
        self.refresh_state();
        match result {
            Ok(()) => {
                let name = path.file_name().unwrap_or_default().to_string_lossy();
                let toast = adw::Toast::builder()
                    .title(format!("Saved {name}"))
                    .button_label("Open")
                    .build();
                let file = gio::File::for_path(path);
                toast.connect_button_clicked(glib::clone!(
                    #[weak(rename_to = control)]
                    self,
                    move |_| {
                        let launcher = gtk::FileLauncher::new(Some(&file));
                        launcher.launch(Some(&control.window), gio::Cancellable::NONE, |_| {});
                    }
                ));
                self.toasts.add_toast(toast);
            }
            Err(error) => {
                self.show_error(&format!("Recording problem: {error}"));
                self.closing.set(false); // or nobody would see that
            }
        }
        if self.closing.get() {
            self.window.close();
        }
    }

    // --- closing ----------------------------------------------------------

    fn on_close(&self) -> glib::Propagation {
        let recorder = self.recorder.borrow().clone();
        if let Some(recorder) = recorder {
            self.closing.set(true); // finish the file first, then close for real
            recorder.stop();
            return glib::Propagation::Stop;
        }
        self.stop_sharing();
        let sources: Vec<_> = self
            .cards
            .borrow()
            .iter()
            .map(|card| card.source.clone())
            .collect();
        for source in sources {
            source.stop();
        }
        glib::Propagation::Proceed
    }

    fn show_error(&self, message: &str) {
        let _ = writeln!(std::io::stderr(), "{message}"); // eprintln would panic without a terminal
        let toast = adw::Toast::builder()
            .title(glib::markup_escape_text(message))
            .timeout(8)
            .build();
        self.toasts.add_toast(toast);
    }
}

/// A shortcut that leaves the keys alone while a name is being typed.
fn unless_typing(
    run: impl Fn(&Rc<Control>) + 'static,
) -> impl Fn(&Rc<Control>, &gtk::Widget) + 'static {
    move |control, window| {
        let focus = window.root().and_then(|root| RootExt::focus(&root));
        if !focus.is_some_and(|widget| widget.is::<gtk::Text>()) {
            run(control);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_projector_is_the_default_screen() {
        let pick = |screens: &[&str], chosen, own| {
            default_screen(screens, chosen, own, |s| is_external(s))
        };
        assert_eq!(pick(&["eDP-1", "HDMI-1"], None, None), Some(1));
        assert_eq!(pick(&["eDP-1", "HDMI-1"], None, Some(&"HDMI-1")), Some(1));
        let three = ["HDMI-1", "eDP-1", "DP-1"];
        assert_eq!(pick(&three, Some(&"DP-1"), None), Some(2));
        assert_eq!(pick(&["HDMI-1", "eDP-1"], Some(&"DP-1"), None), Some(0));
        // A desk monitor and a projector: only the control window tells which is which.
        assert_eq!(pick(&three, None, None), None);
        assert_eq!(pick(&three, None, Some(&"eDP-1")), None);
        assert_eq!(pick(&three, None, Some(&"HDMI-1")), Some(2));
        assert_eq!(pick(&["DP-1", "HDMI-1"], None, Some(&"DP-1")), Some(1));
    }

    #[test]
    fn the_projector_comes_back_but_no_other_screen_takes_its_place() {
        let back = |screens: &[Option<&'static str>]| {
            let known = ["eDP-1", "DP-1", "HDMI-1"];
            returning(screens, &"HDMI-1", &known, |s| is_external(s))
        };
        assert_eq!(back(&[Some("eDP-1")]), None);
        assert_eq!(back(&[Some("eDP-1"), None]), None);
        assert_eq!(back(&[Some("eDP-1"), Some("DP-1")]), None);
        assert_eq!(back(&[Some("DP-1"), Some("HDMI-1")]), Some(1));
        assert_eq!(back(&[Some("eDP-1"), Some("DP-2")]), Some(1));
    }

    #[test]
    fn the_only_screen_is_never_covered_by_default() {
        let pick =
            |screens: &[&str], chosen| default_screen(screens, chosen, None, |s| is_external(s));
        assert_eq!(pick(&["eDP-1"], None), None);
        assert_eq!(pick(&["HDMI-1"], None), None);
        assert_eq!(pick(&["eDP-1", "LVDS-1"], None), None);
        assert_eq!(pick(&["eDP-1"], Some(&"eDP-1")), Some(0));
    }
}
