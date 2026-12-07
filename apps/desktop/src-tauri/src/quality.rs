//! The quality check of library files (see hifi_engine::quality), with its results kept in
//! quality.json so an album checked once shows its verdicts at once next time. A result counts
//! as long as the file has the same size and modification time.

use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, UNIX_EPOCH};

use hifi_engine::quality::{self, Report};
use serde::{Deserialize, Serialize};
use tauri::{AppHandle, Manager, State};

#[derive(Clone, Serialize, Deserialize)]
struct Entry {
    /// The rules the result came from (results from older rules are checked again).
    #[serde(default)]
    rules: u32,
    size: u64,
    mtime: u64,
    report: Report,
}

#[derive(Default, Clone)]
pub struct Quality {
    cache: Arc<Mutex<HashMap<String, Entry>>>,
    dirty: Arc<AtomicBool>,
    file: Option<PathBuf>,
    /// Held while the results are taken and written out (see [`Quality::save`]).
    write: Arc<Mutex<()>>,
}

/// Size and modification time of the file a library path reads (a CUE track: its image).
fn stamp(path: &str) -> Option<(u64, u64)> {
    let m = std::fs::metadata(hifi_engine::source_file(path)).ok()?;
    Some((m.len(), m.modified().ok()?.duration_since(UNIX_EPOCH).ok()?.as_secs()))
}

impl Quality {
    pub fn load(app: &AppHandle) -> Self {
        let file = app.path().app_data_dir().ok().map(|d| d.join("quality.json"));
        #[allow(unused_mut)]
        let mut cache: HashMap<String, Entry> = file.as_deref().and_then(hifi_engine::store::load_json).unwrap_or_default();
        // An iPhone moves the app's folder on updates and restores: what was measured goes with
        // the music (as the library, the marks and the playlists do).
        #[cfg(target_os = "ios")]
        let moved = app.path().document_dir().is_ok_and(|d| crate::folders::rebase_keys(&mut cache, &d));
        #[cfg(not(target_os = "ios"))]
        let moved = false;
        let q = Self { cache: Arc::new(Mutex::new(cache)), dirty: Arc::new(AtomicBool::new(moved)), file, write: Arc::default() };
        // Results arrive one track at a time: write them out at most every couple of seconds.
        let saver = q.clone();
        std::thread::spawn(move || {
            loop {
                std::thread::sleep(Duration::from_secs(2));
                if saver.dirty.swap(false, Ordering::AcqRel) {
                    saver.save();
                }
            }
        });
        q
    }

    /// Write the results out as they are now. Taken and written under one lock: the writes
    /// come one after the other, never an older picture over a newer one.
    fn save(&self) {
        let Some(f) = &self.file else { return };
        let _writing = self.write.lock().unwrap();
        let snapshot = self.cache.lock().unwrap().clone();
        // Best effort: a lost write only means checking those files again.
        let _ = hifi_engine::store::save_json(f, &snapshot);
    }

    /// The quality check's word on a file, for smart playlists: "genuine", "suspect",
    /// "unclear" (can't tell), "other" (lossy, DSD) or "unchecked".
    pub fn word(&self, path: &str) -> &'static str {
        use hifi_engine::quality::Verdict;
        match self.cached(path).map(|r| r.verdict) {
            None => "unchecked",
            Some(Verdict::Genuine) => "genuine",
            Some(Verdict::Upsampled | Verdict::FromLossy | Verdict::Padded { .. }) => "suspect",
            Some(Verdict::Inconclusive) => "unclear",
            Some(_) => "other",
        }
    }

    /// Drop the results for `paths` (they now play as something else: a DTS-CD found in what
    /// was taken for stereo PCM), and write that down at once: the library's index, written
    /// next, no longer says so.
    pub(crate) fn forget(&self, paths: &[String]) {
        let mut cache = self.cache.lock().unwrap();
        let before = cache.len();
        for p in paths {
            cache.remove(p);
        }
        if cache.len() == before {
            return;
        }
        drop(cache);
        // (After any write the saver is in the middle of.)
        self.save();
    }

    fn cached(&self, path: &str) -> Option<Report> {
        let s = stamp(path)?;
        self.cache.lock().unwrap().get(path).filter(|e| (e.rules, e.size, e.mtime) == (quality::RULES_VERSION, s.0, s.1)).map(|e| e.report.clone())
    }
}

