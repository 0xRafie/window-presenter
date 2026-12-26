//! Asks the desktop which window to share. Wayland apps cannot list windows themselves, so
//! the desktop's own dialog always does the choosing.

use std::cell::Cell;
use std::os::fd::{AsRawFd, OwnedFd};
use std::rc::Rc;

use ashpd::WindowIdentifier;
use ashpd::desktop::screencast::{CursorMode, Screencast, SelectSourcesOptions, SourceType};
use ashpd::desktop::{PersistMode, ResponseError, Session};
use futures_util::StreamExt;
use futures_util::future::abortable;
use gtk::glib;
use gtk::prelude::*;

use crate::Error;
use crate::capture::{Source, make};

/// Dropping it ends the session, which also closes a dialog that is still open.
struct OpenSession(Rc<Session<Screencast>>);

impl Drop for OpenSession {
    fn drop(&mut self) {
        let session = self.0.clone();
        glib::spawn_future_local(async move {
            let _ = session.close().await; // fails when the desktop was first
        });
    }
}

/// The desktop's permission to capture one window, until it is dropped.
pub struct Share {
    _session: OpenSession,
    /// `pipewiresrc` makes its own copy when it starts.
    _remote: OwnedFd,
}

#[derive(Default)]
pub struct WindowPicker {
    count: Cell<u32>,
}

impl WindowPicker {
    /// Shows the dialog and passes the chosen window on, unless the user cancels.
    /// Returns when the window is no longer shared.
    ///
    /// One window per session: GNOME ends a whole session when any of its windows closes,
    /// so sharing several in one go would make them all disappear together.
    pub async fn share(
        &self,
        parent: &impl IsA<gtk::Native>,
        on_source: impl FnOnce(&Source),
    ) -> Result<(), Error> {
        let portal = Screencast::new().await?;
        let session = Rc::new(portal.create_session(Default::default()).await?);
        let open = OpenSession(session.clone());
        let mut closed = std::pin::pin!(session.receive_closed().await?);
        let options = SelectSourcesOptions::default()
            .set_sources(SourceType::WINDOW) // no whole screens: the point is to keep them private
            .set_cursor_mode(CursorMode::EMBEDDED)
            .set_persist_mode(PersistMode::DoNot);
        portal.select_sources(&session, options).await?.response()?;
        let answer = {
            let parent = WindowIdentifier::from_native(parent).await;
            portal
                .start(&session, parent.as_ref(), Default::default())
                .await?
        };
        let streams = match answer.response() {
            Err(ashpd::Error::Response(ResponseError::Cancelled)) => return Ok(()),
            streams => streams?,
        };
        let stream = streams
            .streams()
            .first()
            .ok_or("The desktop shared no window")?;

        let element = make("pipewiresrc")?;
        let remote = portal
            .open_pipe_wire_remote(&session, Default::default())
            .await?;
        element.set_property("fd", remote.as_raw_fd());
        match stream.pipewire_serial() {
            Some(serial) => element.set_property("target-object", serial.to_string()),
            None => element.set_property("path", stream.pipe_wire_node_id().to_string()),
        }
        self.count.set(self.count.get() + 1);
        let share = Share {
            _session: open,
            _remote: remote,
        };
        let source = Source::new(
            &format!("Window {}", self.count.get()),
            element,
            Some(share),
        )?;
        on_source(&source);

        let (closed, stop_waiting) = abortable(closed.next());
        source.connect_ended(move |_| stop_waiting.abort());
        let _ = closed.await;
        source.stop();
        Ok(())
    }
}
