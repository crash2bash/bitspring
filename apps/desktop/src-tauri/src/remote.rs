//! The phone remote: a small web page the desktop app serves on the local network. A phone
//! opens it (QR code in Settings), browses the library and controls playback.
//!
//! Commands from the phone go to the app's window as `remote` events, and the window carries
//! them out exactly as its own buttons would: one queue, one chosen output, one set of
//! settings. The phone reads state straight from here.
//!
//! Off until the user switches it on. Every request but the page itself needs the token in
//! the address the QR code carries (128 random bits); "New address" changes it.
//!
//! The same server is the local API for scripts and home automation: see remote_api.rs.

use std::net::{Ipv4Addr, TcpListener, TcpStream, UdpSocket};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};

use hifi_engine::net::http;
use hifi_engine::secrets::Secrets;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use tauri::{AppHandle, Emitter, Manager, State};

use crate::library::Library;
use crate::AppState;

/// The port asked for first, so a bookmark on the phone keeps working.
const PREFERRED_PORT: u16 = 48_173;
const PAGE: &str = include_str!("remote.html");

#[derive(Serialize, Deserialize, Default, Clone)]
struct Config {
    enabled: bool,
    /// The address's secret, kept by the system's store under [`key`](Self::key): read here only
    /// from a file written before, never written back.
    #[serde(default, skip_serializing)]
    token: String,
    port: u16,
    /// What the token is kept under, made anew with each new address: an old token the store
    /// couldn't let go of is never read again.
    #[serde(default)]
    key: String,
}

impl Config {
    fn secret(&self) -> String {
        format!("remote:{}", self.key)
    }
}

fn new_key() -> String {
    http::random_hex().chars().take(12).collect()
}

#[derive(Default)]
struct Running {
    port: u16,
    stop: Arc<AtomicBool>,
}

pub struct Remote {
    config: Mutex<Config>,
    running: Mutex<Option<Running>>,
    file: Option<PathBuf>,
    secrets: Arc<Secrets>,
    /// The token read from a file written before, until the system's store takes it: written
    /// back into the file meanwhile, or the address would be nowhere after a restart.
    unmoved: Mutex<Option<String>>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct RemoteStatus {
    enabled: bool,
    /// The address to open on the phone (with the token), while on.
    url: Option<String>,
    /// The same as a QR code (SVG), while on.
    qr: Option<String>,
    /// Why it couldn't start.
    error: Option<String>,
}

impl Remote {
    pub fn load(app: &AppHandle) -> Self {
        let file = app.path().app_data_dir().ok().map(|d| d.join("remote.json"));
        let mut config: Config = file.as_deref().and_then(hifi_engine::store::load_json).unwrap_or_default();
        let old = Some(config.token.clone()).filter(|t| !t.is_empty());
        if config.key.is_empty() {
            config.key = new_key();
        }
        let migrate = old.is_some();
        let r = Self { config: Mutex::new(config), running: Mutex::new(None), file, secrets: crate::secrets::shared(), unmoved: Mutex::new(old) };
        // A token in a file written before: to the system's store, and the file written again
        // without it (with it still, while the store won't take it).
        if migrate {
            let _ = r.save();
        }
        if r.config.lock().unwrap().enabled {
            let _ = r.start(app);
        }
        r
    }

    /// The token to the system's store, and the file (with the key, whether the store kept the
    /// token or not). What didn't work, said for the user.
    fn save(&self) -> Result<(), String> {
        let c = self.config.lock().unwrap().clone();
        let kept = c.token.is_empty() || self.secrets.keep(&c.secret(), &c.token);
        let mut unmoved = self.unmoved.lock().unwrap();
        let (value, in_file) = written(&c, &mut unmoved, kept);
        drop(unmoved);
        if let Some(f) = &self.file {
            hifi_engine::store::save_json(f, &value).map_err(|e| format!("The settings weren't written ({e}): the address before may work again after a restart."))?;
        }
        if kept || in_file { Ok(()) } else { Err("The address lasts until BitSpring quits: the system's keychain didn't keep it.".into()) }
    }

