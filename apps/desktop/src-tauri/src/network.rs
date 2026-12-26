//! Music on the network, browsed and played where it is: UPnP/DLNA media servers and SMB
//! shares (a NAS, a computer's shared folder). Nothing is added to the library; a track's
//! address in the queue is where it lives (`http://…` on a media server, `smb://…` on a share).
//!
//! Formats the decoder reads front to back (FLAC, ALAC, WAV, AIFF, MP3, AAC, Ogg, Opus) play
//! as they arrive, and seek by asking the server for another part of the file. The rest (DSD,
//! APE, WavPack, TTA, DTS) are copied whole into the cache first, then play as a local file
//! does: DSD goes to the DAC natively or as DoP from there.
//!
//! A computer's password is kept by the system (`secrets.rs`), never in `network.json`.

use std::collections::{HashMap, HashSet, VecDeque};
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use base64::Engine as _;
use hifi_engine::dsd::DsdMode;
use hifi_engine::net::dlna::{self, Entry};
use hifi_engine::net::mdns;
use hifi_engine::net::source::HttpSource;
use hifi_engine::secrets::Secrets;
use hifi_engine::{CoverFallback, MediaSource, Reopen, Track, TrackMeta, UserError};
use hifi_shares::{Account, Refusal, Shares, SmbUri};
use serde::{Deserialize, Serialize};
use tauri::{AppHandle, Manager};

type Res<T> = Result<T, UserError>;

/// Formats played from a copy in the cache: their decoders read a file, not a stream.
const NEEDS_FILE: [&str; 6] = ["dsf", "dff", "iso", "wv", "tta", "dts"];
/// The cache of those copies is kept under this size (oldest go first).
const CACHE_LIMIT: u64 = 4 << 30;
/// A file larger than this isn't copied (a whole SACD image is up to about this).
const FILE_LIMIT: u64 = 3 << 30;
/// A cover picture larger than this is not fetched.
const ART_LIMIT: u64 = 8 << 20;
/// Track details from the media servers kept for the player (by URL).
const META_KEEP: usize = 20_000;
/// A CUE sheet larger than this is something else (a sheet is a few kilobytes).
const SHEET_LIMIT: u64 = 1 << 20;
const COVER_NAMES: [&str; 6] = ["cover", "folder", "front", "albumart", "album", "albumartsmall"];

// ---------------------------------------------------------------------------------------------
// What is kept
// ---------------------------------------------------------------------------------------------

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct Saved {
    #[serde(default)]
    smb: Vec<SmbServer>,
    /// Media servers browsed before: listed at once next time, and found again where they were.
    #[serde(default)]
    dlna: Vec<DlnaServer>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct SmbServer {
    host: String,
    name: String,
    #[serde(default)]
    user: String,
    /// Only from a file written before passwords went to the system's store: moved there at
    /// start or at the next write (`keep_old_passwords`), and cleared then. Until the store
    /// takes it (locked, or none on this system), it stays in the file it was already in: no
    /// password is ever added to the file, but the only copy of one isn't dropped either.
    #[serde(default, skip_serializing_if = "String::is_empty")]
    password: String,
    /// The share to show when the server won't list its shares.
    #[serde(default)]
    share: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct DlnaServer {
    uid: String,
    name: String,
    location: String,
}

/// Track details of what was browsed, by URL (the bounded half of a map).
#[derive(Default)]
struct Metas {
    by_url: HashMap<String, dlna::Item>,
    order: VecDeque<String>,
}

impl Metas {
    fn put(&mut self, item: dlna::Item) {
        if self.by_url.insert(item.url.clone(), item.clone()).is_none() {
            self.order.push_back(item.url);
            while self.order.len() > META_KEEP {
                if let Some(old) = self.order.pop_front() {
                    self.by_url.remove(&old);
                }
            }
        }
    }
}

/// A picture: its MIME type and bytes.
type Picture = (String, Vec<u8>);

pub struct Network {
    file: Option<PathBuf>,
    cache: Option<PathBuf>,
    saved: Mutex<Saved>,
    /// The computers' passwords, by host (`smb_secret`).
    secrets: Arc<Secrets>,
    /// One account change at a time (its password and the file together).
    editing: Mutex<()>,
    shares: Arc<Shares>,
    /// SMB servers announced on the network (mDNS), by host.
    found_smb: Mutex<Vec<(String, String)>>,
    /// SMB servers the app found itself (Bonjour on iPhone, where this search finds nothing):
    /// by host, as those above.
    told_smb: Mutex<Vec<(String, String)>>,
    metas: Mutex<Metas>,
    /// Pictures the UI may ask for: those named by something browsed.
    art: Mutex<HashSet<String>>,
    /// One copy into the cache at a time.
    copying: Mutex<()>,
    /// The last copy that failed, when, and why (cleared when an account changes).
    failed_copy: Mutex<Option<(String, std::time::Instant, UserError)>>,
    /// The cover given to the last few copies played (None: the file has its own, or there
    /// was none), so a seek that reopens one doesn't read it whole or ask the server again.
    copy_covers: Mutex<VecDeque<(PathBuf, Option<Picture>)>>,
    /// The copy of each address found this run to be of the file as the server has it now:
    /// used again without asking the server (a seek reopens it).
    checked: Mutex<HashMap<String, PathBuf>>,
    /// Counts sign-ins changed and computers forgotten: a copy under way when it moves is not
    /// kept (it was made as who we were before).
    copies_era: std::sync::atomic::AtomicU64,
    /// What a media server's answer said a file is, for addresses that don't say (after a
    /// restart, before the folder is browsed again).
    told_kind: Mutex<HashMap<String, String>>,
    /// What the sheets on shares say about the CUE tracks browsed (`smb://…#cue:…`): the
    /// player gets only the address.
    cue_metas: Mutex<HashMap<String, TrackMeta>>,
}

pub fn init(app: &AppHandle) {
    let file = app.path().app_data_dir().ok().map(|d| d.join("network.json"));
    let cache = app.path().app_cache_dir().ok().map(|d| d.join("network"));
    let saved = file.as_deref().and_then(hifi_engine::store::load_json).unwrap_or_default();
    let n = Network {
        file,
        cache,
        saved: Mutex::new(saved),
        secrets: crate::secrets::shared(),
        editing: Mutex::new(()),
        shares: Arc::default(),
        found_smb: Mutex::default(),
        told_smb: Mutex::default(),
        metas: Mutex::default(),
        art: Mutex::default(),
        copying: Mutex::new(()),
        failed_copy: Mutex::new(None),
        copy_covers: Mutex::default(),
        checked: Mutex::default(),
        copies_era: Default::default(),
        told_kind: Mutex::default(),
        cue_metas: Mutex::default(),
    };
    n.migrate();
    app.manage(n);
}

/// Where a computer's password is kept: by its address, as the saved server is found.
fn smb_secret(host: &str) -> String {
    format!("smb:{}", host.to_ascii_lowercase())
}

fn net(app: &AppHandle) -> tauri::State<'_, Network> {
    app.state::<Network>()
}

impl Network {
    /// Change what is kept and write it, under the one lock: two changes at once can't write
    /// over each other, and a change that couldn't be written says so.
    /// (Written first: what isn't on disk isn't taken.)
    fn change<R>(&self, f: impl FnOnce(&mut Saved) -> R) -> Res<R> {
        let mut saved = self.saved.lock().unwrap();
        let mut next = saved.clone();
        let r = f(&mut next);
        self.keep_old_passwords(&mut next);
        if let Some(file) = &self.file {
            hifi_engine::store::save_json(file, &next).map_err(|e| UserError::WriteFailed { detail: e.to_string() })?;
        }
        *saved = next;
        Ok(r)
    }

    /// Who we are to `host`: the saved account, else a guest. An error when the system's store
    /// can't give the password now (locked): rather than knock with a wrong one.
    fn account(&self, host: &str) -> Res<Account> {
        let saved = self.saved.lock().unwrap().smb.iter().find(|s| s.host.eq_ignore_ascii_case(host)).map(|s| (s.host.clone(), s.user.clone(), s.password.clone()));
        match saved {
            // Not moved to the store yet: this run has it here.
            Some((host, user, old)) if !old.is_empty() => Ok(Account { host, user, password: old }),
            Some((host, user, _)) => {
                let password = self.secrets.find(&smb_secret(&host)).map_err(|e| UserError::other(format!("{host}'s password can't be read now: {e}")))?;
                Ok(Account { host, user, password: password.unwrap_or_default() })
            }
            None => Ok(Account::guest(host)),
        }
    }

    /// The copies in the cache of files on `host`, and what this run knew of them.
    fn forget_copies(&self, host: &str) {
        // First: a copy under way now isn't kept.
        self.copies_era.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
        let host = host.to_ascii_lowercase();
        self.checked.lock().unwrap().retain(|uri, _| uri_host(uri) != host);
        if let Some(dir) = &self.cache {
            let prefix = format!("{:08x}-", fnv(&host) as u32);
            for e in std::fs::read_dir(dir).into_iter().flatten().flatten() {
                if e.file_name().to_string_lossy().starts_with(&prefix) {
                    let _ = std::fs::remove_file(e.path());
                }
            }
        }
        self.copy_covers.lock().unwrap().clear();
    }

    /// Passwords a `network.json` from before kept in itself, to the system's store; each one it
    /// kept is cleared here, so the file is written without it.
    fn keep_old_passwords(&self, saved: &mut Saved) {
        for s in saved.smb.iter_mut().filter(|s| !s.password.is_empty()) {
            if self.secrets.keep(&smb_secret(&s.host), &s.password) {
                s.password.clear();
            }
        }
    }

    /// At start: a file from before written again without the passwords the store now keeps.
    fn migrate(&self) {
        let old = self.saved.lock().unwrap().smb.iter().filter(|s| !s.password.is_empty()).count();
        if old == 0 {
            return;
        }
        match self.change(|_| ()) {
            Ok(()) => {
                let left = self.saved.lock().unwrap().smb.iter().filter(|s| !s.password.is_empty()).count();
                log::info!("network: {} of {old} password(s) moved to the system's store", old - left);
            }
            Err(e) => log::warn!("network: network.json not written again: {e:?}"),
        }
    }

    /// Forget a saved server, a computer's password first: one shown as forgotten has none left
    /// behind (and one whose password the store wouldn't let go of stays, saying so). If the
    /// file then can't be written, the password is put back with the server that stays.
    fn forget(&self, server: &str) -> Res<()> {
        if let Some(host) = server.strip_prefix("smb://") {
            let _editing = self.editing.lock().unwrap();
            let account = self.account(host)?;
            let key = smb_secret(host);
            self.secrets.delete(&key).map_err(|e| UserError::WriteFailed { detail: e.to_string() })?;
            self.shares.drop_host(host, None);
            let forgotten = self.change(|saved| saved.smb.retain(|s| !s.host.eq_ignore_ascii_case(host)));
            if forgotten.is_err() && !account.password.is_empty() {
                let _ = self.secrets.set(&key, &account.password);
            }
            if forgotten.is_ok() {
                self.forget_copies(host);
            }
            forgotten
        } else {
            self.change(|saved| saved.dlna.retain(|d| d.uid != server))
        }
    }

    /// The SMB servers announced on the network: found here, or by the app.
    fn found_smb(&self) -> Vec<(String, String)> {
        let mut out = self.found_smb.lock().unwrap().clone();
        for (host, name) in self.told_smb.lock().unwrap().iter() {
            if !out.iter().any(|(h, _)| h.eq_ignore_ascii_case(host)) {
                out.push((host.clone(), name.clone()));
            }
        }
        out
    }

    fn servers(&self) -> Vec<NetServer> {
        let saved = self.saved.lock().unwrap().clone();
        let mut out: Vec<NetServer> = Vec::new();
        for s in &saved.smb {
            out.push(NetServer { id: smb_id(&s.host), kind: "smb", name: s.name.clone(), detail: s.host.clone(), saved: true, online: true });
        }
        for (host, name) in &self.found_smb() {
            if !out.iter().any(|s| s.id.eq_ignore_ascii_case(&smb_id(host))) {
                out.push(NetServer { id: smb_id(host), kind: "smb", name: name.clone(), detail: host.clone(), saved: false, online: true });
            }
        }
        let seen = dlna::known();
        for s in &seen {
            let detail = [s.manufacturer.as_str(), s.model.as_str()].iter().filter(|p| !p.is_empty()).copied().collect::<Vec<_>>().join(" ");
            out.push(NetServer { id: s.uid.clone(), kind: "dlna", name: s.name.clone(), detail, saved: saved.dlna.iter().any(|d| d.uid == s.uid), online: true });
        }
        for d in &saved.dlna {
            if !seen.iter().any(|s| s.uid == d.uid) {
                out.push(NetServer { id: d.uid.clone(), kind: "dlna", name: d.name.clone(), detail: String::new(), saved: true, online: false });
            }
        }
        out
    }

    fn remember_dlna(&self, s: &dlna::MediaServer) {
        let entry = DlnaServer { uid: s.uid.clone(), name: s.name.clone(), location: s.location.clone() };
        let same = |d: &DlnaServer| d.uid == entry.uid && d.location == entry.location && d.name == entry.name;
        if self.saved.lock().unwrap().dlna.iter().any(same) {
            return;
        }
        let kept = self.change(|saved| {
            saved.dlna.retain(|d| d.uid != entry.uid);
            saved.dlna.push(entry);
        });
        if let Err(e) = kept {
            eprintln!("network: can't save the media server: {e}");
        }
    }

    /// Keep what the sheets said about the CUE tracks of a folder browsed.
    fn remember_cue_tracks(&self, tracks: Vec<(String, TrackMeta)>) {
        if tracks.is_empty() {
            return;
        }
        let mut metas = self.cue_metas.lock().unwrap();
        if metas.len() + tracks.len() > META_KEEP {
            metas.clear();
        }
        metas.extend(tracks);
    }

    /// What its sheet says about a CUE track on a share (`file` the image's address): as the
    /// folder was browsed, else read again (a queue from before a restart).
    fn cue_meta(&self, uri: &str, file: &str) -> TrackMeta {
        if let Some(m) = self.cue_metas.lock().unwrap().get(uri) {
            return m.clone();
        }
        let found = || {
            let u = SmbUri::parse(file).ok()?;
            let acc = self.account(&u.host).ok()?;
            let dir = u.path.rsplit_once('/').map_or("", |(d, _)| d);
            let list = self.shares.list(&acc, &u.share, dir).ok()?;
            let sheets = read_sheets(self, &acc, &u.share, dir, &list);
            let seconds = |name: &str| smb_seconds(self, &acc, &u.share, dir, name);
            let (_, metas) = smb_entries(&u.host, &u.share, dir, list, &sheets, &seconds, None);
            let mine = metas.iter().find(|(id, _)| id == uri).map(|(_, m)| m.clone());
            self.remember_cue_tracks(metas);
            mine
        };
        found().unwrap_or_default()
    }

    /// Whether `uri` is on a server the listener has: a saved or announced SMB host, or the
    /// machine of a media server found or browsed. (A playlist may name any address; only
    /// these are played from one.)
    fn knows(&self, uri: &str) -> bool {
        if hifi_shares::is_smb_uri(uri) {
            let Ok(u) = SmbUri::parse(uri) else { return false };
            self.saved.lock().unwrap().smb.iter().any(|s| s.host.eq_ignore_ascii_case(&u.host))
                || self.found_smb().iter().any(|(h, _)| h.eq_ignore_ascii_case(&u.host))
        } else if uri.starts_with("http://") {
            let machine = |url: &str| {
                let h = host_of(url);
                // "[v6]:port" or "host:port" → the machine alone.
                let h = if h.starts_with('[') { h.split(']').next().unwrap_or("").trim_start_matches('[').to_string() } else { h.rsplit_once(':').map_or(h.clone(), |(m, _)| m.to_string()) };
                h.to_ascii_lowercase()
            };
            let m = machine(uri);
            !m.is_empty()
                && (self.saved.lock().unwrap().dlna.iter().any(|d| machine(&d.location) == m) || dlna::known().iter().any(|s| machine(&s.location) == m))
        } else {
            false
        }
    }

    /// [`knows`](Self::knows), held tighter for an address from outside (an imported playlist):
    /// a media server's track only at a server's own address and port (the one it announced, or
    /// one of the tracks browsed from it this run), not any port of its machine; a computer's as
    /// for `knows` (its share is opened with the account saved for it, as for any).
    fn serves(&self, uri: &str) -> bool {
        if !uri.starts_with("http://") {
            return self.knows(uri);
        }
        let origin = |url: &str| {
            let h = host_of(url).to_ascii_lowercase();
            // (No port: 80.)
            let bare = if h.starts_with('[') { !h.contains("]:") } else { !h.contains(':') };
            if bare { format!("{h}:80") } else { h }
        };
        let o = origin(uri);
        !o.is_empty()
            && (self.saved.lock().unwrap().dlna.iter().any(|d| origin(&d.location) == o)
                || dlna::known().iter().any(|s| origin(&s.location) == o)
                || self.metas.lock().unwrap().by_url.keys().any(|u| origin(u) == o))
    }
}

fn smb_id(host: &str) -> String {
    format!("smb://{}", host.to_ascii_lowercase())
}

// ---------------------------------------------------------------------------------------------
// What the UI gets
// ---------------------------------------------------------------------------------------------

/// A media server or a computer with shares.
#[derive(Debug, Clone, Serialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct NetServer {
    /// "dlna:<udn>" or "smb://<host>".
    pub id: String,
    /// "dlna" or "smb".
    pub kind: &'static str,
    pub name: String,
    /// The model, or the host's address.
    pub detail: String,
    /// Kept between runs (an SMB server added by hand, a media server browsed before).
    pub saved: bool,
    /// Seen on the network now (a saved media server may not be).
    pub online: bool,
}

