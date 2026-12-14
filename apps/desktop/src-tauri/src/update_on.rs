//! Updates for the builds from the website (Mac DMG, Windows installer, Android APK, Linux
//! AppImage).
//!
//! Every release on GitHub carries `latest.json`: the version, its notes, and per platform a
//! download and, for Mac and Windows, a signature made with our updater key. Mac and Windows go
//! through Tauri's updater, which refuses anything the key didn't sign. Android downloads the
//! APK and hands it to the system installer, which only accepts an update signed with the same
//! key as the installed app.
//!
//! Nothing installs on its own: the app checks, says what is new, and installs when asked —
//! never in the middle of a record.
//!
//! A release need not change every platform (several in a row were Android fixes only), so
//! each platform's entry in `latest.json` may say `changed_in`: the last version that changed
//! anything for it. A copy already at that version or newer is not offered the release:
//! nobody is asked to update to an identical app. Its download still points at the newest
//! build, so whoever updates later gets everything at once. See `scripts/updater-manifest.mjs`.
//!
//! The native Windows app (WinUI 3, built without Tauri: `native_shell`) reads the same
//! manifests with the same key under a platform key of its own (`windows-native-x86_64`,
//! crates/updater), and only in its website build (the channel the app starts the core with).
//! Its install downloads and checks the installer, then leaves it for the app's shutdown to
//! run: the app saves what it must and quits, and the installer restarts it.
//!
//! App Store builds (Mac App Store, iPhone, Microsoft Store) have none of this — see
//! update_off.rs.

use std::sync::atomic::{AtomicU64, Ordering};

use hifi_engine::UserError;
use serde::Serialize;
use tauri::AppHandle;

