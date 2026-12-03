// Reference numbers for the Swift curve (eq-reference.json, read by EqMathTests), from the
// engine's own filter design (hifi_engine::dsp::eq): each band alone and whole presets, at 44.1
// and 96 kHz. To make them again, in a crate of its own outside the workspace:
//
//   [dependencies]
//   hifi-engine = { path = "<repo>/crates/engine" }
//   serde_json = "1"
//
// with this file as src/main.rs, then `cargo run --release > eq-reference.json`.
use hifi_engine::dsp::eq::{Band, Channels, EqPreset, FilterKind, Phase, sections};
use serde_json::{Value, json};
use std::f64::consts::PI;

fn band_db(b: &Band, f: f64, fs: f64) -> f64 {
    let mut b = b.clone();
    b.enabled = true;
    let w = 2.0 * PI * f / fs;
    sections(&b, fs).iter().map(|s| s.magnitude_db(w)).sum()
}

fn r(v: f64) -> f64 {
    (v * 1e9).round() / 1e9
}

fn main() {
    let rates = [44_100.0, 96_000.0];
    let at = |fs: f64| -> Vec<f64> {
        let mut v = vec![10.0, 31.5, 100.0, 440.0, 1000.0, 3150.0, 8000.0, 12500.0, 19000.0, 21000.0];
        if fs > 50_000.0 {
            v.extend([30000.0, 47000.0]);
        }
        v
    };
    let kinds = [
        (FilterKind::Peak, "peak"),
        (FilterKind::LowShelf, "lowShelf"),
        (FilterKind::HighShelf, "highShelf"),
        (FilterKind::LowPass, "lowPass"),
        (FilterKind::HighPass, "highPass"),
        (FilterKind::BandPass, "bandPass"),
        (FilterKind::Notch, "notch"),
        (FilterKind::AllPass, "allPass"),
    ];
    let freqs = [25.0, 1000.0, 6300.0, 21_500.0, 30_000.0];
    let gains = [-12.0, 0.0, 6.0, 40.0];
    let qs = [0.3, 0.71, 4.0, 60.0];
    let mut bands: Vec<Value> = Vec::new();
    for &fs in &rates {
        for &(kind, kname) in &kinds {
            for &freq in &freqs {
                for &gain in &gains {
                    for &q in &qs {
                        let slopes: &[u32] = if kind.has_slope() { &[6, 12, 18, 24, 36, 48] } else { &[12] };
                        // Gains only matter to three kinds: the others once.
                        if !kind.has_gain() && gain != 6.0 {
                            continue;
                        }
                        for &slope in slopes {
                            let b = Band { enabled: true, kind, freq, gain, q, slope, channels: Channels::Both };
                            let pts = at(fs);
                            let db: Vec<f64> = pts.iter().map(|&f| r(band_db(&b, f, fs))).collect();
                            bands.push(json!({"kind": kname, "freq": freq, "gain": gain, "q": q, "slope": slope, "fs": fs, "at": pts, "db": db}));
                        }
                    }
                }
            }
        }
    }

    let pk = |freq: f64, gain: f64, q: f64| Band { enabled: true, kind: FilterKind::Peak, freq, gain, q, slope: 12, channels: Channels::Both };
    let mut presets: Vec<EqPreset> = Vec::new();
    // A ten-band graphic with a smile, the automatic preamp.
    presets.push(EqPreset {
        name: "Graphic".into(),
        auto_preamp: true,
        bands: [(31.5, 4.0), (63.0, 3.0), (125.0, 1.5), (250.0, 0.0), (500.0, -1.0), (1000.0, -1.5), (2000.0, 0.0), (4000.0, 2.0), (8000.0, 3.5), (16000.0, 5.0)]
            .iter()
            .map(|&(f, g)| pk(f, g, 1.41))
            .collect(),
        ..Default::default()
    });
    // A headphone correction: shelves, a high-pass, a manual preamp, balance to the right.
    presets.push(EqPreset {
        name: "Headphones".into(),
        preamp: -6.4,
        auto_preamp: false,
        balance: 1.5,
        bands: vec![
            Band { kind: FilterKind::HighPass, freq: 15.0, q: 0.71, slope: 24, ..Band::default() },
            Band { kind: FilterKind::LowShelf, freq: 105.0, gain: 6.0, q: 0.7, ..Band::default() },
            pk(2700.0, -3.1, 1.41),
            pk(6200.0, 4.2, 3.0),
            Band { kind: FilterKind::HighShelf, freq: 10000.0, gain: -2.5, q: 0.71, ..Band::default() },
            Band { enabled: false, ..pk(400.0, 9.0, 1.0) },
        ],
        ..Default::default()
    });
    // Per-channel bands, a notch and a low-pass, the automatic preamp.
    presets.push(EqPreset {
        name: "Channels".into(),
        auto_preamp: true,
        bands: vec![
            Band { channels: Channels::Left, ..pk(80.0, 5.0, 0.9) },
            Band { channels: Channels::Right, ..pk(3000.0, 8.0, 2.0) },
            Band { kind: FilterKind::Notch, freq: 60.0, q: 10.0, ..Band::default() },
            Band { kind: FilterKind::LowPass, freq: 18000.0, q: 0.71, slope: 18, ..Band::default() },
        ],
        balance: -2.0,
        phase: Phase::Linear,
        ..Default::default()
    });
    // A GraphicEQ curve with two bands over it.
    presets.push(EqPreset {
        name: "Curve".into(),
        auto_preamp: true,
        curve: vec![[20.0, 3.0], [100.0, 1.0], [1000.0, 0.0], [3000.0, -2.0], [8000.0, 4.0], [20000.0, -6.0]],
        bands: vec![pk(1000.0, 2.0, 1.0), Band { kind: FilterKind::LowShelf, freq: 60.0, gain: -3.0, q: 0.71, ..Band::default() }],
        ..Default::default()
    });
    let mut whole: Vec<Value> = Vec::new();
    for p in &presets {
        let p = p.clone().sanitized();
        for &fs in &rates {
            let pts = at(fs);
            let left: Vec<f64> = pts.iter().map(|&f| r(p.response_db(f, fs, 0))).collect();
            let right: Vec<f64> = pts.iter().map(|&f| r(p.response_db(f, fs, 1))).collect();
            whole.push(json!({
                "preset": p, "fs": fs, "at": pts, "left": left, "right": right,
                "maxBoost": r(p.max_boost_db(fs)), "preamp": r(p.effective_preamp(fs)),
            }));
        }
    }
    println!("{}", json!({"bands": bands, "presets": whole}));
}
