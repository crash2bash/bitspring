//! Library state for the app: folders, the scanned index (persisted as JSON), album covers.

use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};

use hifi_engine::UserError;
use hifi_engine::library::{self, Album, TrackInfo, album_id, folder_image, group_albums};
use serde::{Deserialize, Serialize};
use tauri::http::{Response, StatusCode};
use tauri::{AppHandle, Manager, State};

#[derive(Default, Serialize, Deserialize)]
struct Persisted {
    folders: Vec<String>,
    tracks: Vec<TrackInfo>,
    /// Folder → security-scoped bookmark (macOS: what lets the sandboxed build read the folder
    /// again after a relaunch; see bookmarks.rs).
    #[serde(default)]
    bookmarks: HashMap<String, String>,
    /// Folders the scan leaves out, with everything in them.
    #[serde(default)]
    skipped: Vec<String>,
    /// Album folders → whether a cover picture is in them (see `folder_covers`).
    #[serde(default)]
    folder_covers: HashMap<String, FolderCover>,
}

impl Persisted {
    /// The index as it is once the app's folder is at `documents`: an iPhone moves it on updates
    /// and restores, and the tracks go with it (as the marks and the playlists do). Otherwise
    /// every folder would show on its own until the scan is through, nothing in the library
    /// would play until then, and the scan would read every file again.
    #[cfg_attr(not(target_os = "ios"), allow(dead_code))]
    fn moved_to(mut self, documents: &Path) -> Self {
        for t in &mut self.tracks {
            t.path = crate::folders::rebase(&t.path, documents);
        }
        crate::folders::rebase_keys(&mut self.folder_covers, documents);
        self
    }
}

/// What the last scan saw of an album folder: its time then, and whether a cover picture
/// (`folder_image`) was in it.
#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
struct FolderCover {
    mtime: u64,
    has: bool,
}

#[derive(Default)]
struct Inner {
    folders: Vec<String>,
    /// Folders the scan leaves out (see `hifi_engine::library::scan` for how the lists meet).
    skipped: Vec<String>,
    /// The folders of `folders` the platform gives and the user can't remove (a phone's own).
    fixed: Vec<String>,
    bookmarks: HashMap<String, String>,
    tracks: Arc<Vec<TrackInfo>>,
    albums: Arc<Vec<Album>>,
    /// Album folders → whether a cover picture is in them, as the last scan found: the album
    /// list asks this, not the disk (on a network drive a look per album held it for a minute).
    folder_covers: Arc<HashMap<String, FolderCover>>,
    /// (done, total) while a scan runs; (found so far, 0) while its files are still being looked for.
    progress: Option<(usize, usize)>,
    /// The folders changed (or a rescan was asked for) while a scan was running: scan once more.
    again: bool,
    failed: Vec<(String, String)>,
    /// Bumped after every scan so the UI knows to refetch.
    revision: u64,
    /// Android: the folders the user gave the app through the folder picker, whose CUE sheets
    /// can be read (see `copy_hidden_sheets`).
    granted: Vec<String>,
    /// Android: look at every granted folder's sheets on the next scan, not only at the folders
    /// changed since the last look (a rescan the user asked for).
    recheck: bool,
    /// Android: the app reads every file (`android_media::sees_all_files`), so nothing is hidden.
    all_files: bool,
    /// Look in every album folder for a cover on the next scan, not trusting `folder_covers`:
    /// a rescan the user asked for, or access to the files just given (a folder's time doesn't
    /// move when the app is let see the pictures in it).
    recheck_covers: bool,
}

