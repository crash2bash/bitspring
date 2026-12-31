//! iPhone and Mac system integration: the "Now Playing" player (lock screen and Control Center
//! on the iPhone, Control Center and the menu bar on the Mac) and the remote commands that come
//! from it, from headphone buttons, from CarPlay or a watch — and, on the Mac, from the
//! keyboard's media keys (⏮ ⏯ ⏭), which macOS sends to whichever app is Now Playing.
//!
//! iPhone: the commands act on the same state as the UI's buttons, so the UI just sees the
//! change on its next status poll (the page may be suspended under the lock screen).
//! Mac: track changes go to the window, like the phone remote's, so they behave exactly as its
//! buttons do (the queue there may hold streaming tracks).

use std::ptr::NonNull;
use std::sync::Mutex;
use std::time::Instant;

use block2::RcBlock;
use objc2::encode::{Encode, Encoding, RefEncode};
use objc2::rc::Retained;
use objc2::runtime::{AnyClass, AnyObject};
#[cfg(target_os = "ios")]
use objc2::{class, runtime::Bool};
use objc2::{AnyThread, msg_send};
use objc2_foundation::{NSData, NSMutableDictionary, NSNumber, NSString};
use objc2_media_player::{
    MPChangePlaybackPositionCommandEvent, MPMediaItemArtwork, MPMediaItemPropertyAlbumTitle,
    MPMediaItemPropertyArtist, MPMediaItemPropertyArtwork, MPMediaItemPropertyPlaybackDuration,
    MPMediaItemPropertyTitle, MPNowPlayingInfoCenter, MPNowPlayingInfoPropertyElapsedPlaybackTime,
    MPNowPlayingInfoPropertyPlaybackRate, MPRemoteCommandCenter, MPRemoteCommandEvent, MPRemoteCommandHandlerStatus,
};
use tauri::{AppHandle, Manager};

use crate::AppState;

/// What the lock screen shows for the current track.
pub struct TrackInfo {
    pub title: String,
    pub artist: Option<String>,
    pub album: Option<String>,
    pub duration: f64,
    pub cover: Option<Vec<u8>>,
}

#[repr(C)]
#[derive(Clone, Copy)]
struct CGSize {
    width: f64,
    height: f64,
}
// SAFETY: matches CoreGraphics' CGSize on 64-bit Apple platforms.
unsafe impl Encode for CGSize {
    const ENCODING: Encoding = Encoding::Struct("CGSize", &[f64::ENCODING, f64::ENCODING]);
}
unsafe impl RefEncode for CGSize {
    const ENCODING_REF: Encoding = Encoding::Pointer(&Self::ENCODING);
}

/// The last track info we published, kept so play/pause/seek updates can resend it whole.
struct Published {
    info: Retained<NSMutableDictionary<NSString, AnyObject>>,
    rev: u64,
    paused: bool,
    /// Position we last told iOS, and when: iOS runs the clock on from there by itself.
    position: f64,
    at: Instant,
}

// SAFETY: only touched on the main thread (see `on_main`).
unsafe impl Send for Published {}

static PUBLISHED: Mutex<Option<Published>> = Mutex::new(None);

fn on_main(app: &AppHandle, f: impl FnOnce() + Send + 'static) {
    let _ = app.run_on_main_thread(f);
}

fn number(v: f64) -> Retained<AnyObject> {
    // NSNumber → NSValue → NSObject → AnyObject
    Retained::into_super(Retained::into_super(Retained::into_super(NSNumber::new_f64(v))))
}

fn string(s: &str) -> Retained<AnyObject> {
    Retained::into_super(Retained::into_super(NSString::from_str(s)))
}

