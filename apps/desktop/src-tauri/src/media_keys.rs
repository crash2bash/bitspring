//! What media keys, headphone buttons and the system's own player ask for (Mac, iPhone, Windows,
//! Linux: apple_media.rs, windows_media.rs, linux_media.rs), carried out one after another, in
//! the order it was asked, on a thread of its own. Play may have to start the track anew (its
//! output was given back in a long pause, see `PAUSE_RELEASE`, or failed), and that opens a file
//! and a device: seconds, on a thread of the system's that is the app's main one on a Mac and an
//! iPhone and answers everything else on Linux. On an iPhone calls and changes of route have
//! their turn here too (ios_session.rs), and the app is kept awake for each.

use std::sync::atomic::Ordering;
use std::sync::{OnceLock, mpsc};

use tauri::{AppHandle, Manager};

use crate::AppState;

type Press = Box<dyn FnOnce() + Send>;

/// Carry `press` out after those that came before it. Never waits.
pub(crate) fn in_turn(press: impl FnOnce() + Send + 'static) {
    #[cfg(target_os = "ios")]
    let press = {
        let awake = crate::apple_media::stay_awake();
        move || {
            press();
            drop(awake);
        }
    };
    static TURNS: OnceLock<mpsc::Sender<Press>> = OnceLock::new();
    let turns = TURNS.get_or_init(|| {
        let (tx, rx) = mpsc::channel::<Press>();
        let _ = std::thread::Builder::new().name("hifi-keys".into()).spawn(move || rx.iter().for_each(|press| press()));
        tx
    });
    let _ = turns.send(Box::new(press));
}

/// What a press comes to.
#[derive(Debug, PartialEq)]
enum Does {
    /// What is loaded plays, or pauses.
    Playing(bool),
    /// Nothing is loaded: the window starts its queue, as its own play button does. (iPhone: the
    /// core does, where it can.)
    Queue,
    Nothing,
}

/// `play`: what was asked for; None: the one key for both. `playing`: whether what is loaded
/// plays; None: nothing is loaded.
fn does(play: Option<bool>, playing: Option<bool>) -> Does {
    match (play, playing) {
        (_, Some(playing)) => Does::Playing(play.unwrap_or(!playing)),
        (Some(false), None) => Does::Nothing,
        (_, None) => Does::Queue,
    }
}

/// Play (`Some(true)`), Pause (`Some(false)`), or the one key for both (None).
pub(crate) fn play(app: &AppHandle, play: Option<bool>) {
    let app = app.clone();
    if play == Some(false) {
        app.state::<AppState>().pauses.fetch_add(1, Ordering::AcqRel);
    }
    #[cfg(target_os = "ios")]
    let pauses = app.state::<AppState>().pauses.load(Ordering::Acquire);
    #[cfg(target_os = "ios")]
    let play = now(&app, play);
    let slept = pressed(&app.state::<AppState>(), play);
    in_turn(move || {
        let state = app.state::<AppState>();
        // (A player whose output failed shows as paused: see `status`. iPhone: a queue played to
        // its end starts again as one whose player is gone by now.)
        let playing = state.player.lock().unwrap().as_ref().filter(|p| cfg!(desktop) || !p.is_finished()).map(|p| !p.is_paused() && p.output_error().is_none());
        match does(play, playing) {
            Does::Playing(play) => crate::set_playing_unless_asleep(&state, play, slept),
            #[cfg(desktop)]
            Does::Queue => crate::remote_command(&app, "toggle"),
            #[cfg(target_os = "ios")]
            Does::Queue => {
                if !crate::play_entry_again(&state, slept) {
                    ask_ui_to_play(&app, pauses);
                }
            }
            Does::Nothing => {}
        }
    });
}

/// The sleep timer's count as a key is pressed: the timer ending the music before the press has its
/// turn has the last word. Not a timer that was over by the press (it can be, an iPhone's app was
/// asleep at the time): the listener wants music after it. Never waits.
fn pressed(state: &AppState, play: Option<bool>) -> u64 {
    if play.unwrap_or_else(|| crate::player_now(state).is_some_and(|p| p.as_ref().is_none_or(|p| p.is_paused()))) {
        crate::drop_overdue_sleep(state);
    }
    state.slept.load(Ordering::Acquire)
}