#[derive(Default, Clone)]
pub struct Library(Arc<Mutex<Inner>>);

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct LibraryStatus {
    folders: Vec<String>,
    skipped: Vec<String>,
    fixed: Vec<String>,
    scanning: Option<(usize, usize)>,
    albums: usize,
    tracks: usize,
    failed: usize,
    revision: u64,
    /// Android: library folders whose CUE sheets Android hides until the user gives the app
    /// the folder in the system's picker (`library_allow_folder`).
    hidden: Vec<String>,
    /// Android: the folders the user gave the app in the system's picker, whose sheets it reads
    /// (an album there needs no more asking, though the storage around it is in `hidden`).
    granted: Vec<String>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct AlbumDto {
    #[serde(flatten)]
    album: Album,
    has_cover: bool,
    track_count: usize,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct TrackDto {
    #[serde(flatten)]
    track: TrackInfo,
    album_id: String,
    hi_res: bool,
    /// Its tags can be written (`hifi_engine::tags::can_edit_track`): not DSD (DSF, DFF, DSD
    /// in WavPack), not a part of a CUE image or SACD ISO, a format we write.
    tags_editable: bool,
}

fn index_path(app: &AppHandle) -> Option<PathBuf> {
    Some(app.path().app_data_dir().ok()?.join("library.json"))
}

/// Android: where copies of the CUE sheets Android hides are kept (see
/// `hifi_engine::cue::keep_hidden_sheets_in`), and beside it, which folders were looked at.
#[cfg(target_os = "android")]
fn hidden_sheets_dir(app: &AppHandle) -> Option<PathBuf> {
    Some(app.path().app_local_data_dir().ok()?.join("cue-sheets"))
}

/// The cache of covers: `<album id>.jpg|png` an album's embedded cover as the grid shows it (at
/// most SMALL_COVER px a side, see `keep_cover`), `small/<album id>.jpg` the grid's copy of a
/// cover picture in the album's folder, `full/` the last few covers shown whole (`whole_cover`).
fn covers_dir(app: &AppHandle) -> Option<PathBuf> {
    let d = app.path().app_cache_dir().ok()?.join("covers");
    std::fs::create_dir_all(&d).ok()?;
    Some(d)
}

#[cfg(target_os = "ios")]
fn phone_music_dirs(app: &AppHandle) -> Vec<String> {
    music_dir(app).into_iter().collect()
}
#[cfg(target_os = "android")]
fn phone_music_dirs(_app: &AppHandle) -> Vec<String> {
    crate::android_media::music_dirs()
}
#[cfg(desktop)]
fn phone_music_dirs(_app: &AppHandle) -> Vec<String> {
    Vec::new()
}

/// Android: the folders at the top of a storage that hold the phone's own sounds and apps' data,
/// not music: left out of the whole storage the library scans. Added by hand (as a folder of
/// its own, or one inside them: the app's own Music folder), they are scanned as any other.
/// (MIUI: Xiaomi's recorder and call recordings, themes. NTGenerate…: the notification sounds and
/// ringtones a Nothing phone makes, which Android's media index lists as music.)
pub const SYSTEM_FOLDERS: [&str; 8] =
    ["Android", "Ringtones", "Notifications", "Alarms", "Recordings", "MIUI", "NTGenerateNotification", "NTGenerateRingtone"];

/// [`SYSTEM_FOLDERS`] in each storage of `fixed` (a phone's own folders): those that are a
/// storage's root, not the app's own folder under Android/data, less any of them the user added
/// to the library `folders` itself. Nothing elsewhere.
fn system_skips(fixed: &[String], folders: &[String]) -> Vec<PathBuf> {
    if !cfg!(target_os = "android") {
        return Vec::new();
    }
    // (One the user added itself is scanned: a root on the skip list would be left out whole.)
    storage_skips(fixed).into_iter().filter(|s| !folders.iter().any(|f| Path::new(f) == s)).collect()
}

fn storage_skips(fixed: &[String]) -> Vec<PathBuf> {
    fixed
        .iter()
        .filter(|f| !f.contains("/Android/"))
        .flat_map(|root| SYSTEM_FOLDERS.iter().map(move |s| Path::new(root).join(s)))
        .collect()
}

/// Android: the added folders of `folders` that the phone's own (`fixed`) don't already scan: not
/// one of them, and not inside a storage they scan whole unless the walk from its root doesn't
/// get there: through one of its [`SYSTEM_FOLDERS`], a folder the user `skipped` (a storage
/// skipped, its Music added: Music is reached only as a folder of its own) or a hidden one.
/// A phone's own folder the phone no longer lists (a card taken out) goes with it: the user never
/// added it.
fn uncovered(folders: &[String], fixed: &[String], skipped: &[String]) -> Vec<String> {
    let skips = storage_skips(fixed);
    folders
        .iter()
        .filter(|f| {
            let p = Path::new(f.as_str());
            let reached = fixed.iter().any(|r| {
                !r.contains("/Android/")
                    && p.strip_prefix(r).is_ok_and(|rest| !rest.components().any(|c| c.as_os_str().to_string_lossy().starts_with('.')))
            }) && !skips.iter().any(|s| p.starts_with(s))
                && !skipped.iter().any(|s| p.starts_with(s));
            !fixed.contains(f) && !reached && !phone_own(f)
        })
        .cloned()
        .collect()
}

/// Android: a folder [`phone_music_dirs`] gives rather than the user: a storage's root
/// ("/storage/emulated/0", "/storage/1234-ABCD") or an app's own Music folder under it.
fn phone_own(path: &str) -> bool {
    let Some(rest) = path.strip_prefix("/storage/") else { return false };
    let parts: Vec<&str> = rest.split('/').filter(|p| !p.is_empty()).collect();
    let root = match parts.as_slice() {
        ["emulated", user, ..] if user.chars().all(|c| c.is_ascii_digit()) => 2,
        ["emulated", ..] => return false,
        _ => 1,
    };
    parts.len() == root || (path.contains("/Android/data/") && path.ends_with("/files/Music"))
}

/// Android: the phone's own folders `dirs` (as [`phone_music_dirs`] lists them now) in place of
/// the ones before, with the folders the user added after them. Each launch, and before each
/// scan: a card put in meanwhile is found by a rescan.
#[cfg_attr(not(target_os = "android"), allow(dead_code))]
fn take_phone_dirs(g: &mut Inner, dirs: Vec<String>) {
    // (Up to 0.30 only the shared Music folder was the phone's own: what was added elsewhere on
    // a storage is in the library now anyway.)
    let added = uncovered(&g.folders, &dirs, &g.skipped);
    g.fixed = dirs.clone();
    g.folders = dirs.into_iter().chain(added).collect();
}

/// Beside the index: the folder lists of a settings backup being restored (the Android app's
/// SettingsBackup.kt writes it, the next load takes it in place of the saved ones).
#[derive(Deserialize)]
struct Restore {
    folders: Vec<String>,
    #[serde(default)]
    skipped: Vec<String>,
}

/// Where a phone saves exported playlists: the folder the user reaches from outside the app
/// (iPhone: Files → BitSpring; Android: the app's own Music folder). Desktop: Downloads.
pub fn export_dir(app: &AppHandle) -> Option<PathBuf> {
    if cfg!(mobile) {
        phone_music_dirs(app).last().map(PathBuf::from)
    } else {
        app.path().download_dir().ok()
    }
}

/// The app's Documents folder, where music copied to the phone lives.
fn music_dir(app: &AppHandle) -> Option<String> {
    let d = app.path().document_dir().ok()?;
    std::fs::create_dir_all(&d).ok()?;
    Some(d.to_string_lossy().into_owned())
}

/// Open the saved bookmarks so the folders can be read (and scanned) again. A folder that was
/// moved or renamed since comes back under its new path.
fn reopen_folders(g: &mut Inner) {
    let saved = std::mem::take(&mut g.bookmarks);
    for (folder, bookmark) in saved {
        match crate::bookmarks::open(&bookmark) {
            Some((now, fresh)) => {
                if now != folder {
                    for f in g.folders.iter_mut().filter(|f| **f == folder) {
                        *f = now.clone();
                    }
                }
                g.bookmarks.insert(now, fresh.unwrap_or(bookmark));
            }
            // Gone for now (an unplugged drive): keep it, it may open next time.
            None => {
                g.bookmarks.insert(folder, bookmark);
            }
        }
    }
}

impl Library {
    /// Load the saved index, then refresh it in the background (new or changed files only).
    pub fn load(app: &AppHandle) -> Self {
        let lib = Library::default();
        let saved = index_path(app).and_then(|p| hifi_engine::store::load_json::<Persisted>(&p));
        #[cfg(target_os = "ios")]
        let saved = match phone_music_dirs(app).first() {
            Some(documents) => saved.map(|s| s.moved_to(Path::new(documents))),
            None => saved,
        };
        if let Some(saved) = saved {
            let mut g = lib.0.lock().unwrap();
            g.albums = Arc::new(group_albums(&saved.tracks));
            g.tracks = Arc::new(saved.tracks);
            g.folders = saved.folders;
            g.skipped = saved.skipped;
            g.bookmarks = saved.bookmarks;
            g.folder_covers = Arc::new(saved.folder_covers);
            reopen_folders(&mut g);
        }
        let restore = index_path(app).map(|p| p.with_file_name("library-restore.json"));
        let restored = restore.as_deref().and_then(hifi_engine::store::load_json::<Restore>);
        if let Some(r) = &restored {
            let mut g = lib.0.lock().unwrap();
            g.folders = r.folders.clone();
            g.skipped = r.skipped.clone();
        }
        // A phone has folders of its own that are always in the library. On iPhone that is all
        // there is: the app's folder (Files → On My iPhone → BitSpring, or Finder file sharing),
        // the only one the sandbox lets us keep. On Android: every storage the phone has
        // mounted, whole (less SYSTEM_FOLDERS), plus the app's own folder, and after them
        // whatever folders the user added.
        if cfg!(mobile) {
            let dirs = phone_music_dirs(app);
            if !dirs.is_empty() {
                let mut g = lib.0.lock().unwrap();
                if cfg!(target_os = "android") {
                    take_phone_dirs(&mut g, dirs);
                } else {
                    #[cfg(target_os = "ios")]
                    for s in g.skipped.iter_mut() {
                        *s = crate::folders::rebase(s, Path::new(&dirs[0]));
                    }
                    g.fixed = dirs.clone();
                    g.folders = dirs;
                }
            }
        }
        // A compressed track of an archive is unpacked into a file while it plays: in the cache
        // folder (a phone gives the app no other one to write in).
        if let Ok(cache) = app.path().app_cache_dir() {
            hifi_engine::archive::keep_scratch_in(cache.join("unpack"));
        }
        #[cfg(target_os = "android")]
        {
            if let Some(d) = hidden_sheets_dir(app) {
                hifi_engine::cue::keep_hidden_sheets_in(d);
            }
            let mut g = lib.0.lock().unwrap();
            g.granted = crate::android_media::granted_folders();
            g.all_files = crate::android_media::sees_all_files();
        }
        // The restored lists are the saved ones from now on (the index of tracks stays).
        // (Not written: the next start takes them again.)
        if let (Some(_), Some(p)) = (&restored, &restore)
            && lib.save(app)
        {
            let _ = std::fs::remove_file(p);
        }
        lib.rescan(app.clone());
        lib
    }

    /// Write the index now: the folder lists must outlive a quit in the middle of a scan. Whether
    /// it was written.
    fn save(&self, app: &AppHandle) -> bool {
        let saved = {
            let g = self.0.lock().unwrap();
            Persisted {
                folders: g.folders.clone(),
                tracks: (*g.tracks).clone(),
                bookmarks: g.bookmarks.clone(),
                skipped: g.skipped.clone(),
                folder_covers: (*g.folder_covers).clone(),
            }
        };
        // Best effort: a failed write only means the next launch starts from an older index.
        index_path(app).is_some_and(|p| hifi_engine::store::save_json(&p, &saved).is_ok())
    }

    /// The folder lists changed: keep them, then make the library match.
    fn changed(&self, app: AppHandle) -> LibraryStatus {
        self.save(&app);
        self.rescan(app);
        self.status()
    }

    /// Rescan from outside a command (e.g. tags just written).
    pub fn rescan_now(&self, app: AppHandle) {
        self.rescan(app);
    }

    /// The app may now see files it couldn't (storage permission just granted): rescan, and
    /// look in every album folder for its cover again.
    #[cfg_attr(not(target_os = "android"), allow(dead_code))]
    pub fn access_changed(&self, app: AppHandle) {
        self.0.lock().unwrap().recheck_covers = true;
        self.rescan(app);
    }

    /// Scan in the background. While a scan runs, a second call (a folder added or skipped in
    /// the meantime) makes it go round once more with the lists as they are then.
    fn rescan(&self, app: AppHandle) {
        {
            let mut g = self.0.lock().unwrap();
            if g.progress.is_some() {
                g.again = true;
                return;
            }
            g.progress = Some((0, 0));
        }
        // (The window asks for the library's state often only while it knows a scan runs.)
        changed_event(&app);
        let lib = self.clone();
        std::thread::spawn(move || {
            let covers = covers_dir(&app);
            loop {
                #[cfg(target_os = "android")]
                {
                    let dirs = phone_music_dirs(&app);
                    let mut g = lib.0.lock().unwrap();
                    if !dirs.is_empty() && dirs != g.fixed {
                        take_phone_dirs(&mut g, dirs);
                    }
                }
                let (folders, skipped, previous, covers_before) = {
                    let mut g = lib.0.lock().unwrap();
                    let paths = |v: &[String]| v.iter().map(PathBuf::from).collect::<Vec<_>>();
                    let mut skipped = paths(&g.skipped);
                    skipped.extend(system_skips(&g.fixed, &g.folders));
                    let covers_before =
                        if std::mem::take(&mut g.recheck_covers) { Arc::default() } else { g.folder_covers.clone() };
                    (paths(&g.folders), skipped, g.tracks.clone(), covers_before)
                };
                #[cfg(target_os = "android")]
                lib.copy_hidden_sheets(&app, &folders, &skipped);
                let result = library::scan(
                    &folders,
                    &skipped,
                    &previous,
                    |done, total| lib.0.lock().unwrap().progress = Some((done, total)),
                    |t, (mime, bytes)| {
                        if let Some(dir) = &covers {
                            keep_cover(dir, &album_id(t), &mime, &bytes);
                        }
                    },
                );
                // Files that play as something else now (a DTS-CD found): what was measured of
                // them goes, before the index is written and stops telling.
                if !result.redecoded.is_empty() {
                    if let Some(l) = app.try_state::<crate::loudness::Loudness>() {
                        l.forget(&result.redecoded);
                    }
                    if let Some(q) = app.try_state::<crate::quality::Quality>() {
                        q.forget(&result.redecoded);
                    }
                }
                let albums = group_albums(&result.tracks);
                let found_covers = folder_covers(&albums, &result.tracks, &covers_before);
                let again = {
                    let mut g = lib.0.lock().unwrap();
                    g.albums = Arc::new(albums);
                    g.tracks = Arc::new(result.tracks);
                    g.folder_covers = Arc::new(found_covers);
                    g.failed = result.failed;
                    g.revision += 1;
                    let again = std::mem::take(&mut g.again);
                    g.progress = again.then_some((0, 0));
                    again
                };
                lib.save(&app);
                // Albums may have new ids (their tags were edited): the favourites follow.
                crate::marks::after_scan(&app, &lib);
                changed_event(&app);
                if !again {
                    break;
                }
            }
            // A new revision: a window keeping the grid copies' files it was given asks again
            // (an older version's copy has moved).
            if let Some(dir) = &covers
                && shrink_whole_covers(dir)
            {
                lib.0.lock().unwrap().revision += 1;
                changed_event(&app);
            }
        });
    }

    /// The scanned tracks as they are now.
    pub fn tracks(&self) -> Arc<Vec<TrackInfo>> {
        self.0.lock().unwrap().tracks.clone()
    }

    /// Android: before a scan, copy out the CUE sheets Android hides in the folders the user
    /// gave us (HiddenSheets.kt). Only folders changed since they were last looked at (by their
    /// time, which a file added or removed moves), unless a rescan asked for all: that keeps a
    /// launch from asking the system about every album each time.
    #[cfg(target_os = "android")]
    fn copy_hidden_sheets(&self, app: &AppHandle, folders: &[PathBuf], skipped: &[PathBuf]) {
        let Some(root) = hidden_sheets_dir(app) else { return };
        let granted = crate::android_media::granted_folders();
        let all_files = crate::android_media::sees_all_files();
        let all = {
            let mut g = self.0.lock().unwrap();
            g.granted = granted.clone();
            g.all_files = all_files;
            std::mem::take(&mut g.recheck)
        };
        let record = root.with_extension("json");
        // Every sheet is read where it is: copies would only outlive the sheets they copy. They
        // are made again, all of them, if the access is taken back.
        if all_files {
            let _ = std::fs::remove_dir_all(&root);
            let _ = std::fs::remove_file(&record);
            return;
        }
        if granted.is_empty() {
            return;
        }
        let mut looked: HashMap<String, u64> =
            if all { HashMap::new() } else { hifi_engine::store::load_json(&record).unwrap_or_default() };
        let time = |d: &Path| {
            let t = std::fs::metadata(d).and_then(|m| m.modified()).ok()?;
            Some(t.duration_since(std::time::UNIX_EPOCH).ok()?.as_millis() as u64)
        };
        let due: Vec<(String, Option<u64>)> = library::audio_dirs(folders, skipped)
            .into_iter()
            .filter(|d| granted.iter().any(|g| d.starts_with(g)))
            .map(|d| {
                let t = time(&d);
                (d.to_string_lossy().into_owned(), t)
            })
            .filter(|(d, t)| t.is_none() || looked.get(d) != t.as_ref())
            .collect();
        if due.is_empty() {
            return;
        }
        let names: Vec<String> = due.iter().map(|(d, _)| d.clone()).collect();
        let done = crate::android_media::copy_hidden_sheets(&names, &root.to_string_lossy());
        for (d, t) in due {
            if let (Some(t), true) = (t, done.contains(&d)) {
                looked.insert(d, t);
            }
        }
        looked.retain(|d, _| Path::new(d).is_dir());
        let _ = hifi_engine::store::save_json(&record, &looked);
    }

    fn status(&self) -> LibraryStatus {
        let g = self.0.lock().unwrap();
        // (a phone's own app folder, under Android/data, is ours to read whole, and so is every
        // folder with "All files access")
        let hidden = if cfg!(target_os = "android") && !g.all_files {
            g.folders
                .iter()
                .filter(|f| !f.contains("/Android/data/") && !g.granted.iter().any(|d| Path::new(f.as_str()).starts_with(d)))
                .cloned()
                .collect()
        } else {
            Vec::new()
        };
        LibraryStatus {
            folders: g.folders.clone(),
            skipped: g.skipped.clone(),
            fixed: g.fixed.clone(),
            scanning: g.progress,
            albums: g.albums.len(),
            tracks: g.tracks.len(),
            failed: g.failed.len(),
            revision: g.revision,
            hidden,
            granted: if g.all_files { Vec::new() } else { g.granted.clone() },
        }
    }

    /// Serve `cover://localhost/<album id>`: the embedded art (read from the track), else a
    /// cover.jpg-style file next to the tracks, else 404 (the UI draws its own placeholder).
    /// `cover://localhost/<album id>/small`: the same at most SMALL_COVER px a side, for the
    /// grid. Covers come up to 4000 px (64 MB once decoded): a phone scrolling a grid of them
    /// spends its time decoding.
    pub fn cover_response(&self, app: &AppHandle, path: &str) -> Response<Vec<u8>> {
        let path = path.trim_start_matches('/');
        let (id, small) = match path.strip_suffix("/small") {
            Some(id) => (id, true),
            None => (path, false),
        };
        let not_found = || Response::builder().status(StatusCode::NOT_FOUND).body(Vec::new()).unwrap();
        let Some(served) = self.cover_file(app, id, small) else { return not_found() };
        match std::fs::read(&served) {
            Ok(bytes) => Response::builder()
                .header("Content-Type", if served.extension().is_some_and(|e| e == "png") { "image/png" } else { "image/jpeg" })
                .header("Cache-Control", "max-age=31536000")
                .body(bytes)
                .unwrap(),
            Err(_) => not_found(),
        }
    }

    /// The file `cover://localhost/<id>[/small]` serves (`small`: the grid's copy, made now if
    /// it isn't yet), or None for an album without a cover.
    pub fn cover_file(&self, app: &AppHandle, id: &str, small: bool) -> Option<PathBuf> {
        if id.is_empty() || !id.chars().all(|c| c.is_ascii_hexdigit()) {
            return None;
        }
        let dir = covers_dir(app);
        let cached = dir.as_deref().and_then(|d| cached_cover(d, id));
        if small && let (Some(d), Some(c)) = (dir.as_deref(), &cached) {
            // The grid's copy, the library not asked. An older version kept the cover whole:
            // until `shrink_whole_covers` has made it the grid's copy, a copy as made then.
            let whole_kept = !d.join(SHRUNK_MARKER).exists();
            return Some(if whole_kept { small_cover(app, id, c).unwrap_or_else(|| c.clone()) } else { c.clone() });
        }
        // The album's track with art (the lock let go before any file is read).
        let art = {
            let g = self.0.lock().unwrap();
            g.albums.iter().find(|a| a.id == id).and_then(|a| a.cover_track.clone())
        };
        let embedded = if small {
            // Gone from the cache (the system's "Clear cache"): taken from the track again.
            art.as_deref().and_then(|t| {
                let (mime, bytes) = library::read_cover(cover_source(t))?;
                keep_cover(dir.as_deref()?, id, &mime, &bytes)
            })
        } else {
            art.as_deref().and_then(|t| whole_cover(app, id, t)).or(cached)
        };
        if embedded.is_some() {
            return embedded;
        }
        let paths: Vec<PathBuf> = {
            let g = self.0.lock().unwrap();
            let a = g.albums.iter().find(|a| a.id == id)?;
            a.tracks.iter().filter_map(|&i| g.tracks.get(i)).map(|t| PathBuf::from(&t.path)).collect()
        };
        // (The folders looked in, each once: an album's tracks mostly share one.)
        let mut looked = std::collections::HashSet::new();
        let file = paths.iter().filter(|p| looked.insert(p.parent().map(Path::to_path_buf))).find_map(|p| folder_image(p))?;
        Some(if small { small_cover(app, id, &file).unwrap_or(file) } else { file })
    }

    /// The cover the library shows for the album of the track at `path` (its grid copy), for the
    /// system's player when the track has no art of its own: art inside another of the album's
    /// files, or a cover.jpg beside another of its discs. None: not a library track, or its
    /// album has no cover. May make the grid copy first: not on a thread that keeps others waiting.
    pub fn album_cover_of(&self, app: &AppHandle, path: &str) -> Option<Vec<u8>> {
        let id = self.album_id_of(path)?;
        system_player_cover(std::fs::read(self.cover_file(app, &id, true)?).ok()?)
    }

    /// The id of the album the track at `path` belongs to, or None when it isn't a library track.
    fn album_id_of(&self, path: &str) -> Option<String> {
        let g = self.0.lock().unwrap();
        let i = g.tracks.iter().position(|t| t.path == path)?;
        Some(g.albums.iter().find(|a| a.tracks.contains(&i))?.id.clone())
    }
}

/// The most of a cover the system's player is given whole: a grid copy (at most SMALL_COVER px
/// a side) weighs far less. Android's notification decodes what it gets in one piece.
const SYSTEM_PLAYER_COVER_BYTES: usize = 1 << 20;

/// `bytes` as the system's player gets them: whole when small, else shrunk (a grid copy that
/// couldn't be made, so `cover_file` gave the cover itself), else None (not a picture this reads).
fn system_player_cover(bytes: Vec<u8>) -> Option<Vec<u8>> {
    if bytes.len() <= SYSTEM_PLAYER_COVER_BYTES {
        return Some(bytes);
    }
    shrink_cover(&bytes)
}

/// Longest side of a grid cover: a phone's two-column tile is ~180 CSS px at ~2.75 device px
/// each, a desktop tile less.
const SMALL_COVER: u32 = 512;

/// The grid's copy of a cover (made once, kept with the cached covers), or None to serve the
/// cover itself: already small, or not an image this can read.
fn small_cover(app: &AppHandle, id: &str, full: &Path) -> Option<PathBuf> {
    let dir = covers_dir(app)?.join("small");
    let out = dir.join(format!("{id}.jpg"));
    let modified = |p: &Path| std::fs::metadata(p).and_then(|m| m.modified()).ok();
    // made after the cover last changed: still good
    if let (Some(made), Some(changed)) = (modified(&out), modified(full)) {
        if made >= changed {
            return Some(out);
        }
    }
    let bytes = shrink_cover(&std::fs::read(full).ok()?)?;
    std::fs::create_dir_all(&dir).ok()?;
    write_whole(&out, &bytes)?;
    Some(out)
}

/// `bytes` written to `out` through a temporary name of its own: a half-written file is never
/// served, and two writers of the same file at once don't write into one.
fn write_whole(out: &Path, bytes: &[u8]) -> Option<()> {
    static PART: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);
    let n = PART.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
    let part = out.with_file_name(format!("{}.{n}.part", out.file_name()?.to_string_lossy()));
    std::fs::write(&part, bytes).ok()?;
    std::fs::rename(&part, out).inspect_err(|_| drop(std::fs::remove_file(&part))).ok()
}

/// The album's embedded cover in the cache (`covers_dir`), if it is there.
fn cached_cover(dir: &Path, id: &str) -> Option<PathBuf> {
    ["jpg", "png"].iter().map(|e| dir.join(format!("{id}.{e}"))).find(|p| p.is_file())
}

/// Keep album `id`'s embedded cover (`mime`, `bytes`) in the cache `dir` as the grid shows it,
/// unless it is there already: at most SMALL_COVER px a side, or the cover itself when it is
/// that small already or isn't a picture this reads. Not the cover whole: a big library's
/// covers whole weigh gigabytes (one album's can be 5 MB and more); `whole_cover` reads it from
/// the track when it is shown.
fn keep_cover(dir: &Path, id: &str, mime: &str, bytes: &[u8]) -> Option<PathBuf> {
    // One album's copy made once: a scan's threads often read its tracks at the same time.
    static MAKING: Mutex<Vec<String>> = Mutex::new(Vec::new());
    static MADE: std::sync::Condvar = std::sync::Condvar::new();
    struct Making<'a>(&'a str);
    impl Drop for Making<'_> {
        fn drop(&mut self) {
            MAKING.lock().unwrap_or_else(|e| e.into_inner()).retain(|m| m != self.0);
            MADE.notify_all();
        }
    }
    let _making = {
        let mut making = MADE.wait_while(MAKING.lock().unwrap_or_else(|e| e.into_inner()), |m| m.iter().any(|m| m == id)).unwrap_or_else(|e| e.into_inner());
        if let Some(kept) = cached_cover(dir, id) {
            return Some(kept);
        }
        making.push(id.to_owned());
        Making(id)
    };
    let (bytes, ext) = match shrink_cover(bytes) {
        Some(small) => (small, "jpg"),
        None => (bytes.to_vec(), if mime.contains("png") { "png" } else { "jpg" }),
    };
    let out = dir.join(format!("{id}.{ext}"));
    write_whole(&out, &bytes)?;
    // A grid copy of a folder picture the album was shown with before is not served any more.
    let _ = std::fs::remove_file(dir.join("small").join(format!("{id}.jpg")));
    Some(out)
}

