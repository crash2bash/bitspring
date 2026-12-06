//! The native Windows app's updater, on the Tauri app's scheme (apps/desktop/src-tauri/src/
//! update_on.rs): every release carries `latest.json` (and the website a copy per platform),
//! with the version, its notes and, per platform, a download and its minisign signature made
//! with the updater key. Nothing is installed that the key didn't sign.
//!
//! What differs from Tauri's updater, on purpose:
//!
//! - The platform key is the caller's: the native app reads [`WINDOWS_NATIVE`]
//!   (`windows-native-x86_64`), which installed Tauri copies never read (they look up
//!   `windows-x86_64-nsis`, then `windows-x86_64`), as the Swift Mac app read `darwin-swift`.
//! - A feed that has no entry for that key is passed over for the next one (the website's copy
//!   may lag behind GitHub's), where Tauri stops at the first manifest it can read.
//! - The download must start with one of the caller's addresses, and is written to disk only
//!   once its signature checks out, into a folder of its own with a name nobody can guess, and
//!   held open there so that nothing can change or remove it before it runs ([`Staged`]).
//! - The signature must name the version it was signed for (`tauri signer sign --app-version`),
//!   and that must be the version the manifest announces and newer than the running one:
//!   [`verify`]. Tauri's updater takes signatures without one.
//! - Nothing here runs the installer by itself: [`launch`] does, when the app has shut down.
//!
//! As in update_on.rs, a platform's entry may say `changed_in`, the last version that changed
//! it: a copy already there isn't offered the release (scripts/updater-manifest.mjs).

use std::fs;
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::time::Duration;

use base64::Engine as _;
use base64::engine::general_purpose::STANDARD;
use minisign_verify::{PublicKey, Signature};
use serde_json::Value;

/// The native Windows app's (x64) entry in the update manifest.
pub const WINDOWS_NATIVE: &str = "windows-native-x86_64";

/// What the installer is run with: Tauri's updater's own arguments for an NSIS update in its
/// passive mode (tauri-plugin-updater 2.14, `updater_parameters`): a progress bar only (`/P`), an
/// update in place (`/UPDATE`), the app started again when done (`/R`) with no arguments of
/// its own (`/ARGS`, nothing after it). The website's installer (apps/windows/release) takes
/// exactly these, from Tauri copies and from the native app alike.
pub const INSTALLER_ARGS: [&str; 4] = ["/P", "/UPDATE", "/R", "/ARGS"];

/// More than any installer of ours will be: stops a runaway download.
const MAX_INSTALLER: u64 = 1 << 30;

/// More than any manifest will be.
const MAX_MANIFEST: u64 = 1 << 20;

/// What went wrong, in words (the UI shows it after "the update failed: ").
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Error(pub String);

impl std::fmt::Display for Error {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&self.0)
    }
}

impl std::error::Error for Error {}

fn error(e: impl std::fmt::Display) -> Error {
    Error(e.to_string())
}

/// Where and how to look for updates.
#[derive(Debug, Clone, Copy)]
pub struct Feed<'a> {
    /// The manifests' addresses, asked in this order.
    pub endpoints: &'a [&'a str],
    /// This app's key under `platforms` ([`WINDOWS_NATIVE`]).
    pub target: &'a str,
    /// The updater's public key as Tauri's configuration holds it: the minisign `.pub` file's
    /// text, in base64.
    pub public_key: &'a str,
    /// The only addresses a download may start with.
    pub downloads: &'a [&'a str],
}

/// A newer version this app may install.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Release {
    pub version: String,
    pub notes: Option<String>,
    pub date: Option<String>,
    /// The installer.
    pub url: String,
    /// Its minisign signature, as the manifest has it (the `.sig` file's text, in base64).
    pub signature: String,
}

// ---------------------------------------------------------------------------------------------
// The manifest
// ---------------------------------------------------------------------------------------------