/// Bytes downloaded / expected, for a progress bar while installing.
static DONE: AtomicU64 = AtomicU64::new(0);
static TOTAL: AtomicU64 = AtomicU64::new(0);

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct UpdateInfo {
    version: String,
    notes: Option<String>,
    date: Option<String>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct UpdateCheck {
    /// This build updates itself (false in App Store builds).
    enabled: bool,
    current: String,
    update: Option<UpdateInfo>,
}

fn failed(e: impl std::fmt::Display) -> UserError {
    UserError::UpdateFailed { detail: e.to_string() }
}

// (The native Windows app's own updater compares versions itself: crates/updater.)
#[cfg_attr(all(windows, native_shell), allow(dead_code))]
/// "0.10.2" → ([0, 10, 2], true). The flag is "a release": "0.3.0-beta.1" sorts before
/// "0.3.0", as in semver. Build metadata ("+…") is ignored.
fn parse(v: &str) -> (Vec<u64>, bool) {
    let v = v.trim_start_matches('v').split('+').next().unwrap_or("");
    let (core, pre) = match v.split_once('-') {
        Some((c, _)) => (c, true),
        None => (v, false),
    };
    (core.split('.').map(|p| p.parse().unwrap_or(0)).collect(), !pre)
}

/// Does the release in `manifest` change anything for `platform` over version `current`?
/// Without a `changed_in` (manifests before 0.26.1) every newer release does.
#[cfg_attr(all(windows, native_shell), allow(dead_code))]
fn changes_for(manifest: &serde_json::Value, platform: &str, current: &str) -> bool {
    let changed_in = manifest.get("platforms").and_then(|p| p.get(platform)).and_then(|p| p.get("changed_in")).and_then(|v| v.as_str());
    changed_in.is_none_or(|v| parse(v) > parse(current))
}

#[tauri::command]
pub async fn update_check(app: AppHandle) -> Result<UpdateCheck, UserError> {
    let current = app.package_info().version.to_string();
    // A development build is a bare binary in target/debug, not an installed app: the macOS
    // updater takes the folder around it for the app bundle and replaces it wholesale (it once
    // swapped target/debug for a release BitSpring.app). Only installed builds update.
    if cfg!(debug_assertions) || !self_updating() {
        return Ok(UpdateCheck { enabled: false, current, update: None });
    }
    let update = platform::check(&app, &current).await?;
    Ok(UpdateCheck { enabled: true, current, update })
}

/// Can this copy replace itself? On Linux only the AppImage can (Tauri's updater swaps the
/// file `$APPIMAGE` names); a .deb install is the package manager's to update. The native
/// Windows app only in its website build (the Store's is built without this file; a development
/// build, release or not, is nobody's install).
fn self_updating() -> bool {
    #[cfg(all(windows, native_shell))]
    return platform::website();
    #[cfg(not(all(windows, native_shell)))]
    return !cfg!(target_os = "linux") || std::env::var_os("APPIMAGE").is_some();
}

/// Download and install the newer version, then restart into it (Android: open the system
/// installer, which takes over).
#[tauri::command]
pub async fn update_install(app: AppHandle) -> Result<(), UserError> {
    if cfg!(debug_assertions) || !self_updating() {
        return Ok(()); // see update_check
    }
    DONE.store(0, Ordering::Relaxed);
    TOTAL.store(0, Ordering::Relaxed);
    platform::install(&app).await
}

/// [downloaded, total] bytes of the running install (total 0 = not known yet).
#[tauri::command]
pub fn update_progress() -> [u64; 2] {
    [DONE.load(Ordering::Relaxed), TOTAL.load(Ordering::Relaxed)]
}

#[cfg(all(not(target_os = "android"), not(native_shell)))]
mod platform {
    use super::*;
    use tauri_plugin_updater::{Update, UpdaterExt};

    #[cfg(target_os = "macos")]
    fn swift_update_target(macos_major: isize) -> Option<&'static str> {
        // The Swift website bundle's LSMinimumSystemVersion is 14.0. Its migration feed
        // uses a distinct target so older clients cannot select its archive.
        (macos_major >= 14).then_some("darwin-swift")
    }

    /// The Tauri build for macOS 12 and 13 (apps/apple/release/mac-legacy) needs macOS 12, and
    /// Tauri's updater doesn't look at LSMinimumSystemVersion: it has a feed of its own, which
    /// only a copy that has checked the system asks. `darwin.json` stays on 0.27.2, which
    /// copies on macOS 10.13 to 11 still run.
    #[cfg(target_os = "macos")]
    fn legacy_update_target(macos_major: isize) -> Option<&'static str> {
        (12..14).contains(&macos_major).then_some("darwin-legacy")
    }

    async fn available_update(app: &AppHandle) -> Result<Option<Update>, UserError> {
        #[cfg(target_os = "macos")]
        {
            use objc2_foundation::NSProcessInfo;

            let major = NSProcessInfo::processInfo().operatingSystemVersion().majorVersion;
            // At most one of the two: the Swift app on macOS 14+, the legacy build on 12 and 13.
            if let Some(target) = swift_update_target(major).or(legacy_update_target(major)) {
                let updater = app.updater_builder().target(target).build().map_err(failed)?;
                match updater.check().await {
                    Ok(Some(update)) => return Ok(Some(update)),
                    // Nothing newer there: the usual feed may still have something.
                    Ok(None) | Err(tauri_plugin_updater::Error::ReleaseNotFound) => {}
                    // Any other failure (the site's feed unreachable, then a GitHub release
                    // without that target's entry): nothing from it now, and the usual feed
                    // is still asked, so the check doesn't fail as a whole.
                    Err(error) => eprintln!("update: the {target} feed: {error}"),
                }
            }
        }
        app.updater().map_err(failed)?.check().await.map_err(failed)
    }

    pub async fn check(app: &AppHandle, current: &str) -> Result<Option<UpdateInfo>, UserError> {
        let update = available_update(app).await?;
        // Newer, but with nothing new for this platform: not offered (see `changes_for`).
        let update = update.filter(|u| changes_for(&u.raw_json, &u.target, current));
        Ok(update.map(|u| UpdateInfo { version: u.version.clone(), notes: u.body.clone(), date: u.date.map(|d| d.to_string()) }))
    }

    pub async fn install(app: &AppHandle) -> Result<(), UserError> {
        let Some(update) = available_update(app).await? else {
            return Ok(());
        };
        update
            .download_and_install(
                |chunk, total| {
                    DONE.fetch_add(chunk as u64, Ordering::Relaxed);
                    if let Some(t) = total {
                        TOTAL.store(t, Ordering::Relaxed);
                    }
                },
                || {},
            )
            .await
            .map_err(failed)?;
        // Let go of the DAC (hog mode, sample rate) before the new version starts.
        {
            use tauri::Manager;
            drop(app.state::<crate::AppState>().player.lock().unwrap().take());
        }
        app.restart()
    }

    #[cfg(all(test, target_os = "macos"))]
    #[test]
    fn swift_feed_requires_sonoma_or_later() {
        assert_eq!(swift_update_target(0), None);
        assert_eq!(swift_update_target(10), None);
        assert_eq!(swift_update_target(13), None);
        assert_eq!(swift_update_target(14), Some("darwin-swift"));
        assert_eq!(swift_update_target(27), Some("darwin-swift"));
    }

    #[cfg(all(test, target_os = "macos"))]
    #[test]
    fn legacy_feed_only_on_monterey_and_ventura() {
        assert_eq!(legacy_update_target(10), None);
        assert_eq!(legacy_update_target(11), None);
        assert_eq!(legacy_update_target(12), Some("darwin-legacy"));
        assert_eq!(legacy_update_target(13), Some("darwin-legacy"));
        assert_eq!(legacy_update_target(14), None);
    }
}

