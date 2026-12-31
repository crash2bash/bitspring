//! iPhone and Mac system integration: the "Now Playing" player (lock screen and Control Center
//! on the iPhone, Control Center and the menu bar on the Mac) and the remote commands that come
//! from it, from headphone buttons, from CarPlay or a watch — and, on the Mac, from the
//! keyboard's media keys (⏮ ⏯ ⏭), which macOS sends to whichever app is Now Playing.
//!
//! All are carried out in turn, off the main thread (media_keys.rs).
//! iPhone: the commands act on the same state as the UI's buttons, so the UI just sees the
//! change on its next status poll (the page may be suspended under the lock screen).
//! Mac: track changes go to the window, like the phone remote's, so they behave exactly as its
//! buttons do (the queue there may hold streaming tracks).

use std::ptr::NonNull;
use std::sync::Mutex;
#[cfg(target_os = "ios")]
use std::sync::mpsc;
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
use tauri::AppHandle;
#[cfg(target_os = "ios")]
use tauri::Manager;

#[cfg(target_os = "ios")]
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

/// iPhone: iOS keeps the app running until this is dropped (see [`stay_awake`]).
#[cfg(target_os = "ios")]
pub(crate) struct Awake(#[allow(dead_code)] mpsc::Sender<()>);

/// iPhone: have iOS keep the app running while something is carried out off the main thread that
/// opens a file or the output. In a long pause the app sleeps (its output was given back, see
/// `PAUSE_RELEASE`), as it does soon after a call has stopped the music, and iOS wakes it for one
/// command or one notification alone: without this it could be put back to sleep before the
/// music starts.
#[cfg(target_os = "ios")]
pub(crate) fn stay_awake() -> Awake {
    let (awake, until) = mpsc::channel();
    let until = Mutex::new(until);
    // (Called on a thread of the system's, which keeps the app awake until the block returns;
    // called again, with true, when the time is up, or at once where iOS gives none beyond the
    // command's own: there is nothing to do about it, what is under way can't be broken off.)
    let block = RcBlock::new(move |expired: Bool| {
        if !expired.as_bool() {
            let _: Result<(), _> = until.lock().unwrap_or_else(|p| p.into_inner()).recv();
        }
    });
    let reason = NSString::from_str("Playing on");
    // SAFETY: -[NSProcessInfo performExpiringActivityWithReason:usingBlock:] (iOS 8.2+) copies
    // the block, whose captures are Send, and may be called from any thread.
    unsafe {
        let process: Retained<AnyObject> = msg_send![class!(NSProcessInfo), processInfo];
        let _: () = msg_send![&*process, performExpiringActivityWithReason: &*reason, usingBlock: &*block];
    }
    Awake(awake)
}

/// Hook up the remote commands. Call once, on the main thread.
pub fn install(app: &AppHandle) {
    let play = |app: &AppHandle, play: Option<bool>| crate::media_keys::play(app, play);
    // iPhone: track changes open files, off the main thread.
    #[cfg(target_os = "ios")]
    let jump = |app: &AppHandle, delta: i64| {
        let app = app.clone();
        let slept = app.state::<AppState>().slept.load(std::sync::atomic::Ordering::Acquire);
        crate::media_keys::in_turn(move || crate::jump(&app.state::<AppState>(), delta, slept));
    };
    #[cfg(target_os = "macos")]
    let jump = |app: &AppHandle, delta: i64| crate::remote_command(app, if delta > 0 { "next" } else { "prev" });
    // SAFETY: the shared command center is a singleton; handlers are retained by it.
    unsafe {
        let c = MPRemoteCommandCenter::sharedCommandCenter();
        c.playCommand().addTargetWithHandler(&handler(app, move |a, _| play(a, Some(true))));
        c.pauseCommand().addTargetWithHandler(&handler(app, move |a, _| play(a, Some(false))));
        c.togglePlayPauseCommand().addTargetWithHandler(&handler(app, move |a, _| play(a, None)));
        c.nextTrackCommand().addTargetWithHandler(&handler(app, move |a, _| jump(a, 1)));
        c.previousTrackCommand().addTargetWithHandler(&handler(app, move |a, _| jump(a, -1)));
        c.changePlaybackPositionCommand().addTargetWithHandler(&handler(app, |a, e| {
            let e: &MPChangePlaybackPositionCommandEvent = &*(e as *const _ as *const MPChangePlaybackPositionCommandEvent);
            let secs = e.positionTime();
            crate::media_keys::seek(a, None, move |_| secs);
        }));
    }
}
