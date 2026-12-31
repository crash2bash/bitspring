//! What iOS does to the audio by itself (`ios_session.rs`), on the iOS simulator: a call, another
//! app, headphones and DACs coming and going, Play on the lock screen after the queue's end. The
//! simulator has neither calls nor routes of its own to change, so the test tells the core of
//! them as iOS does (the session's notifications) and stands in for the session's answers about
//! its route and whether it may be active. The rest is real: the core, the audio unit, a file of
//! silence. What only a phone shows (when iOS tells what, and the app asleep) it can't.
//!
//! By hand, with a simulator booted (`xcrun simctl boot <device>`):
//! ```text
//! IPHONEOS_DEPLOYMENT_TARGET=17.0 CARGO_TARGET_AARCH64_APPLE_IOS_SIM_RUNNER="xcrun simctl spawn booted" \
//!   cargo test -p bitspring-native --no-default-features --target aarch64-apple-ios-sim --test ios_session -- --ignored --nocapture
//! ```
#![cfg(target_os = "ios")]

use std::cell::RefCell;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Mutex, OnceLock};
use std::time::{Duration, Instant};

use bitspring_native::native::{self, Config};
use objc2::rc::Retained;
use objc2::runtime::{AnyObject, Bool, Imp, NSObject, Sel};
use objc2::{AnyThread, DefinedClass, class, define_class, msg_send, sel};
use objc2_foundation::{NSArray, NSError, NSMutableDictionary, NSNotificationCenter, NSNumber, NSString};
use serde_json::{Value, json};

// ---------------------------------------------------------------------------------------------
// The session's stand-ins
// ---------------------------------------------------------------------------------------------

/// The route there is: its port's uid and type.
static ROUTE: Mutex<(&str, &str)> = Mutex::new(SPEAKER);
/// iOS keeps the audio for a call.
static REFUSED: AtomicBool = AtomicBool::new(false);
static SET_ACTIVE: OnceLock<Imp> = OnceLock::new();

const SPEAKER: (&str, &str) = ("Speaker", "Speaker");
const DAC: (&str, &str) = ("dac", "USBAudio");
const MUSIC: (&str, &str) = ("AA:BB:CC:DD:EE:FF-tacl", "BluetoothA2DPOutput");
const CALL: (&str, &str) = ("AA:BB:CC:DD:EE:FF-tsco", "BluetoothHFP");

define_class!(
    // SAFETY: NSObject has no rules for its subclasses; nothing here has a Drop.
    #[unsafe(super(NSObject))]
    #[ivars = RefCell<(&'static str, &'static str)>]
    struct Port;

    impl Port {
        #[unsafe(method_id(UID))]
        fn uid(&self) -> Retained<NSString> {
            NSString::from_str(self.ivars().borrow().0)
        }
        #[unsafe(method_id(portName))]
        fn name(&self) -> Retained<NSString> {
            NSString::from_str(self.ivars().borrow().0)
        }
        #[unsafe(method_id(portType))]
        fn kind(&self) -> Retained<NSString> {
            NSString::from_str(self.ivars().borrow().1)
        }
        #[unsafe(method_id(channels))]
        fn channels(&self) -> Option<Retained<NSArray>> {
            None
        }
    }
);

define_class!(
    // SAFETY: as above.
    #[unsafe(super(NSObject))]
    struct Route;

    impl Route {
        #[unsafe(method_id(outputs))]
        fn outputs(&self) -> Retained<NSArray<Port>> {
            let port = Port::alloc().set_ivars(RefCell::new(*ROUTE.lock().unwrap()));
            // SAFETY: NSObject's init.
            let port: Retained<Port> = unsafe { msg_send![super(port), init] };
            NSArray::from_retained_slice(&[port])
        }
    }
);

extern "C-unwind" fn current_route(_: &AnyObject, _: Sel) -> *mut Route {
    // SAFETY: NSObject's new; autoreleased as the real one's answer is.
    let route: Retained<Route> = unsafe { msg_send![<Route as objc2::ClassType>::class(), new] };
    Retained::autorelease_return(route)
}

extern "C-unwind" fn set_active(this: &AnyObject, cmd: Sel, active: Bool, error: *mut *mut NSError) -> Bool {
    if REFUSED.load(Ordering::SeqCst) {
        // AVAudioSessionErrorCodeInsufficientPriority
        let refused = NSError::new(561_017_449, &NSString::from_str("NSOSStatusErrorDomain"));
        // SAFETY: the caller's out pointer, for an autoreleased error.
        unsafe { *error = Retained::autorelease_ptr(refused) };
        return Bool::NO;
    }
    // SAFETY: the implementation this one stands in for, with its own signature.
    let real: extern "C-unwind" fn(&AnyObject, Sel, Bool, *mut *mut NSError) -> Bool = unsafe { std::mem::transmute(*SET_ACTIVE.get().unwrap()) };
    real(this, cmd, active, error)
}