/// The native Windows app (crates/windows): its own entry in the same manifests, the same key.
#[cfg(all(windows, native_shell))]
mod platform {
    use super::*;
    use std::sync::Mutex;
    use std::sync::atomic::AtomicBool;

    use bitspring_updater::{Feed, Release, Staged, WINDOWS_NATIVE};

    /// Where Tauri's updater looks (tauri.conf.json, `{{target}}` being `windows`), in its order.
    const ENDPOINTS: &[&str] = &["https://bitspring.app/updates/windows.json", "https://github.com/crash2bash/bitspring/releases/latest/download/latest.json"];
    /// The updater's public key: tauri.conf.json's `plugins.updater.pubkey`, read by
    /// crates/app-native/build.rs (installed Tauri copies check the same key).
    const PUBLIC_KEY: &str = env!("BITSPRING_UPDATER_PUBKEY");
    /// Installers come from the releases on GitHub only (updater-manifest.mjs's addresses).
    const DOWNLOADS: &[&str] = &["https://github.com/crash2bash/bitspring/releases/"];

    /// This is the website's build (`native::set_update_channel`, before the start).
    static WEBSITE: AtomicBool = AtomicBool::new(false);
    /// The installer downloaded and checked (and held open), for the shutdown to run.
    static STAGED: Mutex<Option<Staged>> = Mutex::new(None);

    pub fn set_website(on: bool) {
        WEBSITE.store(on, Ordering::Relaxed);
    }

    /// The core started at version `current` (native.rs). The website build then clears what
    /// earlier updates downloaded, up to this version only: the installer that ran (it may
    /// still be ending, having started this app: a minute first) or one never run that this
    /// version overtook. A newer version's folder is left alone, since that is where an install
    /// started in this minute downloads to.
    pub fn started(current: &str) {
        if !website() {
            return;
        }
        let current = current.to_owned();
        std::thread::spawn(move || {
            std::thread::sleep(std::time::Duration::from_secs(60));
            bitspring_updater::remove_stale_downloads(&std::env::temp_dir(), &current);
        });
    }

    pub fn website() -> bool {
        WEBSITE.load(Ordering::Relaxed)
    }

