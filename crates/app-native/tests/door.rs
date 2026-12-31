//! The native shell's door (`native.rs`): the core starts in a temporary folder, answers the
//! commands with the shapes `apps/desktop/src/lib/api.ts` describes, and sends its events.
//!
//! The core starts once per process, so every test here shares one (`core()`), and none of
//! them depends on another's changes. Nothing here plays: no command that opens an audio
//! output is called (the machine running the tests may be someone's listening room).

use std::path::{Path, PathBuf};
use std::sync::{Condvar, Mutex, OnceLock};
use std::time::{Duration, Instant};

use bitspring_native::native::{self, Config};
use serde_json::{Value, json};

static EVENTS: Mutex<Vec<(String, String)>> = Mutex::new(Vec::new());
static EVENT_CAME: Condvar = Condvar::new();

struct Core {
    /// A folder holding one album: a short WAV and a cover.
    music: PathBuf,
    data: PathBuf,
}

fn core() -> &'static Core {
    static CORE: OnceLock<Core> = OnceLock::new();
    CORE.get_or_init(|| {
        let root = tempfile::tempdir().unwrap().keep();
        let dir = |name: &str| {
            let d = root.join(name);
            std::fs::create_dir_all(&d).unwrap();
            d
        };
        let music = dir("music");
        let album = music.join("Test Artist - Test Album");
        std::fs::create_dir_all(&album).unwrap();
        write_wav(&album.join("01 - Tone.wav"));
        write_cover(&album.join("cover.jpg"));
        let config = Config {
            data_dir: dir("data"),
            cache_dir: dir("cache"),
            local_data_dir: dir("local"),
            document_dir: Some(dir("documents")),
            download_dir: Some(dir("downloads")),
            version: "9.8.7".into(),
        };
        let data = config.data_dir.clone();
        native::start(
            config,
            Box::new(|name, payload| {
                EVENTS.lock().unwrap().push((name.to_string(), payload.to_string()));
                EVENT_CAME.notify_all();
            }),
        )
        .expect("the core starts");
        Core { music, data }
    })
}

/// Half a second of a 440 Hz tone, 44.1 kHz, 16 bits, stereo.
fn write_wav(path: &Path) {
    let (rate, channels, frames) = (44_100u32, 2u16, 22_050u32);
    let data_len = frames * u32::from(channels) * 2;
    let mut out = Vec::new();
    out.extend_from_slice(b"RIFF");
    out.extend_from_slice(&(36 + data_len).to_le_bytes());
    out.extend_from_slice(b"WAVEfmt ");
    out.extend_from_slice(&16u32.to_le_bytes());
    out.extend_from_slice(&1u16.to_le_bytes()); // PCM
    out.extend_from_slice(&channels.to_le_bytes());
    out.extend_from_slice(&rate.to_le_bytes());
    out.extend_from_slice(&(rate * u32::from(channels) * 2).to_le_bytes());
    out.extend_from_slice(&(channels * 2).to_le_bytes());
    out.extend_from_slice(&16u16.to_le_bytes());
    out.extend_from_slice(b"data");
    out.extend_from_slice(&data_len.to_le_bytes());
    for i in 0..frames {
        let v = ((i as f64 * 440.0 * std::f64::consts::TAU / f64::from(rate)).sin() * 8000.0) as i16;
        for _ in 0..channels {
            out.extend_from_slice(&v.to_le_bytes());
        }
    }
    std::fs::write(path, out).unwrap();
}

/// A cover bigger than the grid's copy (512 px), so `cover_path` with `small` makes one.
fn write_cover(path: &Path) {
    let img = image::RgbImage::from_fn(600, 600, |x, y| image::Rgb([(x % 256) as u8, (y % 256) as u8, 90]));
    img.save(path).unwrap();
}

fn call(command: &str, args: Value) -> Result<Value, Value> {
    core();
    match native::invoke(command, &args.to_string()) {
        Ok(answer) => Ok(serde_json::from_str(&answer).expect("an answer is JSON")),
        Err(error) => Err(serde_json::from_str(&error).expect("an error is JSON")),
    }
}

