//! The updater end to end against a server on 127.0.0.1: manifests, an installer signed with a
//! throwaway minisign key made here (never the real one), the download and its check. The
//! installer is never run: the tests stop at "verified, would run X with these arguments".

use std::collections::HashMap;
use std::io::{BufRead, BufReader, Write};
use std::net::TcpListener;
use std::sync::{Arc, Mutex};

use base64::Engine as _;
use base64::engine::general_purpose::STANDARD;
use bitspring_updater::{Feed, INSTALLER_ARGS, Offer, WINDOWS_NATIVE, agent, check, download, offer, verify};
use ed25519_compact::{KeyPair, Seed};
use serde_json::{Value, json};

/// A minisign key pair in Tauri's clothes: the public key as Tauri's configuration holds it
/// (the `.pub` file in base64), and a signer that writes the `.sig` file in base64 as
/// `tauri signer sign` does (here in minisign's legacy mode, which Tauri accepts too).
struct TestKey {
    pair: KeyPair,
    id: [u8; 8],
}

impl TestKey {
    fn new(seed: u8) -> Self {
        TestKey { pair: KeyPair::from_seed(Seed::new([seed; 32])), id: [seed, 1, 2, 3, 4, 5, 6, 7] }
    }

    fn public(&self) -> String {
        let mut bin = b"Ed".to_vec();
        bin.extend_from_slice(&self.id);
        bin.extend_from_slice(self.pair.pk.as_ref());
        let file = format!("untrusted comment: minisign public key {:016X}\n{}\n", u64::from_le_bytes(self.id), STANDARD.encode(bin));
        STANDARD.encode(file)
    }

    fn sign(&self, data: &[u8], trusted: &str) -> String {
        let sig = self.pair.sk.sign(data, None);
        let mut bin = b"Ed".to_vec();
        bin.extend_from_slice(&self.id);
        bin.extend_from_slice(sig.as_ref());
        let mut global = sig.as_ref().to_vec();
        global.extend_from_slice(trusted.as_bytes());
        let global = self.pair.sk.sign(&global, None);
        let file = format!(
            "untrusted comment: signature from tauri secret key\n{}\ntrusted comment: {trusted}\n{}\n",
            STANDARD.encode(bin),
            STANDARD.encode(global.as_ref())
        );
        STANDARD.encode(file)
    }
}

/// What the server answers, by path: a status and a body.
type Routes = Arc<Mutex<HashMap<String, (u16, Vec<u8>)>>>;

/// A small HTTP/1.1 server on 127.0.0.1 (one request per connection), and its address.
fn serve() -> (Routes, String) {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let base = format!("http://{}", listener.local_addr().unwrap());
    let routes: Routes = Arc::default();
    let served = routes.clone();
    std::thread::spawn(move || {
        for stream in listener.incoming() {
            let Ok(mut stream) = stream else { continue };
            let mut reader = BufReader::new(stream.try_clone().unwrap());
            let mut line = String::new();
            if reader.read_line(&mut line).is_err() {
                continue;
            }
            let path = line.split_whitespace().nth(1).unwrap_or("/").to_owned();
            // The headers, up to the blank line.
            loop {
                let mut h = String::new();
                if reader.read_line(&mut h).is_err() || h == "\r\n" || h.is_empty() {
                    break;
                }
            }
            let (status, body) = served.lock().unwrap().get(&path).cloned().unwrap_or((404, b"not here".to_vec()));
            let head = format!("HTTP/1.1 {status} X\r\nContent-Length: {}\r\nContent-Type: application/octet-stream\r\nConnection: close\r\n\r\n", body.len());
            let _ = stream.write_all(head.as_bytes());
            let _ = stream.write_all(&body);
        }
    });
    (routes, base)
}

/// A pretend installer: a Windows program's first bytes, and some more.
fn installer() -> Vec<u8> {
    let mut exe = b"MZ\x90\x00".to_vec();
    exe.extend((0..300_000u32).map(|i| (i % 251) as u8));
    exe
}

struct Setup {
    routes: Routes,
    base: String,
    key: TestKey,
    exe: Vec<u8>,
}

impl Setup {
    fn new() -> Self {
        let (routes, base) = serve();
        Setup { routes, base, key: TestKey::new(7), exe: installer() }
    }

    fn put(&self, path: &str, status: u16, body: impl Into<Vec<u8>>) {
        self.routes.lock().unwrap().insert(path.into(), (status, body.into()));
    }

