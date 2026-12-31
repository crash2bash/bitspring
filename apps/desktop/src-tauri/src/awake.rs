//! Linux: the computer doesn't go to sleep by itself while music plays. Desktops do that some
//! minutes after the last key, whatever is heard; the Mac and Windows see a stream running and
//! wait. Network players too: what they play is streamed from here.
//!
//! Only that is asked for: the screen goes dark and locks as ever, and the lid and the menu's
//! Suspend put the computer to sleep.

#[cfg(target_os = "linux")]
use std::sync::{OnceLock, mpsc};
use std::time::{Duration, Instant};

/// How long the computer is kept awake once nothing sounds, as long as a pause keeps the output
/// (`PAUSE_RELEASE`). Not less: after hours of listening the last key was hours ago, so it may
/// go to sleep the moment it is let, in the gap before the next track or in a pause made from
/// the phone.
const LET_GO: Duration = Duration::from_secs(30);

/// Whether the computer is to stay awake.
#[derive(Default)]
pub(crate) struct Awake {
    heard: Option<Instant>,
    kept: bool,
}

impl Awake {
    /// Looks at the player: a track `sounds` or not. Some when that changes what is asked of the
    /// desktop: to stay awake, or to do as it likes.
    pub(crate) fn look(&mut self, sounds: bool, now: Instant) -> Option<bool> {
        if sounds {
            self.heard = Some(now);
        }
        let keep = self.heard.is_some_and(|at| now.duration_since(at) < LET_GO);
        (std::mem::replace(&mut self.kept, keep) != keep).then_some(keep)
    }
}

/// Asks the desktop to stay `awake`, or lets it do as it likes. Never waits: it is asked on a
/// thread of its own. A desktop that knows none of the ways sleeps when it wants to.
#[cfg(target_os = "linux")]
pub(crate) fn keep(awake: bool) {
    static ASKED: OnceLock<mpsc::Sender<bool>> = OnceLock::new();
    let asked = ASKED.get_or_init(|| {
        let (tx, rx) = mpsc::channel();
        let _ = std::thread::Builder::new().name("hifi-awake".into()).spawn(move || {
            let mut hold = None;
            for awake in rx {
                // (Let go first: never two at once.)
                drop(hold.take());
                if awake {
                    match desktop::hold(crate::linux_media::session_bus()) {
                        Ok(h) => hold = Some(h),
                        Err(e) => eprintln!("the computer may go to sleep while music plays: {e}"),
                    }
                }
            }
        });
        tx
    });
    let _ = asked.send(awake);
}

/// The ways to ask, over D-Bus. Whichever is used, the desktop forgets it by itself if the app
/// goes away without a word.
#[cfg(target_os = "linux")]
mod desktop {
    use zbus::blocking::{Connection, Proxy};
    use zbus::proxy::MethodFlags;
    use zbus::zvariant::{DynamicType, OwnedFd};

    /// Who asks, and why (KDE shows both in its battery panel).
    const APP: &str = "BitSpring";
    const WHY: &str = "Playing music";

    /// "Not to sleep" among what a session manager can be asked for (8, "not idle", would keep
    /// the screen on too).
    const NO_SUSPEND: u32 = 4;

    /// The computer stays awake until this is dropped.
    pub(super) enum Hold {
        /// The desktop's own service, its word for letting go, and what it knows us by.
        Desktop(Proxy<'static>, &'static str, u32),
        /// (Let go as the descriptor closes.)
        Logind(#[allow(dead_code)] OwnedFd),
    }

    impl Drop for Hold {
        fn drop(&mut self) {
            if let Hold::Desktop(service, let_go, cookie) = self {
                let _ = service.call_method(*let_go, cookie);
            }
        }
    }

    /// The desktop itself is asked first, over its `session` bus: GNOME doesn't go by logind's
    /// locks for this, and KDE keeps the screen on for one. Logind is for where nothing on that
    /// bus knows how: a window manager on its own.
    pub(super) fn hold(session: Option<&Connection>) -> zbus::Result<Hold> {
        if let Some(bus) = session {
            let asked = session_manager(bus).or_else(|_| power_manager(bus));
            if let Ok(hold) = asked {
                return Ok(hold);
            }
        }
        logind(&Connection::system()?)
    }

    /// GNOME's way, and that of the desktops that came from it.
    fn session_manager(bus: &Connection) -> zbus::Result<Hold> {
        let service = Proxy::new(bus, "org.gnome.SessionManager", "/org/gnome/SessionManager", "org.gnome.SessionManager")?;
        ask(service, "Uninhibit", &(APP, 0u32, WHY, NO_SUSPEND))
    }

    /// KDE's and Xfce's.
    fn power_manager(bus: &Connection) -> zbus::Result<Hold> {
        let service = Proxy::new(bus, "org.freedesktop.PowerManagement", "/org/freedesktop/PowerManagement/Inhibit", "org.freedesktop.PowerManagement.Inhibit")?;
        ask(service, "UnInhibit", &(APP, WHY))
    }

    fn ask(service: Proxy<'static>, let_go: &'static str, args: &(impl serde::Serialize + DynamicType)) -> zbus::Result<Hold> {
        // (Another desktop's service, installed beside the one that runs, is not to be started.)
        let cookie = service.call_with_flags("Inhibit", MethodFlags::NoAutoStart.into(), args)?;
        Ok(Hold::Desktop(service, let_go, cookie.unwrap_or_default()))
    }

    /// Only "idle": a lock on "sleep" would stand in the way of the listener's own Suspend too.
    fn logind(system: &Connection) -> zbus::Result<Hold> {
        let manager = Proxy::new(system, "org.freedesktop.login1", "/org/freedesktop/login1", "org.freedesktop.login1.Manager")?;
        Ok(Hold::Logind(manager.call("Inhibit", &("idle", APP, WHY, "block"))?))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_computer_stays_awake_while_music_plays_and_a_little_after() {
        let t0 = Instant::now();
        let at = |secs| t0 + Duration::from_secs(secs);
        let mut a = Awake::default();
        assert_eq!(a.look(false, at(0)), None);
        assert_eq!(a.look(true, at(1)), Some(true));
        assert_eq!(a.look(true, at(5000)), None, "asked for once");
        // The next track takes its time to open.
        assert_eq!(a.look(false, at(5010)), None);
        assert_eq!(a.look(true, at(5020)), None);
        // A pause, or the end of the queue.
        assert_eq!(a.look(false, at(5049)), None);
        assert_eq!(a.look(false, at(5050)), Some(false));
        assert_eq!(a.look(false, at(6000)), None);
        assert_eq!(a.look(true, at(6001)), Some(true));
    }

    /// The pause that gives the output back lets the computer sleep too.
    #[test]
    fn a_pause_lets_go_of_the_computer_and_the_output_alike() {
        if !cfg!(target_os = "ios") {
            assert_eq!(LET_GO, crate::PAUSE_RELEASE);
        }
    }
}