fn artwork(bytes: &[u8]) -> Option<Retained<AnyObject>> {
    let data = NSData::with_bytes(bytes);
    #[cfg(target_os = "ios")]
    let image: Option<Retained<AnyObject>> = {
        let class = AnyClass::get(c"UIImage")?;
        // SAFETY: +[UIImage imageWithData:] returns an autoreleased image or nil.
        unsafe { msg_send![class, imageWithData: &*data] }
    };
    #[cfg(target_os = "macos")]
    let image: Option<Retained<AnyObject>> = {
        let class = AnyClass::get(c"NSImage")?;
        // SAFETY: -[NSImage initWithData:] on a fresh allocation returns the image or nil.
        unsafe {
            let fresh: objc2::rc::Allocated<AnyObject> = msg_send![class, alloc];
            msg_send![fresh, initWithData: &*data]
        }
    };
    let image = image?;
    // SAFETY: plain property read on a live UIImage / NSImage (NSSize is CGSize).
    let size: CGSize = unsafe { msg_send![&*image, size] };
    let handler = RcBlock::new(move |_: CGSize| -> NonNull<AnyObject> { NonNull::from(&*image) });
    // SAFETY: -[MPMediaItemArtwork initWithBoundsSize:requestHandler:] (iOS 10+, macOS 10.13.2+); the block
    // keeps the image alive and returns it for any requested size.
    let art: Retained<MPMediaItemArtwork> =
        unsafe { msg_send![MPMediaItemArtwork::alloc(), initWithBoundsSize: size, requestHandler: &*handler] };
    Some(Retained::into_super(Retained::into_super(art)))
}

/// A new track started.
pub fn set_track(app: &AppHandle, rev: u64, t: TrackInfo) {
    on_main(app, move || {
        let info = NSMutableDictionary::<NSString, AnyObject>::new();
        // SAFETY: the keys are MediaPlayer's constant strings.
        unsafe {
            info.insert(MPMediaItemPropertyTitle, &*string(&t.title));
            if let Some(a) = &t.artist {
                info.insert(MPMediaItemPropertyArtist, &*string(a));
            }
            if let Some(a) = &t.album {
                info.insert(MPMediaItemPropertyAlbumTitle, &*string(a));
            }
            info.insert(MPMediaItemPropertyPlaybackDuration, &*number(t.duration));
            if let Some(art) = t.cover.as_deref().and_then(artwork) {
                info.insert(MPMediaItemPropertyArtwork, &*art);
            }
        }
        let mut g = PUBLISHED.lock().unwrap();
        *g = Some(Published { info, rev, paused: false, position: 0.0, at: Instant::now() });
        publish(g.as_ref().unwrap());
    });
}

/// The cover for the track `set_track` gave without one, found since (the album's): added to
/// what the lock screen shows, at the position it has reached. Call in turn with `set_track`
/// (the main thread takes both in the order they came).
pub fn set_cover(app: &AppHandle, rev: u64, cover: Vec<u8>) {
    on_main(app, move || {
        let mut g = PUBLISHED.lock().unwrap();
        let Some(p) = g.as_mut().filter(|p| p.rev == rev) else { return };
        let Some(art) = artwork(&cover) else { return };
        // SAFETY: the key is MediaPlayer's constant string.
        unsafe { p.info.insert(MPMediaItemPropertyArtwork, &*art) };
        if !p.paused {
            p.position += p.at.elapsed().as_secs_f64();
            p.at = Instant::now();
        }
        publish(p);
    });
}

/// Nothing is loaded any more.
pub fn clear(app: &AppHandle) {
    on_main(app, || {
        *PUBLISHED.lock().unwrap() = None;
        // SAFETY: plain property writes on the shared center.
        unsafe {
            let center = MPNowPlayingInfoCenter::defaultCenter();
            center.setNowPlayingInfo(None);
            #[cfg(target_os = "macos")]
            center.setPlaybackState(objc2_media_player::MPNowPlayingPlaybackState::Stopped);
        }
    });
}

