//! All of the listener's settings as one file they keep where they like, and back: the Linux
//! app's Settings → Backup (4PDA asked it of the Android app: an update or a move to a new
//! computer took the EQ presets and the library's folders with it).
//!
//! The file is the Android app's (SettingsBackup.kt), so either reads the other's: format
//! "bitspring-settings", version 1, the app's version that saved it, `files` by name and the
//! library's folder lists. What it holds: the app's own settings (`ui-settings.json`: the page
//! keeps them in its web view, and hands them over as one object, see uiBackup.ts), the EQ
//! presets (`eq.json`), the playlists (`playlists.json`) and the library's folders, added and
//! skipped (from `library.json`, without its index of the tracks: the library scans them again).
//! Never the passwords and sign-ins (the system's keyring), nor what the app only measured or
//! found (loudness, quality, rip checks): those are made again.
//!
//! Restoring goes through the next start: [`stage`] leaves the file beside the stores, the app
//! starts again, and [`apply_staged`] puts it in place before the stores are loaded
//! (`apply_at_start`, first thing in the Tauri app's setup), so nothing still running can write
//! its old settings over it. The library's lists wait beside its index for its load
//! (`library-restore.json`, library.rs), and the page's own settings for the page
//! (`settings_backup_take_ui`, before it reads any of them).

use std::collections::BTreeMap;
use std::fs;
use std::io::{self, Read};
use std::path::{Component, Path, PathBuf};

use hifi_engine::UserError;
use serde::Deserialize;
use serde_json::{Value, json};
use tauri::{AppHandle, Manager};

pub const FORMAT: &str = "bitspring-settings";
pub const VERSION: u64 = 1;

/// Bigger than a backup is let be: the same bound on saving it and on reading it back.
pub const MAX_BYTES: u64 = 16 << 20;

/// Waits beside the stores for the next start ([`apply_staged`]).
const STAGED: &str = "settings-restore.json";

/// Beside the library's index: the backup's folder lists, for the library's next load to take
/// in place of its own (library.rs `Restore`), the index of tracks left as it is.
#[cfg_attr(any(native_shell, mobile), allow(dead_code))]
const LIBRARY_RESTORE: &str = "library-restore.json";

/// Beside the stores: the backup's settings of the page's own, `{"settings": ...}`, until the
/// page takes them (`settings_backup_take_ui`).
const UI_RESTORE: &str = "ui-settings-restore.json";

/// The app's own settings, as a backup names them.
const UI: &str = "ui-settings.json";

/// The core's stores a backup holds whole, by their names in the data folder.
const STORES: [&str; 2] = ["eq.json", "playlists.json"];

/// What a backup file holds, read: `files` by name (None: there was none, so none after a
/// restore either), and the library's `folders` and `skipped` (folders None: the backup has none).
#[derive(Debug)]
pub struct Backup {
    pub app: String,
    pub files: BTreeMap<String, Option<Value>>,
    pub folders: Option<Vec<String>>,
    pub skipped: Vec<String>,
}

impl Backup {
    /// Nothing in it (a file of this format with no settings).
    pub fn is_empty(&self) -> bool {
        self.files.values().all(Option::is_none) && self.folders.is_none()
    }
}

/// Whether a part of a backup is what its reader needs: one that doesn't fit would be set aside
/// by the core at its next start, after the good file it replaced.
fn fits(name: &str, v: &Value) -> bool {
    let text = |v: &Value, key: &str| v.get(key).is_some_and(Value::is_string);
    let number = |v: &Value, key: &str| v.get(key).is_some_and(|n| n.is_i64() || n.is_u64());
    match name {
        UI => v.is_object(),
        // EqFile: its presets, each with an id and a name.
        "eq.json" => {
            v.is_object()
                && v.get("presets").is_none_or(|p| p.as_array().is_some_and(|ps| ps.iter().all(|p| p.is_object() && text(p, "id") && text(p, "name"))))
        }
        // Playlists: a list of them, each with an id, a name, when made and changed, its entries.
        // (The whole is checked by the core's own reader too: `backup_reads`.)
        "playlists.json" => v.as_array().is_some_and(|ls| {
            ls.iter().all(|l| {
                l.is_object() && text(l, "id") && text(l, "name") && number(l, "created") && number(l, "updated") && l.get("entries").is_some_and(Value::is_array)
            })
        }),
        _ => false,
    }
}