/// What a track's embedded art is read from: a CUE sheet's track is a part of its image. (A
/// track inside an archive is its path there: the archive is the file that changes.)
fn cover_source(track: &str) -> &Path {
    Path::new(hifi_engine::cue::split(track).0)
}

/// Covers shown whole at once kept in `covers/full` (the player's big picture, a remote's): the
/// rest are read from their tracks again when shown.
const WHOLE_COVERS_KEPT: usize = 16;

/// Album `id`'s embedded cover whole, as a file: taken from `track` (the album's track with
/// art) unless it was lately and the track hasn't changed since. None when the track can't be
/// read now (a drive not mounted): the cached grid copy is shown instead.
fn whole_cover(app: &AppHandle, id: &str, track: &str) -> Option<PathBuf> {
    let source = cover_source(track);
    let dir = covers_dir(app)?.join("full");
    let modified = |p: &Path| std::fs::metadata(p).and_then(|m| m.modified()).ok();
    if let Some(made) = cached_cover(&dir, id)
        && let (Some(at), Some(changed)) = (modified(&made), modified(Path::new(hifi_engine::source_file(track))))
        && at >= changed
    {
        // shown last: the last to go
        let _ = std::fs::File::options().write(true).open(&made).and_then(|f| f.set_modified(std::time::SystemTime::now()));
        return Some(made);
    }
    let (mime, bytes) = library::read_cover(source)?;
    std::fs::create_dir_all(&dir).ok()?;
    let ext = if mime.contains("png") { "png" } else { "jpg" };
    let out = dir.join(format!("{id}.{ext}"));
    write_whole(&out, &bytes)?;
    let other = if ext == "png" { "jpg" } else { "png" };
    let _ = std::fs::remove_file(dir.join(format!("{id}.{other}")));
    keep_newest(&dir, WHOLE_COVERS_KEPT);
    Some(out)
}