fn publish(p: &Published) {
    // SAFETY: the keys are MediaPlayer's constant strings; the center is a singleton.
    unsafe {
        p.info.insert(MPNowPlayingInfoPropertyElapsedPlaybackTime, &*number(p.position));
        p.info.insert(MPNowPlayingInfoPropertyPlaybackRate, &*number(if p.paused { 0.0 } else { 1.0 }));
        let center = MPNowPlayingInfoCenter::defaultCenter();
        center.setNowPlayingInfo(Some(&p.info));
        // The Mac has no audio session to tell it whether we play: it must be told, or the
        // media keys go to another app.
        #[cfg(target_os = "macos")]
        center.setPlaybackState(if p.paused {
            objc2_media_player::MPNowPlayingPlaybackState::Paused
        } else {
            objc2_media_player::MPNowPlayingPlaybackState::Playing
        });
    }
}

/// Called from the queue thread every tick: resend position and rate when the user paused,
/// resumed or seeked (iOS extrapolates the clock in between on its own).
pub fn sync(app: &AppHandle, rev: u64, position: f64, paused: bool) {
    let stale = {
        let g = PUBLISHED.lock().unwrap();
        g.as_ref().is_some_and(|p| {
            let expected = if p.paused { p.position } else { p.position + p.at.elapsed().as_secs_f64() };
            p.rev == rev && (p.paused != paused || (position - expected).abs() > 1.0)
        })
    };
    if stale {
        on_main(app, move || {
            let mut g = PUBLISHED.lock().unwrap();
            if let Some(p) = g.as_mut().filter(|p| p.rev == rev) {
                p.paused = paused;
                p.position = position;
                p.at = Instant::now();
                publish(p);
            }
        });
    }
}

type Handler = RcBlock<dyn Fn(NonNull<MPRemoteCommandEvent>) -> MPRemoteCommandHandlerStatus>;

fn handler(app: &AppHandle, f: impl Fn(&AppHandle, &MPRemoteCommandEvent) + 'static) -> Handler {
    let app = app.clone();
    RcBlock::new(move |event: NonNull<MPRemoteCommandEvent>| {
        // SAFETY: MediaPlayer passes a live event for the duration of the call.
        f(&app, unsafe { event.as_ref() });
        MPRemoteCommandHandlerStatus::Success
    })
}

/// iPhone: carry out a remote command that opens a file or the output, off the main thread, and
/// have iOS keep the app running until it is done. In a long pause the app sleeps (its output was
/// given back, see `PAUSE_RELEASE`), and iOS wakes it for the command alone: without this it
/// could be put back to sleep before the music starts.
#[cfg(target_os = "ios")]
fn awake(app: &AppHandle, f: impl FnOnce(&AppState) + Send + 'static) {
    let app = app.clone();
    let todo = Mutex::new(Some(f));
    // (Called on a thread of the system's, which keeps the app awake until the block returns;
    // called again, with true, when the time is up: the work is taken by then, and opening a
    // file can't be broken off.)
    let block = RcBlock::new(move |expired: Bool| {
        let f = todo.lock().unwrap_or_else(|p| p.into_inner()).take();
        let Some(f) = f else { return };
        if expired.as_bool() {
            // True at the first call: iOS gives no time beyond the command's own. The block is
            // to return at once then; the command is still carried out, in the time there is.
            let app = app.clone();
            std::thread::spawn(move || f(&app.state::<AppState>()));
        } else {
            f(&app.state::<AppState>());
        }
    });
    let reason = NSString::from_str("Play from the lock screen");
    // SAFETY: -[NSProcessInfo performExpiringActivityWithReason:usingBlock:] (iOS 8.2+) copies
    // the block, whose captures are Send, and may be called from any thread.
    unsafe {
        let process: Retained<AnyObject> = msg_send![class!(NSProcessInfo), processInfo];
        let _: () = msg_send![&*process, performExpiringActivityWithReason: &*reason, usingBlock: &*block];
    }
}

/// iPhone: Play is on its way (see [`play_anew`]), and what is wanted by now: true to play,
/// false to be paused after all.
#[cfg(target_os = "ios")]
static RESUMING: Mutex<Option<bool>> = Mutex::new(None);