    /// A release's manifest as updater-manifest.mjs writes it, with the native entry or not.
    fn manifest(&self, version: &str, signature: &str, native: bool) -> Value {
        let url = format!("{}/download/v{version}/BitSpring-windows-setup.exe", self.base);
        let entry = json!({ "url": url, "signature": signature, "changed_in": version });
        let mut platforms = json!({ "windows-x86_64": entry, "windows": entry });
        if native {
            platforms[WINDOWS_NATIVE] = entry.clone();
        }
        json!({ "version": version, "notes": "What's new", "pub_date": "2026-12-20T10:00:00Z", "platforms": platforms })
    }
}

fn feed<'a>(endpoints: &'a [&'a str], key: &'a str, downloads: &'a [&'a str]) -> Feed<'a> {
    Feed { endpoints, target: WINDOWS_NATIVE, public_key: key, downloads }
}

#[test]
fn an_update_is_found_downloaded_and_verified() {
    let s = Setup::new();
    let signature = s.key.sign(&s.exe, "timestamp:1766224800\tfile:BitSpring-windows-setup.exe\tversion:0.28.1");
    // The website's copy lags behind (no native entry yet); GitHub's has it.
    s.put("/updates/windows.json", 200, s.manifest("0.28.1", &signature, false).to_string());
    s.put("/latest/latest.json", 200, s.manifest("0.28.1", &signature, true).to_string());
    s.put("/download/v0.28.1/BitSpring-windows-setup.exe", 200, s.exe.clone());

    let site = format!("{}/updates/windows.json", s.base);
    let github = format!("{}/latest/latest.json", s.base);
    let endpoints = [site.as_str(), github.as_str()];
    let public = s.key.public();
    let allowed = format!("{}/download/", s.base);
    let downloads = [allowed.as_str()];
    let feed = feed(&endpoints, &public, &downloads);
    let agent = agent("0.28.0");

    let release = check(&feed, "0.28.0", &agent).unwrap().expect("0.28.1 is offered");
    assert_eq!(release.version, "0.28.1");
    assert_eq!(release.notes.as_deref(), Some("What's new"));
    assert_eq!(check(&feed, "0.28.1", &agent).unwrap(), None, "up to date");

    let folder = tempfile::tempdir().unwrap();
    let mut seen = Vec::new();
    let staged = download(&feed, &release, "0.28.0", &agent, folder.path(), |done, total| seen.push((done, total))).unwrap();
    let path = staged.path();
    assert_eq!(std::fs::read(path).unwrap(), s.exe);
    assert_eq!(path.extension().unwrap(), "exe");
    // In a folder of its own inside the one given, held until it runs.
    assert_eq!(path.parent().unwrap().parent(), Some(folder.path()));
    #[cfg(windows)]
    assert!(std::fs::OpenOptions::new().write(true).open(path).is_err(), "held: nobody can change it");
    assert_eq!(seen.last(), Some(&(s.exe.len() as u64, s.exe.len() as u64)), "the progress reaches the whole");
    // Where an installed app would hand over to the installer.
    println!("verified, would run {} {}", path.display(), INSTALLER_ARGS.join(" "));
    assert_eq!(INSTALLER_ARGS, ["/P", "/UPDATE", "/R", "/ARGS"]);
}

#[test]
fn a_bad_signature_leaves_nothing_to_run() {
    let s = Setup::new();
    let stranger = TestKey::new(9);
    // Signed by another key; then the right key over other bytes.
    for signature in [
        stranger.sign(&s.exe, "timestamp:1\tfile:BitSpring-windows-setup.exe\tversion:0.28.1"),
        s.key.sign(b"another installer", "timestamp:1\tfile:BitSpring-windows-setup.exe\tversion:0.28.1"),
    ] {
        s.put("/latest.json", 200, s.manifest("0.28.1", &signature, true).to_string());
        s.put("/download/v0.28.1/BitSpring-windows-setup.exe", 200, s.exe.clone());
        let endpoint = format!("{}/latest.json", s.base);
        let endpoints = [endpoint.as_str()];
        let public = s.key.public();
        let allowed = format!("{}/download/", s.base);
        let downloads = [allowed.as_str()];
        let feed = feed(&endpoints, &public, &downloads);
        let agent = agent("0.28.0");
        let release = check(&feed, "0.28.0", &agent).unwrap().unwrap();
        let folder = tempfile::tempdir().unwrap();
        let e = download(&feed, &release, "0.28.0", &agent, folder.path(), |_, _| {}).unwrap_err();
        assert!(e.0.contains("signature") || e.0.contains("different key"), "{e}");
        let left: Vec<_> = std::fs::read_dir(folder.path()).unwrap().flatten().map(|e| e.file_name()).collect();
        assert!(left.is_empty(), "nothing written: {left:?}");
    }
}