/// One entry of a folder: a folder to open, or a track to play (`id` is its address, to go
/// into the queue as a library track's path does).
#[derive(Debug, Clone, Serialize, Default, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct NetEntry {
    /// "folder" or "track".
    pub kind: &'static str,
    pub id: String,
    pub title: String,
    pub artist: Option<String>,
    pub album: Option<String>,
    pub album_artist: Option<String>,
    pub genre: Option<String>,
    pub year: Option<u32>,
    pub track_number: Option<u32>,
    pub disc_number: Option<u32>,
    pub duration: Option<f64>,
    /// "FLAC 24/96", "DSF", …
    pub format: Option<String>,
    /// A picture to ask `network_art` for.
    pub art: Option<String>,
}

// ---------------------------------------------------------------------------------------------
// Commands
// ---------------------------------------------------------------------------------------------

async fn blocking<T: Send + 'static>(app: AppHandle, f: impl FnOnce(&Network) -> Res<T> + Send + 'static) -> Res<T> {
    tauri::async_runtime::spawn_blocking(move || f(&net(&app))).await.map_err(UserError::other)?
}

/// The servers known now (no search): saved ones, and those found lately.
#[tauri::command]
pub fn network_servers(app: AppHandle) -> Vec<NetServer> {
    net(&app).servers()
}

/// Look for media servers and shares on the network (takes about three seconds).
#[tauri::command]
pub async fn network_discover(app: AppHandle) -> Res<Vec<NetServer>> {
    blocking(app, |n| {
        let smb = std::thread::spawn(|| mdns::browse("_smb._tcp.local", Duration::from_secs(3)).unwrap_or_default());
        dlna::discover(Duration::from_secs(3));
        let found: Vec<(String, String)> = smb
            .join()
            .unwrap_or_default()
            .into_iter()
            .filter_map(|i| {
                let host = i.ip.map(|ip| ip.to_string()).or_else(|| Some(i.host.trim_end_matches('.').to_string()).filter(|h| !h.is_empty()))?;
                let name = i.name.split("._smb.").next().unwrap_or(&i.name).replace("\\032", " ").to_string();
                Some((host, name))
            })
            .collect();
        let mut seen = HashSet::new();
        *n.found_smb.lock().unwrap() = found.into_iter().filter(|(h, _)| seen.insert(h.to_ascii_lowercase())).collect();
        Ok(n.servers())
    })
    .await
}

/// An SMB server the app found itself.
#[derive(Deserialize)]
pub struct FoundSmb {
    host: String,
    name: String,
}

/// The SMB servers the app found itself (Bonjour on iPhone), the latest search's: known from
/// now on as those this core finds (listed, a playlist's tracks on them playable).
#[tauri::command]
pub fn network_found_smb(app: AppHandle, found: Vec<FoundSmb>) {
    let mut seen = HashSet::new();
    let found = found.into_iter().map(|f| (f.host.trim().to_string(), f.name)).filter(|(h, _)| !h.is_empty() && seen.insert(h.to_ascii_lowercase()));
    *net(&app).told_smb.lock().unwrap() = found.collect();
}

/// The entries of a folder of `server` (`folder` None: its top).
#[tauri::command]
pub async fn network_browse(app: AppHandle, server: String, folder: Option<String>) -> Res<Vec<NetEntry>> {
    blocking(app, move |n| {
        if let Some(host) = server.strip_prefix("smb://") {
            browse_smb(n, host, folder.as_deref().unwrap_or(""))
        } else if server.starts_with("dlna:") {
            browse_dlna(n, &server, folder.as_deref().unwrap_or("0"))
        } else {
            Err(UserError::other(format!("unknown server {server}")))
        }
    })
    .await
}