/// The results already known for `paths` (None where a file hasn't been checked, or changed).
#[tauri::command]
pub fn quality_cached(q: State<'_, Quality>, paths: Vec<String>) -> Vec<Option<Report>> {
    paths.iter().map(|p| q.cached(p)).collect()
}

/// Check one track (or return what is known about it). Takes a moment: the whole file is
/// decoded. The same pass measures its loudness and dynamic range, where nobody has yet.
#[tauri::command]
pub async fn quality_check(q: State<'_, Quality>, loud: State<'_, crate::loudness::Loudness>, path: String) -> Result<Report, String> {
    let measure = !loud.has_dynamics(&path);
    if let Some(r) = q.cached(&path) {
        // Checked before the dynamics were measured: only those are missing.
        if measure {
            let p = path.clone();
            let measured = tauri::async_runtime::spawn_blocking(move || hifi_engine::dsp::loudness::analyze(Path::new(&p))).await.map_err(|e| e.to_string())?;
            if let Ok(m) = measured {
                loud.store(&path, m);
            }
        }
        return Ok(r);
    }
    let p = path.clone();
    let (report, measured) = tauri::async_runtime::spawn_blocking(move || hifi_engine::quality::analyze_with(Path::new(&p), measure))
        .await
        .map_err(|e| e.to_string())?
        .map_err(|e| format!("{e:#}"))?;
    if let Some(m) = measured {
        loud.store(&path, m);
    }
    if let Some((size, mtime)) = stamp(&path) {
        q.cache.lock().unwrap().insert(path, Entry { rules: quality::RULES_VERSION, size, mtime, report: report.clone() });
        q.dirty.store(true, Ordering::Release);
    }
    Ok(report)
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Results for two files (a.flac, b.flac) in folder `name`, kept in its quality.json.
    fn two_results(name: &str) -> (Quality, Vec<String>, PathBuf) {
        let d = std::env::temp_dir().join(format!("bitspring-quality-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&d);
        std::fs::create_dir_all(&d).unwrap();
        let q = Quality { file: Some(d.join("quality.json")), ..Default::default() };
        let mut paths = Vec::new();
        for name in ["a.flac", "b.flac"] {
            let path = d.join(name).to_string_lossy().into_owned();
            std::fs::write(&path, b"stands in for audio").unwrap();
            let (size, mtime) = stamp(&path).unwrap();
            let report = Report {
                verdict: quality::Verdict::Genuine,
                sample_rate: 44_100,
                bits: Some(16),
                effective_bits: None,
                cutoff_hz: None,
                wall: false,
                spectrum: Vec::new(),
                peak_db: -1.0,
                clipped: 0,
                analysed_secs: 1.0,
            };
            q.cache.lock().unwrap().insert(path.clone(), Entry { rules: quality::RULES_VERSION, size, mtime, report });
            paths.push(path);
        }
        (q, paths, d)
    }

    /// A file found to play as something else (a DTS-CD): its result goes, at once in the
    /// file the results are kept in too; the others stay.
    #[test]
    fn the_result_for_a_redecoded_file_goes() {
        let (q, paths, d) = two_results("forget");
        q.forget(&paths[..1]);
        assert!(q.cached(&paths[0]).is_none());
        assert!(q.cached(&paths[1]).is_some());
        let saved: HashMap<String, Entry> = hifi_engine::store::load_json(&d.join("quality.json")).unwrap();
        assert_eq!(saved.keys().collect::<Vec<_>>(), [&paths[1]]);
        let _ = std::fs::remove_dir_all(&d);
    }

    /// The saver in the middle of writing what it took before a result was dropped: the
    /// drop is written after it, not overwritten by it.
    #[test]
    fn a_dropped_result_is_written_after_the_saver() {
        let (q, paths, d) = two_results("forget-saver");
        let kept = d.join("quality.json");
        let writing = q.write.lock().unwrap();
        let before = q.cache.lock().unwrap().clone();
        let forgetting = {
            let (q, path) = (q.clone(), paths[0].clone());
            std::thread::spawn(move || q.forget(&[path]))
        };
        std::thread::sleep(Duration::from_millis(200));
        hifi_engine::store::save_json(&kept, &before).unwrap();
        drop(writing);
        forgetting.join().unwrap();
        let saved: HashMap<String, Entry> = hifi_engine::store::load_json(&kept).unwrap();
        assert_eq!(saved.keys().collect::<Vec<_>>(), [&paths[1]]);
        let _ = std::fs::remove_dir_all(&d);
    }
}
