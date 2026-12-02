//! What measuring a track for volume levelling / peak headroom costs when it is opened: how
//! long until it is decoded whole, and how long the meter then takes over it in memory (the
//! old wait); and, measured as it is decoded, how long until the figure is there (the new one
//! pass). A track too long for its window is only measured whole by playing it through: for
//! it, how long until the window is full with the meter on and off.
//! `cargo run --release -p hifi-engine --example level_speed -- <file or CUE track path>...`
use std::path::Path;
use std::sync::mpsc;
use std::time::{Duration, Instant};

use hifi_engine::dsp::loudness;

fn main() -> anyhow::Result<()> {
    for file in std::env::args().skip(1) {
        let path = Path::new(&file);
        let t = Instant::now();
        let track = hifi_engine::open_file(path, hifi_engine::dsd::DsdMode::Pcm)?;
        let opened = t.elapsed().as_secs_f64();
        let whole = track.loads_whole();
        track.wait_for(usize::MAX, Duration::from_secs(120));
        let decoded = t.elapsed().as_secs_f64();
        let m = Instant::now();
        let measured = loudness::measure_loaded(&track);
        let metered = m.elapsed().as_secs_f64();
        drop(track);

        // The same, measured as it is decoded.
        let t = Instant::now();
        let track = hifi_engine::open_file(path, hifi_engine::dsd::DsdMode::Pcm)?;
        track.measure();
        let live = if whole {
            let (tx, rx) = mpsc::channel();
            track.on_measured(move |m| {
                let _ = tx.send((Instant::now(), m));
            });
            match rx.recv_timeout(Duration::from_secs(120)) {
                Ok((at, m)) => format!(
                    "one pass: measured {:.3} s, {:.2} LUFS, true peak {:.3}{}",
                    (at - t).as_secs_f64(),
                    m.lufs.unwrap_or(f64::NEG_INFINITY),
                    m.peak,
                    if Some(&m) == measured.as_ref() { " (same figure)" } else { " (DIFFERENT figure)" }
                ),
                Err(_) => "one pass: no figure".into(),
            }
        } else {
            track.wait_for(usize::MAX, Duration::from_secs(120));
            format!("window full {:.3} s with the meter on, {:.3} s off", t.elapsed().as_secs_f64(), decoded)
        };

        let name = path.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
        println!(
            "{name}: {:.0} s of {} Hz, {} ch | open {:.3} s | decoded {:.3} s | meter {:.3} s | loads whole: {whole} | {} | {live}",
            track.duration_secs(),
            track.sample_rate,
            track.channels,
            opened,
            decoded,
            metered,
            match measured {
                Some(m) => format!("{:.2} LUFS, true peak {:.3}", m.lufs.unwrap_or(f64::NEG_INFINITY), m.peak),
                None => "not measurable in memory".into(),
            }
        );
    }
    Ok(())
}