/// "0.10.2" → ([0, 10, 2], true). The flag is "a release": "0.3.0-beta.1" sorts before
/// "0.3.0", as in semver. Build metadata ("+…") is ignored. (update_on.rs's `parse`.)
pub fn version_key(v: &str) -> (Vec<u64>, bool) {
    let v = v.trim().trim_start_matches('v').split('+').next().unwrap_or("");
    let (core, pre) = match v.split_once('-') {
        Some((c, _)) => (c, true),
        None => (v, false),
    };
    let mut parts: Vec<u64> = core.split('.').map(|p| p.parse().unwrap_or(0)).collect();
    // "1.0" and "1.0.0" are the same version.
    while parts.len() > 1 && parts.last() == Some(&0) {
        parts.pop();
    }
    (parts, !pre)
}

/// Is `v` a version as a release names one (`0.28.1`, `v0.28.1`, `1.2.3.4`, `0.30.0-beta.1`)?
/// Two to four numbers, then perhaps a pre-release of letters, digits and dots
/// (`^v?\d+(\.\d+){1,3}(-[0-9A-Za-z.]+)?$`), and short. The version becomes part of a folder's
/// and a file's names ([`download`], [`stale_downloads`]): nothing else gets that far.
pub fn valid_version(v: &str) -> bool {
    let v = v.strip_prefix('v').unwrap_or(v);
    if v.is_empty() || v.len() > 64 {
        return false;
    }
    let (core, pre) = match v.split_once('-') {
        Some((c, p)) => (c, Some(p)),
        None => (v, None),
    };
    let numbers: Vec<&str> = core.split('.').collect();
    (2..=4).contains(&numbers.len())
        && numbers.iter().all(|n| !n.is_empty() && n.bytes().all(|b| b.is_ascii_digit()))
        && pre.is_none_or(|p| !p.is_empty() && p.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'.'))
}

/// Is `candidate` newer than `current`?
pub fn newer(candidate: &str, current: &str) -> bool {
    version_key(candidate) > version_key(current)
}

/// Does the release in `manifest` change anything for `platform` over version `current`?
/// Without a `changed_in` every newer release does. (update_on.rs's `changes_for`.)
pub fn changes_for(manifest: &Value, platform: &str, current: &str) -> bool {
    let changed_in = manifest.pointer(&format!("/platforms/{platform}/changed_in")).and_then(Value::as_str);
    changed_in.is_none_or(|v| newer(v, current))
}

/// What a manifest offers this app.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Offer {
    /// A newer version, with something new for this platform.
    Update(Release),
    /// Nothing newer for this platform (the release isn't newer, or changes nothing here).
    UpToDate,
    /// The manifest has no entry for this platform.
    NoEntry,
}

/// What `manifest` offers the app at version `current` reading key `target`.
pub fn offer(manifest: &Value, target: &str, current: &str) -> Result<Offer, Error> {
    let version = manifest.get("version").and_then(Value::as_str).ok_or_else(|| error("the update manifest has no version"))?;
    if !valid_version(version) {
        return Err(error(format!("the update manifest's version isn't one: {version:?}")));
    }
    let Some(entry) = manifest.pointer(&format!("/platforms/{target}")) else {
        return Ok(Offer::NoEntry);
    };
    let url = entry.get("url").and_then(Value::as_str).filter(|u| !u.is_empty());
    let signature = entry.get("signature").and_then(Value::as_str).filter(|s| !s.is_empty());
    let (Some(url), Some(signature)) = (url, signature) else {
        // (An entry without a download or a signature can't be installed: as if there were none.)
        return Ok(Offer::NoEntry);
    };
    if !newer(version, current) || !changes_for(manifest, target, current) {
        return Ok(Offer::UpToDate);
    }
    let text = |k: &str| manifest.get(k).and_then(Value::as_str).filter(|s| !s.is_empty()).map(String::from);
    Ok(Offer::Update(Release {
        version: version.trim_start_matches('v').to_owned(),
        notes: text("notes"),
        date: text("pub_date"),
        url: url.to_owned(),
        signature: signature.to_owned(),
    }))
}

// ---------------------------------------------------------------------------------------------
// The signature
// ---------------------------------------------------------------------------------------------

/// The same version, pre-release included ("0.28" is "0.28.0"; "0.30.0-beta.1" isn't
/// "0.30.0-beta.2"). Build metadata ("+…") is ignored, as in [`version_key`].
fn same_version(a: &str, b: &str) -> bool {
    let pre = |v: &str| v.trim().split('+').next().unwrap_or("").split_once('-').map(|(_, p)| p.to_owned());
    version_key(a) == version_key(b) && pre(a) == pre(b)
}

