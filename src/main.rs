mod app;
mod capture;
mod mirror;
mod portal;
mod recorder;

use std::cell::OnceCell;
use std::rc::Rc;

use adw::prelude::*;
use gtk::glib;

type Error = Box<dyn std::error::Error>;

const SIGINT: i32 = 2;
const SIGTERM: i32 = 15;

fn main() -> glib::ExitCode {
    gst::init().expect("GStreamer cannot start");
    let app = adw::Application::builder()
        .application_id("io.github._0xRafie.WindowPresenter")
        .build();
    let control = Rc::new(OnceCell::new());
    app.connect_activate(glib::clone!(
        #[strong]
        control,
        move |app| control
            .get_or_init(|| app::Control::new(app))
            .window
            .present()
    ));
    for signal in [SIGINT, SIGTERM] {
        // Closing the window finishes a running recording first.
        let (app, control) = (app.clone(), control.clone());
        glib_unix::unix_signal_add_local(signal, move || {
            match control.get() {
                Some(control) => control.window.close(),
                None => app.quit(),
            }
            glib::ControlFlow::Continue
        });
    }
    app.run()
}