fn ok(command: &str, args: Value) -> Value {
    call(command, args).unwrap_or_else(|e| panic!("{command} failed: {e}"))
}

fn has(v: &Value, keys: &[&str]) {
    for k in keys {
        assert!(v.get(k).is_some(), "no `{k}` in {v}");
    }
}

#[test]
fn status_answers_as_api_ts_says() {
    let s = ok("status", json!({}));
    has(&s, &["active", "position", "duration", "paused", "finished", "underruns", "buffering", "queueIndex", "nowRev", "advanceError", "crossfading"]);
    assert_eq!(s["active"], false, "nothing plays");
}

#[test]
fn the_simple_queries_answer_as_api_ts_says() {
    let lib = ok("library_status", json!({}));
    has(&lib, &["folders", "skipped", "fixed", "scanning", "albums", "tracks", "failed", "revision"]);

    let eq = ok("eq_state", json!({}));
    has(&eq, &["presets", "activeId", "enabled", "perDevice", "bypass", "devices", "last", "playingOn", "effectiveId"]);

    let marks = ok("marks", json!({}));
    has(&marks, &["rev", "tracks", "albums"]);

    let streaming = ok("streaming_status", json!({}));
    has(&streaming, &["available", "accounts", "quality"]);

    // A debug build never offers an update, whichever updater it has.
    let update = ok("update_check", json!({}));
    assert_eq!(update["enabled"], false);
    assert_eq!(update["current"], "9.8.7", "the version the shell gave");
    assert!(update["update"].is_null());

    let report = ok("crash_report", json!({}));
    assert!(report.is_null() || report.is_string());

    // Android keeps the output log; here it is one line saying so, still a string.
    assert!(ok("output_log", json!({})).is_string());

    // The native-rate mode is Android's; elsewhere it is taken and does nothing.
    assert!(ok("set_native_rate", json!({ "mode": "auto" })).is_null());

    // Bit-perfect mode by settings key, for every app: with nothing playing, nothing restarts.
    assert!(ok("set_bit_perfect_outputs", json!({ "keys": ["coreaudio:Some DAC"] })).is_null());
    assert!(ok("set_bit_perfect_outputs", json!({ "keys": [] })).is_null());
    assert!(ok("set_bit_perfect_outputs", json!({ "keys": [], "restart": false })).is_null());

    // The outputs held at full volume, for every app: with nothing playing, none is touched.
    assert!(ok("set_fixed_volume_outputs", json!({ "keys": ["coreaudio:Some DAC"] })).is_null());
    assert!(ok("set_fixed_volume_outputs", json!({ "keys": [] })).is_null());

    // A settings backup's store, checked by the core's own reader before it is put in place.
    assert_eq!(ok("store_reads", json!({ "name": "playlists.json", "text": "[]" })), json!(true));
    assert_eq!(ok("store_reads", json!({ "name": "playlists.json", "text": "{}" })), json!(false));
}

#[test]
fn playlists_list_answers_as_api_ts_says() {
    let made = ok("playlist_create", json!({ "name": "Door test", "entries": [], "smart": null }));
    has(&made, &["id", "name", "count", "duration", "updated", "smart"]);
    let list = ok("playlists_list", json!({}));
    let list = list.as_array().expect("a list");
    assert!(list.iter().any(|p| p["id"] == made["id"] && p["name"] == "Door test"));
}