fn stand_in() {
    // SAFETY: both have the signatures of the methods they stand in for.
    unsafe {
        let session: Retained<AnyObject> = msg_send![class!(AVAudioSession), sharedInstance];
        let of = session.class();
        let route: extern "C-unwind" fn(&AnyObject, Sel) -> *mut Route = current_route;
        of.instance_method(sel!(currentRoute)).unwrap().set_implementation(std::mem::transmute::<_, Imp>(route));
        let active: extern "C-unwind" fn(&AnyObject, Sel, Bool, *mut *mut NSError) -> Bool = set_active;
        let real = of.instance_method(sel!(setActive:error:)).unwrap().set_implementation(std::mem::transmute::<_, Imp>(active));
        SET_ACTIVE.set(real).unwrap();
    }
}

/// Post one of the session's notifications.
fn post(name: &str, info: &[(&str, usize)]) {
    let dict = NSMutableDictionary::<NSString, AnyObject>::new();
    for (key, value) in info {
        dict.insert(&*NSString::from_str(key), &**NSNumber::new_usize(*value));
    }
    // SAFETY: a notification with the info its receivers expect.
    unsafe { NSNotificationCenter::defaultCenter().postNotificationName_object_userInfo(&NSString::from_str(name), None, Some(dict.cast_unchecked())) };
}

fn began(reason: usize) {
    post("AVAudioSessionInterruptionNotification", &[("AVAudioSessionInterruptionTypeKey", 1), ("AVAudioSessionInterruptionReasonKey", reason)]);
}

fn ended(should_resume: bool) {
    let resume = usize::from(should_resume);
    post("AVAudioSessionInterruptionNotification", &[("AVAudioSessionInterruptionTypeKey", 0), ("AVAudioSessionInterruptionOptionKey", resume)]);
}

const PLUGGED: usize = 1;
const UNPLUGGED: usize = 2;
const CATEGORY: usize = 3;
const PICKED: usize = 4;

fn route(to: (&'static str, &'static str), reason: usize) {
    *ROUTE.lock().unwrap() = to;
    post("AVAudioSessionRouteChangeNotification", &[("AVAudioSessionRouteChangeReasonKey", reason)]);
}

/// Press a key of the lock screen: MediaPlayer hands the command to the core's handler. (No
/// public way to do it: the app never does.)
fn press(command: &str) {
    // SAFETY: MediaPlayer's own way in, with the types it has there (iOS 27).
    unsafe {
        let center: Retained<AnyObject> = msg_send![class!(MPRemoteCommandCenter), sharedCommandCenter];
        let command: Retained<AnyObject> = msg_send![&*center, performSelector: Sel::register(&std::ffi::CString::new(command).unwrap())];
        let event: Retained<AnyObject> = msg_send![&*command, newCommandEvent];
        let done = block2::RcBlock::new(|_: usize| {});
        let _: () = msg_send![&*command, invokeCommandWithEvent: &*event, completion: &*done];
    }
}

// ---------------------------------------------------------------------------------------------
// The core
// ---------------------------------------------------------------------------------------------

static EVENTS: Mutex<Vec<(String, Value)>> = Mutex::new(Vec::new());

/// The payloads of the events `name` since the last look.
fn told(name: &str) -> Vec<Value> {
    let mut events = EVENTS.lock().unwrap();
    let (these, rest) = events.drain(..).partition(|(n, _)| n == name);
    *events = rest;
    these.into_iter().map(|(_, payload): (String, Value)| payload).collect()
}

fn ok(command: &str, args: Value) -> Value {
    match native::invoke(command, &args.to_string()) {
        Ok(answer) => serde_json::from_str(&answer).unwrap(),
        Err(e) => panic!("{command} failed: {e}"),
    }
}

fn status() -> Value {
    ok("status", json!({}))
}

fn on() -> String {
    ok("now_playing", json!({}))["deviceUid"].as_str().unwrap_or_default().to_string()
}

fn position() -> f64 {
    status()["position"].as_f64().unwrap()
}