/// Remove all but the `n` newest files in `dir` (by time changed).
fn keep_newest(dir: &Path, n: usize) {
    let Ok(entries) = std::fs::read_dir(dir) else { return };
    let mut files: Vec<(std::time::SystemTime, PathBuf)> = entries
        .filter_map(|e| {
            let e = e.ok()?;
            let m = e.metadata().ok()?;
            m.is_file().then(|| (m.modified().unwrap_or(std::time::UNIX_EPOCH), e.path()))
        })
        .collect();
    files.sort_by_key(|f| std::cmp::Reverse(f.0));
    for (_, p) in files.into_iter().skip(n) {
        let _ = std::fs::remove_file(p);
    }
}

/// In the covers' cache: `shrink_whole_covers` has been through it.
const SHRUNK_MARKER: &str = "grid-copies-only";

/// Once: the embedded covers an older version kept whole in the cache `dir` become grid copies
/// (the copy already made for the grid, else one made now). After a scan, in the background.
/// A marker in `dir` says it is done (a cache cleared has nothing to do); a cover that couldn't
/// be shrunk now (no room) is tried again after the next scan. True: a cover was changed.
fn shrink_whole_covers(dir: &Path) -> bool {
    let done = dir.join(SHRUNK_MARKER);
    if done.exists() {
        return false;
    }
    let Ok(entries) = std::fs::read_dir(dir) else { return false };
    let (mut changed, mut failed) = (false, false);
    // (by what is in the file: an older version named it by what the track said it was)
    let dimensions = |p: &Path| image::ImageReader::open(p).ok()?.with_guessed_format().ok()?.into_dimensions().ok();
    let small = dir.join("small");
    for path in entries.filter_map(|e| Some(e.ok()?.path())) {
        let (Some(id), Some(ext)) = (path.file_stem().and_then(|s| s.to_str()), path.extension().and_then(|s| s.to_str())) else {
            continue;
        };
        if !(ext == "jpg" || ext == "png") || id.is_empty() || !id.chars().all(|c| c.is_ascii_hexdigit()) {
            continue;
        }
        let out = dir.join(format!("{id}.jpg"));
        let copy = small.join(format!("{id}.jpg"));
        let modified = |p: &Path| std::fs::metadata(p).and_then(|m| m.modified()).ok();
        // (made from this cover: a copy older than it was made from a folder's picture before)
        let fresh = matches!((modified(&copy), modified(&path)), (Some(made), Some(changed)) if made >= changed);
        let shrunk = if fresh {
            Some(std::fs::rename(&copy, &out).is_ok())
        } else if dimensions(&path).is_some_and(|(w, h)| w.max(h) > SMALL_COVER) {
            Some(std::fs::read(&path).ok().and_then(|b| shrink_cover(&b)).and_then(|b| write_whole(&out, &b)).is_some())
        } else {
            None
        };
        match shrunk {
            Some(true) => {
                changed = true;
                if path != out {
                    let _ = std::fs::remove_file(&path);
                }
            }
            Some(false) => failed = true,
            None => {}
        }
    }
    if !failed {
        let _ = std::fs::write(done, b"");
    }
    changed
}