#[test]
fn arguments_go_by_their_camel_case_names() {
    let rev = ok("status", json!({}))["nowRev"].clone();
    ok("set_queue", json!({ "paths": ["/nowhere/a.flac", "/nowhere/b.flac"], "index": 1, "rev": rev }));
    assert_eq!(ok("status", json!({}))["queueIndex"], 1);
    // Optional arguments may be left out (`index: Option<usize>`).
    ok("set_queue", json!({ "paths": ["/nowhere/a.flac"], "rev": rev }));
    assert!(ok("status", json!({}))["queueIndex"].is_null());

    assert!(ok("set_play_modes", json!({ "shuffle": true, "repeat": "all" })).is_null());
    ok("set_play_modes", json!({ "shuffle": false, "repeat": "off" }));

    let path = "/nowhere/favourite.flac";
    let rev = ok("mark_favorite", json!({ "path": path, "on": true }));
    assert!(rev.is_u64());
    let marks = ok("marks", json!({}));
    assert_eq!(marks["tracks"][path]["fav"], true, "{marks}");
    assert!(marks["rev"].as_u64() >= rev.as_u64());
}

#[test]
fn bad_calls_answer_with_the_error_shape() {
    let e = call("no_such_command", json!({})).unwrap_err();
    assert_eq!(e["code"], "other");
    assert!(e["message"].as_str().unwrap().contains("no_such_command"));

    let e = call("set_queue", json!({ "paths": "not a list", "index": 0, "rev": 0 })).unwrap_err();
    assert_eq!(e["code"], "other");
    assert!(e["message"].as_str().unwrap().contains("`paths`"), "{e}");

    let e = call("set_queue", json!({ "index": 0, "rev": 0 })).unwrap_err();
    assert_eq!(e["message"], "command set_queue missing required key paths");

    let e = native::invoke("status", "{not json").unwrap_err();
    assert_eq!(serde_json::from_str::<Value>(&e).unwrap()["code"], "other");

    // An error of the command itself comes as the engine's `UserError`, as in the web UI.
    let e = call("playlist_get", json!({ "id": "no such playlist" })).unwrap_err();
    assert!(e["code"].is_string(), "{e}");
}

#[test]
fn a_second_start_is_an_error() {
    core();
    let again = Config {
        data_dir: core().data.clone(),
        cache_dir: core().data.clone(),
        local_data_dir: core().data.clone(),
        document_dir: None,
        download_dir: None,
        version: "0".into(),
    };
    let e = native::start(again, Box::new(|_, _| {})).unwrap_err();
    assert_eq!(serde_json::from_str::<Value>(&e).unwrap()["code"], "other");
    // and the first one carries on
    ok("status", json!({}));
}

/// Wait until `pred` holds for the events so far.
fn wait_for_event(pred: impl Fn(&(String, String)) -> bool, within: Duration) -> bool {
    let deadline = Instant::now() + within;
    let mut events = EVENTS.lock().unwrap();
    loop {
        if events.iter().any(&pred) {
            return true;
        }
        let left = deadline.saturating_duration_since(Instant::now());
        if left.is_zero() {
            return false;
        }
        events = EVENT_CAME.wait_timeout(events, left).unwrap().0;
    }
}

#[test]
fn a_folder_added_is_scanned_and_listed_with_its_cover() {
    let core = core();
    EVENTS.lock().unwrap().retain(|(name, _)| name != "library");
    let folder = core.music.to_string_lossy().into_owned();
    let status = ok("library_add_folder", json!({ "path": folder }));
    assert!(status["folders"].as_array().unwrap().iter().any(|f| *f == folder.as_str()));
    assert!(wait_for_event(|(name, payload)| name == "library" && payload == "null", Duration::from_secs(10)), "a `library` event");

    let deadline = Instant::now() + Duration::from_secs(60);
    loop {
        let s = ok("library_status", json!({}));
        if s["scanning"].is_null() && s["tracks"] == 1 {
            break;
        }
        assert!(Instant::now() < deadline, "the scan didn't finish: {s}");
        std::thread::sleep(Duration::from_millis(100));
    }

    let tracks = ok("library_tracks", json!({}));
    let track = &tracks.as_array().unwrap()[0];
    has(track, &["path", "title", "duration", "sampleRate", "channels", "format", "lossless", "albumId", "hiRes"]);
    assert!(track["path"].as_str().unwrap().ends_with("01 - Tone.wav"));
    assert_eq!(track["sampleRate"], 44_100);

    let albums = ok("library_albums", json!({}));
    let album = &albums.as_array().unwrap()[0];
    has(album, &["id", "title", "artist", "tracks", "duration", "format", "hasCover", "trackCount"]);
    assert_eq!(album["id"], track["albumId"]);
    assert_eq!(album["hasCover"], true);

    let id = album["id"].as_str().unwrap();
    let full = ok("cover_path", json!({ "id": id, "small": false }));
    assert!(full.as_str().unwrap().ends_with("cover.jpg"), "{full}");
    let small = ok("cover_path", json!({ "id": id, "small": true }));
    let small = PathBuf::from(small.as_str().unwrap());
    assert!(small.is_absolute() && small.is_file(), "{}", small.display());
    assert_ne!(small, PathBuf::from(full.as_str().unwrap()), "a 600 px cover gets a small copy");
    assert!(ok("cover_path", json!({ "id": "0123abcd", "small": false })).is_null());
    assert!(ok("cover_path", json!({ "id": "../../etc", "small": false })).is_null());
}

