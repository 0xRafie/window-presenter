//! The control window on the presenter's own screen.

use std::cell::{Cell, OnceCell, RefCell};
use std::io::Write as _;
use std::path::Path;
use std::rc::Rc;

use adw::prelude::*;
use gst::prelude::DeviceExt as _;
use gtk::{gdk, gio, glib};

use crate::Error;
use crate::capture::{Source, list_devices};
use crate::mirror::{MirrorView, mirror_window};
use crate::portal::WindowPicker;
use crate::recorder::{Frame, Microphone, Recorder};

const BUILT_IN: [&str; 3] = ["eDP", "LVDS", "DSI"];
/// Keeps the projector picture in place while the GNOME overview is open. The RPM installs it, see extension/.
const EXTENSION: &str = "window-presenter@0xrafie.github.io";
const CSS: &str = "
.source { padding: 8px; border-radius: 12px; border: 3px solid transparent; }
.source.live { border-color: @accent_color; }
.source picture { background: black; border-radius: 6px; }
";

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

/// Which screen the audience gets, or `None` for "In a window".
fn default_screen<T: PartialEq>(
    screens: &[T],
    chosen: Option<&T>,
    external: impl Fn(&T) -> bool,
) -> Option<usize> {
    let still_there = chosen.and_then(|chosen| screens.iter().position(|s| s == chosen));
    if still_there.is_some() || screens.len() < 2 {
        return still_there; // never cover the presenter's only screen by default
    }
    screens.iter().position(external)
}

/// One shared window: live preview, editable name, remove button.
struct Card {
    source: Source,
    child: gtk::FlowBoxChild,
    frame: gtk::Box,
}