    /// Serve the page. Running, it may still say what didn't work: the address wasn't kept
    /// (it lasts until BitSpring quits).
    fn start(&self, app: &AppHandle) -> std::io::Result<Option<String>> {
        // (Not even tried where the sandbox forbids it: one switched on before would otherwise
        // be tried, ten times over, at every start.)
        if !may_serve() {
            return Err(std::io::Error::new(std::io::ErrorKind::PermissionDenied, "This version of BitSpring can't take connections from the network."));
        }
        let mut running = self.running.lock().unwrap();
        if running.is_some() {
            return Ok(None);
        }
        let mut c = self.config.lock().unwrap();
        // The address as it was: a new one only when there surely was none (a store that can't
        // answer now would otherwise cost every phone its bookmark).
        if c.token.is_empty() {
            c.token = self.secrets.find(&c.secret()).map_err(std::io::Error::other)?.unwrap_or_default();
        }
        if c.token.len() < 32 {
            c.token = http::random_hex();
        }
        let wanted = if c.port != 0 { c.port } else { PREFERRED_PORT };
        // The port may take a moment to come free after a restart (new address).
        let mut listener = TcpListener::bind((Ipv4Addr::UNSPECIFIED, wanted));
        for _ in 0..10 {
            if listener.is_ok() {
                break;
            }
            std::thread::sleep(std::time::Duration::from_millis(50));
            listener = TcpListener::bind((Ipv4Addr::UNSPECIFIED, wanted));
        }
        let listener = listener.or_else(|_| TcpListener::bind((Ipv4Addr::UNSPECIFIED, 0)))?;
        let port = listener.local_addr()?.port();
        c.port = port;
        let stop = Arc::new(AtomicBool::new(false));
        let (app2, token, stopped) = (app.clone(), c.token.clone(), stop.clone());
        http::accept_loop(listener, "hifi-remote", stop.clone(), move |mut conn| {
            let _ = handle(&app2, &token, &mut conn, &stopped);
        })?;
        *running = Some(Running { port, stop });
        drop(c);
        Ok(self.save().err())
    }

    fn stop(&self) {
        if let Some(r) = self.running.lock().unwrap().take() {
            r.stop.store(true, Ordering::Release);
            // Wake the accept loop so it sees the flag.
            let _ = TcpStream::connect((Ipv4Addr::LOCALHOST, r.port));
        }
    }