/// Add (or change) an SMB server: checked first, kept only if the server takes the account.
/// An empty `user` is a guest. `share` is needed only for a server that won't list its shares.
#[tauri::command]
pub async fn network_add_smb(app: AppHandle, host: String, user: String, password: String, name: Option<String>, share: Option<String>) -> Res<NetServer> {
    blocking(app, move |n| {
        let host = host.trim().trim_start_matches("smb://").trim_start_matches(r"\\").trim_end_matches(['/', '\\']).to_string();
        if host.is_empty() || host.contains(['/', '\\', ' ']) {
            return Err(UserError::other("bad server address"));
        }
        // (No share given, as when only the password changes: the one it was added with.)
        let share = share.map(|s| s.trim().trim_matches(['/', '\\']).to_string()).filter(|s| !s.is_empty()).or_else(|| {
            n.saved.lock().unwrap().smb.iter().find(|s| s.host.eq_ignore_ascii_case(&host)).and_then(|s| s.share.clone())
        });
        let acc = Account { host: host.clone(), user: user.trim().to_string(), password };
        n.shares.drop_client(&acc);
        // A share named is tried itself: an account may reach it and still not be let list
        // the shares (IPC$ refused), or the share may be one the list leaves out (hidden).
        let checked = match &share {
            Some(s) => n.shares.check(&acc, s),
            None => n.shares.shares(&acc).map(drop),
        };
        if let Err(e) = checked {
            // (Not kept: a wrong password's connection is of no use.)
            n.shares.drop_client(&acc);
            return Err(smb_error(&host, &e));
        }
        let found_name = n.found_smb().into_iter().find(|(h, _)| h.eq_ignore_ascii_case(&host)).map(|(_, name)| name);
        let name = name.map(|s| s.trim().to_string()).filter(|s| !s.is_empty()).or(found_name).unwrap_or_else(|| host.clone());
        // The password to the system's store before the server is saved (an empty one, a guest:
        // none). A system with no store keeps it for this run; a store that refuses (locked)
        // changes nothing, and neither does a file that can't be written: the password before
        // is put back with the account that stays.
        let _editing = n.editing.lock().unwrap();
        let key = smb_secret(&host);
        let write_failed = |e: hifi_engine::secrets::SecretError| UserError::WriteFailed { detail: e.to_string() };
        let before = n.secrets.find(&key).map_err(write_failed)?.unwrap_or_default();
        if let Err(e) = n.secrets.set(&key, &acc.password) {
            let _ = n.secrets.set(&key, &before);
            return Err(write_failed(e));
        }
        let server = SmbServer { host: host.clone(), name, user: acc.user.clone(), password: String::new(), share };
        let saved = n.change(|saved| {
            saved.smb.retain(|s| !s.host.eq_ignore_ascii_case(&host));
            saved.smb.push(server);
        });
        if saved.is_err() {
            let _ = n.secrets.set(&key, &before);
        }
        saved?;
        *n.failed_copy.lock().unwrap() = None;
        // Who we were to it before (another password, another user): its connections, and the
        // copies made with them, go.
        n.shares.drop_host(&host, Some(&acc));
        n.forget_copies(&host);
        Ok(n.servers().into_iter().find(|s| s.id == smb_id(&host)).expect("just saved"))
    })
    .await
}

/// Forget a saved server (its password with it).
#[tauri::command]
pub fn network_forget(app: AppHandle, server: String) -> Res<()> {
    net(&app).forget(&server)
}

/// A picture named by a browsed entry, as a data: URL (None: there is none any more).
#[tauri::command]
pub async fn network_art(app: AppHandle, url: String) -> Res<Option<String>> {
    blocking(app, move |n| {
        if !n.art.lock().unwrap().contains(&url) {
            return Ok(None);
        }
        // (A server that didn't answer is an error, asked again later; None is "it has none".)
        Ok(fetch_picture(n, &url)?.map(|(mime, bytes)| format!("data:{mime};base64,{}", base64::engine::general_purpose::STANDARD.encode(bytes))))
    })
    .await
}

// ---------------------------------------------------------------------------------------------
// Browsing
// ---------------------------------------------------------------------------------------------

fn smb_error(host: &str, e: &anyhow::Error) -> UserError {
    match hifi_shares::refusal(e) {
        Some(Refusal::Login) => UserError::NetworkLogin { server: host.to_string() },
        _ => UserError::NetworkUnreachable { server: host.to_string(), detail: format!("{e:#}") },
    }
}

fn browse_smb(n: &Network, host: &str, folder: &str) -> Res<Vec<NetEntry>> {
    let acc = n.account(host)?;
    let folder = folder.trim_matches('/');
    if folder.is_empty() {
        let fixed = n.saved.lock().unwrap().smb.iter().find(|s| s.host.eq_ignore_ascii_case(host)).and_then(|s| s.share.clone());
        // The share named when the server was added shows whatever the list says (it may
        // leave it out, or not be had at all); its own sign-in is asked for once it's opened.
        let shares = match (n.shares.shares(&acc), fixed) {
            (Ok(mut list), Some(share)) => {
                if !list.iter().any(|s| s.eq_ignore_ascii_case(&share)) {
                    list.insert(0, share);
                }
                list
            }
            (Ok(list), None) => list,
            (Err(_), Some(share)) => vec![share],
            (Err(e), None) => return Err(smb_error(host, &e)),
        };
        return Ok(shares.into_iter().map(|s| NetEntry { kind: "folder", id: s.clone(), title: s, ..Default::default() }).collect());
    }
    let (share, dir) = folder.split_once('/').unwrap_or((folder, ""));
    let list = n.shares.list(&acc, share, dir).map_err(|e| smb_error(host, &e))?;
    let cover = list.iter().filter(|e| !e.folder && e.size <= ART_LIMIT).find(|e| is_cover_name(&e.name)).map(|e| uri_in(host, share, dir, &e.name));
    if let Some(c) = &cover {
        n.art.lock().unwrap().insert(c.clone());
    }
    let sheets = read_sheets(n, &acc, share, dir, &list);
    let seconds = |name: &str| smb_seconds(n, &acc, share, dir, name);
    let (out, metas) = smb_entries(host, share, dir, list, &sheets, &seconds, cover);
    n.remember_cue_tracks(metas);
    Ok(out)
}

/// A file a folder on a share lists as a track: an audio file, not an .iso (a whole SACD: the
/// library lists its tracks, here it would be one track that can't play). Its extension.
fn listed_audio(e: &hifi_shares::DirEntry) -> Option<String> {
    let ext = name_extension(&e.name)?;
    (!e.folder && !e.name.starts_with('.') && hifi_engine::library::AUDIO_EXTENSIONS.contains(&ext.as_str()) && ext != "iso").then_some(ext)
}

fn is_sacd_image(e: &hifi_shares::DirEntry) -> bool {
    !e.folder && name_extension(&e.name).as_deref() == Some("iso")
}

/// The CUE sheets in a listed folder on a share, read (a sheet is a few kilobytes; one that
/// can't be read is left out, and its image lists as one track).
fn read_sheets(n: &Network, acc: &Account, share: &str, dir: &str, list: &[hifi_shares::DirEntry]) -> Vec<(String, Vec<u8>)> {
    list.iter()
        .filter(|e| !e.folder && e.size <= SHEET_LIMIT && hifi_engine::cue::is_sheet(Path::new(&e.name)))
        .filter_map(|e| {
            let path = if dir.is_empty() { e.name.clone() } else { format!("{dir}/{}", e.name) };
            Some((e.name.clone(), n.shares.read_all(acc, share, &path, SHEET_LIMIT).ok()?))
        })
        .collect()
}

/// How long a file on a share is, by its header, when the PCM decoders read it (asked only
/// when a sheet's image is guessed: see `hifi_engine::cue::images_listed`).
fn smb_seconds(n: &Network, acc: &Account, share: &str, dir: &str, name: &str) -> Option<f64> {
    let ext = name_extension(name)?;
    if NEEDS_FILE.contains(&ext.as_str()) {
        return None;
    }
    let path = if dir.is_empty() { name.to_string() } else { format!("{dir}/{name}") };
    let src = n.shares.open(acc, share, &path).ok()?;
    hifi_engine::library::source_header_duration(Box::new(src), Some(&ext))
}

/// A folder on a share as the Network section lists it: its folders, then its tracks in the
/// server's order, an image a sheet there splits listed as the sheet's tracks
/// (`smb://…/Image.flac#cue:…`, see `hifi_engine::cue`). Returns too the tags the sheets give
/// those tracks, for when they play.
fn smb_entries(
    host: &str,
    share: &str,
    dir: &str,
    list: Vec<hifi_shares::DirEntry>,
    sheets: &[(String, Vec<u8>)],
    seconds: &dyn Fn(&str) -> Option<f64>,
    cover: Option<String>,
) -> (Vec<NetEntry>, Vec<(String, TrackMeta)>) {
    use hifi_engine::cue;
    // (A SACD image too, not listed: a sheet naming it is its, and takes no other file.)
    let audio: Vec<String> = list.iter().filter(|e| listed_audio(e).is_some() || is_sacd_image(e)).map(|e| e.name.clone()).collect();
    let images: HashMap<String, cue::CueFile> = if sheets.is_empty() { HashMap::new() } else { cue::images_listed(&audio, sheets, seconds).into_iter().collect() };
    let (mut out, mut metas) = (Vec::new(), Vec::new());
    for e in list {
        if e.folder {
            let id = if dir.is_empty() { format!("{share}/{}", e.name) } else { format!("{share}/{dir}/{}", e.name) };
            out.push(NetEntry { kind: "folder", id, title: e.name, ..Default::default() });
            continue;
        }
        let Some(ext) = listed_audio(&e) else { continue };
        let uri = uri_in(host, share, dir, &e.name);
        let stem = e.name.rsplit_once('.').map_or(e.name.as_str(), |(s, _)| s).to_string();
        let format = Some(ext.to_ascii_uppercase());
        let Some(sheet) = images.get(&e.name) else {
            out.push(NetEntry { kind: "track", id: uri, title: stem, format, art: cover.clone(), ..Default::default() });
            continue;
        };
        for (i, r) in sheet.ranges().into_iter().enumerate() {
            let m = sheet.meta(i);
            let id = cue::track_path(&uri, r);
            out.push(NetEntry {
                kind: "track",
                id: id.clone(),
                // (Named as the library names an untitled one.)
                title: m.title.clone().unwrap_or_else(|| format!("{stem} {:02}", sheet.tracks[i].number)),
                artist: m.artist.clone(),
                album: m.album.clone(),
                album_artist: m.album_artist.clone(),
                genre: m.genre.clone(),
                year: m.year.as_deref().and_then(|y| y.get(..4)?.parse().ok()),
                track_number: m.track_number.map(|n| n as u32),
                disc_number: m.disc_number.map(|n| n as u32),
                // (The last track runs to the end of the file, whose length isn't known here.)
                duration: r.end.map(|end| (end - r.start) as f64 / cue::FRAMES_PER_SEC as f64),
                format: format.clone(),
                art: cover.clone(),
            });
            metas.push((id, m));
        }
    }
    (out, metas)
}

fn uri_in(host: &str, share: &str, dir: &str, name: &str) -> String {
    let path = if dir.is_empty() { name.to_string() } else { format!("{dir}/{name}") };
    SmbUri { host: host.to_string(), share: share.to_string(), path }.to_uri()
}