/// iPhone: Play for a player without its output: the track starts anew, off the main thread. A
/// Pause that comes meanwhile finds only the old player, so it is kept in `resuming` (the lock on
/// [`RESUMING`]) and done here.
#[cfg(target_os = "ios")]
fn play_anew(app: &AppHandle, resuming: &mut Option<bool>) {
    *resuming = Some(true);
    awake(app, |state| {
        let wanted = || RESUMING.lock().unwrap_or_else(|p| p.into_inner());
        {
            let mut now = wanted();
            if *now == Some(false) {
                *now = None;
                return;
            }
        }
        crate::set_playing(state, true);
        // (Held to the end: a command that comes now waits, and then finds the new player. Not
        // through `set_playing`: it may wait for a file being opened, and the main thread, where
        // the commands come, with it.)
        let mut now = wanted();
        if now.take() == Some(false) && let Some(p) = state.player.lock().unwrap().as_ref() {
            p.set_paused(true);
        }
    });
}

/// Hook up the remote commands. Call once, on the main thread.
pub fn install(app: &AppHandle) {
    let paused = |app: &AppHandle, value: Option<bool>| {
        let state = app.state::<AppState>();
        #[cfg(target_os = "ios")]
        let mut resuming = RESUMING.lock().unwrap_or_else(|p| p.into_inner());
        #[cfg(target_os = "ios")]
        if let Some(play) = resuming.as_mut() {
            *play = value.map_or(!*play, |pause| !pause);
            return;
        }
        let loaded = match state.player.lock().unwrap().as_ref() {
            // iPhone: Play when the output was given back in a long pause, or failed (the
            // headphones pulled out), starts the track anew, as the UI's button does (see
            // `set_playing`). (Looked at under the lock the output is given back under: it
            // can't go between the look and letting the player play on.)
            #[cfg(target_os = "ios")]
            Some(p) if value != Some(true) && p.is_paused() && (p.output_released() || p.output_error().is_some()) => {
                play_anew(app, &mut resuming);
                true
            }
            Some(p) => {
                p.set_paused(value.unwrap_or(!p.is_paused()));
                true
            }
            None => false,
        };
        // Mac: nothing loaded — "play" starts the window's queue, as its own play button does.
        #[cfg(target_os = "macos")]
        if !loaded && value != Some(true) {
            crate::remote_command(app, "toggle");
        }
        #[cfg(not(target_os = "macos"))]
        let _ = loaded;
    };
    // iPhone: track changes open files, off the main thread.
    #[cfg(target_os = "ios")]
    let jump = |app: &AppHandle, delta: i64| awake(app, move |state| crate::jump(state, delta));
    #[cfg(target_os = "macos")]
    let jump = |app: &AppHandle, delta: i64| crate::remote_command(app, if delta > 0 { "next" } else { "prev" });
    // SAFETY: the shared command center is a singleton; handlers are retained by it.
    unsafe {
        let c = MPRemoteCommandCenter::sharedCommandCenter();
        c.playCommand().addTargetWithHandler(&handler(app, move |a, _| paused(a, Some(false))));
        c.pauseCommand().addTargetWithHandler(&handler(app, move |a, _| paused(a, Some(true))));
        c.togglePlayPauseCommand().addTargetWithHandler(&handler(app, move |a, _| paused(a, None)));
        c.nextTrackCommand().addTargetWithHandler(&handler(app, move |a, _| jump(a, 1)));
        c.previousTrackCommand().addTargetWithHandler(&handler(app, move |a, _| jump(a, -1)));
        c.changePlaybackPositionCommand().addTargetWithHandler(&handler(app, |a, e| {
            let e: &MPChangePlaybackPositionCommandEvent = &*(e as *const _ as *const MPChangePlaybackPositionCommandEvent);
            crate::seek_to(&a.state::<AppState>(), e.positionTime());
        }));
    }
}