    fn status(&self, error: Option<String>) -> RemoteStatus {
        let c = self.config.lock().unwrap().clone();
        let port = self.running.lock().unwrap().as_ref().map(|r| r.port);
        let url = port.filter(|_| c.enabled).map(|p| format!("http://{}:{p}/?t={}", lan_ip(), c.token));
        let qr = url.as_deref().and_then(qr_svg);
        RemoteStatus { enabled: c.enabled, url, qr, error }
    }
}

/// What the file holds: the settings, and the token only while it is the one an earlier file
/// held and the store hasn't taken it (a new one is never written there). Whether it's in.
fn written(c: &Config, unmoved: &mut Option<String>, kept: bool) -> (Value, bool) {
    let mut value = serde_json::to_value(c).unwrap_or_else(|_| json!({}));
    match unmoved.as_deref() {
        Some(t) if !kept && t == c.token => {
            value["token"] = t.into();
            (value, true)
        }
        _ => {
            // Kept now, or no longer the address (a new one): done with.
            *unmoved = None;
            (value, false)
        }
    }
}

/// This computer's address on the local network (the interface used to go anywhere).
fn lan_ip() -> String {
    UdpSocket::bind((Ipv4Addr::UNSPECIFIED, 0))
        .and_then(|s| s.connect((Ipv4Addr::new(192, 0, 2, 1), 9)).map(|_| s))
        .and_then(|s| s.local_addr())
        .map(|a| a.ip().to_string())
        .unwrap_or_else(|_| "127.0.0.1".into())
}

/// This process may take connections: not when it is sandboxed without
/// `com.apple.security.network.server`, as the Mac App Store build is (App Review refused the
/// entitlement under 2.4.5). Read from the process's own signature, as the Swift app's
/// LocalServing reads it, so AppStore.entitlements alone decides.
#[cfg(target_os = "macos")]
fn may_serve() -> bool {
    use std::ffi::{CStr, c_char, c_void};
    use std::sync::OnceLock;
    type Ref = *const c_void;
    #[link(name = "CoreFoundation", kind = "framework")]
    unsafe extern "C" {
        static kCFBooleanTrue: Ref;
        fn CFStringCreateWithCString(alloc: Ref, s: *const c_char, encoding: u32) -> Ref;
        fn CFRelease(r: Ref);
    }
    #[link(name = "Security", kind = "framework")]
    unsafe extern "C" {
        fn SecTaskCreateFromSelf(alloc: Ref) -> Ref;
        fn SecTaskCopyValueForEntitlement(task: Ref, entitlement: Ref, error: *mut Ref) -> Ref;
    }
    const UTF8: u32 = 0x0800_0100;
    static MAY: OnceLock<bool> = OnceLock::new();
    *MAY.get_or_init(|| unsafe {
        let task = SecTaskCreateFromSelf(std::ptr::null());
        if task.is_null() {
            return true;
        }
        let entitled = |name: &CStr| {
            let key = CFStringCreateWithCString(std::ptr::null(), name.as_ptr(), UTF8);
            if key.is_null() {
                return false;
            }
            let value = SecTaskCopyValueForEntitlement(task, key, std::ptr::null_mut());
            CFRelease(key);
            if value.is_null() {
                return false;
            }
            // (Booleans are CoreFoundation's two shared instances.)
            let on = value == kCFBooleanTrue;
            CFRelease(value);
            on
        };
        let may = !entitled(c"com.apple.security.app-sandbox") || entitled(c"com.apple.security.network.server");
        CFRelease(task);
        may
    })
}

#[cfg(not(target_os = "macos"))]
fn may_serve() -> bool {
    true
}

fn qr_svg(url: &str) -> Option<String> {
    let code = qrcode::QrCode::with_error_correction_level(url.as_bytes(), qrcode::EcLevel::M).ok()?;
    Some(code.render::<qrcode::render::svg::Color>().min_dimensions(200, 200).quiet_zone(true).build())
}

#[tauri::command]
pub fn remote_status(remote: State<'_, Remote>) -> RemoteStatus {
    remote.status(None)
}

#[tauri::command]
pub fn remote_enable(app: AppHandle, remote: State<'_, Remote>, enabled: bool) -> RemoteStatus {
    remote.config.lock().unwrap().enabled = enabled;
    let _ = remote.save();
    let error = if enabled { started(remote.start(&app)) } else { None };
    if !enabled {
        remote.stop();
    }
    remote.status(error)
}

/// A new token: the old address (and every phone that has it) stops working.
#[tauri::command]
pub fn remote_new_address(app: AppHandle, remote: State<'_, Remote>) -> RemoteStatus {
    remote.stop();
    // Under a new key: the old token isn't read again, even if the store keeps it.
    let old = {
        let mut c = remote.config.lock().unwrap();
        c.token = http::random_hex();
        let old = c.secret();
        c.key = new_key();
        old
    };
    let saved = remote.save();
    let _ = remote.secrets.delete(&old);
    let enabled = remote.config.lock().unwrap().enabled;
    let error = if enabled { started(remote.start(&app)) } else { None };
    remote.status(error.or(saved.err()))
}

/// What to tell the user of a start: why it didn't, or what didn't work though it did.
fn started(r: std::io::Result<Option<String>>) -> Option<String> {
    r.unwrap_or_else(|e| Some(e.to_string()))
}

// ---------------------------------------------------------------------------------------------
// Requests
// ---------------------------------------------------------------------------------------------

fn handle(app: &AppHandle, token: &str, conn: &mut TcpStream, stop: &AtomicBool) -> anyhow::Result<()> {
    conn.set_write_timeout(Some(std::time::Duration::from_secs(20)))?;
    let req = http::read_request(conn, 1 << 20)?;
    let json_ok = |conn: &mut TcpStream, v: &Value| http::respond(conn, "200 OK", "application/json", &[("Cache-Control", "no-store")], v.to_string().as_bytes());
    // The page and its words need no token: nothing in them is private.
    match (req.method.as_str(), req.path.as_str()) {
        ("GET", "/") | ("GET", "/index.html") => {
            return Ok(http::respond(conn, "200 OK", "text/html; charset=utf-8", &[("Cache-Control", "no-cache")], PAGE.as_bytes())?);
        }
        ("GET", p) if p.starts_with("/fonts/") => {
            let font: &[u8] = match p {
                "/fonts/barlow-400.woff2" => include_bytes!("remote_fonts/barlow-latin-400-normal.woff2"),
                "/fonts/barlow-600.woff2" => include_bytes!("remote_fonts/barlow-latin-600-normal.woff2"),
                "/fonts/barlow-sc-600.woff2" => include_bytes!("remote_fonts/barlow-semi-condensed-latin-600-normal.woff2"),
                _ => return Ok(http::respond(conn, "404 Not Found", "text/plain", &[], b"")?),
            };
            return Ok(http::respond(conn, "200 OK", "font/woff2", &[("Cache-Control", "max-age=604800")], font)?);
        }
        ("GET", p) if p.starts_with("/locales/") => {
            match locale(p.trim_start_matches("/locales/").trim_end_matches(".json")) {
                Some(text) => http::respond(conn, "200 OK", "application/json; charset=utf-8", &[("Cache-Control", "max-age=3600")], text.as_bytes())?,
                None => http::respond(conn, "404 Not Found", "text/plain", &[], b"")?,
            }
            return Ok(());
        }
        _ => {}
    }
    // The token: in the page's own header, as a bearer token (what automation tools send),
    // or in the address.
    let bearer = req.headers.get("authorization").and_then(|a| a.strip_prefix("Bearer ").or_else(|| a.strip_prefix("bearer "))).map(str::trim);
    let given = req.headers.get("x-token").map(String::as_str).or(bearer).or_else(|| req.query.get("t").map(String::as_str)).unwrap_or("");
    if !same(given, token) {
        return Ok(http::respond(conn, "403 Forbidden", "application/json", &[], br#"{"error":"token"}"#)?);
    }
    if let Some(path) = req.path.strip_prefix("/api/v1/") {
        return crate::remote_api::handle(app, conn, &req, path, stop);
    }
    let state = app.state::<AppState>();
    match (req.method.as_str(), req.path.as_str()) {
        ("GET", "/api/state") => {
            let status = crate::status(app.state::<AppState>());
            let (paths, index, shuffle, repeat) = {
                let q = state.queue.lock().unwrap();
                (q.paths.clone(), q.index, q.shuffle, q.repeat)
            };
            let lib = app.state::<Library>();
            let known = lib.tracks_by_path(&paths);
            let queue: Vec<Value> = paths
                .iter()
                .map(|p| match known.get(p) {
                    Some(t) => json!({"path": p, "title": t.title, "artist": t.artist, "duration": t.duration, "albumId": t.album_id}),
                    None => json!({"path": p, "title": file_title(p)}),
                })
                .collect();
            let output = state.current.lock().unwrap().as_ref().map(|c| c.device_uid.clone());
            // The heart of what plays (null: not a library track, so it can't have one).
            let favorite = crate::now_playing(app.state::<AppState>())
                .filter(|n| known.contains_key(&n.path))
                .map(|n| app.state::<crate::marks::Marks>().of(&n.path).fav);
            json_ok(conn, &json!({"status": status, "queue": queue, "index": index, "shuffle": shuffle, "repeat": repeat, "favorite": favorite, "network": output.as_deref().is_some_and(hifi_engine::net::is_network_uid)}))?;
        }
        ("GET", "/api/now") => {
            let now = crate::now_playing(app.state::<AppState>());
            let album_id = now.as_ref().and_then(|n| app.state::<Library>().tracks_by_path(std::slice::from_ref(&n.path)).remove(&n.path)).map(|t| t.album_id);
            let mut v = serde_json::to_value(&now)?;
            if let (Some(obj), Some(id)) = (v.as_object_mut(), album_id) {
                obj.insert("albumId".into(), json!(id));
            }
            json_ok(conn, &v)?;
        }
        ("GET", "/api/library") => {
            let albums = crate::library::library_albums(app.clone(), app.state::<Library>());
            let tracks = crate::library::library_tracks(app.state::<Library>());
            json_ok(conn, &json!({"albums": albums, "tracks": tracks}))?;
        }
        ("GET", p) if p.starts_with("/cover/") => {
            let id = p.trim_start_matches("/cover");
            let r = app.state::<Library>().cover_response(app, id);
            let ct = r.headers().get("Content-Type").and_then(|v| v.to_str().ok()).unwrap_or("image/jpeg").to_string();
            if r.status().is_success() {
                http::respond(conn, "200 OK", &ct, &[("Cache-Control", "max-age=86400"), ("X-Content-Type-Options", "nosniff")], r.body())?;
            } else {
                http::respond(conn, "404 Not Found", "text/plain", &[], b"")?;
            }
        }
        ("GET", "/api/volume") => {
            let uid = state.current.lock().unwrap().as_ref().map(|c| c.device_uid.clone());
            let v = uid.and_then(crate::output_volume).map(|v| v.level);
            json_ok(conn, &json!({"volume": v}))?;
        }
        ("POST", "/api/volume") => {
            let v: Value = serde_json::from_slice(&req.body).unwrap_or(Value::Null);
            let uid = state.current.lock().unwrap().as_ref().map(|c| c.device_uid.clone());
            if let (Some(uid), Some(vol)) = (uid, v["volume"].as_u64()) {
                crate::set_output_volume(uid, vol.min(100) as u32);
            }
            json_ok(conn, &json!({}))?;
        }
        ("POST", "/api/do") => {
            let cmd: Value = serde_json::from_slice(&req.body).unwrap_or(Value::Null);
            // The heart of what plays is kept here, not in the window: done at once.
            if cmd["kind"] == "favorite" {
                let done = crate::now_playing(app.state::<AppState>()).and_then(|n| crate::marks::remote_favorite(app, &n.path, cmd["on"].as_bool()));
                return Ok(match done {
                    Some(on) => json_ok(conn, &json!({"favorite": on}))?,
                    None => http::respond(conn, "400 Bad Request", "application/json", &[], br#"{"error":"command"}"#)?,
                });
            }
            match checked(app, &cmd) {
                Some(cmd) => {
                    let _ = app.emit("remote", cmd);
                    json_ok(conn, &json!({}))?;
                }
                None => http::respond(conn, "400 Bad Request", "application/json", &[], br#"{"error":"command"}"#)?,
            }
        }
        _ => http::respond(conn, "404 Not Found", "text/plain", &[], b"")?,
    }
    Ok(())
}

/// A command from the phone (or the API), rebuilt from what is expected (and nothing else):
/// tracks only from the library, numbers in range.
pub(crate) fn checked(app: &AppHandle, cmd: &Value) -> Option<Value> {
    let kind = cmd["kind"].as_str()?;
    Some(match kind {
        "toggle" | "next" | "prev" | "pause" | "resume" | "stop" => json!({"kind": kind}),
        // On or off — or, with nothing said, the other one (the remote's key).
        "shuffle" => match &cmd["on"] {
            Value::Null => json!({"kind": kind}),
            on => json!({"kind": kind, "on": on.as_bool()?}),
        },
        // A mode — or, with nothing said, the next one.
        "repeat" => match &cmd["mode"] {
            Value::Null => json!({"kind": kind}),
            mode => json!({"kind": kind, "mode": mode.as_str().filter(|m| ["off", "all", "one"].contains(m))?}),
        },
        "seek" => json!({"kind": kind, "secs": cmd["secs"].as_f64().filter(|s| s.is_finite() && *s >= 0.0)?}),
        "jump" => json!({"kind": kind, "index": cmd["index"].as_u64()?}),
        "play" | "enqueue" => {
            let paths: Vec<String> = cmd["paths"].as_array()?.iter().filter_map(|p| p.as_str().map(str::to_string)).take(5000).collect();
            let known = app.state::<Library>().known_paths();
            if paths.is_empty() || !paths.iter().all(|p| known.contains(p)) {
                return None;
            }
            let index = cmd["index"].as_u64().unwrap_or(0).min(paths.len() as u64 - 1);
            json!({"kind": kind, "paths": paths, "index": index})
        }
        _ => return None,
    })
}

/// Compare without stopping at the first difference.
fn same(a: &str, b: &str) -> bool {
    a.len() == b.len() && a.bytes().zip(b.bytes()).fold(0u8, |acc, (x, y)| acc | (x ^ y)) == 0
}

pub(crate) fn file_title(path: &str) -> String {
    Path::new(hifi_engine::library::file_of(path)).file_stem().map(|s| s.to_string_lossy().into_owned()).unwrap_or_else(|| path.to_string())
}

/// The UI's own dictionaries, for the page.
fn locale(code: &str) -> Option<&'static str> {
    macro_rules! locales {
        ($($code:literal),*) => {
            match code {
                $($code => Some(include_str!(concat!("../../src/lib/locales/", $code, ".json"))),)*
                _ => None,
            }
        };
    }
    locales!(
        "ar", "cs", "da", "de", "el", "en", "es", "fi", "fr", "hu", "it", "ja", "ko", "nb", "nl", "pl", "pt-br", "ro", "ru", "sv", "tr", "uk",
        "zh-hans", "zh-hant"
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The tests run unsandboxed: they may serve (and the signature is read without a crash).
    #[test]
    fn an_unsandboxed_process_may_serve() {
        assert!(may_serve());
        assert!(may_serve());
    }

    #[test]
    fn an_old_token_stays_in_the_file_until_the_store_takes_it() {
        let c = Config { enabled: true, token: "a".repeat(32), port: 1, key: "k".into() };
        let mut unmoved = Some(c.token.clone());
        let (v, in_file) = written(&c, &mut unmoved, false);
        assert!(in_file && v["token"] == c.token.as_str() && unmoved.is_some(), "the store refused: still in the file");
        let (v, in_file) = written(&c, &mut unmoved, true);
        assert!(!in_file && v.get("token").is_none() && unmoved.is_none(), "kept: out of the file");
        // A new address the store won't take is never written to the file.
        let mut unmoved = Some("b".repeat(32));
        let (v, in_file) = written(&c, &mut unmoved, false);
        assert!(!in_file && v.get("token").is_none() && unmoved.is_none());
        let (v, _) = written(&c, &mut None, false);
        assert!(v.get("token").is_none());
    }

    #[test]
    fn tokens_compare_whole() {
        assert!(same("abc", "abc"));
        assert!(!same("abc", "abd"));
        assert!(!same("abc", "ab"));
        assert!(!same("", "a"));
    }

    #[test]
    fn the_address_becomes_a_qr_code() {
        let svg = qr_svg("http://192.168.0.2:48173/?t=0123456789abcdef0123456789abcdef").unwrap();
        assert!(svg.starts_with("<?xml") || svg.starts_with("<svg"), "{}", &svg[..40]);
        assert!(svg.contains("<path") || svg.contains("<rect"));
    }

    #[test]
    fn every_language_is_served() {
        for code in ["en", "ru", "zh-hant", "pt-br", "ar"] {
            let text = locale(code).unwrap();
            let v: Value = serde_json::from_str(text).unwrap();
            assert!(v["remote.title"].is_string(), "{code}");
        }
        assert!(locale("../secret").is_none());
    }
}