fn is_cover_name(name: &str) -> bool {
    let lower = name.to_ascii_lowercase();
    let Some((stem, ext)) = lower.rsplit_once('.') else { return false };
    matches!(ext, "jpg" | "jpeg" | "png") && COVER_NAMES.iter().any(|c| stem == *c || stem.starts_with(&format!("{c} ")) || stem.starts_with(&format!("{c}_")))
}

fn browse_dlna(n: &Network, uid: &str, folder: &str) -> Res<Vec<NetEntry>> {
    let location = n.saved.lock().unwrap().dlna.iter().find(|d| d.uid == uid).map(|d| d.location.clone());
    let server = dlna::find(uid, location.as_deref()).map_err(|e| UserError::NetworkUnreachable { server: uid.to_string(), detail: format!("{e:#}") })?;
    let entries = server.browse(folder).map_err(|e| UserError::NetworkUnreachable { server: server.name.clone(), detail: format!("{e:#}") })?;
    n.remember_dlna(&server);
    let mut out = Vec::with_capacity(entries.len());
    let (mut metas, mut art) = (n.metas.lock().unwrap(), n.art.lock().unwrap());
    for e in entries {
        match e {
            Entry::Folder(f) => {
                if let Some(a) = &f.art {
                    art.insert(a.clone());
                }
                out.push(NetEntry { kind: "folder", id: f.id, title: f.title, art: f.art, ..Default::default() });
            }
            Entry::Track(t) => {
                if let Some(a) = &t.art {
                    art.insert(a.clone());
                }
                out.push(NetEntry {
                    kind: "track",
                    id: t.url.clone(),
                    title: t.title.clone(),
                    artist: t.artist.clone(),
                    album: t.album.clone(),
                    album_artist: t.album_artist.clone(),
                    genre: t.genre.clone(),
                    year: t.year,
                    track_number: t.track_number,
                    disc_number: t.disc_number,
                    duration: t.duration,
                    format: format_of(&t),
                    art: t.art.clone(),
                });
                metas.put(t);
            }
        }
    }
    Ok(out)
}

/// "FLAC 24/96" from what a media server says of a track.
fn format_of(t: &dlna::Item) -> Option<String> {
    let codec = t.mime.as_deref().and_then(codec_of_mime).map(str::to_string).or_else(|| extension(&t.url).map(|e| e.to_ascii_uppercase()))?;
    Some(match (t.bits, t.sample_rate) {
        (Some(b), Some(r)) if r > 0 && !codec.starts_with("DS") => format!("{codec} {b}/{}", khz(r)),
        (None, Some(r)) if r > 0 && !codec.starts_with("DS") => format!("{codec} {}", khz(r)),
        _ => codec,
    })
}

fn khz(rate: u32) -> String {
    if rate.is_multiple_of(1000) { (rate / 1000).to_string() } else { format!("{:.1}", rate as f64 / 1000.0) }
}

fn codec_of_mime(m: &str) -> Option<&'static str> {
    let m = m.trim().to_ascii_lowercase();
    let m = m.split(';').next().unwrap_or("");
    Some(match m {
        "audio/flac" | "audio/x-flac" => "FLAC",
        "audio/wav" | "audio/x-wav" | "audio/wave" | "audio/vnd.wave" => "WAV",
        "audio/l16" | "audio/l24" => "PCM",
        "audio/aiff" | "audio/x-aiff" => "AIFF",
        "audio/mpeg" | "audio/mp3" => "MP3",
        "audio/mp4" | "audio/x-m4a" | "audio/m4a" | "audio/aac" => "M4A",
        "audio/ogg" | "application/ogg" | "audio/x-ogg" => "OGG",
        "audio/opus" => "OPUS",
        "audio/x-dsf" | "audio/dsf" => "DSF",
        "audio/x-dff" | "audio/dff" => "DFF",
        "audio/x-ape" | "audio/ape" => "APE",
        "audio/x-wavpack" | "audio/wavpack" => "WV",
        _ => return None,
    })
}

// ---------------------------------------------------------------------------------------------
// Playing
// ---------------------------------------------------------------------------------------------

/// A track on the network (`smb://…`, or a media server's `http://…`).
pub fn is_uri(s: &str) -> bool {
    hifi_shares::is_smb_uri(s) || s.starts_with("http://")
}

/// The extension of the file a URL names (no query, no fragment).
fn extension(url: &str) -> Option<String> {
    name_extension(url.split(['?', '#']).next()?.rsplit('/').next()?)
}

/// The extension of a file name as it is ("Song #1.flac" is a FLAC).
fn name_extension(name: &str) -> Option<String> {
    let (_, ext) = name.rsplit_once('.')?;
    (!ext.is_empty() && ext.len() <= 5).then(|| ext.to_ascii_lowercase())
}

/// Whether `uri` is on a server the listener has (see `Network::knows`): a playlist's network
/// entries count as there only then.
pub fn is_known(uri: &str) -> bool {
    crate::APP.get().is_some_and(|app| net(app).knows(uri))
}

/// A network address from outside (an imported playlist) as it is kept: an `smb://` one in its
/// own form with no user name or password in it (`smb://user:pass@nas/…` → `smb://nas/…`); an
/// `http://` one with any is refused. None: not a network address, or not one to keep.
pub fn imported_uri(location: &str) -> Option<String> {
    let l = location.trim();
    if hifi_shares::is_smb_uri(l) {
        // (A CUE track's part of its image stays as it is.)
        let (file, range) = hifi_engine::cue::split(l);
        let file = SmbUri::parse(file).ok()?.to_uri();
        return Some(range.map_or_else(|| file.clone(), |r| hifi_engine::cue::track_path(&file, r)));
    }
    let authority = l.strip_prefix("http://")?.split(['/', '?', '#']).next()?;
    (!authority.is_empty() && !authority.contains('@')).then(|| l.to_string())
}

/// Whether an address from outside (an imported playlist) may be kept: see `Network::serves`.
pub fn is_served(uri: &str) -> bool {
    crate::APP.get().is_some_and(|app| net(app).serves(uri))
}

/// The file extension a track plays as: its name's, else (a media server's URL often has
/// none) what the server said it is.
fn kind_of(n: &Network, uri: &str) -> Option<String> {
    let known = |e: &str| hifi_engine::library::AUDIO_EXTENSIONS.contains(&e);
    if let Some(e) = extension(uri).filter(|e| known(e)) {
        return Some(e);
    }
    let browsed = n.metas.lock().unwrap().by_url.get(uri).and_then(|i| i.mime.clone());
    let mime = browsed.or_else(|| n.told_kind.lock().unwrap().get(uri).cloned())?;
    kind_of_mime(&mime)
}

fn kind_of_mime(mime: &str) -> Option<String> {
    Some(codec_of_mime(mime)?.to_ascii_lowercase()).map(|e| if e == "pcm" { "wav".into() } else { e })
}

/// Remember what the server said `uri` is (when its address doesn't say).
fn told(n: &Network, uri: &str, mime: Option<&str>) {
    if let Some(m) = mime.filter(|m| codec_of_mime(m).is_some()) {
        let mut told = n.told_kind.lock().unwrap();
        if told.len() >= META_KEEP {
            told.clear();
        }
        told.insert(uri.to_string(), m.to_string());
    }
}

/// Whether `uri` must be copied to the cache before it can play.
pub fn needs_file(uri: &str) -> bool {
    let Some(app) = crate::APP.get() else { return false };
    is_uri(uri) && kind_of(&net(app), file_of(uri)).is_some_and(|e| NEEDS_FILE.contains(&e.as_str()))
}

/// The address of the file a network track reads: its image's, for a CUE track of one on a
/// share (`smb://…/Image.flac#cue:…`, where a `#` of a name is written `%23`).
fn file_of(uri: &str) -> &str {
    split_track(uri).0
}

/// A network track's address split as `hifi_engine::cue::split` does, for a share's only: a
/// media server's address is its own, whatever it ends with.
fn split_track(uri: &str) -> (&str, Option<hifi_engine::cue::Range>) {
    if hifi_shares::is_smb_uri(uri) { hifi_engine::cue::split(uri) } else { (uri, None) }
}

/// The copy of `uri` in the cache, if it is there already (never fetches).
pub fn cached_copy(uri: &str) -> Option<PathBuf> {
    let app = crate::APP.get()?;
    let n = net(app);
    let uri = file_of(uri);
    n.checked.lock().unwrap().get(uri).filter(|p| p.is_file()).cloned().or_else(|| find_copy(&n, uri))
}

/// Copy `uri` into the cache now if it needs a file and isn't there yet (blocks meanwhile).
pub fn prepare(uri: &str) -> anyhow::Result<()> {
    if needs_file(uri)
        && let Some(app) = crate::APP.get()
    {
        local_copy(&net(app), file_of(uri))?;
    }
    Ok(())
}

/// Open a network track for playback, decoding from `start_secs` on.
/// A CUE track of an image on a share (`…#cue:…`) is its part of the image, tagged as its sheet
/// says.
pub fn open(uri: &str, mode: DsdMode, start_secs: f64) -> anyhow::Result<Arc<Track>> {
    let app = crate::APP.get().ok_or_else(|| anyhow::anyhow!("the app hasn't started yet"))?;
    let n = net(app);
    let track = uri;
    let (uri, range) = split_track(uri);
    let sheet = range.map(|_| n.cue_meta(track, uri));
    let kind = kind_of(&n, uri);
    if kind.as_deref().is_some_and(|e| NEEDS_FILE.contains(&e)) {
        let path = local_copy(&n, uri)?;
        let (meta, cover) = copy_extras(&n, uri);
        return open_copy(&n, &path, range, mode, start_secs, sheet.unwrap_or(meta), cover);
    }
    let mut kind = kind;
    // The server can't be asked: a copy from before plays (see `copy_there_is`).
    let from_copy = |(e, refused): (anyhow::Error, bool), sheet: Option<TrackMeta>| {
        let Some(path) = copy_there_is(&n, uri, &e, refused) else { return Err(e) };
        let (meta, cover) = copy_extras(&n, uri);
        open_copy(&n, &path, range, mode, start_secs, sheet.unwrap_or(meta), cover)
    };
    let (source, meta, cover, reopen): (Box<dyn MediaSource>, TrackMeta, Option<CoverFallback>, Reopen) = if hifi_shares::is_smb_uri(uri) {
        let (src, acc, u) = match open_smb(&n, uri) {
            Ok(opened) => opened,
            Err(e) => return from_copy(e, sheet),
        };
        let (shares, dir) = (n.shares.clone(), u.path.rsplit_once('/').map_or(String::new(), |(d, _)| d.to_string()));
        let reopen: Reopen = {
            let (shares, acc, u) = (shares.clone(), acc.clone(), u.clone());
            Arc::new(move || shares.open(&acc, &u.share, &u.path).ok().map(|s| Box::new(s) as Box<dyn MediaSource>))
        };
        let cover: CoverFallback = Box::new(move || smb_folder_cover(&shares, &acc, &u.share, &dir));
        (Box::new(src), sheet.unwrap_or_default(), Some(cover), reopen)
    } else {
        let src = match open_http(uri) {
            Ok(src) => src,
            Err(e) => return from_copy(e, sheet),
        };
        let item = n.metas.lock().unwrap().by_url.get(uri).cloned();
        if kind.is_none() {
            // An address that doesn't say what it is (a media server's, after a restart): the
            // answer does. A kind that needs the whole file goes the way it would have.
            told(&n, uri, src.mime());
            kind = src.mime().and_then(kind_of_mime);
            if kind.as_deref().is_some_and(|e| NEEDS_FILE.contains(&e)) {
                drop(src);
                let path = local_copy(&n, uri)?;
                let (meta, cover) = copy_extras(&n, uri);
                return open_copy(&n, &path, range, mode, start_secs, meta, cover);
            }
        }
        let url = uri.to_string();
        let reopen: Reopen = Arc::new(move || HttpSource::open(&url).ok().map(|s| Box::new(s) as Box<dyn MediaSource>));
        let meta = item.as_ref().map(meta_of).unwrap_or_default();
        let art = item.and_then(|i| i.art);
        let cover: Option<CoverFallback> = art.map(|a| Box::new(move || http_picture(&a)) as CoverFallback);
        if src.is_seekable() {
            (Box::new(src), meta, cover, reopen)
        } else {
            // A server that can't seek (or won't say how long the file is): played from a copy,
            // so only a window of it is held decoded and it's read as a local file is (a CD
            // rip's DTS, an edit list).
            drop(src);
            let path = local_copy(&n, uri)?;
            return open_copy(&n, &path, range, mode, start_secs, meta, cover);
        }
    };
    hifi_engine::open_seekable_range_at(source, kind.as_deref(), range, start_secs, meta, cover, Some(reopen))
}

