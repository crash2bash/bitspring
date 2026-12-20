//! Scan folders with the music inside their zip and rar archives listed, then play every track
//! found, whole and from its middle, and print what came out: to check archives made by real
//! tools against the same files unpacked (the same audio gives the same sum).
//! `archive_check <folder>...`
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

/// A sum of the frames from `from` on, as 16-bit samples.
fn sum(t: &hifi_engine::Track, from: usize) -> u64 {
    let mut h = 0xcbf29ce484222325u64;
    for f in from..t.frames() {
        for c in 0..t.channels {
            h = (h ^ (t.sample(f, c) * 32768.0) as i64 as u64).wrapping_mul(0x100000001b3);
        }
    }
    h
}

fn main() -> anyhow::Result<()> {
    hifi_engine::archive::list_in_library(true);
    let folders: Vec<PathBuf> = std::env::args().skip(1).map(PathBuf::from).collect();
    let started = Instant::now();
    let covers = std::sync::Mutex::new(Vec::new());
    let r = hifi_engine::library::scan(&folders, &[], &[], |_, _| {}, |t, (mime, bytes)| covers.lock().unwrap().push(format!("{} {mime} {}", t.path, bytes.len())));
    println!("scanned {} tracks in {:.0?}, {} failed", r.tracks.len(), started.elapsed(), r.failed.len());
    for (path, why) in &r.failed {
        println!("  FAILED {path}: {why}");
    }
    for c in covers.into_inner().unwrap() {
        println!("  cover {c}");
    }
    let again = Instant::now();
    let second = hifi_engine::library::scan(&folders, &[], &r.tracks, |_, _| {}, |_, _| {});
    println!("scanned again in {:.0?}: {} tracks", again.elapsed(), second.tracks.len());
    for t in &r.tracks {
        let opened = Instant::now();
        let whole = hifi_engine::open_file(Path::new(&t.path), hifi_engine::dsd::DsdMode::Pcm)?;
        let first = whole.wait_for(whole.sample_rate as usize / 10, Duration::from_secs(60)).then(|| opened.elapsed());
        whole.wait_for(usize::MAX, Duration::from_secs(120));
        // (The sums below are of decoded frames only when all of the track is held at once:
        // a long one is decoded a window at a time, and this is not the tool to check it.)
        if whole.ready_frames() < whole.frames() {
            println!("{}\n  too long to check here: {} of {} frames held", t.path, whole.ready_frames(), whole.frames());
            continue;
        }
        let half = t.duration / 2.0;
        let seek = Instant::now();
        let mid = hifi_engine::open_file_at(Path::new(&t.path), hifi_engine::dsd::DsdMode::Pcm, half)?;
        let sought = mid.wait_for(mid.held_from() + 1, Duration::from_secs(60)).then(|| seek.elapsed());
        mid.wait_for(usize::MAX, Duration::from_secs(120));
        println!(
            "{}\n  {} {}/{:?} {:.2}s \"{}\" by {:?} on {:?} cover={} | frames {} sum {:016x} err {:?} first sound {:.0?} | from {} sum {:016x} (whole from there {:016x}) seek {:.0?} cover {:?}",
            t.path,
            t.format,
            t.sample_rate,
            t.bits,
            t.duration,
            t.title,
            t.artist,
            t.album,
            t.has_cover,
            whole.frames(),
            sum(&whole, 0),
            whole.error(),
            first.unwrap_or_default(),
            mid.held_from(),
            sum(&mid, mid.held_from()),
            sum(&whole, mid.held_from()),
            sought.unwrap_or_default(),
            whole.meta.cover.as_ref().map(|c| c.1.len()),
        );
    }
    Ok(())
}