    fn feed() -> Feed<'static> {
        Feed { endpoints: ENDPOINTS, target: WINDOWS_NATIVE, public_key: PUBLIC_KEY, downloads: DOWNLOADS }
    }

    fn latest(current: &str) -> Result<Option<Release>, UserError> {
        bitspring_updater::check(&feed(), current, &bitspring_updater::agent(current)).map_err(failed)
    }

    pub async fn check(_app: &AppHandle, current: &str) -> Result<Option<UpdateInfo>, UserError> {
        let current = current.to_string();
        tauri::async_runtime::spawn_blocking(move || {
            Ok(latest(&current)?.map(|r| UpdateInfo { version: r.version, notes: r.notes, date: r.date }))
        })
        .await
        .map_err(failed)?
    }

    /// Downloads and checks the newer version's installer and keeps it for [`launch_staged`]:
    /// answering means the app is to quit now (the UI saves what it must, as on any close).
    /// Unlike Tauri's, an install with nothing newer to install is an error: the app must not
    /// quit for nothing.
    pub async fn install(app: &AppHandle) -> Result<(), UserError> {
        let current = app.package_info().version.to_string();
        tauri::async_runtime::spawn_blocking(move || {
            let release = latest(&current)?.ok_or_else(|| failed("there is no newer version"))?;
            // (The manifest's version was checked to be one: offer() refuses anything else.)
            let folder = std::env::temp_dir().join(bitspring_updater::download_folder_name(&release.version).ok_or_else(|| failed("not a version"))?);
            let agent = bitspring_updater::agent(&current);
            let installer = bitspring_updater::download(&feed(), &release, &current, &agent, &folder, |done, total| {
                DONE.store(done, Ordering::Relaxed);
                TOTAL.store(total, Ordering::Relaxed);
            })
            .map_err(failed)?;
            *STAGED.lock().unwrap() = Some(installer);
            Ok(())
        })
        .await
        .map_err(failed)?
    }

    /// The shutdown (native.rs): the DAC is back with the system, the UI has saved; the
    /// installer staged by [`install`], if any, starts, waits for the app to be gone, replaces
    /// it and starts it again.
    pub fn launch_staged() {
        if let Some(installer) = STAGED.lock().unwrap().take() {
            let path = installer.path().display().to_string();
            if let Err(e) = bitspring_updater::launch(installer) {
                eprintln!("update: the installer {path} didn't start: {e}");
            }
        }
    }
}

/// The native Windows app's channel and the installer it leaves for its shutdown (native.rs).
#[cfg(all(windows, native_shell))]
pub use platform::{launch_staged, set_website, started};

#[cfg(target_os = "android")]
mod platform {
    use super::*;
    use std::io::{Read, Write};
    use std::time::Duration;

    /// The website publishes the latest Android APK independently of desktop releases.
    const MANIFEST: &str = "https://bitspring.app/updates/android.json";
    const PLATFORM: &str = "android-aarch64";
    /// More than any APK of ours will ever be; stops a runaway download.
    const MAX_APK: u64 = 300 * 1024 * 1024;

    fn agent() -> ureq::Agent {
        ureq::Agent::config_builder()
            .timeout_connect(Some(Duration::from_secs(15)))
            .timeout_recv_response(Some(Duration::from_secs(30)))
            // A stalled download ends with an error instead of hanging forever (an APK takes
            // well under this even on a slow connection).
            .timeout_recv_body(Some(Duration::from_secs(15 * 60)))
            .user_agent(concat!("BitSpring/", env!("CARGO_PKG_VERSION")))
            .build()
            .into()
    }

    struct Latest {
        version: String,
        notes: Option<String>,
        date: Option<String>,
        url: String,
        /// The manifest as read (see `changes_for`).
        manifest: serde_json::Value,
    }

    fn latest() -> Result<Option<Latest>, UserError> {
        let mut resp = agent().get(MANIFEST).call().map_err(failed)?;
        let bytes = resp.body_mut().with_config().limit(1 << 20).read_to_vec().map_err(failed)?;
        let v: serde_json::Value = serde_json::from_slice(&bytes).map_err(failed)?;
        let s = |k: &str| v.get(k).and_then(|x| x.as_str()).map(String::from);
        let Some(version) = s("version") else { return Ok(None) };
        let Some(url) = v.pointer(&format!("/platforms/{PLATFORM}/url")).and_then(|x| x.as_str()) else { return Ok(None) };
        let url = url.to_string();
        Ok(Some(Latest { version, notes: s("notes"), date: s("pub_date"), url, manifest: v }))
    }

    fn newer(l: &Latest, current: &str) -> bool {
        parse(&l.version) > parse(current) && changes_for(&l.manifest, PLATFORM, current)
    }

    pub async fn check(_app: &AppHandle, current: &str) -> Result<Option<UpdateInfo>, UserError> {
        let current = current.to_string();
        tauri::async_runtime::spawn_blocking(move || {
            Ok(latest()?.filter(|l| newer(l, &current)).map(|l| UpdateInfo { version: l.version, notes: l.notes, date: l.date }))
        })
        .await
        .map_err(failed)?
    }