/// Checks that `data` is what the updater key signed for version `version`, and that `version`
/// is newer than `current`, the running one. First the minisign signature (prehashed, or legacy
/// as Tauri allows), as Tauri's updater does (`verify_signature`); then the version in its
/// trusted comment (`version:`, which `tauri signer sign --app-version` writes), which must be
/// there, must be `version` and must be newer than `current`.
///
/// Tauri's updater lets a signature without a version through (unless `requireSignedVersion`).
/// This one doesn't: the manifest itself isn't signed, so a feed that isn't ours could otherwise
/// pair a newer version number with any older installer the key once signed (every Tauri one,
/// and Tauri's NSIS installer goes back a version without asking), and have it installed.
pub fn verify(data: &[u8], signature: &str, public_key: &str, version: &str, current: &str) -> Result<(), Error> {
    let text = |b64: &str, what: &str| -> Result<String, Error> {
        let bytes = STANDARD.decode(b64.trim()).map_err(|_| error(format!("the {what} isn't base64")))?;
        String::from_utf8(bytes).map_err(|_| error(format!("the {what} isn't text")))
    };
    let key = PublicKey::decode(&text(public_key, "public key")?).map_err(|e| error(format!("the public key: {e}")))?;
    let signature = Signature::decode(&text(signature, "signature")?).map_err(|e| error(format!("the signature: {e}")))?;
    key.verify(data, &signature, true).map_err(|e| error(format!("the installer's signature doesn't check out: {e}")))?;
    // Only now is the trusted comment worth anything: the global signature covers it.
    let Some(signed) = signature.trusted_comment().split('\t').find_map(|f| f.strip_prefix("version:")) else {
        return Err(error("the installer's signature names no version (sign it with --app-version)"));
    };
    if !valid_version(signed) || !same_version(signed, version) {
        return Err(error(format!("the installer was signed for {signed}, not {version}")));
    }
    if !newer(signed, current) {
        return Err(error(format!("the installer is for {signed}, which isn't newer than {current}")));
    }
    Ok(())
}

// ---------------------------------------------------------------------------------------------
// The network
// ---------------------------------------------------------------------------------------------

/// An HTTP client for the feeds and the download, saying it is BitSpring `version`.
pub fn agent(version: &str) -> ureq::Agent {
    ureq::Agent::config_builder()
        .timeout_connect(Some(Duration::from_secs(15)))
        .timeout_recv_response(Some(Duration::from_secs(30)))
        // A stalled download ends with an error instead of hanging for ever.
        .timeout_recv_body(Some(Duration::from_secs(30 * 60)))
        .user_agent(format!("BitSpring/{version}"))
        .build()
        .into()
}

/// The newest release for this app, from the first of `feed`'s manifests that has an entry for
/// it. `None`: up to date. An error only when no manifest could be read at all.
pub fn check(feed: &Feed, current: &str, agent: &ureq::Agent) -> Result<Option<Release>, Error> {
    let mut failure = None;
    for endpoint in feed.endpoints {
        let manifest = match fetch_manifest(agent, endpoint) {
            Ok(Some(m)) => m,
            Ok(None) => continue,
            Err(e) => {
                failure = Some(e);
                continue;
            }
        };
        match offer(&manifest, feed.target, current) {
            Ok(Offer::Update(release)) => return Ok(Some(release)),
            Ok(Offer::UpToDate) => return Ok(None),
            Ok(Offer::NoEntry) => {
                // (Read, so not a failure: the next feed may have the entry.)
                failure = None;
            }
            Err(e) => failure = Some(e),
        }
    }
    failure.map_or(Ok(None), Err)
}

/// One manifest; `None` when the address has none (HTTP 204 or 404).
fn fetch_manifest(agent: &ureq::Agent, url: &str) -> Result<Option<Value>, Error> {
    let mut response = match agent.get(url).header("Accept", "application/json").call() {
        Ok(r) => r,
        Err(ureq::Error::StatusCode(404)) => return Ok(None),
        Err(e) => return Err(error(format!("{url}: {e}"))),
    };
    if response.status() == 204 {
        return Ok(None);
    }
    let bytes = response.body_mut().with_config().limit(MAX_MANIFEST).read_to_vec().map_err(|e| error(format!("{url}: {e}")))?;
    serde_json::from_slice(&bytes).map(Some).map_err(|e| error(format!("{url}: {e}")))
}