/// iPhone: what can be done of a press at once, before those that came before it are through
/// (Next, whose track opens from a slow share), and what is left to do in turn. Never waits.
#[cfg(target_os = "ios")]
fn now(app: &AppHandle, play: Option<bool>) -> Option<bool> {
    // (Music about to go on by itself after a call shows as paused: the one key means Play.)
    if play.is_none() && crate::ios_session::going_on() {
        return Some(true);
    }
    if play == Some(true) {
        return play;
    }
    if play == Some(false) {
        crate::ios_session::stays_paused();
    }
    let state = app.state::<AppState>();
    let player = crate::player_now(&state);
    match player.as_ref().and_then(|p| p.as_ref()).filter(|p| !p.is_paused() && !p.is_finished() && p.output_error().is_none()) {
        // What plays is silent now, and what opens meanwhile starts paused in its turn.
        Some(p) => {
            p.set_paused(true);
            Some(false)
        }
        None => play,
    }
}

/// iPhone: Play where the core has nothing to go by: the UI knows what waits (the place kept of
/// the last time, say). The app stays awake until that is loaded. `pauses`: the count of Pauses as
/// Play was pressed: one pressed since, with nothing loaded yet to pause, has the last word.
#[cfg(target_os = "ios")]
fn ask_ui_to_play(app: &AppHandle, pauses: u64) {
    let (app, awake) = (app.clone(), crate::apple_media::stay_awake());
    std::thread::spawn(move || {
        crate::remote_command(&app, "resume");
        for _ in 0..100 {
            std::thread::sleep(std::time::Duration::from_millis(100));
            let state = app.state::<AppState>();
            if state.player.lock().unwrap().is_some() {
                if state.pauses.load(Ordering::Acquire) != pauses {
                    crate::set_playing(&state, false);
                }
                break;
            }
        }
        drop(awake);
    });
}

/// Jump to where `to` says, in seconds, given where the track stands when this has its turn.
/// `rev`: the track it is meant for, as the system's player was given it; another one that plays by
/// then is left alone. None: the system doesn't say.
pub(crate) fn seek(app: &AppHandle, rev: Option<u64>, to: impl FnOnce(f64) -> f64 + Send + 'static) {
    let app = app.clone();
    in_turn(move || crate::seek_from(&app.state::<AppState>(), rev, to));
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::Duration;

    #[test]
    fn the_one_key_turns_round_what_plays() {
        assert_eq!(does(None, Some(true)), Does::Playing(false));
        assert_eq!(does(None, Some(false)), Does::Playing(true));
        for playing in [true, false] {
            assert_eq!(does(Some(true), Some(playing)), Does::Playing(true));
            assert_eq!(does(Some(false), Some(playing)), Does::Playing(false));
        }
        // Nothing loaded: Pause has nothing to do.
        assert_eq!(does(None, None), Does::Queue);
        assert_eq!(does(Some(true), None), Does::Queue);
        assert_eq!(does(Some(false), None), Does::Nothing);
    }

    /// Play that has to open the output first, and a Pause right after it: the Pause waits, and
    /// has the last word. The thread the keys come on never does.
    #[test]
    fn presses_are_carried_out_in_the_order_they_came() {
        let (tx, rx) = mpsc::channel();
        let asked = std::time::Instant::now();
        for i in 0..20 {
            let tx = tx.clone();
            in_turn(move || {
                if i == 0 {
                    std::thread::sleep(Duration::from_millis(300));
                }
                tx.send(i).unwrap();
            });
        }
        assert!(asked.elapsed() < Duration::from_millis(250));
        let done: Vec<i32> = (0..20).map(|_| rx.recv_timeout(Duration::from_secs(10)).unwrap()).collect();
        assert_eq!(done, (0..20).collect::<Vec<_>>());
    }
}