impl Card {
    fn new(source: &Source) -> Self {
        let picture = gtk::Picture::builder()
            .paintable(&source.paintable())
            .width_request(240)
            .height_request(135)
            .can_shrink(true)
            .build();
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
            .tooltip_text("Stop sharing")
            .build();
        remove.connect_clicked(glib::clone!(
            #[weak]
            source,
            move |_| source.stop()
        ));
        let row = gtk::Box::default();
        row.append(&name);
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
        Self {
            source: source.clone(),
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
    picker: WindowPicker,
    view: MirrorView,
    mirror: RefCell<Option<Mirror>>,
    recorder: RefCell<Option<Rc<Recorder>>>,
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
    present: gtk::ToggleButton,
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
                .default_height(600)
                .build(),
            picker: WindowPicker::default(),
            view: MirrorView::new(),
            mirror: RefCell::default(),
            recorder: RefCell::default(),
            closing: Cell::default(),
            cards: RefCell::default(),
            microphones: RefCell::default(),
            monitors: display.monitors(),
            screens: RefCell::default(),
            flow: gtk::FlowBox::builder()
                .selection_mode(gtk::SelectionMode::None)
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
            present: gtk::ToggleButton::with_label("Present"),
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
            level: gtk::LevelBar::builder()
                .width_request(70)
                .valign(gtk::Align::Center)
                .build(),
        });
        control.window.set_content(Some(&control.content()));
        control.add_shortcuts(control.window.upcast_ref());
        control.monitors.connect_items_changed(glib::clone!(
            #[weak]
            control,
            move |_, _, _, _| control.refresh_screens()
        ));
        control.refresh_devices();
        control.refresh_screens();
        control.refresh_state();
        control.window.connect_close_request(glib::clone!(
            #[weak]
            control,
            #[upgrade_or]
            glib::Propagation::Proceed,
            move |_| control.on_close()
        ));
        control
    }

    // --- layout -----------------------------------------------------------

    fn content(self: &Rc<Self>) -> adw::ToolbarView {
        let add = gtk::Button::builder()
            .label("Add Window…")
            .css_classes(["suggested-action"])
            .build();
        add.connect_clicked(glib::clone!(
            #[weak(rename_to = control)]
            self,
            move |_| control.choose_window()
        ));
        let header = adw::HeaderBar::new();
        header.pack_start(&add);

        self.flow.connect_child_activated(glib::clone!(
            #[weak(rename_to = control)]
            self,
            move |_, child| control.present_card(child.index() as usize)
        ));
        let empty = adw::StatusPage::builder()
            .icon_name("video-display-symbolic")
            .title("Nothing shared yet")
            .description(
                "Add each window you may want to show, then click one to switch. \
                 Everything else on this laptop stays private.",
            )
            .build();
        self.stack.add_named(&empty, Some("empty"));
        let sources = gtk::ScrolledWindow::builder()
            .child(&self.flow)
            .hscrollbar_policy(gtk::PolicyType::Never)
            .build();
        self.stack.add_named(&sources, Some("sources"));

        let body = gtk::Box::default();
        body.append(&self.device_list());
        body.append(&gtk::Separator::new(gtk::Orientation::Horizontal));
        body.append(&self.stack);
        self.toasts.set_child(Some(&body));
        self.toasts.set_vexpand(true);

        let view = adw::ToolbarView::builder().content(&self.toasts).build();
        view.add_top_bar(&header);
        view.add_bottom_bar(&self.controls());
        view
    }

    fn device_list(self: &Rc<Self>) -> gtk::Box {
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
        let title = gtk::Box::default();
        title.append(
            &gtk::Label::builder()
                .label("Cameras")
                .css_classes(["heading"])
                .xalign(0.0)
                .hexpand(true)
                .build(),
        );
        title.append(&refresh);
        let side = gtk::Box::builder()
            .orientation(gtk::Orientation::Vertical)
            .spacing(6)
            .width_request(190)
            .hexpand(false) // the title's hexpand would widen the whole panel
            .margin_top(12)
            .margin_start(12)
            .margin_end(12)
            .build();
        side.append(&title);
        side.append(&self.devices);
        side
    }

    fn controls(self: &Rc<Self>) -> gtk::ActionBar {
        let handler = self.screen_choice.connect_selected_notify(glib::clone!(
            #[weak(rename_to = control)]
            self,
            move |_| control.place_mirror()
        ));
        self.screen_handler.set(handler).expect("set only here");
        let flip = gtk::ToggleButton::builder()
            .label("Flip")
            .tooltip_text("Mirror left and right")
            .build();
        for (button, run) in [
            (&self.present, Self::on_present as fn(&Rc<Self>, bool)),
            (&self.blank, |control, active| {
                control.view.set_blank(active)
            }),
            (&self.freeze, |control, active| {
                control.view.set_frozen(active)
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

        let bar = gtk::ActionBar::new();
        bar.pack_start(&self.screen_choice);
        for button in [&self.present, &self.blank, &self.freeze, &flip] {
            bar.pack_start(button);
        }
        bar.pack_end(&self.record);
        bar.pack_end(&self.mic_choice);
        bar.pack_end(&self.level);
        bar
    }

    /// Same keys in both windows, since either one may have the focus.
    fn add_shortcuts(self: &Rc<Self>, window: &gtk::Window) {
        let keys = gtk::ShortcutController::new();
        keys.set_scope(gtk::ShortcutScope::Global);
        let black = unless_typing(|control| control.blank.set_active(!control.blank.is_active()));
        keys.add_shortcut(self.shortcut("b", black));
        let freeze = unless_typing(|control| {
            control.freeze.activate();
        });
        keys.add_shortcut(self.shortcut("f", freeze));
        for number in 1..=9 {
            let show = unless_typing(move |control| control.present_card(number - 1));
            keys.add_shortcut(self.shortcut(&number.to_string(), show));
        }
        if window != self.window.upcast_ref::<gtk::Window>() {
            // A quick way out if it covers the wrong screen.
            let close = |control: &Self, _: &gtk::Widget| control.present.set_active(false);
            keys.add_shortcut(self.shortcut("Escape", close));
        }
        window.add_controller(keys);
    }

    fn shortcut(
        self: &Rc<Self>,
        key: &str,
        run: impl Fn(&Self, &gtk::Widget) + 'static,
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
        let cameras = list_devices("Video/Source");
        if cameras.is_empty() {
            let none = gtk::Label::builder()
                .label("None found")
                .css_classes(["dim-label"])
                .xalign(0.0)
                .build();
            self.devices.append(&none);
        }
        for camera in cameras {
            let button = gtk::Button::with_label(&camera.display_name());
            if let Some(label) = button.child().and_downcast::<gtk::Label>() {
                label.set_ellipsize(gtk::pango::EllipsizeMode::End);
            }
            button.connect_clicked(glib::clone!(
                #[weak(rename_to = control)]
                self,
                move |_| control.add_camera(&camera)
            ));
            self.devices.append(&button);
        }
        let microphones = list_devices("Audio/Source");
        let mut names: Vec<_> = microphones
            .iter()
            .map(|m| short(&m.display_name()))
            .collect();
        names.push("No microphone".to_owned());
        self.microphones.replace(microphones);
        self.mic_choice
            .set_model(Some(&gtk::StringList::from_iter(names)));
    }

    fn refresh_screens(&self) {
        let chosen = self.screen();
        let screens: Vec<gdk::Monitor> = self.monitors.iter().flatten().collect();
        let external = |screen: &gdk::Monitor| is_external(&screen.connector().unwrap_or_default());
        let mut names: Vec<_> = screens
            .iter()
            .map(|screen| {
                if !external(screen) {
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
        names.push("In a window".to_owned());
        let in_a_window = screens.len();
        let selected = default_screen(&screens, chosen.as_ref(), external).unwrap_or(in_a_window);
        self.screens.replace(screens);

        // A new list briefly selects its first entry, often the laptop itself.
        let handler = self.screen_handler.get().expect("set in controls");
        self.screen_choice.block_signal(handler);
        self.screen_choice
            .set_model(Some(&gtk::StringList::from_iter(names)));
        self.screen_choice.set_selected(selected as u32);
        self.screen_choice.unblock_signal(handler);
        self.place_mirror();
    }

    /// The chosen screen, or `None` for "In a window".
    fn screen(&self) -> Option<gdk::Monitor> {
        self.screens
            .borrow()
            .get(self.screen_choice.selected() as usize)
            .cloned()
    }

    // --- sources ----------------------------------------------------------

    fn choose_window(self: &Rc<Self>) {
        let control = self.clone();
        glib::spawn_future_local(async move {
            let add = |source: &Source| control.add_source(source);
            if let Err(error) = control.picker.share(&control.window, add).await {
                control.show_error(&error.to_string());
            }
        });
    }

    fn add_camera(self: &Rc<Self>, camera: &gst::Device) {
        let element = camera.create_element(None).map_err(Error::from);
        match element.and_then(|element| Source::new(&camera.display_name(), element, None)) {
            Ok(source) => self.add_source(&source),
            Err(error) => self.show_error(&error.to_string()),
        }
    }

    fn add_source(self: &Rc<Self>, source: &Source) {
        let card = Card::new(source);
        self.flow.append(&card.child);
        self.cards.borrow_mut().push(card);
        source.connect_ended(glib::clone!(
            #[weak(rename_to = control)]
            self,
            move |source| control.on_source_ended(source)
        ));
        self.present_source(source);
    }

    fn on_source_ended(&self, source: &Source) {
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
        if self.view.source().as_ref() == Some(source) {
            self.freeze.set_active(false);
            self.view.show_source(None);
        }
        self.refresh_state();
    }

    fn present_card(&self, index: usize) {
        let source = self
            .cards
            .borrow()
            .get(index)
            .map(|card| card.source.clone());
        if let Some(source) = source {
            self.present_source(&source);
        }
    }

    fn present_source(&self, source: &Source) {
        self.freeze.set_active(false);
        self.view.show_source(Some(source));
        self.present.set_active(true);
        self.refresh_state();
    }

    fn refresh_state(&self) {
        let shown = self.view.source();
        let cards = self.cards.borrow();
        self.stack
            .set_visible_child_name(if cards.is_empty() { "empty" } else { "sources" });
        for card in cards.iter() {
            if shown.as_ref() == Some(&card.source) {
                card.frame.add_css_class("live");
            } else {
                card.frame.remove_css_class("live");
            }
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
    }

    // --- audience window --------------------------------------------------

    fn on_present(self: &Rc<Self>, active: bool) {
        if active && self.mirror.borrow().is_none() {
            let window = mirror_window(&self.view);
            self.add_shortcuts(&window);
            window.connect_close_request(glib::clone!(
                #[weak(rename_to = control)]
                self,
                #[upgrade_or]
                glib::Propagation::Proceed,
                move |_| {
                    control.present.set_active(false);
                    glib::Propagation::Proceed
                }
            ));
            let inhibitor = self.app.inhibit(
                Some(&self.window),
                gtk::ApplicationInhibitFlags::IDLE,
                Some("Presenting a window"),
            );
            self.mirror.replace(Some(Mirror {
                window: window.clone(),
                inhibitor,
            }));
            self.place_mirror();
            window.present();
            self.enable_extension();
        } else if !active && let Some(mirror) = self.mirror.take() {
            self.record.set_active(false);
            self.app.uninhibit(mirror.inhibitor);
            mirror.window.set_child(gtk::Widget::NONE);
            mirror.window.destroy();
        }
    }

    /// Other desktops, and a GNOME that has not restarted since the install, answer with an error. Presenting works anyway.
    fn enable_extension(&self) {
        if let Some(session) = self.app.dbus_connection() {
            session.call(
                Some("org.gnome.Shell.Extensions"),
                "/org/gnome/Shell/Extensions",
                "org.gnome.Shell.Extensions",
                "EnableExtension",
                Some(&(EXTENSION,).to_variant()),
                None,
                gio::DBusCallFlags::NO_AUTO_START,
                -1,
                gio::Cancellable::NONE,
                |_| (),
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
            Err(error) => self.show_error(&format!("Recording problem: {error}")),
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
        self.present.set_active(false);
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
fn unless_typing(run: impl Fn(&Control) + 'static) -> impl Fn(&Control, &gtk::Widget) + 'static {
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
        let pick = |screens: &[&str], chosen| default_screen(screens, chosen, |s| is_external(s));
        assert_eq!(pick(&["eDP-1", "HDMI-1"], None), Some(1));
        assert_eq!(pick(&["DP-1", "HDMI-1"], None), Some(0));
        assert_eq!(pick(&["HDMI-1", "eDP-1", "DP-1"], Some(&"DP-1")), Some(2));
        assert_eq!(pick(&["HDMI-1", "eDP-1"], Some(&"DP-1")), Some(0));
    }

    #[test]
    fn the_only_screen_is_never_covered_by_default() {
        let pick = |screens: &[&str], chosen| default_screen(screens, chosen, |s| is_external(s));
        assert_eq!(pick(&["eDP-1"], None), None);
        assert_eq!(pick(&["HDMI-1"], None), None);
        assert_eq!(pick(&["eDP-1", "LVDS-1"], None), None);
        assert_eq!(pick(&["eDP-1"], Some(&"eDP-1")), Some(0));
    }
}