/// Of the library's index, only its folder lists (the tracks are skipped as they are read).
#[derive(Deserialize, Default)]
struct Lists {
    #[serde(default)]
    folders: Vec<String>,
    #[serde(default)]
    skipped: Vec<String>,
}

fn too_big() -> io::Error {
    io::Error::other("the settings are too big for one file")
}

/// The backup of what is in `dir` (the app's data folder) now, with the app's own settings `ui`
/// (an object), by `version` of the app. Fails when a file that is there can't be read, or the
/// whole is too big to read back: a backup that leaves something out mustn't be taken for a
/// whole one.
pub fn pack(dir: &Path, ui: &Value, version: &str) -> io::Result<String> {
    if !fits(UI, ui) {
        return Err(io::Error::other(format!("{UI} is not what it should be")));
    }
    // (Before any is read: a store far too big mustn't be held whole to find that out.)
    let on_disk: u64 = STORES.iter().map(|n| fs::metadata(dir.join(n)).map_or(0, |m| m.len())).sum();
    if on_disk + ui.to_string().len() as u64 > MAX_BYTES {
        return Err(too_big());
    }
    let mut files = serde_json::Map::new();
    files.insert(UI.into(), ui.clone());
    for name in STORES {
        let e = read_json(&dir.join(name))?;
        if let Some(e) = &e
            && !fits(name, e)
        {
            return Err(io::Error::other(format!("{name} is not what it should be")));
        }
        files.insert(name.into(), e.unwrap_or(Value::Null));
    }
    let library = read_lists(&dir.join("library.json"))?.unwrap_or_default();
    let out = json!({
        "format": FORMAT,
        "version": VERSION,
        "app": version,
        "files": files,
        "library": { "folders": library.folders, "skipped": library.skipped },
    });
    let text = out.to_string();
    if text.len() as u64 > MAX_BYTES {
        return Err(too_big());
    }
    Ok(text)
}

/// `text` as a backup; None when it is not one (another file picked, a newer format, or a part
/// of it not what it should be: nothing of such a file is put in place).
pub fn read(text: &str) -> Option<Backup> {
    let v: Value = serde_json::from_str(text).ok()?;
    let o = v.as_object()?;
    if o.get("format")?.as_str()? != FORMAT {
        return None;
    }
    if o.get("version")?.as_u64()? > VERSION {
        return None;
    }
    let mut files = BTreeMap::new();
    // (Files it doesn't know are left out: a newer app's, or put in by hand.)
    for (name, e) in o.get("files").and_then(Value::as_object).into_iter().flatten() {
        if name != UI && !STORES.contains(&name.as_str()) {
            continue;
        }
        let part = match e {
            Value::Null => None,
            e if fits(name, e) => Some(e.clone()),
            _ => return None,
        };
        files.insert(name.clone(), part);
    }
    let (folders, skipped) = match o.get("library") {
        None => (None, Vec::new()),
        Some(l) => {
            let l = l.as_object()?;
            let folders = strings(l.get("folders")?)?;
            let skipped = match l.get("skipped") {
                Some(s) => strings(s)?,
                None => Vec::new(),
            };
            // (Only folders this computer can name: a phone's, a hand-edited "/" or "..", would
            // be walked at every start.)
            (Some(folders.into_iter().filter(|f| on_this_system(f)).collect()), skipped.into_iter().filter(|f| on_this_system(f)).collect())
        }
    };
    Some(Backup { app: o.get("app").and_then(Value::as_str).unwrap_or_default().to_string(), files, folders, skipped })
}