/// Covers decoded at once: one 4000 px is 64 MB decoded, and a scan keeps up to 8 threads busy.
const DECODING_AT_ONCE: usize = 2;
static DECODING: Mutex<usize> = Mutex::new(0);
static DECODED: std::sync::Condvar = std::sync::Condvar::new();

/// A JPEG of the image at most SMALL_COVER px a side, or None when it is that small already or
/// isn't an image this can read.
fn shrink_cover(bytes: &[u8]) -> Option<Vec<u8>> {
    // (the slot given back however the decoding ends, a panic included)
    struct Slot;
    impl Drop for Slot {
        fn drop(&mut self) {
            *DECODING.lock().unwrap_or_else(|e| e.into_inner()) -= 1;
            DECODED.notify_one();
        }
    }
    let _slot = {
        let mut n = DECODED.wait_while(DECODING.lock().unwrap_or_else(|e| e.into_inner()), |n| *n >= DECODING_AT_ONCE).unwrap_or_else(|e| e.into_inner());
        *n += 1;
        Slot
    };
    shrink_now(bytes)
}

fn shrink_now(bytes: &[u8]) -> Option<Vec<u8>> {
    let img = image::load_from_memory(bytes).ok()?;
    if img.width().max(img.height()) <= SMALL_COVER {
        return None;
    }
    let small = img.resize(SMALL_COVER, SMALL_COVER, image::imageops::FilterType::Triangle).into_rgb8();
    let mut out = Vec::new();
    image::codecs::jpeg::JpegEncoder::new_with_quality(&mut out, 85).encode_image(&small).ok()?;
    Some(out)
}

/// The albums whose embedded cover is in the cache (`covers_dir`), by id.
fn cached_cover_ids(covers: Option<&Path>) -> std::collections::HashSet<String> {
    covers
        .and_then(|d| std::fs::read_dir(d).ok())
        .map(|it| {
            it.filter_map(|e| {
                let p = e.ok()?.path();
                matches!(p.extension()?.to_str()?, "jpg" | "png").then(|| p.file_stem()?.to_str().map(str::to_owned))?
            })
            .collect()
        })
        .unwrap_or_default()
}

/// The folder an album's track is in, as `folder_covers` keys it.
fn album_folder(track_path: &str) -> Option<String> {
    Some(Path::new(track_path).parent()?.to_string_lossy().into_owned())
}

/// A folder's time in milliseconds, or None when it can't be read now.
fn folder_time(dir: &Path) -> Option<u64> {
    let t = std::fs::metadata(dir).ok()?.modified().ok()?;
    Some(t.duration_since(std::time::UNIX_EPOCH).ok()?.as_millis() as u64)
}

/// Whether each album's folder (its first track's, as the cover the grid shows is looked for
/// there first) has a cover picture in it. A folder whose time hasn't moved since `before`
/// keeps what was found then, so a scan looks once at a folder, not twenty times; a picture
/// added or removed moves the time. A folder that can't be read now (a network drive not
/// mounted yet) keeps what it had. Albums with embedded art (`Album::cover_track`) are shown
/// with it: their folders aren't looked in. On the scan's thread: on a NAS each look
/// goes over the network.
fn folder_covers(
    albums: &[Album],
    tracks: &[TrackInfo],
    before: &HashMap<String, FolderCover>,
) -> HashMap<String, FolderCover> {
    let mut found = HashMap::new();
    for a in albums.iter().filter(|a| a.cover_track.is_none()) {
        let Some(path) = a.tracks.first().and_then(|&i| tracks.get(i)).map(|t| t.path.as_str()) else { continue };
        let Some(dir) = album_folder(path) else { continue };
        if found.contains_key(&dir) {
            continue;
        }
        let seen = match (folder_time(Path::new(&dir)), before.get(&dir)) {
            (Some(mtime), Some(&c)) if c.mtime == mtime => Some(c),
            (Some(mtime), _) => Some(FolderCover { mtime, has: folder_image(Path::new(path)).is_some() }),
            (None, kept) => kept.copied(),
        };
        if let Some(c) = seen {
            found.insert(dir, c);
        }
    }
    found
}

#[cfg(test)]
mod tests {
    use super::*;

    const OWN: &str = "/storage/emulated/0/Android/data/app.bitspring.player/files/Music";

    #[test]
    fn a_phone_scans_each_storage_whole_less_its_system_folders() {
        let fixed = vec!["/storage/emulated/0".to_string(), "/storage/1234-ABCD".to_string(), OWN.to_string()];
        let skips = storage_skips(&fixed);
        assert!(skips.contains(&PathBuf::from("/storage/emulated/0/Android")));
        assert!(skips.contains(&PathBuf::from("/storage/1234-ABCD/Recordings")));
        // A Nothing phone's generated sounds.
        assert!(skips.contains(&PathBuf::from("/storage/emulated/0/NTGenerateNotification")));
        assert!(skips.contains(&PathBuf::from("/storage/emulated/0/NTGenerateRingtone")));
        // (Nothing below the app's own folder: it is scanned whole.)
        assert!(!skips.iter().any(|s| s.starts_with(OWN)));
        assert_eq!(skips.len(), 2 * SYSTEM_FOLDERS.len());
    }

    #[test]
    fn folders_added_on_a_storage_give_way_to_it() {
        let fixed = vec!["/storage/emulated/0".to_string(), OWN.to_string()];
        let added = [
            // Up to 0.30 one of the phone's own; others the user added: all inside the storage now.
            "/storage/emulated/0/Music",
            "/storage/emulated/0/Download/Albums",
            // A system folder added by hand (a recorder's, a messenger's) stays added.
            "/storage/emulated/0/Recordings/Live",
            "/storage/emulated/0/Android/media/org.telegram.messenger",
            // A storage the phone doesn't list now (a card taken out) stays too.
            "/storage/9999-0000/Music",
            OWN,
        ];
        let folders: Vec<String> = fixed.iter().map(|s| s.to_string()).chain(added.iter().map(|s| s.to_string())).collect();
        assert_eq!(
            uncovered(&folders, &fixed, &[]),
            ["/storage/emulated/0/Recordings/Live", "/storage/emulated/0/Android/media/org.telegram.messenger", "/storage/9999-0000/Music"]
        );
        // A card taken out: its root goes (the phone gave it), what the user added on it stays.
        let gone = vec!["/storage/9999-0000".to_string(), "/storage/9999-0000/Android/data/x/files/Music".to_string()];
        assert!(uncovered(&gone, &fixed, &[]).is_empty());
        // A hidden folder added by hand: the walk from the root doesn't go into it.
        let hidden = vec!["/storage/emulated/0/.collection/Albums".to_string()];
        assert_eq!(uncovered(&hidden, &fixed, &[]), hidden);
        // "/storage/emulated/0Music" is not inside "/storage/emulated/0".
        assert_eq!(uncovered(&["/storage/emulated/0Music".to_string()], &fixed, &[]), ["/storage/emulated/0Music"]);
        // The storage skipped and its Music added: Music is scanned as a folder of its own.
        let music = vec!["/storage/emulated/0/Music".to_string()];
        assert_eq!(uncovered(&music, &fixed, &["/storage/emulated/0".to_string()]), music);
    }

    #[test]
    fn a_system_folder_added_itself_is_scanned() {
        let fixed = vec!["/storage/emulated/0".to_string(), OWN.to_string()];
        let added = vec!["/storage/emulated/0/Recordings".to_string()];
        let skips = system_skips(&fixed, &added);
        if cfg!(target_os = "android") {
            assert!(!skips.contains(&PathBuf::from("/storage/emulated/0/Recordings")));
            assert!(skips.contains(&PathBuf::from("/storage/emulated/0/Ringtones")));
        } else {
            assert!(skips.is_empty());
        }
        // (What the filter takes out, on any platform.)
        assert!(storage_skips(&fixed).contains(&PathBuf::from("/storage/emulated/0/Recordings")));
    }