/// The sleep timer shows in `status` from the moment it is set to when it is taken off, as the
/// time it ends at (on the engine's clock) or, for the end of the track, with none.
#[test]
fn the_sleep_timer_shows_in_the_status() {
    let sleep = || ok("status", json!({}))["sleep"].clone();
    assert!(sleep().is_null());

    let before = hifi_engine::boot_clock::now().as_millis() as u64;
    ok("set_sleep_timer", json!({ "minutes": 30 }));
    let ends_at = sleep()["endsAt"].as_u64().unwrap();
    assert!((before + 1_800_000..before + 1_830_000).contains(&ends_at), "{ends_at} from {before}");
    let left = sleep()["leftMs"].as_u64().unwrap();
    assert!((1_770_000..=1_800_000).contains(&left), "{left}");
    assert!(wait_for_event(|(name, _)| name == "player", Duration::from_secs(5)));

    // The end of a track wins over minutes, and goes with what was playing.
    ok("set_sleep_timer", json!({ "minutes": 30, "endOfTrack": true }));
    assert_eq!(sleep(), json!({ "endsAt": null, "leftMs": null }));
    ok("stop", json!({}));
    assert!(sleep().is_null());

    // One by the clock outlives a stop.
    ok("set_sleep_timer", json!({ "minutes": 30 }));
    ok("stop", json!({}));
    assert!(sleep()["endsAt"].is_u64());
    ok("set_sleep_timer", json!({}));
    assert!(sleep().is_null());
}

/// Every `#[tauri::command]` in the sources is in the command list (lib.rs `with_commands!`):
/// one missing would be unknown to both shells.
#[test]
fn every_command_is_listed() {
    let src = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../apps/desktop/src-tauri/src");
    let listed = native::commands();
    let mut missing = Vec::new();
    let mut found = 0;
    for entry in std::fs::read_dir(&src).unwrap() {
        let path = entry.unwrap().path();
        if path.extension().is_none_or(|e| e != "rs") {
            continue;
        }
        let text = std::fs::read_to_string(&path).unwrap();
        let mut lines = text.lines();
        while let Some(line) = lines.next() {
            if !line.trim_start().starts_with("#[tauri::command") {
                continue;
            }
            // The function's name: on the first line after the attribute that has `fn `.
            let name = lines
                .by_ref()
                .find_map(|l| l.split_once("fn ").map(|(_, rest)| rest.split(['(', '<']).next().unwrap().trim().to_string()))
                .expect("a function after #[tauri::command]");
            found += 1;
            if !listed.contains(&name.as_str()) {
                missing.push(format!("{name} ({})", path.file_name().unwrap().to_string_lossy()));
            }
        }
    }
    assert!(found >= 100, "only {found} commands found: is the source folder right?");
    assert!(missing.is_empty(), "not in with_commands! (lib.rs): {missing:?}");
}