/// A downloaded installer that checked out, on disk and held open until [`launch`] runs it.
///
/// It sits in a folder of its own whose name nobody can guess, made for this download alone,
/// and the open handle lets others read it (Windows must, to run it) but not write, delete or
/// rename it: what runs is what was verified, even though it waits there until the app quits.
#[derive(Debug)]
pub struct Staged {
    path: PathBuf,
    /// (Held, never read again.)
    _hold: fs::File,
}

impl Staged {
    /// The installer.
    pub fn path(&self) -> &Path {
        &self.path
    }
}

/// A new folder in `parent` with a random name (64 bits from the standard library's
/// OS-seeded hash keys): made here, so never one that was there before.
fn private_folder(parent: &Path) -> Result<PathBuf, Error> {
    use std::collections::hash_map::RandomState;
    use std::hash::BuildHasher;
    for attempt in 0..16u32 {
        let name = RandomState::new().hash_one((std::process::id(), attempt, std::time::SystemTime::now()));
        let folder = parent.join(format!("{name:016x}"));
        match fs::create_dir(&folder) {
            Ok(()) => return Ok(folder),
            Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => continue,
            Err(e) => return Err(error(e)),
        }
    }
    Err(error("no new folder for the download"))
}

/// Opens `path` for writing, a new file that nobody else may open meanwhile.
fn create_alone(path: &Path) -> std::io::Result<fs::File> {
    let mut options = fs::OpenOptions::new();
    options.write(true).create_new(true);
    #[cfg(windows)]
    std::os::windows::fs::OpenOptionsExt::share_mode(&mut options, 0);
    options.open(path)
}

/// Opens `path` for reading, letting others read it too but not write, delete or rename it
/// (no FILE_SHARE_WRITE, no FILE_SHARE_DELETE) for as long as the handle lives.
fn open_held(path: &Path) -> std::io::Result<fs::File> {
    let mut options = fs::OpenOptions::new();
    options.read(true);
    #[cfg(windows)]
    std::os::windows::fs::OpenOptionsExt::share_mode(&mut options, 0x0000_0001); // FILE_SHARE_READ
    options.open(path)
}

/// Writes `data` (verified) to `folder\<random>\name` and holds it: see [`Staged`].
fn stage(folder: &Path, name: &str, data: &[u8]) -> Result<Staged, Error> {
    // (Made again if something removed it while the download ran.)
    fs::create_dir_all(folder).map_err(error)?;
    let private = private_folder(folder)?;
    let path = private.join(name);
    let held = (|| -> std::io::Result<fs::File> {
        let mut file = create_alone(&path)?;
        file.write_all(data)?;
        file.sync_all()?;
        drop(file);
        // Between that close and this open the file is unheld for a moment: what is held is
        // read back and compared, so a change made in that moment is caught.
        let mut held = open_held(&path)?;
        let mut back = Vec::with_capacity(data.len());
        held.read_to_end(&mut back)?;
        if back != data {
            return Err(std::io::Error::other("the installer changed on disk"));
        }
        Ok(held)
    })();
    match held {
        Ok(hold) => Ok(Staged { path, _hold: hold }),
        Err(e) => {
            let _ = fs::remove_dir_all(&private);
            Err(error(e))
        }
    }
}