    fn jpeg(w: u32, h: u32) -> Vec<u8> {
        let img = image::RgbImage::from_fn(w, h, |x, y| image::Rgb([(x % 256) as u8, (y % 256) as u8, 128]));
        let mut out = Vec::new();
        image::codecs::jpeg::JpegEncoder::new_with_quality(&mut out, 90).encode_image(&img).unwrap();
        out
    }

    #[test]
    fn shrinks_big_covers_keeping_the_shape() {
        let small = image::load_from_memory(&shrink_cover(&jpeg(3000, 2000)).unwrap()).unwrap();
        assert_eq!((small.width(), small.height()), (512, 341));
    }

    #[test]
    fn leaves_small_covers_and_non_images_alone() {
        assert!(shrink_cover(&jpeg(500, 500)).is_none());
        assert!(shrink_cover(b"not an image").is_none());
    }

    #[test]
    fn the_system_player_gets_a_small_cover_whole_and_a_big_one_shrunk() {
        let small = jpeg(400, 400);
        assert_eq!(system_player_cover(small.clone()), Some(small));
        let big = jpeg(4000, 4000);
        assert!(big.len() > SYSTEM_PLAYER_COVER_BYTES);
        let given = image::load_from_memory(&system_player_cover(big).unwrap()).unwrap();
        assert_eq!((given.width(), given.height()), (SMALL_COVER, SMALL_COVER));
        // Megabytes of something that isn't a picture: nothing.
        assert!(system_player_cover(vec![7; SYSTEM_PLAYER_COVER_BYTES + 1]).is_none());
    }

    #[test]
    fn a_track_finds_its_album_by_path() {
        let track = |path: &str, album: &str| TrackInfo {
            path: path.into(),
            title: path.into(),
            artist: Some("Kaleo".into()),
            album_artist: None,
            album: Some(album.into()),
            genre: None,
            year: None,
            track_number: None,
            disc_number: None,
            duration: 1.0,
            sample_rate: 44_100,
            bits: None,
            channels: 2,
            format: "Vorbis".into(),
            lossless: false,
            has_cover: false,
            size: 0,
            mtime: 0,
            scanner: library::SCANNER,
        };
        let tracks = vec![track("/m/AB/01 Way Down We Go.ogg", "A/B"), track("/m/AB/02 No Good.ogg", "A/B"), track("/m/Other/01.ogg", "Other")];
        let lib = Library::of(tracks.clone());
        assert_eq!(lib.album_id_of("/m/AB/02 No Good.ogg"), Some(album_id(&tracks[0])));
        assert_eq!(lib.album_id_of("/m/Other/01.ogg"), Some(album_id(&tracks[2])));
        assert_eq!(lib.album_id_of("/elsewhere/x.ogg"), None);
    }

