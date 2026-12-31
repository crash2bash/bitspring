//! iPhone: what iOS does to the audio by itself, met with what the core plays. A call or another
//! app takes it (the rules: `hifi_engine::interruptions`), the output route changes (the rules:
//! `route_watch.rs` in the engine), the system's audio service starts over. All but the route's
//! news for the UI is carried out in turn with the lock screen's keys (media_keys.rs), with the
//! app kept awake until it is done.

use std::sync::atomic::Ordering;
use std::sync::{Mutex, MutexGuard};
use std::time::{Duration, Instant};

use hifi_engine::interruptions::Interruptions;
use hifi_engine::ios_out::{self, SessionEvent};
use tauri::{AppHandle, Emitter, Manager};

use crate::AppState;

/// (Locked on its own for a moment, never while taking another lock or asking iOS.)
static RULES: Mutex<Interruptions> = Mutex::new(Interruptions::new());

fn rules() -> MutexGuard<'static, Interruptions> {
    RULES.lock().unwrap_or_else(|p| p.into_inner())
}

/// After a call the route (the headphones' music profile) and the audio itself may take this
/// long to be back; what isn't by then stays paused.
const BACK_WITHIN: Duration = Duration::from_secs(3);

/// Follow iOS from now on. Call once.
pub fn install(app: &AppHandle) {
    let app = app.clone();
    let shown = Mutex::new(ios_out::route_uid());
    // (Called on the main thread too: nothing here waits.)
    ios_out::watch_session(move |event| {
        if let SessionEvent::Route { plugged } = event {
            return tell_route(&app, &shown, plugged);
        }
        let app = app.clone();
        let slept = app.state::<AppState>().slept.load(Ordering::Acquire);
        crate::media_keys::in_turn(move || carry_out(&app.state::<AppState>(), event, slept));
    });
}

/// The UI's `outputs` event (native.rs), when the route is another one than it was last told.
fn tell_route(app: &AppHandle, shown: &Mutex<Option<String>>, plugged: bool) {
    let now = ios_out::route_uid();
    if std::mem::replace(&mut *shown.lock().unwrap(), now.clone()) != now {
        let arrived: Vec<String> = now.into_iter().filter(|_| plugged).collect();
        let _ = app.emit("outputs", serde_json::json!({ "arrived": arrived }));
    }
}

/// `slept`: the sleep timer's count when iOS said it: music the timer has ended since then
/// doesn't go on.
fn carry_out(state: &AppState, event: SessionEvent, slept: u64) {
    match event {
        SessionEvent::Taken => crate::yield_output(state, |playing| rules().began(playing)),
        SessionEvent::Over { may_resume } => {
            if rules().ended(may_resume) {
                go_on(state, slept);
            }
        }
        // (iOS stopped the output: paused, whatever the route looks like. The player says that
        // its output went once it has looked.)
        SessionEvent::Unplugged => crate::yield_output(state, |_| rules().stays_paused()),
        SessionEvent::Moved => crate::follow_route(state),
        SessionEvent::Reset => {
            rules().stays_paused();
            crate::drop_output(state);
        }
        SessionEvent::Route { .. } => {}
    }
}

/// The call is over: the music goes on where it stood, once the output it played on is back. If
/// that went meanwhile (the headphones put away) it stays paused, as when they are pulled out.
fn go_on(state: &AppState, slept: u64) {
    // (The sleep timer's time came during the call, with the app asleep: it doesn't.)
    crate::sleep_if_due(state);
    let until = Instant::now() + BACK_WITHIN;
    let back = loop {
        // The listener paused or stopped it, or started something, meanwhile. Or the next call is
        // here already: its turn comes after this one's, and the music goes on after that.
        if !rules().starting() || ios_out::audio_away() {
            return;
        }
        let last = Instant::now() >= until;
        // (A blind or channel test has no `current`: nothing here started it.)
        let loaded = state.current.lock().unwrap().is_some();
        // (Ours first: what route there is without that says little.)
        let back = (loaded && ios_out::activate().is_ok()).then(|| state.player.lock().unwrap().as_ref()?.route_is_back(!last)).flatten();
        if back.is_some() || last || !loaded {
            break back;
        }
        std::thread::sleep(Duration::from_millis(100));
    };
    if let Some(there) = back {
        // (Asked once more in turn: the listener may have paused it, or loaded another track paused,
        // while iOS was asked for the audio. And there only: headphones gone again by then must not
        // leave the music to the speaker.)
        crate::set_playing_if(state, true, slept, Some(&there), || rules().starting());
    }
    rules().settled();
}

/// Music is about to start: whether it may. False during a call: it is to stay paused, and goes
/// on after it. Another player's audio is taken from it: the listener pressed Play here. (A call
/// that iOS told us nothing of, as it began before anything played here, has no end we would
/// hear of either: true, and the start says that the audio is taken.)
///
/// `taken`: how many times the audio had been taken when the music was asked for. Taken again
/// since, it isn't taken back: the listener turned to the other app while the file opened. Taken
/// and given back since, it plays only with iOS's word that music may go on, as what played before.
pub fn may_play(taken: u64) -> bool {
    let since = ios_out::times_taken() != taken;
    let away = ios_out::audio_away();
    if !away && since && !ios_out::gave_leave() {
        rules().stays_paused();
        return false;
    }
    let may = !away || (!since && ios_out::activate().is_ok());
    if may {
        rules().ours();
    } else {
        rules().waits();
    }
    may
}

/// What is paused for a call stays paused after it: the listener paused it, or loaded something
/// else without playing it, or the sleep timer ended the music.
pub fn stays_paused() {
    rules().stays_paused();
}

/// A call is over and the music about to go on by itself.
pub fn going_on() -> bool {
    rules().starting()
}