#[test]
fn a_signature_for_another_version_is_refused() {
    let s = Setup::new();
    let older = s.key.sign(&s.exe, "timestamp:1\tfile:BitSpring-windows-setup.exe\tversion:0.28.0");
    let public = s.key.public();
    let e = verify(&s.exe, &older, &public, "0.28.1", "0.27.9").unwrap_err();
    assert!(e.0.contains("signed for 0.28.0"), "{e}");
    let right = s.key.sign(&s.exe, "timestamp:1\tfile:BitSpring-windows-setup.exe\tversion:0.28.1");
    verify(&s.exe, &right, &public, "0.28.1", "0.28.0").unwrap();
    verify(&s.exe, &right, &public, "v0.28.1", "0.28.0").unwrap();
    // Without a version in the trusted comment (every Tauri installer's signature, from before
    // --app-version): refused, unlike Tauri's updater, since the manifest could otherwise pair
    // any of them with a newer version number and take the app back to it.
    let unversioned = s.key.sign(&s.exe, "timestamp:1\tfile:BitSpring-windows-setup.exe");
    let e = verify(&s.exe, &unversioned, &public, "0.28.1", "0.28.0").unwrap_err();
    assert!(e.0.contains("names no version"), "{e}");
}

#[test]
fn a_signed_version_no_newer_than_the_running_one_is_refused() {
    let s = Setup::new();
    let public = s.key.public();
    let signed = s.key.sign(&s.exe, "timestamp:1\tfile:BitSpring-windows-setup.exe\tversion:0.28.1");
    for current in ["0.28.1", "0.29.0"] {
        let e = verify(&s.exe, &signed, &public, "0.28.1", current).unwrap_err();
        assert!(e.0.contains("isn't newer"), "{current}: {e}");
    }
    // Through download too, for a Release made by hand (check() would not offer it).
    s.put("/download/v0.28.1/BitSpring-windows-setup.exe", 200, s.exe.clone());
    let allowed = format!("{}/download/", s.base);
    let downloads = [allowed.as_str()];
    let feed = feed(&[], &public, &downloads);
    let release = bitspring_updater::Release {
        version: "0.28.1".into(),
        notes: None,
        date: None,
        url: format!("{}/download/v0.28.1/BitSpring-windows-setup.exe", s.base),
        signature: signed,
    };
    let folder = tempfile::tempdir().unwrap();
    let e = download(&feed, &release, "0.28.1", &agent("0.28.1"), folder.path(), |_, _| {}).unwrap_err();
    assert!(e.0.contains("isn't newer"), "{e}");
    let left: Vec<_> = std::fs::read_dir(folder.path()).unwrap().flatten().map(|e| e.file_name()).collect();
    assert!(left.is_empty(), "nothing written: {left:?}");
}

#[test]
fn downloads_come_only_from_the_given_addresses() {
    let s = Setup::new();
    let signature = s.key.sign(&s.exe, "timestamp:1\tfile:x\tversion:0.28.1");
    s.put("/latest.json", 200, s.manifest("0.28.1", &signature, true).to_string());
    let endpoint = format!("{}/latest.json", s.base);
    let endpoints = [endpoint.as_str()];
    let public = s.key.public();
    let downloads = ["https://github.com/crash2bash/bitspring/releases/"];
    let feed = feed(&endpoints, &public, &downloads);
    let agent = agent("0.28.0");
    let release = check(&feed, "0.28.0", &agent).unwrap().unwrap();
    let folder = tempfile::tempdir().unwrap();
    let e = download(&feed, &release, "0.28.0", &agent, folder.path(), |_, _| {}).unwrap_err();
    assert!(e.0.contains("unexpected download address"), "{e}");
}

#[test]
fn feeds_that_fail_or_lack_the_entry_are_passed_over() {
    let s = Setup::new();
    let public = s.key.public();
    let agent = agent("0.28.0");
    let missing = format!("{}/nothing.json", s.base);
    let broken = format!("{}/broken.json", s.base);
    s.put("/broken.json", 500, "oops");
    let tauri_only = format!("{}/tauri.json", s.base);
    s.put("/tauri.json", 200, s.manifest("0.28.1", "sig", false).to_string());

    // A 404 is no manifest; a 500 is a failure, which is what a check says when nothing answered.
    let endpoints = [missing.as_str(), broken.as_str()];
    assert!(check(&feed(&endpoints, &public, &[]), "0.28.0", &agent).is_err());
    let endpoints = [missing.as_str()];
    assert_eq!(check(&feed(&endpoints, &public, &[]), "0.28.0", &agent).unwrap(), None);
    // A manifest read, with no entry for the native app: up to date, not an error.
    let endpoints = [broken.as_str(), tauri_only.as_str()];
    assert_eq!(check(&feed(&endpoints, &public, &[]), "0.28.0", &agent).unwrap(), None);
    assert_eq!(offer(&s.manifest("0.28.1", "sig", false), WINDOWS_NATIVE, "0.28.0").unwrap(), Offer::NoEntry);
}