/// A folder this system can name as it is: a whole path (Linux: from "/"), not a root, with no
/// ".." in it.
fn on_this_system(path: &str) -> bool {
    let p = Path::new(path);
    p.is_absolute() && p.parent().is_some() && !p.components().any(|c| c == Component::ParentDir)
}

/// Every file of `backup` reads as the core reads its own ([`read`] checks their shape only):
/// one that wouldn't is set aside at the next start, its settings gone.
pub fn backup_reads(backup: &Backup) -> bool {
    backup.files.iter().all(|(name, e)| e.as_ref().is_none_or(|e| crate::store_reads(name.clone(), e.to_string())))
}

/// `text`, a file the listener picked, read whole: at most [`MAX_BYTES`] of it (a bigger one is
/// no backup, and is refused before it is read).
fn read_file(path: &Path) -> io::Result<String> {
    let file = fs::File::open(path)?;
    if file.metadata()?.len() > MAX_BYTES {
        return Err(io::Error::other("the file is too big for a settings backup"));
    }
    let mut bytes = Vec::new();
    // (And as it is read: a file that grows meanwhile, or reports no size.)
    file.take(MAX_BYTES + 1).read_to_end(&mut bytes)?;
    if bytes.len() as u64 > MAX_BYTES {
        return Err(io::Error::other("the file is too big for a settings backup"));
    }
    String::from_utf8(bytes).map_err(|_| io::Error::other("the file is not text"))
}

/// Leave `text` (a backup [`read`] took) in `dir` for the next start to put in place.
pub fn stage(dir: &Path, text: &str) -> io::Result<()> {
    write_atomically(&dir.join(STAGED), text)
}

/// At start, before anything reads the settings: the backup [`stage`] left, put in place (a file
/// it had none of goes). The library's folder lists wait for its load ([`LIBRARY_RESTORE`]), the
/// page's own settings for the page ([`UI_RESTORE`]). All of it or none: every file is written
/// beside its place first, and only when all are there do they take their places (a full disk
/// leaves the settings as they were, not half restored). The staged file goes either way: one
/// that can't be read or put in place is let go, not tried again over what is changed after.
/// True when settings were restored; an error when they couldn't be. (Only the Tauri app on a
/// computer stages and restores so: the phones' and the native shells' apps have their own.)
#[cfg_attr(any(native_shell, mobile), allow(dead_code))]
pub fn apply_staged(dir: &Path) -> io::Result<bool> {
    let staged = dir.join(STAGED);
    if !staged.exists() {
        return Ok(false);
    }
    let result = apply(dir, &staged);
    let _ = fs::remove_file(&staged);
    result
}

#[cfg_attr(any(native_shell, mobile), allow(dead_code))]
fn apply(dir: &Path, staged: &Path) -> io::Result<bool> {
    let Some(backup) = fs::read_to_string(staged).ok().as_deref().and_then(read) else {
        return Ok(false);
    };
    // Each file's place and what goes there (None: it goes).
    let mut writes: Vec<(PathBuf, Option<String>)> = Vec::new();
    for (name, value) in &backup.files {
        if name == UI {
            // (Its "none" too: the page then keeps none of its own.)
            writes.push((dir.join(UI_RESTORE), Some(json!({ "settings": value }).to_string())));
        } else {
            writes.push((dir.join(name), value.as_ref().map(Value::to_string)));
        }
    }
    if let Some(folders) = &backup.folders {
        writes.push((dir.join(LIBRARY_RESTORE), Some(json!({ "folders": folders, "skipped": backup.skipped }).to_string())));
    }
    let mut steps = Steps::default();
    if let Err(e) = steps.put_in_place(&writes) {
        steps.undo();
        return Err(e);
    }
    for (old, _) in &steps.aside {
        let _ = fs::remove_file(old);
    }
    Ok(true)
}