/// Playing, and the samples go somewhere.
fn plays() -> bool {
    let s = status();
    let at = position();
    std::thread::sleep(Duration::from_millis(250));
    s["active"] == true && s["paused"] == false && s["error"].is_null() && s["finished"] == false && position() > at + 0.05
}

#[track_caller]
fn within(secs: f64, what: &str, mut is: impl FnMut() -> bool) {
    let until = Instant::now() + Duration::from_secs_f64(secs);
    while !is() {
        assert!(Instant::now() < until, "not within {secs} s: {what}\n{}\non {}", status(), on());
        std::thread::sleep(Duration::from_millis(20));
    }
}

/// Paused, with nothing wrong, now and for a while.
#[track_caller]
fn stays_paused(secs: f64) {
    within(1.0, "paused", || status()["paused"] == true);
    // (The buffer the output is on, and the fade in it, still play out.)
    std::thread::sleep(Duration::from_millis(80));
    let (at, until) = (position(), Instant::now() + Duration::from_secs_f64(secs));
    while Instant::now() < until {
        let s = status();
        assert!(s["paused"] == true && s["error"].is_null() && s["advanceError"].is_null() && s["active"] == true, "{s}");
        assert!((position() - at).abs() < 0.01);
        std::thread::sleep(Duration::from_millis(50));
    }
}

fn silence(path: &Path, secs: f64) {
    let data = vec![0u8; (44_100.0 * secs) as usize * 4];
    let mut wav = b"RIFF".to_vec();
    wav.extend((36 + data.len() as u32).to_le_bytes());
    wav.extend(b"WAVEfmt \x10\0\0\0\x01\0\x02\0");
    wav.extend([44_100u32, 44_100 * 4].iter().flat_map(|v| v.to_le_bytes()));
    wav.extend(b"\x04\0\x10\0data");
    wav.extend((data.len() as u32).to_le_bytes());
    wav.extend(data);
    std::fs::write(path, wav).unwrap();
}

fn play(path: &Path, index: usize, paused: bool, at: f64) {
    let uid = ROUTE.lock().unwrap().0;
    ok("play_file", json!({ "path": path, "deviceUid": uid, "exclusive": true, "index": index, "paused": paused, "startAt": at }));
}

/// On `place`, playing the first track from 20 s on, with nothing left of the step before.
fn fresh(files: &[PathBuf], place: (&'static str, &'static str)) {
    REFUSED.store(false, Ordering::SeqCst);
    if *ROUTE.lock().unwrap() != place {
        ok("stop", json!({}));
        route(place, CATEGORY);
    }
    play(&files[0], 0, false, 20.0);
    within(2.0, "playing", plays);
    EVENTS.lock().unwrap().clear();
}