    #[test]
    fn album_folders_are_looked_in_once_and_remembered() {
        let root = std::env::temp_dir().join(format!("bitspring-folder-covers-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        let (with, without) = (root.join("With"), root.join("Without"));
        std::fs::create_dir_all(&with).unwrap();
        std::fs::create_dir_all(&without).unwrap();
        std::fs::write(with.join("cover.jpg"), b"jpg").unwrap();
        let track = |dir: &Path, album: &str| TrackInfo {
            path: dir.join("01.flac").to_string_lossy().into_owned(),
            title: "01".into(),
            artist: Some("A".into()),
            album_artist: None,
            album: Some(album.into()),
            genre: None,
            year: None,
            track_number: None,
            disc_number: None,
            duration: 1.0,
            sample_rate: 44_100,
            bits: None,
            channels: 2,
            format: "FLAC".into(),
            lossless: true,
            has_cover: false,
            size: 0,
            mtime: 0,
            scanner: library::SCANNER,
        };
        let gone = root.join("Unplugged");
        let tracks = vec![track(&with, "With"), track(&without, "Without"), track(&gone, "Unplugged")];
        let albums = group_albums(&tracks);
        let key = |d: &Path| d.to_string_lossy().into_owned();

        // First look: the folders as they are; a folder that can't be read is left out.
        let first = folder_covers(&albums, &tracks, &HashMap::new());
        assert!(first[&key(&with)].has);
        assert!(!first[&key(&without)].has);
        assert!(!first.contains_key(&key(&gone)));

        // A folder whose time hasn't moved is not looked in again: what was found stays (the
        // flipped answers here could only come from the record, not the disk). A folder that
        // can't be read keeps what it had.
        let mut before = first.clone();
        before.get_mut(&key(&with)).unwrap().has = false;
        before.insert(key(&gone), FolderCover { mtime: 1, has: true });
        let again = folder_covers(&albums, &tracks, &before);
        assert!(!again[&key(&with)].has);
        assert!(again[&key(&gone)].has);

        // A folder whose time moved is looked in again.
        before.get_mut(&key(&with)).unwrap().mtime -= 1;
        assert!(folder_covers(&albums, &tracks, &before)[&key(&with)].has);

        // An album with embedded art is shown with it: its folder isn't looked in.
        let mut art = tracks.clone();
        art[0].has_cover = true;
        assert!(!folder_covers(&group_albums(&art), &art, &HashMap::new()).contains_key(&key(&with)));
        let _ = std::fs::remove_dir_all(&root);
    }

    /// An iPhone's index saved before an update moved the app's folder: its tracks (a CUE
    /// sheet's and an archive's too) and its folders' covers are where the music is now, in one
    /// library folder, and the scan finds the files it knows.
    #[cfg(unix)]
    #[test]
    fn an_index_follows_the_iphone_app_folder() {
        let (was, now) = ("/var/mobile/Containers/Data/Application/OLD-ID/Documents", "/var/mobile/Containers/Data/Application/NEW-ID/Documents");
        let track = |path: String| TrackInfo {
            path,
            title: "One".into(),
            artist: Some("X".into()),
            album_artist: None,
            album: Some("Y".into()),
            genre: None,
            year: None,
            track_number: None,
            disc_number: None,
            duration: 1.0,
            sample_rate: 44_100,
            bits: Some(16),
            channels: 2,
            format: "FLAC".into(),
            lossless: true,
            has_cover: true,
            size: 7,
            mtime: 9,
            scanner: library::SCANNER,
        };
        let names = ["Музыка/1.flac", "Rip/Image.flac#cue:0-300", "Box.zip/Disc 1/01.flac"];
        let index = |at: &str| Persisted {
            folders: vec![at.to_string()],
            tracks: names.iter().map(|n| track(format!("{at}/{n}"))).collect(),
            folder_covers: HashMap::from([(format!("{at}/Музыка"), FolderCover { mtime: 5, has: true })]),
            ..Default::default()
        };
        let paths = |p: &Persisted| p.tracks.iter().map(|t| t.path.clone()).collect::<Vec<_>>();
        let here = index(now);
        let moved = index(was).moved_to(Path::new(now));
        assert_eq!(paths(&moved), paths(&here));
        assert_eq!(moved.folder_covers, here.folder_covers);
        // (What the scan knows a file by, beside its path.)
        assert!(moved.tracks.iter().all(|t| (t.size, t.mtime) == (7, 9)));
        assert!(group_albums(&moved.tracks)[0].cover_track.as_deref().is_some_and(|c| c.starts_with(now)));
        // Nothing has moved: the index stays as it was.
        assert_eq!(paths(&index(now).moved_to(Path::new(now))), paths(&here));
    }

    /// An index saved before folder covers were kept still loads (none known until the scan).
    #[test]
    fn an_older_index_loads_without_folder_covers() {
        let saved: Persisted = serde_json::from_str(r#"{"folders":["/m"],"tracks":[]}"#).unwrap();
        assert!(saved.folder_covers.is_empty());
    }

    fn picture(side: u32, png: bool) -> Vec<u8> {
        let img = image::RgbImage::from_fn(side, side, |x, y| image::Rgb([(x % 256) as u8, (y % 256) as u8, 90]));
        let mut out = std::io::Cursor::new(Vec::new());
        img.write_to(&mut out, if png { image::ImageFormat::Png } else { image::ImageFormat::Jpeg }).unwrap();
        out.into_inner()
    }

    fn side(path: &Path) -> u32 {
        let (w, h) = image::image_dimensions(path).unwrap();
        w.max(h)
    }

    fn temp(name: &str) -> PathBuf {
        let d = std::env::temp_dir().join(format!("bitspring-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&d);
        std::fs::create_dir_all(&d).unwrap();
        d
    }

    /// The cache keeps an embedded cover as the grid shows it, not whole; one already small
    /// stays as it is; one kept is not made again.
    #[test]
    fn a_cover_is_kept_as_the_grids_copy() {
        let dir = temp("keep-cover");
        let big = keep_cover(&dir, "aa", "image/png", &picture(1500, true)).unwrap();
        assert_eq!(big, dir.join("aa.jpg"));
        assert_eq!(side(&big), SMALL_COVER);
        let small = keep_cover(&dir, "bb", "image/png", &picture(300, true)).unwrap();
        assert_eq!((small.file_name().unwrap().to_str().unwrap(), side(&small)), ("bb.png", 300));
        // A grid copy of a folder picture made before goes: the embedded one is shown now.
        std::fs::create_dir_all(dir.join("small")).unwrap();
        std::fs::write(dir.join("small/cc.jpg"), b"x").unwrap();
        keep_cover(&dir, "cc", "image/jpeg", &picture(600, false)).unwrap();
        assert!(!dir.join("small/cc.jpg").exists());
        // Already kept: left alone (here a different picture would make a different file).
        assert_eq!(keep_cover(&dir, "aa", "image/png", &picture(200, true)), Some(big.clone()));
        assert_eq!(side(&big), SMALL_COVER);
        let names: Vec<_> = std::fs::read_dir(&dir).unwrap().map(|e| e.unwrap().file_name()).collect();
        assert!(!names.iter().any(|n| n.to_string_lossy().ends_with(".part")), "{names:?}");
        let _ = std::fs::remove_dir_all(&dir);
    }

    /// An older version's covers kept whole become grid copies once: the grid's copy of one
    /// when it was made, else one made now; small ones and other files stay.
    #[test]
    fn covers_kept_whole_are_shrunk_once() {
        let dir = temp("shrink-whole");
        std::fs::create_dir_all(dir.join("small")).unwrap();
        std::fs::write(dir.join("a1.png"), picture(1200, true)).unwrap();
        std::fs::write(dir.join("small/a1.jpg"), picture(512, false)).unwrap();
        std::fs::write(dir.join("b2.jpg"), picture(2000, false)).unwrap();
        std::fs::write(dir.join("c3.jpg"), picture(400, false)).unwrap();
        // a folder picture's grid copy (no cached cover of its own) stays where it is
        std::fs::write(dir.join("small/d4.jpg"), picture(512, false)).unwrap();
        // a grid copy older than the cover (made from a folder picture before) is not it
        std::fs::write(dir.join("f6.jpg"), picture(700, false)).unwrap();
        std::fs::write(dir.join("small/f6.jpg"), picture(100, false)).unwrap();
        let long_ago = std::time::SystemTime::now() - std::time::Duration::from_secs(3600);
        std::fs::File::options().write(true).open(dir.join("small/f6.jpg")).unwrap().set_modified(long_ago).unwrap();
        // a PNG an older version named .jpg (the track said nothing of its type)
        std::fs::write(dir.join("a7.jpg"), picture(900, true)).unwrap();
        assert!(shrink_whole_covers(&dir));
        assert_eq!(side(&dir.join("f6.jpg")), SMALL_COVER);
        assert_eq!(image::image_dimensions(dir.join("a7.jpg")).unwrap(), (SMALL_COVER, SMALL_COVER));
        assert!(!dir.join("a1.png").exists());
        assert!(!dir.join("small/a1.jpg").exists());
        assert_eq!(side(&dir.join("a1.jpg")), 512);
        assert_eq!(side(&dir.join("b2.jpg")), SMALL_COVER);
        assert_eq!(side(&dir.join("c3.jpg")), 400);
        assert!(dir.join("small/d4.jpg").is_file());
        assert_eq!(cached_cover_ids(Some(&dir)), ["a1", "a7", "b2", "c3", "f6"].map(String::from).into());
        // Done once: a whole cover put there afterwards is not looked at.
        std::fs::write(dir.join("e5.jpg"), picture(900, false)).unwrap();
        assert!(!shrink_whole_covers(&dir));
        assert_eq!(side(&dir.join("e5.jpg")), 900);
        let _ = std::fs::remove_dir_all(&dir);
    }

    /// A scan's threads keeping one album's cover at once: one copy, made whole.
    #[test]
    fn one_cover_kept_by_many_threads_at_once() {
        let dir = temp("keep-at-once");
        let big = picture(1500, false);
        let kept: Vec<_> = std::thread::scope(|s| {
            let all: Vec<_> = (0..8).map(|_| s.spawn(|| keep_cover(&dir, "ab", "image/jpeg", &big))).collect();
            all.into_iter().map(|t| t.join().unwrap()).collect()
        });
        assert!(kept.iter().all(|k| k.as_deref() == Some(dir.join("ab.jpg").as_path())), "{kept:?}");
        assert_eq!(side(&dir.join("ab.jpg")), SMALL_COVER);
        assert_eq!(std::fs::read_dir(&dir).unwrap().count(), 1);
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn only_the_newest_whole_covers_stay() {
        let dir = temp("keep-newest");
        let now = std::time::SystemTime::now();
        for i in 0..5u64 {
            let f = dir.join(format!("{i}.jpg"));
            std::fs::write(&f, b"x").unwrap();
            let at = now - std::time::Duration::from_secs(100 - i * 10);
            std::fs::File::options().write(true).open(&f).unwrap().set_modified(at).unwrap();
        }
        keep_newest(&dir, 2);
        let mut left: Vec<_> = std::fs::read_dir(&dir).unwrap().map(|e| e.unwrap().file_name().into_string().unwrap()).collect();
        left.sort();
        assert_eq!(left, ["3.jpg", "4.jpg"]);
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_cue_tracks_art_is_in_its_image() {
        let track = hifi_engine::cue::track_path("/m/Album/image.flac", hifi_engine::cue::Range { start: 17266, end: None });
        assert_eq!(cover_source(&track), Path::new("/m/Album/image.flac"));
        assert_eq!(cover_source("/m/Album/01.flac"), Path::new("/m/Album/01.flac"));
    }

    /// A real 4000 px cover, when the test machine has the music drive (timing in release builds).
    #[test]
    fn real_cover() {
        let path = "/Volumes/SSD/music/Dire Straits - 1988 - Money For Nothing (2022 Remaster) (24bit-192kHz)/folder.jpg";
        let Ok(bytes) = std::fs::read(path) else { return };
        let t = std::time::Instant::now();
        let small = shrink_cover(&bytes).unwrap();
        eprintln!("{} KB -> {} KB in {:?}", bytes.len() / 1024, small.len() / 1024, t.elapsed());
        let img = image::load_from_memory(&small).unwrap();
        assert_eq!(img.width().max(img.height()), 512);
    }
}

#[derive(Serialize)]
pub struct TagFailure {
    path: String,
    error: String,
}

/// Tell the window the library changed (a scan started or ended, new measurements): it then
/// asks for the library's state, rather than asking every second whether anything happened.
pub(crate) fn changed_event(app: &AppHandle) {
    use tauri::Emitter;
    let _ = app.emit("library", ());
}

/// Write tags into library files (each its own change), then rescan so the library shows
/// them. Returns the files that failed and why; those are left as they were.
#[tauri::command(async)]
pub fn edit_tags(app: AppHandle, lib: State<'_, Library>, edits: Vec<(String, hifi_engine::tags::TagEdit)>) -> Vec<TagFailure> {
    let known = lib.known_paths();
    let mut failed = Vec::new();
    for (path, edit) in edits {
        let result = if !known.contains(&path) {
            Err(anyhow::anyhow!("not in the library"))
        } else {
            hifi_engine::tags::write(Path::new(&path), &edit)
        };
        if let Err(e) = result {
            failed.push(TagFailure { path, error: format!("{e:#}") });
        }
    }
    lib.rescan(app);
    failed
}

/// What the phone remote shows of a track in the queue.
pub struct QueuedTrack {
    pub title: String,
    pub artist: Option<String>,
    pub duration: f64,
    pub album_id: String,
}

impl Library {
    /// Library tracks among `paths`, by path.
    pub fn tracks_by_path(&self, paths: &[String]) -> std::collections::HashMap<String, QueuedTrack> {
        let g = self.0.lock().unwrap();
        let wanted: std::collections::HashSet<&str> = paths.iter().map(String::as_str).collect();
        let mut out = std::collections::HashMap::new();
        for (i, t) in g.tracks.iter().enumerate() {
            if wanted.contains(t.path.as_str()) {
                let album_id = g.albums.iter().find(|a| a.tracks.contains(&i)).map(|a| a.id.clone()).unwrap_or_default();
                out.insert(t.path.clone(), QueuedTrack { title: t.title.clone(), artist: t.artist.clone(), duration: t.duration, album_id });
            }
        }
        out
    }

    /// The paths of the album `path` belongs to, itself included. Empty when it isn't a
    /// library track.
    pub fn album_of(&self, path: &str) -> Vec<String> {
        let g = self.0.lock().unwrap();
        let Some(i) = g.tracks.iter().position(|t| t.path == path) else { return Vec::new() };
        match g.albums.iter().find(|a| a.tracks.contains(&i)) {
            Some(a) => a.tracks.iter().filter_map(|&j| g.tracks.get(j)).map(|t| t.path.clone()).collect(),
            None => vec![path.to_string()],
        }
    }

    /// Every album: its id and its tracks' paths.
    pub fn albums_with_paths(&self) -> Vec<(String, Vec<String>)> {
        let g = self.0.lock().unwrap();
        g.albums.iter().map(|a| (a.id.clone(), a.tracks.iter().filter_map(|&i| g.tracks.get(i)).map(|t| t.path.clone()).collect())).collect()
    }

    /// A library of these tracks, for tests.
    #[cfg(test)]
    pub fn of(tracks: Vec<TrackInfo>) -> Self {
        let lib = Library::default();
        {
            let mut g = lib.0.lock().unwrap();
            g.albums = Arc::new(group_albums(&tracks));
            g.tracks = Arc::new(tracks);
        }
        lib
    }

    /// Every track path in the library (what the remote may ask to play).
    pub fn known_paths(&self) -> std::collections::HashSet<String> {
        self.0.lock().unwrap().tracks.iter().map(|t| t.path.clone()).collect()
    }
}

#[tauri::command]
pub fn library_status(lib: State<'_, Library>) -> LibraryStatus {
    lib.status()
}

#[tauri::command(async)]
pub fn library_albums(app: AppHandle, lib: State<'_, Library>) -> Vec<AlbumDto> {
    let (albums, tracks, folder_covers) = {
        let g = lib.0.lock().unwrap();
        (g.albums.clone(), g.tracks.clone(), g.folder_covers.clone())
    };
    let cached = cached_cover_ids(covers_dir(&app).as_deref());
    albums
        .iter()
        .map(|a| AlbumDto {
            // (Nothing on the disk is looked at here but the cache's own folder: see folder_covers.)
            has_cover: a.cover_track.is_some()
                || cached.contains(&a.id)
                || a.tracks.first().is_some_and(|&i| {
                    album_folder(&tracks[i].path).and_then(|d| folder_covers.get(&d)).is_some_and(|c| c.has)
                }),
            track_count: a.tracks.len(),
            album: a.clone(),
        })
        .collect()
}

#[tauri::command(async)]
pub fn library_tracks(lib: State<'_, Library>) -> Vec<TrackDto> {
    let (albums, tracks) = {
        let g = lib.0.lock().unwrap();
        (g.albums.clone(), g.tracks.clone())
    };
    let mut owner: HashMap<usize, &str> = HashMap::new();
    for a in albums.iter() {
        for &i in &a.tracks {
            owner.insert(i, &a.id);
        }
    }
    tracks
        .iter()
        .enumerate()
        .map(|(i, t)| TrackDto {
            album_id: owner.get(&i).unwrap_or(&"").to_string(),
            hi_res: t.hi_res(),
            tags_editable: hifi_engine::tags::can_edit_track(t),
            track: t.clone(),
        })
        .collect()
}

impl Library {
    fn add_folder(&self, app: AppHandle, path: String) -> LibraryStatus {
        {
            let mut g = self.0.lock().unwrap();
            if !g.folders.contains(&path) {
                // Made now, while the open panel's permission is live: the only moment it can be.
                if let Some(b) = crate::bookmarks::create(&path) {
                    g.bookmarks.insert(path.clone(), b);
                }
                g.folders.push(path.clone());
            }
            // Adding a folder asks for it to be scanned: it can't stay skipped as well.
            g.skipped.retain(|s| *s != path);
        }
        self.changed(app)
    }
}

#[tauri::command]
pub fn library_add_folder(app: AppHandle, lib: State<'_, Library>, path: String) -> LibraryStatus {
    lib.add_folder(app, path)
}

/// Android: choose a folder in the system's own picker and add it to the library. None: the
/// picker was closed without a choice. Files are then read by path under the audio
/// permission, so a folder that isn't on the phone's storage or a card (a cloud drive) is
/// refused.
#[tauri::command(async)]
pub fn library_pick_folder(app: AppHandle, lib: State<'_, Library>) -> Result<Option<LibraryStatus>, UserError> {
    #[cfg(target_os = "android")]
    {
        let Some(uri) = crate::android_media::pick_folder(None) else { return Ok(None) };
        let path = crate::android_media::storage_root()
            .and_then(|root| crate::folders::tree_uri_path(&uri, Path::new(&root)))
            .filter(|p| p.is_dir())
            .ok_or(UserError::FolderNotOnDevice)?;
        // (the picker's grant was kept: its CUE sheets can be read now)
        lib.0.lock().unwrap().granted = crate::android_media::granted_folders();
        Ok(Some(lib.add_folder(app, path.to_string_lossy().into_owned())))
    }
    #[cfg(not(target_os = "android"))]
    {
        let _ = (app, lib);
        Ok(None)
    }
}

/// Android: give the app a library folder (`path`) in the system's folder picker, opened at it,
/// so the CUE sheets Android hides there can be read; then scan again. None: the picker was
/// closed without a choice. Whatever folder is chosen is kept: it counts for the folders it
/// holds.
#[tauri::command(async)]
pub fn library_allow_folder(app: AppHandle, lib: State<'_, Library>, path: String) -> Option<LibraryStatus> {
    #[cfg(target_os = "android")]
    {
        crate::android_media::pick_folder(Some(&path))?;
        lib.0.lock().unwrap().granted = crate::android_media::granted_folders();
        lib.rescan(app);
        Some(lib.status())
    }
    #[cfg(not(target_os = "android"))]
    {
        let _ = (app, lib, path);
        None
    }
}

#[tauri::command]
pub fn library_remove_folder(app: AppHandle, lib: State<'_, Library>, path: String) -> LibraryStatus {
    {
        let mut g = lib.0.lock().unwrap();
        // A phone's own folders stay; they can be skipped instead.
        if g.fixed.contains(&path) {
            drop(g);
            return lib.status();
        }
        g.folders.retain(|f| *f != path);
        g.bookmarks.remove(&path);
        let Inner { skipped, folders, .. } = &mut *g;
        crate::folders::drop_orphans(skipped, folders);
    }
    lib.changed(app)
}

/// Leave a folder, with everything in it, out of the library.
#[tauri::command]
pub fn library_skip_folder(app: AppHandle, lib: State<'_, Library>, path: String) -> LibraryStatus {
    {
        let mut g = lib.0.lock().unwrap();
        if !g.skipped.contains(&path) {
            g.skipped.push(path);
        }
    }
    lib.changed(app)
}

/// Scan a skipped folder again.
#[tauri::command]
pub fn library_unskip_folder(app: AppHandle, lib: State<'_, Library>, path: String) -> LibraryStatus {
    lib.0.lock().unwrap().skipped.retain(|s| *s != path);
    lib.changed(app)
}

/// The folders holding library tracks right inside `path`, or the library's own folders when
/// there is none: what "Skip a folder" lets the user walk through.
#[tauri::command(async)]
pub fn library_subfolders(lib: State<'_, Library>, path: Option<String>) -> Vec<crate::folders::Subfolder> {
    let (tracks, folders) = {
        let g = lib.0.lock().unwrap();
        (g.tracks.clone(), g.folders.clone())
    };
    match path {
        Some(p) => crate::folders::subfolders(&tracks, Path::new(&p)),
        None => crate::folders::roots(&tracks, &folders),
    }
}

#[tauri::command]
pub fn library_rescan(app: AppHandle, lib: State<'_, Library>) -> LibraryStatus {
    {
        let mut g = lib.0.lock().unwrap();
        g.recheck = true;
        g.recheck_covers = true;
    }
    lib.rescan(app);
    lib.status()
}

/// Copy files picked from the Files app into the library folder (the picker hands us
/// temporary copies that iOS deletes later). Returns the kept copies, in the given order.
#[tauri::command(async)]
pub fn import_files(app: AppHandle, lib: State<'_, Library>, paths: Vec<String>) -> Result<Vec<String>, UserError> {
    let dir = PathBuf::from(music_dir(&app).ok_or(UserError::NoAppFolder)?);
    let mut kept = Vec::new();
    for p in paths.iter().map(PathBuf::from) {
        let Some(name) = p.file_name() else { continue };
        if p.starts_with(&dir) {
            kept.push(p.to_string_lossy().into_owned());
            continue;
        }
        let size = std::fs::metadata(&p).map(|m| m.len()).ok();
        // The same file imported twice is kept once; a different file with the same name
        // gets a number.
        let stem = p.file_stem().map(|s| s.to_string_lossy().into_owned()).unwrap_or_default();
        let ext = p.extension().map(|e| format!(".{}", e.to_string_lossy())).unwrap_or_default();
        let mut target = dir.join(name);
        let mut n = 2;
        while target.exists() && std::fs::metadata(&target).map(|m| m.len()).ok() != size {
            target = dir.join(format!("{stem} {n}{ext}"));
            n += 1;
        }
        if !target.exists() {
            std::fs::copy(&p, &target).map_err(|e| UserError::CopyFailed { name: name.to_string_lossy().into_owned(), detail: e.to_string() })?;
            let _ = std::fs::remove_file(&p);
        }
        kept.push(target.to_string_lossy().into_owned());
    }
    lib.rescan(app);
    Ok(kept)
}