/// The tags and the cover of a track played from a copy: a media server's tags, and the
/// picture next to it on its share or the one its server names.
fn copy_extras(n: &Network, uri: &str) -> (TrackMeta, Option<CoverFallback>) {
    if hifi_shares::is_smb_uri(uri) {
        let Ok(u) = SmbUri::parse(uri) else { return Default::default() };
        let Ok(acc) = n.account(&u.host) else { return Default::default() };
        let (shares, dir) = (n.shares.clone(), u.path.rsplit_once('/').map_or(String::new(), |(d, _)| d.to_string()));
        (TrackMeta::default(), Some(Box::new(move || smb_folder_cover(&shares, &acc, &u.share, &dir))))
    } else {
        let item = n.metas.lock().unwrap().by_url.get(uri).cloned();
        let meta = item.as_ref().map(meta_of).unwrap_or_default();
        let cover = item.and_then(|i| i.art).map(|a| Box::new(move || http_picture(&a)) as CoverFallback);
        (meta, cover)
    }
}

/// Play the cached copy of a network file. The copy is away from its folder, so a file with no
/// picture inside takes `cover`'s, as one played from where it is would take its folder's.
/// Found once per copy: a seek far off reopens it, and that stays on this computer.
fn open_copy(
    n: &Network,
    path: &Path,
    range: Option<hifi_engine::cue::Range>,
    mode: DsdMode,
    start_secs: f64,
    mut meta: TrackMeta,
    cover: Option<CoverFallback>,
) -> anyhow::Result<Arc<Track>> {
    if meta.cover.is_none() {
        let known = n.copy_covers.lock().unwrap().iter().find(|(p, _)| p == path).map(|(_, c)| c.clone());
        meta.cover = known.unwrap_or_else(|| {
            let found = if hifi_engine::library::read_cover(path).is_some() { None } else { cover.and_then(|f| f()) };
            let mut seen = n.copy_covers.lock().unwrap();
            seen.retain(|(p, _)| p != path);
            seen.push_back((path.to_path_buf(), found.clone()));
            while seen.len() > 4 {
                seen.pop_front();
            }
            found
        });
    }
    hifi_engine::open_file_with(path, range, mode, start_secs, meta)
}

fn host_of(url: &str) -> String {
    url.split("://").nth(1).and_then(|r| r.split('/').next()).unwrap_or(url).to_string()
}

fn meta_of(i: &dlna::Item) -> TrackMeta {
    TrackMeta {
        title: Some(i.title.clone()).filter(|t| !t.is_empty()),
        artist: i.artist.clone(),
        album: i.album.clone(),
        album_artist: i.album_artist.clone(),
        genre: i.genre.clone(),
        year: i.year.map(|y| y.to_string()),
        track_number: i.track_number.map(u64::from),
        disc_number: i.disc_number.map(u64::from),
        ..Default::default()
    }
}

fn picture_mime(name: &str, bytes: &[u8]) -> String {
    if bytes.starts_with(b"\x89PNG") || name.to_ascii_lowercase().ends_with(".png") { "image/png" } else { "image/jpeg" }.to_string()
}

fn smb_folder_cover(shares: &Arc<Shares>, acc: &Account, share: &str, dir: &str) -> Option<(String, Vec<u8>)> {
    let list = shares.list(acc, share, dir).ok()?;
    let name = list.iter().filter(|e| !e.folder && e.size <= ART_LIMIT).find(|e| is_cover_name(&e.name))?.name.clone();
    let path = if dir.is_empty() { name.clone() } else { format!("{dir}/{name}") };
    let bytes = shares.read_all(acc, share, &path, ART_LIMIT).ok()?;
    Some((picture_mime(&name, &bytes), bytes))
}

fn http_picture(url: &str) -> Option<(String, Vec<u8>)> {
    picture_of(HttpSource::open(url).ok()?, url).ok().flatten()
}

/// The picture `src` serves (None: none to show, too big or empty; an error: it didn't all
/// arrive).
fn picture_of(mut src: HttpSource, url: &str) -> std::io::Result<Option<(String, Vec<u8>)>> {
    if src.byte_len().is_some_and(|l| l > ART_LIMIT) {
        return Ok(None);
    }
    let mut bytes = Vec::new();
    (&mut src).take(ART_LIMIT + 1).read_to_end(&mut bytes)?;
    // A server that hung up early (and can't be asked for the rest): half a picture isn't one,
    // and nothing at all where it said there would be something isn't "no picture".
    if src.byte_len().is_some_and(|l| l != bytes.len() as u64) {
        return Err(std::io::ErrorKind::UnexpectedEof.into());
    }
    if bytes.is_empty() || bytes.len() as u64 > ART_LIMIT {
        return Ok(None);
    }
    let mime = src.mime().filter(|m| m.starts_with("image/")).map(str::to_string).unwrap_or_else(|| picture_mime(url, &bytes));
    Ok(Some((mime, bytes)))
}

fn fetch_picture(n: &Network, url: &str) -> Res<Option<(String, Vec<u8>)>> {
    if hifi_shares::is_smb_uri(url) {
        let Ok(u) = SmbUri::parse(url) else { return Ok(None) };
        match n.shares.read_all(&n.account(&u.host)?, &u.share, &u.path, ART_LIMIT) {
            Ok(bytes) => Ok(Some((picture_mime(&u.path, &bytes), bytes))),
            Err(e) if hifi_shares::refusal(&e) == Some(Refusal::NotFound) => Ok(None),
            Err(e) => Err(smb_error(&u.host, &e)),
        }
    } else {
        let unreachable = |detail: String| UserError::NetworkUnreachable { server: host_of(url), detail };
        let src = match HttpSource::open(url) {
            Ok(src) => src,
            // Gone from the server: none to show, not one to ask for again.
            Err(e) if matches!(hifi_engine::net::source::http_status(&e), Some(404 | 410)) => return Ok(None),
            Err(e) => return Err(unreachable(format!("{e:#}"))),
        };
        picture_of(src, url).map_err(|e| unreachable(e.to_string()))
    }
}

// ---------------------------------------------------------------------------------------------
// The cache of whole copies
// ---------------------------------------------------------------------------------------------

/// FNV-1a: a stable short name (not a secret).
fn fnv(s: &str) -> u64 {
    let mut h: u64 = 0xcbf2_9ce4_8422_2325;
    for b in s.bytes() {
        h = (h ^ b as u64).wrapping_mul(0x100_0000_01b3);
    }
    h
}

/// The server of a network address, as copies are named by it: as the address names it (an
/// `smb://` one's decoded, as its computer is saved), in lower case.
fn uri_host(uri: &str) -> String {
    match SmbUri::parse(uri) {
        Ok(u) if hifi_shares::is_smb_uri(uri) => u.host,
        _ => host_of(uri),
    }
    .to_ascii_lowercase()
}

/// The start of the names of `uri`'s copies: its server, then the address.
fn copy_prefix(uri: &str) -> String {
    format!("{:08x}-{:016x}-", fnv(&uri_host(uri)) as u32, fnv(uri))
}

/// The copy of `uri` for the file as `stamp` says it is (its length and when it changed): a
/// file changed on the server is another copy.
fn cache_path(n: &Network, uri: &str, stamp: &str) -> Option<PathBuf> {
    let ext = kind_of(n, uri).unwrap_or_else(|| "bin".into());
    Some(n.cache.as_ref()?.join(format!("{}{:016x}.{ext}", copy_prefix(uri), fnv(stamp))))
}

/// The latest copy of `uri` in the cache, of whatever version of the file.
fn find_copy(n: &Network, uri: &str) -> Option<PathBuf> {
    let prefix = copy_prefix(uri);
    std::fs::read_dir(n.cache.as_ref()?)
        .ok()?
        .flatten()
        .filter(|e| {
            let name = e.file_name().to_string_lossy().into_owned();
            name.starts_with(&prefix) && !name.ends_with(".part")
        })
        .filter_map(|e| Some((e.metadata().ok()?.modified().ok()?, e.path())))
        .max_by_key(|(t, _)| *t)
        .map(|(_, p)| p)
}

/// Used now: the last to be cleared away.
fn touch(path: &Path) {
    let _ = std::fs::File::options().append(true).open(path).and_then(|f| f.set_modified(std::time::SystemTime::now()));
}

/// The whole file in the cache, fetched now if it isn't there or has changed on the server.
fn local_copy(n: &Network, uri: &str) -> anyhow::Result<PathBuf> {
    let _one = n.copying.lock().unwrap();
    // Found to be the file as it is earlier this run: no need to ask the server again.
    if let Some(p) = n.checked.lock().unwrap().get(uri).filter(|p| p.is_file()).cloned() {
        touch(&p);
        return Ok(p);
    }
    // The same file failing again right after (a start goes through here more than once):
    // its reason, not another download of it.
    if let Some((u, at, why)) = &*n.failed_copy.lock().unwrap()
        && u == uri
        && at.elapsed() < Duration::from_secs(20)
    {
        return Err(anyhow::Error::new(why.clone()));
    }
    let copied = copy_into(n, uri);
    *n.failed_copy.lock().unwrap() = copied.as_ref().err().map(|e| (uri.to_string(), std::time::Instant::now(), UserError::of(e)));
    copied
}

/// Why a file couldn't be opened, and whether the server refused us (a file no longer ours to
/// read, or gone).
type NotOpened = (anyhow::Error, bool);

