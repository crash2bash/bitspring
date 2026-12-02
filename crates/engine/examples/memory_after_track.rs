//! How much memory the process keeps after a track is let go of: decodes a file into its
//! window twice, dropping it each time, and prints the process's footprint (macOS
//! `footprint`, else RSS) at each step. Before 0.26.1 a 24/192 file left ~195 MB behind.
//! `cargo run --release -p hifi-engine --example memory_after_track -- <file>`
use std::path::Path;
use std::process::Command;
use std::time::Duration;

fn footprint() -> String {
    let pid = std::process::id().to_string();
    if cfg!(target_os = "macos") {
        let out = Command::new("footprint").arg(&pid).output().map(|o| String::from_utf8_lossy(&o.stdout).into_owned()).unwrap_or_default();
        out.lines().find(|l| l.contains("Footprint:")).map(|l| l.trim().to_string()).unwrap_or(out)
    } else {
        let s = std::fs::read_to_string("/proc/self/status").unwrap_or_default();
        s.lines().find(|l| l.starts_with("VmRSS")).unwrap_or("").to_string()
    }
}

fn main() -> anyhow::Result<()> {
    let file = std::env::args().nth(1).expect("a file");
    println!("start:           {}", footprint());
    for round in 1..=2 {
        let track = hifi_engine::open_file(Path::new(&file), hifi_engine::dsd::DsdMode::Pcm)?;
        // Decoded as far as the window lets it run ahead of a reader that never moves.
        track.wait_for(usize::MAX, Duration::from_secs(20));
        std::thread::sleep(Duration::from_secs(2));
        println!("round {round} decoded: {}", footprint());
        drop(track);
        std::thread::sleep(Duration::from_millis(1500));
        println!("round {round} dropped: {}", footprint());
    }
    Ok(())
}