#[test]
#[ignore = "needs a booted iOS simulator"]
fn what_ios_does_to_the_audio() {
    let root = std::env::temp_dir().join(format!("bitspring-ios-session-{}", std::process::id()));
    let dir = |name: &str| {
        let d = root.join(name);
        std::fs::create_dir_all(&d).unwrap();
        d
    };
    let files: Vec<PathBuf> = [("1.wav", 120.0), ("2.wav", 120.0), ("3.wav", 1.5)]
        .iter()
        .map(|(name, secs)| {
            let file = dir("music").join(name);
            silence(&file, *secs);
            file
        })
        .collect();
    stand_in();
    let config = Config {
        data_dir: dir("data"),
        cache_dir: dir("cache"),
        local_data_dir: dir("local"),
        document_dir: Some(dir("documents")),
        download_dir: None,
        version: "9.8.7".into(),
    };
    native::start(config, Box::new(|name, payload| EVENTS.lock().unwrap().push((name.into(), serde_json::from_str(payload).unwrap_or(Value::Null))))).unwrap();
    ok("set_queue", json!({ "paths": files, "index": 0, "rev": status()["nowRev"] }));

    println!("the route changes with nothing loaded: only told");
    route(DAC, PLUGGED);
    route(SPEAKER, UNPLUGGED);
    route(SPEAKER, CATEGORY);
    assert_eq!(told("outputs"), [json!({ "arrived": ["dac"] }), json!({ "arrived": [] })]);
    assert_eq!(status()["active"], false);

    println!("plugged in while it plays: on there, once, at its place");
    fresh(&files, SPEAKER);
    let (rev, at) = (status()["nowRev"].as_u64().unwrap(), position());
    route(DAC, PLUGGED);
    // (Our own session says something of its own after each start.)
    route(DAC, CATEGORY);
    within(2.0, "on the DAC", || on() == "dac");
    within(1.0, "playing there", plays);
    assert!((at..at + 2.0).contains(&position()), "{at} -> {}", position());
    std::thread::sleep(Duration::from_millis(800));
    assert_eq!(status()["nowRev"], rev + 1);
    assert_eq!(told("outputs"), [json!({ "arrived": ["dac"] })]);

    println!("the speaker picked by hand: on there");
    route(SPEAKER, PICKED);
    within(2.0, "on the speaker", || on() == "Speaker");
    within(1.0, "playing there", plays);
    assert_eq!(told("outputs"), [json!({ "arrived": [] })]);

    println!("pulled out: paused, and said so");
    fresh(&files, DAC);
    route(SPEAKER, UNPLUGGED);
    within(1.0, "paused with the reason", || status()["paused"] == true && status()["error"]["code"] == "deviceUnplugged");
    std::thread::sleep(Duration::from_millis(700));
    assert_eq!((status()["paused"].clone(), on().as_str()), (json!(true), "dac"));
    ok("set_paused", json!({ "paused": false }));
    within(1.0, "Play goes to the speaker", || on() == "Speaker" && plays());

    println!("plugged in in a pause, short or long: nothing starts, and Play goes there");
    for wait in [0, 2500] {
        fresh(&files, SPEAKER);
        ok("set_paused", json!({ "paused": true }));
        std::thread::sleep(Duration::from_millis(wait));
        route(DAC, PLUGGED);
        stays_paused(1.5);
        assert_eq!((told("outputs"), on().as_str()), (vec![json!({ "arrived": ["dac"] })], "Speaker"), "after {wait} ms");
        ok("set_paused", json!({ "paused": false }));
        within(1.0, "Play goes to the DAC", || on() == "dac" && plays());
    }
    println!("pulled out in a long pause: said so");
    ok("set_paused", json!({ "paused": true }));
    std::thread::sleep(Duration::from_millis(2500));
    route(SPEAKER, UNPLUGGED);
    within(2.0, "the reason", || status()["paused"] == true && status()["error"]["code"] == "deviceUnplugged");

    println!("pulled out as iOS 17 tells it, the output stopped too");
    fresh(&files, MUSIC);
    began(4);
    route(SPEAKER, UNPLUGGED);
    within(2.0, "paused with the reason", || status()["paused"] == true && status()["error"]["code"] == "deviceUnplugged");
    ended(true);
    std::thread::sleep(Duration::from_millis(500));
    assert_eq!(status()["paused"], true);

    println!("a call, on headphones that go over to its sound and back");
    fresh(&files, MUSIC);
    route(CALL, CATEGORY);
    began(0);
    stays_paused(1.5);
    let at = position();
    ended(true);
    std::thread::sleep(Duration::from_millis(600));
    assert_eq!(status()["paused"], true);
    route(MUSIC, CATEGORY);
    within(1.0, "the music goes on", plays);
    assert_eq!(on(), MUSIC.0);
    assert!((at..at + 1.5).contains(&position()));

    println!("paused by hand during the call: it stays paused");
    fresh(&files, SPEAKER);
    began(0);
    stays_paused(0.3);
    ok("set_paused", json!({ "paused": true }));
    ended(true);
    stays_paused(1.0);

    println!("paused before the call: nothing to go on with");
    fresh(&files, SPEAKER);
    ok("set_paused", json!({ "paused": true }));
    began(0);
    ended(true);
    stays_paused(1.0);
    ok("set_paused", json!({ "paused": false }));
    within(1.0, "Play plays", plays);

    println!("the headphones put away during the call: not on the speaker");
    fresh(&files, MUSIC);
    began(0);
    route(SPEAKER, UNPLUGGED);
    std::thread::sleep(Duration::from_millis(300));
    ended(true);
    stays_paused(4.0);
    within(4.0, "said in the end", || status()["error"]["code"] == "deviceUnplugged" && status()["paused"] == true);

    println!("no word that music may go on: it stays paused, and Play takes the audio");
    fresh(&files, SPEAKER);
    began(0);
    ended(false);
    stays_paused(1.0);
    fresh(&files, SPEAKER);
    began(0);
    stays_paused(0.5);
    ok("set_paused", json!({ "paused": false }));
    within(1.0, "Play plays", plays);

    println!("a track started during the call waits for its end");
    fresh(&files, SPEAKER);
    REFUSED.store(true, Ordering::SeqCst);
    began(0);
    stays_paused(0.3);
    play(&files[1], 1, false, 5.0);
    stays_paused(0.7);
    ok("set_paused", json!({ "paused": false }));
    stays_paused(0.3);
    REFUSED.store(false, Ordering::SeqCst);
    ended(true);
    within(1.0, "it plays", plays);
    assert!((5.0..7.0).contains(&position()));
    assert!(ok("now_playing", json!({}))["path"].as_str().unwrap().ends_with("2.wav"));

    println!("another track loaded paused during the call stays paused");
    began(0);
    play(&files[0], 0, true, 30.0);
    ended(true);
    stays_paused(1.0);
    assert!((position() - 30.0).abs() < 0.01);

    println!("a second call before the music is back");
    fresh(&files, MUSIC);
    began(0);
    route(SPEAKER, CATEGORY);
    ended(true);
    std::thread::sleep(Duration::from_millis(300));
    began(0);
    stays_paused(0.5);
    route(MUSIC, CATEGORY);
    ended(true);
    within(1.0, "the music goes on", plays);

    println!("the app was only put to sleep: nothing changes");
    began(1);
    assert!(plays());
    ended(true);
    assert!(plays());

    println!("a call nobody told of: the place stays, with the reason");
    fresh(&files, SPEAKER);
    ok("set_paused", json!({ "paused": true }));
    std::thread::sleep(Duration::from_millis(2500));
    let at = position();
    REFUSED.store(true, Ordering::SeqCst);
    ok("set_paused", json!({ "paused": false }));
    let s = status();
    assert_eq!((&s["active"], &s["paused"], &s["advanceError"]["error"]["code"]), (&json!(true), &json!(true), &json!("audioBusy")), "{s}");
    REFUSED.store(false, Ordering::SeqCst);
    ok("set_paused", json!({ "paused": false }));
    within(1.0, "Play plays", plays);
    assert!((at..at + 1.5).contains(&position()) && status()["advanceError"].is_null());

    println!("the audio service starts over: paused, and Play starts anew");
    post("AVAudioSessionMediaServicesWereResetNotification", &[]);
    stays_paused(0.7);
    ok("set_paused", json!({ "paused": false }));
    within(1.0, "Play plays", plays);

    println!("a channel check is paused by a call, and plays on when asked");
    ok("channel_test", json!({ "deviceUid": "Speaker" }));
    began(0);
    within(1.0, "paused", || status()["paused"] == true);
    ended(true);
    stays_paused(0.7);
    ok("set_paused", json!({ "paused": false }));
    within(1.0, "it plays on", plays);
    println!("... and by another output: it can't be moved");
    route(DAC, PLUGGED);
    within(1.0, "paused with the reason", || status()["paused"] == true && status()["error"]["code"] == "deviceUnplugged");
    route(SPEAKER, UNPLUGGED);

    println!("keys on the lock screen");
    fresh(&files, SPEAKER);
    press("pauseCommand");
    stays_paused(0.3);
    press("playCommand");
    within(1.0, "Play plays", plays);
    press("togglePlayPauseCommand");
    press("togglePlayPauseCommand");
    press("togglePlayPauseCommand");
    std::thread::sleep(Duration::from_millis(300));
    stays_paused(2.5);
    press("playCommand");
    press("pauseCommand");
    std::thread::sleep(Duration::from_millis(500));
    stays_paused(0.3);
    press("togglePlayPauseCommand");
    within(1.0, "the one key plays", plays);
    press("nextTrackCommand");
    press("pauseCommand");
    std::thread::sleep(Duration::from_millis(500));
    stays_paused(0.3);
    assert_eq!(status()["queueIndex"], 1);

    println!("Play after the queue has ended: the last track again");
    for wait in [0, 7] {
        play(&files[2], 2, false, 0.0);
        within(4.0, "ended", || status()["finished"] == true);
        std::thread::sleep(Duration::from_secs(wait));
        assert_eq!(status()["active"], wait == 0);
        press("pauseCommand");
        std::thread::sleep(Duration::from_millis(200));
        press("playCommand");
        within(1.0, "it plays again", || status()["finished"] == false && status()["active"] == true && status()["paused"] == false);
        assert_eq!(status()["queueIndex"], 2);
    }
    assert!(told("remote").is_empty());
    println!("Play with nothing loaded: the UI's to do");
    ok("stop", json!({}));
    press("playCommand");
    std::thread::sleep(Duration::from_millis(300));
    assert_eq!(told("remote"), [json!({ "kind": "resume" })]);
    std::fs::remove_dir_all(root).unwrap();
}