fn open_smb(n: &Network, uri: &str) -> Result<(hifi_shares::SmbSource, Account, SmbUri), NotOpened> {
    let u = SmbUri::parse(uri).map_err(|e| (e, false))?;
    let acc = n.account(&u.host).map_err(|e| (anyhow::Error::new(e), false))?;
    let s = n.shares.open(&acc, &u.share, &u.path).map_err(|e| (anyhow::Error::new(smb_error(&u.host, &e)), hifi_shares::refusal(&e).is_some()))?;
    Ok((s, acc, u))
}

fn open_http(uri: &str) -> Result<HttpSource, NotOpened> {
    HttpSource::open(uri).map_err(|e| {
        let refused = hifi_engine::net::source::http_status(&e).is_some_and(|s| matches!(s, 401 | 403 | 404 | 410));
        (anyhow::Error::new(UserError::NetworkUnreachable { server: host_of(uri), detail: format!("{e:#}") }), refused)
    })
}

/// The copy to play when the server can't be asked now (gone, its password locked away): still
/// the file as it was. Not one it refused us, or no longer has.
fn copy_there_is(n: &Network, uri: &str, why: &anyhow::Error, refused: bool) -> Option<PathBuf> {
    let path = find_copy(n, uri).filter(|_| !refused)?;
    log::info!("network: {why:#}; playing the copy there is");
    touch(&path);
    Some(path)
}

fn copy_into(n: &Network, uri: &str) -> anyhow::Result<PathBuf> {
    let era = n.copies_era.load(std::sync::atomic::Ordering::SeqCst);
    // The sign-in changed (or the computer was forgotten) since this began: not ours to keep.
    let moved_on = || n.copies_era.load(std::sync::atomic::Ordering::SeqCst) != era;
    // The file, its length if said, what it is now (its length and when it last changed).
    type Opened = (Box<dyn Read>, Option<u64>, String);
    let opened: Result<Opened, NotOpened> = if hifi_shares::is_smb_uri(uri) {
        open_smb(n, uri).map(|(s, ..)| {
            let (len, stamp) = (s.len(), format!("{}|{}", s.len(), s.modified()));
            (Box::new(s) as Box<dyn Read>, Some(len), stamp)
        })
    } else {
        open_http(uri).map(|s| {
            told(n, uri, s.mime());
            let stamp = format!("{:?}|{}", s.byte_len(), s.modified().unwrap_or(""));
            let len = s.byte_len();
            (Box::new(s) as Box<dyn Read>, len, stamp)
        })
    };
    let (mut src, size, stamp) = match opened {
        Ok(o) => o,
        Err((e, refused)) => return copy_there_is(n, uri, &e, refused).ok_or(e),
    };
    let path = cache_path(n, uri, &stamp).ok_or_else(|| anyhow::anyhow!("no cache folder"))?;
    if path.is_file() && !moved_on() {
        touch(&path);
        n.checked.lock().unwrap().insert(uri.to_string(), path.clone());
        return Ok(path);
    }
    let dir = path.parent().expect("in the cache folder");
    std::fs::create_dir_all(dir)?;
    if size.is_some_and(|l| l > FILE_LIMIT) {
        anyhow::bail!("the file is too large to play from the network");
    }
    // Copies of the file as it was before: not to be played again.
    let prefix = copy_prefix(uri);
    for e in std::fs::read_dir(dir).into_iter().flatten().flatten() {
        if e.file_name().to_string_lossy().starts_with(&prefix) {
            let _ = std::fs::remove_file(e.path());
        }
    }
    n.copy_covers.lock().unwrap().retain(|(p, _)| !p.file_name().is_some_and(|f| f.to_string_lossy().starts_with(&prefix)));
    // Room for it first, then no more than that: a server can't fill the disk.
    trim_cache(dir, CACHE_LIMIT.saturating_sub(size.unwrap_or(FILE_LIMIT)), &path);
    let part = path.with_extension("part");
    let result = (|| {
        let mut out = std::fs::File::create(&part)?;
        let copied = std::io::copy(&mut (&mut src).take(FILE_LIMIT + 1), &mut out)?;
        if copied > FILE_LIMIT {
            return Err(std::io::Error::other("the file is too large to play from the network"));
        }
        // A server that hangs up early ends the read as if the file did: not a copy to keep.
        if size.is_some_and(|l| copied != l) {
            return Err(std::io::Error::new(std::io::ErrorKind::UnexpectedEof, format!("the copy ended after {copied} of {} bytes", size.unwrap_or(0))));
        }
        out.flush()?;
        out.sync_all()?;
        if moved_on() {
            return Err(std::io::Error::other("the sign-in changed while the file was being copied"));
        }
        std::fs::rename(&part, &path)
    })();
    if let Err(e) = result {
        let _ = std::fs::remove_file(&part);
        return Err(e.into());
    }
    trim_cache(dir, CACHE_LIMIT, &path);
    if moved_on() {
        let _ = std::fs::remove_file(&path);
        anyhow::bail!("the sign-in changed while the file was being copied");
    }
    n.checked.lock().unwrap().insert(uri.to_string(), path.clone());
    Ok(path)
}