/// Downloads `release`'s installer, reporting `(done, total)` bytes as they come (total 0 while
/// unknown), and checks it against `feed`'s key and the running version `current` ([`verify`]).
/// Only then is it written, into a new folder of its own in `folder` (which is made anew:
/// earlier attempts go), and held there ([`Staged`]). Nothing is left on disk that didn't check
/// out.
pub fn download(feed: &Feed, release: &Release, current: &str, agent: &ureq::Agent, folder: &Path, mut progress: impl FnMut(u64, u64)) -> Result<Staged, Error> {
    if !feed.downloads.iter().any(|prefix| release.url.starts_with(prefix)) {
        return Err(error(format!("unexpected download address: {}", release.url)));
    }
    // ([`offer`] checked it; a Release made elsewhere is checked here, before any file is touched.)
    if !valid_version(&release.version) {
        return Err(error(format!("not a version: {:?}", release.version)));
    }
    let _ = fs::remove_dir_all(folder);
    fs::create_dir_all(folder).map_err(error)?;
    let response = agent.get(&release.url).call().map_err(|e| error(format!("{}: {e}", release.url)))?;
    let total = response.headers().get("content-length").and_then(|v| v.to_str().ok()).and_then(|v| v.parse::<u64>().ok()).unwrap_or(0);
    progress(0, total);
    let mut body = response.into_body().into_with_config().limit(MAX_INSTALLER).reader();
    let mut data = Vec::with_capacity(usize::try_from(total).unwrap_or(0).min(MAX_INSTALLER as usize));
    let mut buf = vec![0u8; 64 * 1024];
    loop {
        let n = body.read(&mut buf).map_err(error)?;
        if n == 0 {
            break;
        }
        data.extend_from_slice(&buf[..n]);
        progress(data.len() as u64, total);
    }
    if total > 0 && data.len() as u64 != total {
        return Err(error(format!("the download stopped at {} of {total} bytes", data.len())));
    }
    verify(&data, &release.signature, feed.public_key, &release.version, current)?;
    if !data.starts_with(b"MZ") {
        return Err(error("the download isn't a Windows program"));
    }
    stage(folder, &format!("BitSpring-{}-setup.exe", release.version), &data)
}

/// The name of the folder in the temporary folder a download of `version` goes to
/// (`BitSpring-<version>-update`), or `None` for something that isn't a version.
pub fn download_folder_name(version: &str) -> Option<String> {
    valid_version(version).then(|| format!("BitSpring-{}-update", version.trim_start_matches('v')))
}

/// The folders earlier downloads left in `temp` (`BitSpring-<version>-update`, the version a
/// real one) for versions up to `current`, the running one: the installer that ran, or one
/// never run that this version has overtaken. A newer version's folder stays: it may be a
/// download running right now (the only kind there is, a check offering only newer versions),
/// or one waiting for the app to quit. Only those: anything else in the temporary folder is
/// never looked at twice.
pub fn stale_downloads(temp: &Path, current: &str) -> Vec<PathBuf> {
    let Ok(entries) = fs::read_dir(temp) else {
        return Vec::new();
    };
    entries
        .filter_map(Result::ok)
        .filter(|e| e.file_type().is_ok_and(|t| t.is_dir()))
        .filter(|e| {
            e.file_name()
                .to_str()
                .and_then(|n| n.strip_prefix("BitSpring-"))
                .and_then(|n| n.strip_suffix("-update"))
                .is_some_and(|v| !v.starts_with('v') && valid_version(v) && !newer(v, current))
        })
        .map(|e| e.path())
        .collect()
}

/// Deletes [`stale_downloads`] (what can be: an installer still running from one, or one still
/// held by a [`Staged`], stays till the next start).
pub fn remove_stale_downloads(temp: &Path, current: &str) {
    for folder in stale_downloads(temp, current) {
        let _ = fs::remove_dir_all(folder);
    }
}