/// How far a restore got: the new files written beside their places (and where they go), the
/// files there before moved aside (and where they were), and the new ones in their places.
#[cfg_attr(any(native_shell, mobile), allow(dead_code))]
#[derive(Default)]
struct Steps {
    ready: Vec<(PathBuf, PathBuf)>,
    aside: Vec<(PathBuf, PathBuf)>,
    placed: Vec<PathBuf>,
}

#[cfg_attr(any(native_shell, mobile), allow(dead_code))]
impl Steps {
    /// The new files written beside their places; then each file there now moved aside (kept
    /// until the end), then the new ones put in place.
    fn put_in_place(&mut self, writes: &[(PathBuf, Option<String>)]) -> io::Result<()> {
        for (file, text) in writes {
            let Some(text) = text else { continue };
            if let Some(d) = file.parent() {
                fs::create_dir_all(d)?;
            }
            let tmp = beside(file, "restore-tmp");
            self.ready.push((tmp.clone(), file.clone()));
            fs::write(&tmp, text)?;
        }
        for (file, _) in writes {
            if !file.exists() {
                continue;
            }
            let old = beside(file, "restore-old");
            let _ = fs::remove_file(&old);
            fs::rename(file, &old).map_err(|e| io::Error::new(e.kind(), format!("can't move {} aside: {e}", name_of(file))))?;
            self.aside.push((old, file.clone()));
        }
        for (tmp, file) in &self.ready {
            fs::rename(tmp, file).map_err(|e| io::Error::new(e.kind(), format!("can't put {} in place: {e}", name_of(file))))?;
            self.placed.push(file.clone());
        }
        Ok(())
    }

    /// Anything failing on the way puts back what was there.
    fn undo(&self) {
        for (tmp, _) in &self.ready {
            let _ = fs::remove_file(tmp);
        }
        for file in &self.placed {
            let _ = fs::remove_file(file);
        }
        for (old, file) in &self.aside {
            let _ = fs::rename(old, file);
        }
    }
}

/// "eq.json" → "eq.json.<what>", in the same folder.
fn beside(file: &Path, what: &str) -> PathBuf {
    let mut name = file.file_name().unwrap_or_default().to_os_string();
    name.push(".");
    name.push(what);
    file.with_file_name(name)
}

fn name_of(file: &Path) -> String {
    file.file_name().unwrap_or_default().to_string_lossy().into_owned()
}

/// The index's folder lists; None when there is no index. Read as a stream: the tracks of a
/// large library are never held. Fails when it is there and can't be read.
fn read_lists(file: &Path) -> io::Result<Option<Lists>> {
    let f = match fs::File::open(file) {
        Ok(f) => f,
        Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(None),
        Err(e) => return Err(e),
    };
    serde_json::from_reader(io::BufReader::new(f)).map(Some).map_err(|e| io::Error::other(format!("{} can't be read: {e}", name_of(file))))
}

/// A file's JSON; None when there is no such file. Fails when it is there and can't be read.
fn read_json(file: &Path) -> io::Result<Option<Value>> {
    let text = match fs::read_to_string(file) {
        Ok(t) => t,
        Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(None),
        Err(e) => return Err(io::Error::new(e.kind(), format!("{} can't be read: {e}", name_of(file)))),
    };
    serde_json::from_str(&text).map(Some).map_err(|e| io::Error::other(format!("{} can't be read: {e}", name_of(file))))
}

/// A list of strings; None when `v` is anything else.
fn strings(v: &Value) -> Option<Vec<String>> {
    v.as_array()?.iter().map(|s| s.as_str().map(str::to_string)).collect()
}

fn write_atomically(file: &Path, text: &str) -> io::Result<()> {
    if let Some(d) = file.parent() {
        fs::create_dir_all(d)?;
    }
    let tmp = beside(file, "restore-tmp");
    fs::write(&tmp, text)?;
    fs::rename(&tmp, file).inspect_err(|_| {
        let _ = fs::remove_file(&tmp);
    })
}