/// Remove the oldest copies until the folder holds at most `limit` bytes (`keep` stays).
fn trim_cache(dir: &Path, limit: u64, keep: &Path) {
    let Ok(rd) = std::fs::read_dir(dir) else { return };
    let mut files: Vec<(std::time::SystemTime, u64, PathBuf)> = rd
        .flatten()
        .filter_map(|e| {
            let m = e.metadata().ok()?;
            m.is_file().then(|| (m.modified().unwrap_or(std::time::UNIX_EPOCH), m.len(), e.path()))
        })
        .collect();
    let mut total: u64 = files.iter().map(|f| f.1).sum();
    files.sort_by_key(|f| f.0);
    for (_, len, p) in files {
        if total <= limit {
            break;
        }
        if p != keep && std::fs::remove_file(&p).is_ok() {
            total -= len;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use hifi_engine::secrets::{MemoryStore, SERVICE, SecretError, SecretStore};

    fn network(file: Option<PathBuf>, saved: Saved, secrets: Secrets) -> Network {
        Network {
            file,
            cache: None,
            saved: Mutex::new(saved),
            secrets: Arc::new(secrets),
            editing: Mutex::new(()),
            shares: Arc::default(),
            found_smb: Mutex::default(),
            told_smb: Mutex::default(),
            metas: Mutex::default(),
            art: Mutex::default(),
            copying: Mutex::new(()),
            failed_copy: Mutex::new(None),
            copy_covers: Mutex::default(),
            checked: Mutex::default(),
            copies_era: Default::default(),
            told_kind: Mutex::default(),
            cue_metas: Mutex::default(),
        }
    }

    fn smb(host: &str, user: &str, password: &str) -> SmbServer {
        SmbServer { host: host.into(), name: host.into(), user: user.into(), password: password.into(), share: None }
    }

    fn temp_dir(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("bitspring-net-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    /// `network.json` as it was before passwords went to the system's store.
    const OLD_FILE: &str = r#"{"smb":[{"host":"NAS.local","name":"NAS","user":"me","password":"hunter2","share":"music"},{"host":"guest-box","name":"Box","user":"","password":""}],"dlna":[]}"#;

    /// A store that is there but won't do what it's asked.
    struct Refusing(MemoryStore, SecretError);

    impl SecretStore for Refusing {
        fn get(&self, service: &str, account: &str) -> Result<Option<String>, SecretError> {
            self.0.get(service, account)
        }
        fn set(&self, _: &str, _: &str, _: &str) -> Result<(), SecretError> {
            Err(self.1.clone())
        }
        fn delete(&self, _: &str, _: &str) -> Result<(), SecretError> {
            Err(self.1.clone())
        }
    }

    #[test]
    fn old_passwords_move_to_the_store_and_out_of_the_file() {
        let dir = temp_dir("migrate");
        let file = dir.join("network.json");
        std::fs::write(&file, OLD_FILE).unwrap();
        let store = MemoryStore::default();
        let n = network(Some(file.clone()), hifi_engine::store::load_json(&file).unwrap(), Secrets::new(store.clone(), ""));
        n.migrate();

        assert_eq!(store.get(SERVICE, "smb:nas.local").unwrap().as_deref(), Some("hunter2"));
        assert_eq!(store.get(SERVICE, "smb:guest-box").unwrap(), None, "a guest has no password to keep");
        let written = std::fs::read_to_string(&file).unwrap();
        assert!(!written.contains("hunter2") && !written.contains("password"), "{written}");
        assert!(written.contains("\"user\":\"me\"") && written.contains("\"share\":\"music\""), "the rest stays: {written}");

        // The next start reads the file without it, and the password from the store.
        let next = network(Some(file.clone()), hifi_engine::store::load_json(&file).unwrap(), Secrets::new(store.clone(), ""));
        next.migrate();
        let acc = next.account("nas.local").unwrap();
        assert_eq!((acc.user.as_str(), acc.password.as_str()), ("me", "hunter2"));
        assert_eq!(next.account("guest-box").unwrap().password, "");
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn with_no_store_the_old_password_stays_where_it_was() {
        let dir = temp_dir("migrate-nowhere");
        let file = dir.join("network.json");
        std::fs::write(&file, OLD_FILE).unwrap();
        let locked = Refusing(MemoryStore::default(), SecretError::Unavailable("locked".into()));
        let n = network(Some(file.clone()), hifi_engine::store::load_json(&file).unwrap(), Secrets::new(locked, ""));
        n.migrate();
        assert!(std::fs::read_to_string(&file).unwrap().contains("hunter2"), "its only copy");
        assert_eq!(n.account("NAS.local").unwrap().password, "hunter2", "known for this run");
        // A later change writes the file: the password that was in it stays.
        n.change(|s| s.dlna.clear()).unwrap();
        assert!(std::fs::read_to_string(&file).unwrap().contains("hunter2"));
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn an_old_password_moves_once_the_store_takes_it() {
        let dir = temp_dir("migrate-later");
        let file = dir.join("network.json");
        std::fs::write(&file, OLD_FILE).unwrap();
        let store = MemoryStore::default();
        let mut saved: Saved = hifi_engine::store::load_json(&file).unwrap();
        // Started while the store was locked: the password is still in the file and in memory.
        saved.smb[0].password = "hunter2".into();
        let n = network(Some(file.clone()), saved, Secrets::new(store.clone(), ""));
        n.change(|s| s.dlna.clear()).unwrap();
        assert_eq!(store.get(SERVICE, "smb:nas.local").unwrap().as_deref(), Some("hunter2"));
        assert!(!std::fs::read_to_string(&file).unwrap().contains("hunter2"));
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_locked_store_stops_before_the_server_is_asked() {
        struct Locked;
        impl SecretStore for Locked {
            fn get(&self, _: &str, _: &str) -> Result<Option<String>, SecretError> {
                Err(SecretError::Unavailable("locked".into()))
            }
            fn set(&self, _: &str, _: &str, _: &str) -> Result<(), SecretError> {
                Err(SecretError::Unavailable("locked".into()))
            }
            fn delete(&self, _: &str, _: &str) -> Result<(), SecretError> {
                Err(SecretError::Unavailable("locked".into()))
            }
        }
        let n = network(None, Saved { smb: vec![smb("nas", "me", "")], dlna: vec![] }, Secrets::new(Locked, ""));
        assert!(n.account("nas").is_err(), "not a guest's empty password");
        assert_eq!(n.account("elsewhere").unwrap().user, "", "a server not saved is a guest");
    }

    #[test]
    fn forgetting_a_computer_forgets_its_password() {
        let dir = temp_dir("forget");
        let file = dir.join("network.json");
        let store = MemoryStore::default();
        store.set(SERVICE, "smb:nas.local", "hunter2").unwrap();
        store.set(SERVICE, "smb:other", "kept").unwrap();
        let n = network(Some(file.clone()), Saved { smb: vec![smb("NAS.local", "me", ""), smb("other", "you", "")], dlna: vec![] }, Secrets::new(store.clone(), ""));
        assert_eq!(n.account("nas.local").unwrap().password, "hunter2");

        n.forget("smb://nas.local").unwrap();
        assert_eq!(store.get(SERVICE, "smb:nas.local").unwrap(), None);
        assert_eq!(store.get(SERVICE, "smb:other").unwrap().as_deref(), Some("kept"));
        assert_eq!(n.account("nas.local").unwrap().password, "", "a guest now");
        let saved: Saved = hifi_engine::store::load_json(&file).unwrap();
        assert_eq!(saved.smb.iter().map(|s| s.host.as_str()).collect::<Vec<_>>(), ["other"]);
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_password_the_store_wont_let_go_of_keeps_its_server() {
        let store = MemoryStore::default();
        store.set(SERVICE, "smb:nas", "hunter2").unwrap();
        let n = network(None, Saved { smb: vec![smb("nas", "me", "")], dlna: vec![] }, Secrets::new(Refusing(store, SecretError::Failed("locked".into())), ""));
        assert!(matches!(n.forget("smb://nas"), Err(UserError::WriteFailed { .. })));
        assert_eq!(n.saved.lock().unwrap().smb.len(), 1, "not shown as forgotten while its password is still kept");
        assert_eq!(n.account("nas").unwrap().password, "hunter2");
    }

    #[test]
    fn a_server_that_cant_be_forgotten_keeps_its_password() {
        let store = MemoryStore::default();
        store.set(SERVICE, "smb:nas", "hunter2").unwrap();
        // A file where a folder should be: the write fails on every system.
        let dir = temp_dir("unwritable");
        std::fs::write(dir.join("file"), b"").unwrap();
        let n = network(Some(dir.join("file").join("network.json")), Saved { smb: vec![smb("nas", "me", "")], dlna: vec![] }, Secrets::new(store.clone(), ""));
        assert!(matches!(n.forget("smb://nas"), Err(UserError::WriteFailed { .. })));
        assert_eq!(n.saved.lock().unwrap().smb.len(), 1);
        assert_eq!(store.get(SERVICE, "smb:nas").unwrap().as_deref(), Some("hunter2"), "put back");
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_password_never_goes_into_the_file() {
        let dir = temp_dir("never");
        let file = dir.join("network.json");
        let n = network(Some(file.clone()), Saved::default(), Secrets::in_memory());
        // A password in a record goes to the store before the file is written.
        n.change(|s| s.smb.push(smb("nas", "me", "hunter2"))).unwrap();
        assert!(!std::fs::read_to_string(&file).unwrap().contains("hunter2"));
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn formats_read_like_the_library() {
        let mut t = dlna::Item { mime: Some("audio/x-flac".into()), bits: Some(24), sample_rate: Some(96000), url: "http://x/1".into(), ..Default::default() };
        assert_eq!(format_of(&t).as_deref(), Some("FLAC 24/96"));
        t.sample_rate = Some(44100);
        t.bits = Some(16);
        assert_eq!(format_of(&t).as_deref(), Some("FLAC 16/44.1"));
        t.mime = Some("audio/x-dsf".into());
        t.sample_rate = Some(2_822_400);
        assert_eq!(format_of(&t).as_deref(), Some("DSF"));
        t = dlna::Item { url: "http://x/a.wv".into(), ..Default::default() };
        assert_eq!(format_of(&t).as_deref(), Some("WV"));
    }

    #[test]
    fn extensions_ignore_queries_and_folders() {
        assert_eq!(extension("http://10.0.0.2:9000/disk/music/O12.flac?x=1").as_deref(), Some("flac"));
        assert_eq!(extension("http://10.0.0.2:9000/a.b/stream").as_deref(), None);
        assert_eq!(extension("smb://nas/m/A/01 Intro.DSF").as_deref(), Some("dsf"));
        // A name on a share is a name, not a URL; its address has the '#' encoded.
        assert_eq!(name_extension("Song #1.flac").as_deref(), Some("flac"));
        assert_eq!(extension(&uri_in("nas", "m", "A", "Song #1?.flac")).as_deref(), Some("flac"));
    }

    #[test]
    fn a_playlist_plays_only_from_servers_the_listener_has() {
        let n = network(
            None,
            Saved {
                smb: vec![smb("NAS.local", "", "")],
                dlna: vec![DlnaServer { uid: "dlna:x".into(), name: "M".into(), location: "http://10.0.0.2:8200/rootDesc.xml".into() }],
            },
            Secrets::in_memory(),
        );
        n.found_smb.lock().unwrap().push(("10.0.0.9".into(), "Mac".into()));
        assert!(n.knows("smb://nas.local/m/a.flac"));
        assert!(n.knows("smb://10.0.0.9/m/a.flac"));
        assert!(!n.knows("smb://10.0.0.7/m/a.flac"));
        // Found by the app (Bonjour on iPhone): known as well, and listed once.
        n.told_smb.lock().unwrap().push(("10.0.0.7".into(), "iMac".into()));
        assert!(n.knows("smb://10.0.0.7/m/a.flac"));
        n.told_smb.lock().unwrap().push(("10.0.0.9".into(), "Mac again".into()));
        assert_eq!(n.servers().iter().filter(|s| s.id == smb_id("10.0.0.9")).count(), 1);
        assert!(n.knows("http://10.0.0.2:9000/MediaItems/1.flac"));
        assert!(!n.knows("http://10.0.0.3:8200/MediaItems/1.flac"));
        assert!(!n.knows("http://evil.example/1.flac"));
        // From an imported playlist: the media server's own port only, not the machine's others.
        assert!(n.serves("http://10.0.0.2:8200/MediaItems/1.flac"));
        assert!(!n.serves("http://10.0.0.2:9000/MediaItems/1.flac"));
        assert!(!n.serves("http://10.0.0.2/admin"));
        n.metas.lock().unwrap().put(dlna::Item { url: "http://10.0.0.2:10243/WMPNSSv4/1/x.flac".into(), ..Default::default() });
        assert!(n.serves("http://10.0.0.2:10243/WMPNSSv4/1/y.flac"), "a port its tracks were browsed at");
        assert!(n.serves("smb://nas.local/m/a.flac") && !n.serves("smb://10.0.0.8/m/a.flac"));
    }

    #[test]
    fn a_change_that_cant_be_written_isnt_taken() {
        let n = network(Some(PathBuf::from("/dev/null/network.json")), Saved { smb: vec![smb("nas", "me", "")], dlna: vec![] }, Secrets::in_memory());
        assert!(matches!(n.change(|s| s.smb.clear()), Err(UserError::WriteFailed { .. })));
        assert_eq!(n.saved.lock().unwrap().smb.len(), 1, "still there, as it still is on disk");
    }

    #[test]
    fn cover_pictures_are_recognised_by_name() {
        for yes in ["cover.jpg", "Folder.JPG", "front.png", "AlbumArtSmall.jpg", "cover (1).jpeg", "folder_hq.jpg"] {
            assert!(is_cover_name(yes), "{yes}");
        }
        for no in ["cover.txt", "back.jpg", "booklet.pdf", "covers.jpg", "01 cover me.flac"] {
            assert!(!is_cover_name(no), "{no}");
        }
    }

    #[test]
    fn the_cache_keeps_the_newest_and_the_one_in_use() {
        let dir = std::env::temp_dir().join(format!("bitspring-net-cache-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let t0 = std::time::SystemTime::now() - Duration::from_secs(1000);
        for (i, name) in ["a", "b", "c", "d"].iter().enumerate() {
            let p = dir.join(name);
            std::fs::write(&p, vec![0u8; 100]).unwrap();
            std::fs::File::options().append(true).open(&p).unwrap().set_modified(t0 + Duration::from_secs(i as u64 * 10)).unwrap();
        }
        // "a" is the oldest but in use.
        trim_cache(&dir, 250, &dir.join("a"));
        let mut left: Vec<String> = std::fs::read_dir(&dir).unwrap().flatten().map(|e| e.file_name().to_string_lossy().into_owned()).collect();
        left.sort();
        assert_eq!(left, ["a", "d"]);
        let _ = std::fs::remove_dir_all(&dir);
    }
    /// A server answering each connection with the next of `bodies` (a 404 once they run out),
    /// saying the type and the time each was changed.
    fn serve_files(bodies: Vec<(&'static str, &'static str, Vec<u8>)>) -> String {
        use std::net::TcpListener;
        let l = TcpListener::bind("127.0.0.1:0").unwrap();
        let port = l.local_addr().unwrap().port();
        std::thread::spawn(move || {
            let mut bodies = bodies.into_iter();
            for c in l.incoming() {
                let Ok(mut c) = c else { return };
                let mut r = std::io::BufReader::new(c.try_clone().unwrap());
                let mut line = String::new();
                while std::io::BufRead::read_line(&mut r, &mut line).unwrap_or(0) > 2 {
                    line.clear();
                }
                match bodies.next() {
                    Some((mime, modified, body)) => {
                        let head = format!("HTTP/1.1 200 OK\r\nContent-Type: {mime}\r\nLast-Modified: {modified}\r\nContent-Length: {}\r\n\r\n", body.len());
                        let _ = c.write_all(head.as_bytes());
                        let _ = c.write_all(&body);
                    }
                    None => {
                        let _ = c.write_all(b"HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n\r\n");
                    }
                }
            }
        });
        format!("http://127.0.0.1:{port}/MediaItems/42")
    }

    #[test]
    fn a_file_changed_on_the_server_is_copied_again() {
        let dir = temp_dir("copies");
        let mut n = network(None, Saved::default(), Secrets::new(MemoryStore::default(), ""));
        n.cache = Some(dir.clone());
        let monday = "Mon, 07 Dec 2026 10:00:00 GMT";
        let url = serve_files(vec![
            ("audio/x-dsf", monday, b"first".to_vec()),
            ("audio/x-dsf", monday, b"first".to_vec()),
            ("audio/x-dsf", "Tue, 08 Dec 2026 10:00:00 GMT", b"retagged".to_vec()),
        ]);
        let first = local_copy(&n, &url).unwrap();
        // No extension in the address: the server's answer said what it is.
        assert_eq!(first.extension().unwrap(), "dsf");
        assert_eq!(std::fs::read(&first).unwrap(), b"first");
        // Checked this run: used again without asking.
        assert_eq!(local_copy(&n, &url).unwrap(), first);
        // Next run: asked, the same file, the same copy.
        n.checked.lock().unwrap().clear();
        assert_eq!(local_copy(&n, &url).unwrap(), first);
        // Changed on the server: a new copy, and the old one gone.
        n.checked.lock().unwrap().clear();
        let second = local_copy(&n, &url).unwrap();
        assert_ne!(second, first);
        assert!(!first.exists());
        assert_eq!(std::fs::read(&second).unwrap(), b"retagged");
        // A server that no longer has it: not played from the copy.
        n.checked.lock().unwrap().clear();
        *n.failed_copy.lock().unwrap() = None;
        assert!(local_copy(&n, &url).is_err());
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_folder_on_a_share_lists_an_image_as_its_sheets_tracks() {
        let entry = |name: &str, folder: bool| hifi_shares::DirEntry { name: name.into(), folder, size: 1000 };
        let list = vec![
            entry("Scans", true),
            entry("Album.flac", false),
            entry("Album.cue", false),
            entry("Bonus #1.flac", false),
            entry("._Album.flac", false),
            entry("Album.log", false),
        ];
        let sheet = "PERFORMER \"Би-2\"\nTITLE \"Мяу Кисс Ми\"\nREM DATE 2001\nFILE \"Album.wav\" WAVE\n TRACK 01 AUDIO\n  TITLE \"Мяу Кисс Ми\"\n  INDEX 01 00:00:00\n TRACK 02 AUDIO\n  INDEX 01 03:50:16\n";
        let sheets = [("Album.cue".to_string(), sheet.as_bytes().to_vec())];
        let (out, metas) = smb_entries("nas", "music", "Би-2/2001", list, &sheets, &|_| None, Some("smb://nas/music/cover.jpg".into()));
        let image = uri_in("nas", "music", "Би-2/2001", "Album.flac");
        let ids: Vec<&str> = out.iter().map(|e| e.id.as_str()).collect();
        let (one, two) = (format!("{image}#cue:0-17266"), format!("{image}#cue:17266-"));
        assert_eq!(ids, ["music/Би-2/2001/Scans", one.as_str(), two.as_str(), uri_in("nas", "music", "Би-2/2001", "Bonus #1.flac").as_str()]);
        let t = &out[1];
        assert_eq!((t.title.as_str(), t.artist.as_deref(), t.album.as_deref(), t.year, t.track_number), ("Мяу Кисс Ми", Some("Би-2"), Some("Мяу Кисс Ми"), Some(2001), Some(1)));
        assert_eq!(t.duration, Some(17266.0 / 75.0));
        assert_eq!((t.format.as_deref(), t.art.as_deref()), (Some("FLAC"), Some("smb://nas/music/cover.jpg")));
        // Untitled: as the library names one. The last runs to an end not known here.
        assert_eq!((out[2].title.as_str(), out[2].duration), ("Album 02", None));
        assert_eq!(metas.iter().map(|(id, _)| id.as_str()).collect::<Vec<_>>(), [one.as_str(), two.as_str()]);
        // The address says which file it reads, and the part of it.
        assert_eq!(hifi_engine::cue::split(&two), (image.as_str(), Some(hifi_engine::cue::Range { start: 17266, end: None })));
        assert_eq!(file_of(&uri_in("nas", "music", "", "Song #cue:1-2.flac")), uri_in("nas", "music", "", "Song #cue:1-2.flac"));
        assert_eq!(extension(&one).as_deref(), Some("flac"));
        // A media server's address is its own.
        assert_eq!(split_track("http://10.0.0.2:9000/a.flac#cue:0-1"), ("http://10.0.0.2:9000/a.flac#cue:0-1", None));
        // No sheet: the file is one track, as before.
        let (out, metas) = smb_entries("nas", "music", "", vec![entry("Album.flac", false)], &[], &|_| None, None);
        assert_eq!((out.len(), out[0].title.as_str(), metas.len()), (1, "Album", 0));
    }

    #[test]
    fn an_imported_address_keeps_no_password() {
        assert_eq!(imported_uri("smb://me:secret@nas.local/music/a%20b.flac").as_deref(), Some("smb://nas.local/music/a%20b.flac"));
        assert_eq!(imported_uri(" smb://nas.local/music/a b.flac ").as_deref(), Some("smb://nas.local/music/a%20b.flac"));
        assert_eq!(imported_uri("smb://nas.local/../etc"), None);
        assert_eq!(imported_uri("http://10.0.0.2:8200/MediaItems/1.flac").as_deref(), Some("http://10.0.0.2:8200/MediaItems/1.flac"));
        assert_eq!(imported_uri("http://me:secret@10.0.0.2:8200/MediaItems/1.flac"), None);
        assert_eq!(imported_uri("/Music/a.flac"), None);
        // A CUE track keeps its part of the image.
        assert_eq!(imported_uri("smb://me@nas.local/music/A%20b.flac#cue:0-17266").as_deref(), Some("smb://nas.local/music/A%20b.flac#cue:0-17266"));
    }

    #[test]
    fn copies_are_named_by_the_computer_as_it_is_saved() {
        // A host the address has to encode: the same name for the copy and for forgetting it.
        let host = "fe80::1%en0";
        let uri = SmbUri { host: host.into(), share: "m".into(), path: "a.dsf".into() }.to_uri();
        assert_eq!(uri_host(&uri), host);
        assert!(copy_prefix(&uri).starts_with(&format!("{:08x}-", fnv(host) as u32)));
        assert_eq!(uri_host("http://10.0.0.2:8200/x"), "10.0.0.2:8200");
    }

    #[test]
    fn a_copy_made_as_who_we_were_before_isnt_kept() {
        let dir = temp_dir("era");
        let mut n = network(None, Saved::default(), Secrets::new(MemoryStore::default(), ""));
        n.cache = Some(dir.clone());
        // A server slow to send: the sign-in changes meanwhile.
        let url = {
            use std::net::TcpListener;
            let l = TcpListener::bind("127.0.0.1:0").unwrap();
            let port = l.local_addr().unwrap().port();
            std::thread::spawn(move || {
                let (mut c, _) = l.accept().unwrap();
                let mut r = std::io::BufReader::new(c.try_clone().unwrap());
                let mut line = String::new();
                while std::io::BufRead::read_line(&mut r, &mut line).unwrap_or(0) > 2 {
                    line.clear();
                }
                let _ = c.write_all(b"HTTP/1.1 200 OK\r\nContent-Type: audio/x-dsf\r\nContent-Length: 4\r\n\r\nab");
                std::thread::sleep(Duration::from_millis(300));
                let _ = c.write_all(b"cd");
            });
            format!("http://127.0.0.1:{port}/x")
        };
        let n = Arc::new(n);
        let copying = {
            let (n, url) = (n.clone(), url.clone());
            std::thread::spawn(move || local_copy(&n, &url))
        };
        std::thread::sleep(Duration::from_millis(100));
        n.forget_copies("127.0.0.1");
        assert!(copying.join().unwrap().is_err());
        assert!(n.checked.lock().unwrap().is_empty());
        assert_eq!(std::fs::read_dir(&dir).unwrap().count(), 0, "nothing left in the cache");
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_server_gone_quiet_plays_the_copy_there_is() {
        let dir = temp_dir("offline");
        let mut n = network(None, Saved::default(), Secrets::new(MemoryStore::default(), ""));
        n.cache = Some(dir.clone());
        let url = serve_files(vec![("audio/x-wavpack", "Mon, 07 Dec 2026 10:00:00 GMT", b"wv".to_vec())]);
        let copy = local_copy(&n, &url).unwrap();
        n.checked.lock().unwrap().clear();
        // The same copy under a server that can't be reached at all.
        let gone = url.replace(&host_of(&url), "127.0.0.1:9");
        let path = n.cache.as_ref().unwrap().join(format!("{}x.wv", copy_prefix(&gone)));
        std::fs::copy(&copy, &path).unwrap();
        assert_eq!(local_copy(&n, &gone).unwrap(), path);
        // So does one of a file that is read straight from the server (an APE copied before).
        let Err((e, refused)) = open_http(&gone) else { panic!("nobody is there") };
        assert_eq!(copy_there_is(&n, &gone, &e, refused), Some(path.clone()));
        assert_eq!(copy_there_is(&n, &gone, &e, true), None, "refused: no longer ours to read");
        // Forgetting the server takes its copies.
        n.forget_copies(&host_of(&url));
        assert!(!copy.exists() && path.exists());
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn half_a_picture_isnt_one() {
        use std::net::TcpListener;
        let serve = |head: &'static str, body: Vec<u8>| {
            let l = TcpListener::bind("127.0.0.1:0").unwrap();
            let port = l.local_addr().unwrap().port();
            std::thread::spawn(move || {
                let (mut c, _) = l.accept().unwrap();
                let mut r = std::io::BufReader::new(c.try_clone().unwrap());
                let mut line = String::new();
                while std::io::BufRead::read_line(&mut r, &mut line).unwrap_or(0) > 2 {
                    line.clear();
                }
                c.write_all(head.as_bytes()).unwrap();
                c.write_all(&body).unwrap();
            });
            format!("http://127.0.0.1:{port}/art.jpg")
        };
        let jpeg = |n: usize| [&[0xffu8, 0xd8][..], &vec![7u8; n - 2]].concat();
        let url = serve("HTTP/1.1 200 OK\r\nContent-Type: image/jpeg\r\nContent-Length: 5000\r\n\r\n", jpeg(1234));
        assert!(picture_of(HttpSource::open(&url).unwrap(), &url).is_err(), "cut at 1234 of 5000");
        let url = serve("HTTP/1.1 200 OK\r\nContent-Type: image/jpeg\r\nContent-Length: 5000\r\n\r\n", Vec::new());
        assert!(picture_of(HttpSource::open(&url).unwrap(), &url).is_err(), "cut before the first byte");
        let url = serve("HTTP/1.1 200 OK\r\nContent-Type: image/jpeg\r\nContent-Length: 0\r\n\r\n", Vec::new());
        assert_eq!(picture_of(HttpSource::open(&url).unwrap(), &url).unwrap(), None, "an empty picture is none");
        let url = serve("HTTP/1.1 200 OK\r\nContent-Type: image/jpeg\r\nContent-Length: 5000\r\n\r\n", jpeg(5000));
        let (mime, bytes) = picture_of(HttpSource::open(&url).unwrap(), &url).unwrap().unwrap();
        assert_eq!((mime.as_str(), bytes.len()), ("image/jpeg", 5000));
    }

    #[test]
    fn a_picture_the_server_no_longer_has_is_none() {
        let n = network(None, Saved::default(), Secrets::new(MemoryStore::default(), ""));
        let url = serve_files(Vec::new());
        assert_eq!(fetch_picture(&n, &url).unwrap(), None);
    }
}