    pub async fn install(app: &AppHandle) -> Result<(), UserError> {
        let current = app.package_info().version.to_string();
        tauri::async_runtime::spawn_blocking(move || {
            let Some(l) = latest()?.filter(|l| newer(l, &current)) else { return Ok(()) };
            // Only from our own release downloads (the repository was called hi-fi up to 0.4.1;
            // GitHub redirects that name, and latest.json keeps it for the older builds).
            if !["https://github.com/crash2bash/bitspring/releases/", "https://github.com/crash2bash/hi-fi/releases/"].iter().any(|p| l.url.starts_with(p)) {
                return Err(failed("unexpected download address"));
            }
            // Before downloading: the first time, Android must be told to let BitSpring install apps.
            if !crate::android_media::install_allowed() {
                return Err(UserError::InstallNotAllowed);
            }
            let dir = crate::android_media::cache_dir().ok_or_else(|| failed("no cache folder"))?.join("updates");
            let path = dir.join(format!("BitSpring-{}.apk", l.version));
            // Downloaded already (the installer was cancelled last time): hand it over again.
            // Only a finished download is ever named .apk; it arrives as .part.
            if path.is_file() {
                return if crate::android_media::install_apk(&path.to_string_lossy()) { Ok(()) } else { Err(UserError::InstallNotAllowed) };
            }
            let _ = std::fs::remove_dir_all(&dir);
            std::fs::create_dir_all(&dir).map_err(failed)?;
            let part = path.with_extension("apk.part");
            let resp = agent().get(&l.url).call().map_err(failed)?;
            if let Some(n) = resp.headers().get("content-length").and_then(|v| v.to_str().ok()).and_then(|v| v.parse().ok()) {
                TOTAL.store(n, Ordering::Relaxed);
            }
            let mut body = resp.into_body().into_with_config().limit(MAX_APK).reader();
            let mut file = std::fs::File::create(&part).map_err(failed)?;
            let mut buf = vec![0u8; 64 * 1024];
            loop {
                let n = body.read(&mut buf).map_err(failed)?;
                if n == 0 {
                    break;
                }
                file.write_all(&buf[..n]).map_err(failed)?;
                DONE.fetch_add(n as u64, Ordering::Relaxed);
            }
            file.sync_all().map_err(failed)?;
            drop(file);
            // A body shorter than its Content-Length is already a read error above (ureq checks).
            std::fs::rename(&part, &path).map_err(failed)?;
            if crate::android_media::install_apk(&path.to_string_lossy()) { Ok(()) } else { Err(UserError::InstallNotAllowed) }
        })
        .await
        .map_err(failed)?
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn versions_compare_as_numbers() {
        assert!(parse("0.10.0") > parse("0.9.3"));
        assert!(parse("v1.0.0") > parse("0.99.99"));
        assert!(parse("0.2.0") == parse("0.2.0"));
        assert!(parse("0.3.0") > parse("0.3.0-beta.1"));
        assert!(parse("0.3.0-beta.1") > parse("0.2.9"));
        assert!(parse("0.3.0+build5") == parse("0.3.0"));
    }

    #[test]
    fn a_release_that_changes_nothing_for_a_platform_is_not_offered_there() {
        // 0.26.2 fixed Android only; the Mac build last changed in 0.26.1.
        let m = json!({ "version": "0.26.2", "platforms": {
            "darwin-aarch64": { "url": "u", "signature": "s", "changed_in": "0.26.1" },
            "android-aarch64": { "url": "u", "signature": "", "changed_in": "0.26.2" },
            "windows-x86_64": { "url": "u", "signature": "s" },
        }});
        assert!(!changes_for(&m, "darwin-aarch64", "0.26.1"));
        assert!(changes_for(&m, "darwin-aarch64", "0.26.0"), "a copy older than the last Mac change still updates");
        assert!(changes_for(&m, "android-aarch64", "0.26.1"));
        assert!(changes_for(&m, "windows-x86_64", "0.26.1"), "no changed_in: every newer release counts");
        assert!(changes_for(&json!({ "version": "0.26.2" }), "darwin-aarch64", "0.26.1"));
    }
}