fn data_dir(app: &AppHandle) -> Result<PathBuf, UserError> {
    app.path().app_data_dir().map_err(UserError::other)
}

/// The Tauri app's start, before the stores are loaded: a backup staged by
/// `settings_backup_restore` put in place. A failure leaves the settings as they were.
#[cfg(all(desktop, not(native_shell)))]
pub fn apply_at_start(app: &AppHandle) {
    let Ok(dir) = app.path().app_data_dir() else { return };
    match apply_staged(&dir) {
        Ok(true) => log::info!("settings restored from a backup"),
        Ok(false) => {}
        Err(e) => log::warn!("settings backup not restored: {e}"),
    }
}

/// Every setting, with the app's own `ui` (the page's: see uiBackup.ts), to the file `path` the
/// save dialog gave. Checked as a restore will check it (a backup that couldn't be restored isn't
/// one). The name it was saved under.
#[tauri::command]
pub async fn settings_backup_save(app: AppHandle, path: String, ui: Value) -> Result<String, UserError> {
    tauri::async_runtime::spawn_blocking(move || {
        let dir = data_dir(&app)?;
        let text = pack(&dir, &ui, &app.package_info().version.to_string()).map_err(UserError::other)?;
        if !read(&text).is_some_and(|b| backup_reads(&b)) {
            return Err(UserError::other("the settings don't read back"));
        }
        let path = PathBuf::from(path);
        fs::write(&path, text).map_err(UserError::other)?;
        Ok(name_of(&path))
    })
    .await
    .map_err(UserError::other)?
}

/// What a restore from the file `path` would be: the version of the app that saved it, or None
/// when it is no backup (another file, a newer format, nothing in it, or a part the core's own
/// readers wouldn't take: a playlist it couldn't read would leave none).
#[derive(serde::Serialize)]
pub struct BackupInfo {
    app: String,
}

#[tauri::command]
pub async fn settings_backup_open(path: String) -> Result<Option<BackupInfo>, UserError> {
    tauri::async_runtime::spawn_blocking(move || {
        let text = read_file(Path::new(&path)).map_err(UserError::other)?;
        Ok(read(&text).filter(|b| !b.is_empty() && backup_reads(b)).map(|b| BackupInfo { app: b.app }))
    })
    .await
    .map_err(UserError::other)?
}

/// The backup in the file `path` in place of the current settings: staged for the next start,
/// then the app starts again (through its exit, which lets go of the DAC). Only the Tauri app on
/// a computer restarts itself: elsewhere this is an error and nothing is staged.
#[tauri::command]
pub async fn settings_backup_restore(app: AppHandle, path: String) -> Result<(), UserError> {
    if cfg!(any(native_shell, mobile)) {
        return Err(UserError::other("restoring settings is the app's own here"));
    }
    let staged = app.clone();
    tauri::async_runtime::spawn_blocking(move || {
        let text = read_file(Path::new(&path)).map_err(UserError::other)?;
        // (Read again, as it is now: the file may have changed since it was looked at.)
        if !read(&text).is_some_and(|b| !b.is_empty() && backup_reads(&b)) {
            return Err(UserError::other("not a settings backup"));
        }
        stage(&data_dir(&staged)?, &text).map_err(UserError::other)
    })
    .await
    .map_err(UserError::other)??;
    #[cfg(not(native_shell))]
    app.request_restart();
    Ok(())
}