/// Runs the installer with [`INSTALLER_ARGS`], on its own (it outlives the app, which must
/// quit next: the installer waits for it, then replaces it and starts it again). The file is
/// held until it has started, then let go.
#[cfg(windows)]
pub fn launch(installer: Staged) -> std::io::Result<()> {
    use std::os::windows::process::CommandExt;
    use std::process::{Command, Stdio};
    // Not a child that goes with us: a process group and no console of its own.
    const DETACHED_PROCESS: u32 = 0x0000_0008;
    const CREATE_NEW_PROCESS_GROUP: u32 = 0x0000_0200;
    let started = Command::new(installer.path())
        .args(INSTALLER_ARGS)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .creation_flags(DETACHED_PROCESS | CREATE_NEW_PROCESS_GROUP)
        .spawn()
        .map(drop);
    drop(installer);
    started
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn versions_compare_as_numbers() {
        assert!(newer("0.10.0", "0.9.3"));
        assert!(newer("v1.0.0", "0.99.99"));
        assert!(!newer("0.2.0", "0.2.0"));
        assert!(newer("0.3.0", "0.3.0-beta.1"));
        assert!(newer("0.3.0-beta.1", "0.2.9"));
        assert!(!newer("0.3.0+build5", "0.3.0"));
        assert!(!newer("0.28", "0.28.0"));
        assert!(newer("0.28.0", "0.27.6"));
    }

    fn manifest() -> Value {
        json!({
            "version": "0.28.1",
            "notes": "Fixes",
            "pub_date": "2026-12-20T10:00:00Z",
            "platforms": {
                "windows-x86_64": { "url": "https://github.com/crash2bash/bitspring/releases/download/v0.28.1/BitSpring-windows-setup.exe", "signature": "tauri", "changed_in": "0.28.1" },
                "windows-native-x86_64": { "url": "https://github.com/crash2bash/bitspring/releases/download/v0.28.1/BitSpring-windows-setup.exe", "signature": "native", "changed_in": "0.28.1" },
                "android-aarch64": { "url": "u", "signature": "", "changed_in": "0.28.1" },
            }
        })
    }

    #[test]
    fn the_native_app_reads_its_own_key_only() {
        let Offer::Update(r) = offer(&manifest(), WINDOWS_NATIVE, "0.28.0").unwrap() else { panic!() };
        assert_eq!(r.signature, "native", "never the entry Tauri copies read");
        assert_eq!(r.version, "0.28.1");
        assert_eq!(r.notes.as_deref(), Some("Fixes"));
        assert_eq!(r.date.as_deref(), Some("2026-12-20T10:00:00Z"));

        let mut tauri_only = manifest();
        tauri_only["platforms"].as_object_mut().unwrap().remove(WINDOWS_NATIVE);
        assert_eq!(offer(&tauri_only, WINDOWS_NATIVE, "0.28.0").unwrap(), Offer::NoEntry, "a Tauri installer is never offered to the native app");
    }

    #[test]
    fn an_entry_without_a_signature_or_download_is_no_entry() {
        let mut m = manifest();
        m["platforms"][WINDOWS_NATIVE]["signature"] = json!("");
        assert_eq!(offer(&m, WINDOWS_NATIVE, "0.28.0").unwrap(), Offer::NoEntry);
        assert_eq!(offer(&m, "android-aarch64", "0.28.0").unwrap(), Offer::NoEntry);
        assert!(offer(&json!({ "platforms": {} }), WINDOWS_NATIVE, "0.28.0").is_err(), "no version: not a manifest");
    }

    #[test]
    fn a_version_is_numbers_and_perhaps_a_pre_release() {
        for ok in ["0.28.1", "v0.28.1", "1.0", "1.2.3.4", "0.30.0-beta.1", "10.0.0-rc1"] {
            assert!(valid_version(ok), "{ok}");
        }
        for bad in ["", "1", "v", "1.2.3.4.5", "1..2", ".1.2", "1.2.", "0.28.1 ", " 0.28.1", "0.28.1/../..", "..\\..\\x", "0.28.1-", "0.28.1-beta/1", "0.28.1+build", "1.2-a b", "１.２", &format!("1.{}", "2".repeat(70))] {
            assert!(!valid_version(bad), "{bad:?}");
        }
    }

    #[test]
    fn a_manifest_with_no_real_version_is_refused() {
        for bad in ["../../Windows", "0.29.0\\..\\..\\x", "99", "latest"] {
            let mut m = manifest();
            m["version"] = json!(bad);
            let e = offer(&m, WINDOWS_NATIVE, "0.28.0").unwrap_err();
            assert!(e.0.contains("isn't one"), "{e}");
        }
    }

    #[test]
    fn a_download_of_no_real_version_touches_nothing() {
        let temp = std::env::temp_dir().join(format!("bitspring-updater-badversion-{}", std::process::id()));
        let folder = temp.join("keep");
        fs::create_dir_all(&folder).unwrap();
        fs::write(folder.join("x"), b"x").unwrap();
        let feed = Feed { endpoints: &[], target: WINDOWS_NATIVE, public_key: "", downloads: &["http://127.0.0.1/"] };
        let release = Release { version: "../..".into(), notes: None, date: None, url: "http://127.0.0.1/x.exe".into(), signature: String::new() };
        let e = download(&feed, &release, "0.28.0", &agent("0.28.0"), &folder, |_, _| {}).unwrap_err();
        assert!(e.0.contains("not a version"), "{e}");
        assert!(folder.join("x").exists(), "the folder was left alone");
        let _ = fs::remove_dir_all(&temp);
    }

    #[test]
    fn stale_downloads_are_the_updaters_own_folders_only() {
        let temp = std::env::temp_dir().join(format!("bitspring-updater-stale-{}", std::process::id()));
        let _ = fs::remove_dir_all(&temp);
        for d in ["BitSpring-0.28.1-update", "BitSpring-0.29.0-beta.1-update", "BitSpring-0.29.0-update", "BitSpring-0.29.1-update", "BitSpring-update", "BitSpring-x-update", "BitSpring-0.28.1-updates", "BitSpring-v0.28.1-update", "Other-0.28.1-update", "BitSpring-web-import-1234"] {
            fs::create_dir_all(temp.join(d)).unwrap();
            fs::write(temp.join(d).join("BitSpring-setup.exe"), b"MZ").unwrap();
        }
        // A file of that name is not a download's folder.
        fs::write(temp.join("BitSpring-0.27.0-update"), b"").unwrap();
        // Running 0.29.0: its own installer's folder and older ones go; 0.29.1's may be a
        // download running now, and stays.
        let mut found: Vec<String> = stale_downloads(&temp, "0.29.0").iter().map(|p| p.file_name().unwrap().to_string_lossy().into_owned()).collect();
        found.sort();
        assert_eq!(found, ["BitSpring-0.28.1-update", "BitSpring-0.29.0-beta.1-update", "BitSpring-0.29.0-update"]);
        remove_stale_downloads(&temp, "0.29.0");
        assert!(!temp.join("BitSpring-0.28.1-update").exists());
        assert!(!temp.join("BitSpring-0.29.0-beta.1-update").exists());
        assert!(!temp.join("BitSpring-0.29.0-update").exists());
        for kept in ["BitSpring-0.29.1-update", "BitSpring-update", "BitSpring-x-update", "BitSpring-0.28.1-updates", "BitSpring-v0.28.1-update", "Other-0.28.1-update", "BitSpring-web-import-1234", "BitSpring-0.27.0-update"] {
            assert!(temp.join(kept).exists(), "{kept} stays");
        }
        assert_eq!(download_folder_name("v0.28.1").as_deref(), Some("BitSpring-0.28.1-update"));
        assert_eq!(download_folder_name("../x"), None);
        let _ = fs::remove_dir_all(&temp);
    }

    #[test]
    fn not_newer_is_up_to_date() {
        assert_eq!(offer(&manifest(), WINDOWS_NATIVE, "0.28.1").unwrap(), Offer::UpToDate);
        assert_eq!(offer(&manifest(), WINDOWS_NATIVE, "0.29.0").unwrap(), Offer::UpToDate);
    }

    #[test]
    fn a_release_that_changes_nothing_for_the_native_app_is_not_offered() {
        let mut m = manifest();
        m["platforms"][WINDOWS_NATIVE]["changed_in"] = json!("0.28.0");
        assert_eq!(offer(&m, WINDOWS_NATIVE, "0.28.0").unwrap(), Offer::UpToDate);
        assert!(matches!(offer(&m, WINDOWS_NATIVE, "0.27.9").unwrap(), Offer::Update(_)), "older than the last change: offered");
        m["platforms"][WINDOWS_NATIVE].as_object_mut().unwrap().remove("changed_in");
        assert!(matches!(offer(&m, WINDOWS_NATIVE, "0.28.0").unwrap(), Offer::Update(_)), "no changed_in: every newer release counts");
    }

    // minisign's own sample (minisign-verify's tests): "test" signed in prehashed mode, as
    // `tauri signer sign` signs.
    const SAMPLE_KEY: &str = "untrusted comment: minisign public key E7620F1842B4E81F\nRWQf6LRCGA9i53mlYecO4IzT51TGPpvWucNSCh1CBM0QTaLn73Y7GFO3\n";
    const SAMPLE_PREHASHED: &str = "untrusted comment: signature from minisign secret key\nRUQf6LRCGA9i559r3g7V1qNyJDApGip8MfqcadIgT9CuhV3EMhHoN1mGTkUidF/z7SrlQgXdy8ofjb7bNJJylDOocrCo8KLzZwo=\ntrusted comment: timestamp:1556193335\tfile:test\ny/rUw2y8/hOUYjZU71eHp/Wo1KZ40fGy2VJEDl34XMJM+TX48Ss/17u3IvIfbVR1FkZZSNCisQbuQY+bHwhEBg==\n";

    fn b64(s: &str) -> String {
        STANDARD.encode(s)
    }

    #[test]
    fn a_prehashed_signature_checks_out_and_a_changed_file_does_not() {
        // The sample's signature is good, but names no version: refused for that alone.
        let e = verify(b"test", &b64(SAMPLE_PREHASHED), &b64(SAMPLE_KEY), "1.0.0", "0.9.0").unwrap_err();
        assert!(e.0.contains("names no version"), "{e}");
        let e = verify(b"Test", &b64(SAMPLE_PREHASHED), &b64(SAMPLE_KEY), "1.0.0", "0.9.0").unwrap_err();
        assert!(e.0.contains("doesn't check out"), "{e}");
        assert!(verify(b"test", "not base64!", &b64(SAMPLE_KEY), "1.0.0", "0.9.0").is_err());
        assert!(verify(b"test", &b64(SAMPLE_PREHASHED), &b64("untrusted comment: x\nRWQ=\n"), "1.0.0", "0.9.0").is_err());
    }

    #[test]
    fn versions_are_the_same_with_their_pre_release() {
        assert!(same_version("0.28.1", "v0.28.1"));
        assert!(same_version("0.28", "0.28.0"));
        assert!(same_version("0.30.0-beta.1", "0.30.0-beta.1+build"));
        assert!(!same_version("0.30.0-beta.1", "0.30.0-beta.2"));
        assert!(!same_version("0.30.0-beta.1", "0.30.0"));
        assert!(!same_version("0.28.1", "0.28.0"));
    }

    #[test]
    fn a_staged_installer_is_held_and_alone() {
        let temp = tempfile::tempdir().unwrap();
        let folder = temp.path().join("BitSpring-0.28.1-update");
        let a = stage(&folder, "BitSpring-0.28.1-setup.exe", b"MZ one").unwrap();
        let b = stage(&folder, "BitSpring-0.28.1-setup.exe", b"MZ two").unwrap();
        // Each in a new folder of its own, inside `folder`.
        assert_ne!(a.path().parent(), b.path().parent());
        assert_eq!(a.path().parent().unwrap().parent(), Some(folder.as_path()));
        assert_eq!(fs::read(a.path()).unwrap(), b"MZ one", "others may read it");
        #[cfg(windows)]
        {
            assert!(fs::OpenOptions::new().write(true).open(a.path()).is_err(), "nobody may write it");
            assert!(fs::remove_file(a.path()).is_err(), "nor delete it");
            assert!(fs::rename(a.path(), folder.join("x.exe")).is_err(), "nor move it");
            assert!(fs::remove_dir_all(&folder).is_err(), "nor the folders around it");
        }
        let path = a.path().to_owned();
        drop(a);
        fs::remove_file(&path).expect("let go once dropped");
        drop(b);
    }

    /// What is held can still be run: Windows opens the program to read and execute, which the
    /// hold allows. (A copy of the system's cmd.exe, run with `/c exit 7`.)
    #[cfg(windows)]
    #[test]
    fn a_held_installer_can_still_be_run() {
        let system = std::env::var_os("SystemRoot").map(PathBuf::from).unwrap_or_else(|| PathBuf::from(r"C:\Windows"));
        let cmd = fs::read(system.join("System32").join("cmd.exe")).unwrap();
        let temp = tempfile::tempdir().unwrap();
        let staged = stage(temp.path(), "cmd-copy.exe", &cmd).unwrap();
        let status = std::process::Command::new(staged.path()).args(["/c", "exit 7"]).status().unwrap();
        assert_eq!(status.code(), Some(7));
        assert!(fs::remove_file(staged.path()).is_err(), "still held after it ran");
    }
}