/// The page's own settings from the backup restored at this start (`{"settings": ...}`, see
/// uiBackup.ts), once: they are let go of as they are handed over. None when there are none.
#[tauri::command]
pub fn settings_backup_take_ui(app: AppHandle) -> Option<Value> {
    let file = app.path().app_data_dir().ok()?.join(UI_RESTORE);
    let text = fs::read_to_string(&file).ok();
    let _ = fs::remove_file(&file);
    serde_json::from_str::<Value>(&text?).ok().filter(|v| v.get("settings").is_some())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn tmp() -> PathBuf {
        use std::sync::atomic::{AtomicU32, Ordering};
        static N: AtomicU32 = AtomicU32::new(0);
        let d = std::env::temp_dir().join(format!("bitspring-backup-{}-{}", std::process::id(), N.fetch_add(1, Ordering::Relaxed)));
        let _ = fs::remove_dir_all(&d);
        fs::create_dir_all(&d).unwrap();
        d
    }

    /// A computer's data folder, with what a backup holds and what it doesn't.
    fn computer() -> PathBuf {
        let d = tmp();
        fs::write(d.join("eq.json"), r#"{"presets":[{"id":"a","name":"HD 600","bands":[]}]}"#).unwrap();
        fs::write(d.join("playlists.json"), r#"[{"id":"p1","name":"Road","created":1,"updated":2,"entries":[]}]"#).unwrap();
        fs::write(d.join("library.json"), r#"{"folders":["/home/me/Music","/mnt/nas/Hi-Res"],"tracks":[{"path":"/x.flac"}],"skipped":["/home/me/Music/Podcasts"]}"#).unwrap();
        // Not in a backup: what holds sign-ins, and what the app measured.
        fs::write(d.join("network.json"), r#"{"smb":[{"host":"nas"}]}"#).unwrap();
        fs::write(d.join("loudness.json"), "{}").unwrap();
        d
    }

    fn ui() -> Value {
        json!({ "localStorage": { "look": "\"glass\"", "language": "ru", "dspByDevice": { "alsa:Q7:0": { "settings": { "headroom": true } } } } })
    }

    #[test]
    fn a_backup_holds_the_settings_not_the_secrets_nor_the_index() {
        let text = pack(&computer(), &ui(), "0.30.2").unwrap();
        let v: Value = serde_json::from_str(&text).unwrap();
        let names: Vec<&String> = v["files"].as_object().unwrap().keys().collect();
        assert_eq!(names, ["eq.json", "playlists.json", "ui-settings.json"]);
        assert_eq!(v["format"], FORMAT);
        assert_eq!(v["version"], 1);
        assert!(!text.contains("network.json"));
        assert!(!text.contains("/x.flac"));
        let back = read(&text).unwrap();
        assert_eq!(back.app, "0.30.2");
        assert_eq!(back.folders.as_deref(), Some(&["/home/me/Music".to_string(), "/mnt/nas/Hi-Res".to_string()][..]));
        assert_eq!(back.skipped, ["/home/me/Music/Podcasts"]);
        assert!(backup_reads(&back));
    }

    #[test]
    fn restoring_waits_for_the_next_start_then_puts_it_all_in_place() {
        let text = pack(&computer(), &ui(), "0.30.2").unwrap();
        // A new computer: its own library index, no EQ yet.
        let fresh = tmp();
        let index = r#"{"folders":["/home/new/Music"],"tracks":[{"path":"/y.flac"}],"bookmarks":{}}"#;
        fs::write(fresh.join("library.json"), index).unwrap();
        stage(&fresh, &text).unwrap();
        assert!(!fresh.join("eq.json").exists());

        assert!(apply_staged(&fresh).unwrap());
        assert!(!fresh.join(STAGED).exists());
        assert!(fs::read_to_string(fresh.join("eq.json")).unwrap().contains("HD 600"));
        // (The playlists are a list, not an object.)
        assert!(fs::read_to_string(fresh.join("playlists.json")).unwrap().contains("\"Road\""));
        // The page's own settings wait for the page.
        let pending: Value = serde_json::from_str(&fs::read_to_string(fresh.join(UI_RESTORE)).unwrap()).unwrap();
        assert_eq!(pending["settings"], ui());
        // The folder lists wait for the library; the computer's own index isn't touched.
        assert_eq!(fs::read_to_string(fresh.join("library.json")).unwrap(), index);
        let lists: Value = serde_json::from_str(&fs::read_to_string(fresh.join(LIBRARY_RESTORE)).unwrap()).unwrap();
        assert_eq!(lists["folders"].as_array().unwrap().len(), 2);
        assert_eq!(lists["skipped"][0], "/home/me/Music/Podcasts");
        // Once only.
        assert!(!apply_staged(&fresh).unwrap());
    }

    #[test]
    fn what_the_backed_up_computer_had_none_of_goes() {
        // Saved where no playlist was ever made, restored where there are some.
        let src = computer();
        fs::remove_file(src.join("playlists.json")).unwrap();
        let text = pack(&src, &ui(), "0.30.2").unwrap();
        let dest = computer();
        stage(&dest, &text).unwrap();
        apply_staged(&dest).unwrap();
        assert!(!dest.join("playlists.json").exists());
    }

    #[test]
    fn a_store_that_cant_be_read_fails_the_backup() {
        let d = computer();
        fs::write(d.join("eq.json"), "{broken").unwrap();
        assert!(pack(&d, &ui(), "0.30.2").is_err());
        // Nor settings of the page's that aren't an object.
        assert!(pack(&computer(), &json!(["look"]), "0.30.2").is_err());
    }

    #[test]
    fn other_files_are_not_backups() {
        assert!(read(r#"{"format":"hifi-eq","presets":[]}"#).is_none());
        assert!(read("not json").is_none());
        assert!(read(r#"{"format":"bitspring-settings","version":99,"files":{}}"#).is_none());
        // A part of the wrong shape: nothing of it is taken.
        assert!(read(r#"{"format":"bitspring-settings","version":1,"files":{"playlists.json":{"lists":[]}}}"#).is_none());
        assert!(read(r#"{"format":"bitspring-settings","version":1,"files":{"ui-settings.json":[]}}"#).is_none());
        assert!(read(r#"{"format":"bitspring-settings","version":1,"library":{"folders":[1]}}"#).is_none());
        // A playlist or a preset its reader can't take.
        assert!(read(r#"{"format":"bitspring-settings","version":1,"files":{"playlists.json":[{}]}}"#).is_none());
        assert!(read(r#"{"format":"bitspring-settings","version":1,"files":{"playlists.json":[{"id":"p","name":"N","entries":[]}]}}"#).is_none());
        assert!(read(r#"{"format":"bitspring-settings","version":1,"files":{"eq.json":{"presets":[{"id":"a"}]}}}"#).is_none());
        // Only folders this computer can name as they are.
        let lists = read(r#"{"format":"bitspring-settings","version":1,"library":{"folders":["/","Music","/home/me/Music","/home/me/../..","./x"],"skipped":["/home/me/Music/..","/home/me/Music/Old"]}}"#).unwrap();
        assert_eq!(lists.folders.unwrap(), ["/home/me/Music"]);
        assert_eq!(lists.skipped, ["/home/me/Music/Old"]);
        // Files it doesn't know are left out (a newer app's, or put in by hand).
        let b = read(r#"{"format":"bitspring-settings","version":1,"files":{"network.json":{"smb":[]},"eq.json":{"presets":[]}}}"#).unwrap();
        assert_eq!(b.files.keys().collect::<Vec<_>>(), ["eq.json"]);
        assert!(b.folders.is_none());
        assert!(read(r#"{"format":"bitspring-settings","version":1}"#).unwrap().is_empty());
    }

    /// The core's own readers have the last word: a shape [`read`] lets by but a store's reader
    /// wouldn't load (an EQ preset's bands that aren't a list) makes no backup.
    #[test]
    fn a_part_the_core_wouldnt_load_is_no_backup() {
        let b = read(r#"{"format":"bitspring-settings","version":1,"files":{"eq.json":{"presets":[{"id":"a","name":"X","bands":"none"}]}}}"#).unwrap();
        assert!(!backup_reads(&b));
    }

    #[test]
    fn a_restore_that_cant_be_written_whole_changes_nothing() {
        let src = computer();
        fs::write(src.join("eq.json"), r#"{"presets":[{"id":"b","name":"HE-1","bands":[]}]}"#).unwrap();
        let text = pack(&src, &ui(), "0.30.2").unwrap();
        let d = computer();
        let eq = fs::read_to_string(d.join("eq.json")).unwrap();
        let playlists = fs::read_to_string(d.join("playlists.json")).unwrap();
        stage(&d, &text).unwrap();
        // The playlists can't be written (as on a full disk): the EQ, written before them, isn't
        // put in place either.
        fs::create_dir_all(d.join("playlists.json.restore-tmp")).unwrap();
        assert!(apply_staged(&d).is_err());
        assert_eq!(fs::read_to_string(d.join("eq.json")).unwrap(), eq);
        assert_eq!(fs::read_to_string(d.join("playlists.json")).unwrap(), playlists);
        assert!(!d.join("eq.json.restore-tmp").exists());
        assert!(!d.join(LIBRARY_RESTORE).exists());
        assert!(!d.join(UI_RESTORE).exists());
        // Not tried again at the next start, over what is changed meanwhile.
        assert!(!d.join(STAGED).exists());
    }

    #[test]
    fn a_restore_that_stops_half_way_in_place_puts_back_what_was_there() {
        let src = computer();
        fs::write(src.join("eq.json"), r#"{"presets":[{"id":"b","name":"HE-1","bands":[]}]}"#).unwrap();
        let text = pack(&src, &ui(), "0.30.2").unwrap();
        let d = computer();
        let eq = fs::read_to_string(d.join("eq.json")).unwrap();
        let playlists = fs::read_to_string(d.join("playlists.json")).unwrap();
        stage(&d, &text).unwrap();
        // The EQ goes aside, then the playlists can't: what went aside comes back.
        fs::create_dir_all(d.join("playlists.json.restore-old/x")).unwrap();
        assert!(apply_staged(&d).is_err());
        assert_eq!(fs::read_to_string(d.join("eq.json")).unwrap(), eq);
        assert_eq!(fs::read_to_string(d.join("playlists.json")).unwrap(), playlists);
        assert!(!d.join("eq.json.restore-tmp").exists());
        assert!(!d.join("eq.json.restore-old").exists());
        assert!(!d.join(LIBRARY_RESTORE).exists());
        assert!(!d.join(UI_RESTORE).exists());
    }

    #[test]
    fn settings_too_big_are_refused_before_they_are_read() {
        let d = computer();
        fs::File::options().write(true).open(d.join("playlists.json")).unwrap().set_len(MAX_BYTES + 1).unwrap();
        let e = pack(&d, &ui(), "0.30.2").unwrap_err();
        assert!(e.to_string().contains("too big"));
        // And a picked file that big is refused before it is read.
        let e = read_file(&d.join("playlists.json")).unwrap_err();
        assert!(e.to_string().contains("too big"));
    }

    #[test]
    fn a_damaged_staged_file_changes_nothing() {
        let d = computer();
        let before = fs::read_to_string(d.join("eq.json")).unwrap();
        fs::write(d.join(STAGED), "{broken").unwrap();
        assert!(!apply_staged(&d).unwrap());
        assert_eq!(fs::read_to_string(d.join("eq.json")).unwrap(), before);
        assert!(!d.join(STAGED).exists());
        assert!(!d.join(LIBRARY_RESTORE).exists());
    }

    #[test]
    fn the_android_apps_backup_reads_here() {
        // As SettingsBackup.kt writes it: its own settings, a phone's folders.
        let text = r#"{"format":"bitspring-settings","version":1,"app":"0.30.2","files":{"ui-settings.json":{"look":"glass"},"eq.json":{"presets":[]},"playlists.json":null},"library":{"folders":["/storage/emulated/0"],"skipped":[]}}"#;
        let b = read(text).unwrap();
        assert_eq!(b.app, "0.30.2");
        assert_eq!(b.files.len(), 3);
        assert!(b.files["playlists.json"].is_none());
        assert!(backup_reads(&b));
    }
}
