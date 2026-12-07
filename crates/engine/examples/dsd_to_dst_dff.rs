//! Make a DST-compressed DSDIFF test file from a plain DSD64 (to DSD512) one, all channels kept:
//! `cargo run --release -p hifi-engine --example dsd_to_dst_dff -- <in.dsf|in.dff> <out.dff> [order=32]`.
//!
//! Every frame is coded with one fitted prediction filter of `order` taps per channel (more
//! taps: smaller and slower), checked to decode back to the same bits, and stored plain when
//! coding doesn't make it smaller. Frames are coded on every core. The file gets a CRC per
//! frame and a DSTI index; at the end it is read back through the engine and compared.
//! A last partial frame is filled up with DSD silence (DST frames are always whole). Tags are
//! not copied; the speakers the source names (DSDIFF channel IDs, DSF channel type) are, where
//! DSDIFF's channel IDs can name them, and the output says when they can't. The file is
//! written to a temporary file of its own beside the output (`<out.dff>.<pid>.tmp`), takes its
//! name only once it has read back right, and never replaces the input.

#[path = "../src/dst_enc.rs"]
mod dst_enc;

use std::fs::{File, OpenOptions};
use std::path::{Path, PathBuf};
use std::time::Instant;

use hifi_engine::dsd::{DstDffWriter, dff_ids, dff_names, probe, read_runs};
// The decoder `dst_enc` checks its frames with.
use hifi_engine::dst_dec;

/// FNV-1a over a channel's bytes, to compare input and output without keeping either.
fn fnv(h: &mut u64, bytes: &[u8]) {
    for &b in bytes {
        *h = (*h ^ b as u64).wrapping_mul(0x100_0000_01b3);
    }
}

/// Whether `a` and `b` are one file, by path or (on Unix) as a hard link: writing either would
/// destroy the other.
fn same_file(a: &Path, b: &Path) -> bool {
    let (Ok(ma), Ok(mb)) = (std::fs::metadata(a), std::fs::metadata(b)) else { return false };
    #[cfg(unix)]
    {
        use std::os::unix::fs::MetadataExt;
        if (ma.dev(), ma.ino()) == (mb.dev(), mb.ino()) {
            return true;
        }
    }
    let _ = (ma, mb);
    matches!((a.canonicalize(), b.canonicalize()), (Ok(x), Ok(y)) if x == y)
}

fn main() -> anyhow::Result<()> {
    let args: Vec<String> = std::env::args().collect();
    let usage = "usage: dsd_to_dst_dff <in.dsf|in.dff> <out.dff> [order=32]";
    let input = PathBuf::from(args.get(1).expect(usage));
    let output = PathBuf::from(args.get(2).expect(usage));
    let order: usize = args.get(3).map(|s| s.parse().expect(usage)).unwrap_or(32);
    anyhow::ensure!((1..=128).contains(&order), "order is 1 to 128");
    anyhow::ensure!(!same_file(&input, &output), "{} is the input file: give another name for the output", output.display());
    let (tmp, file) = temp_beside(&output)?;
    // From here on `tmp` is this run's own file: the only one it ever removes.
    let done = convert(&input, &tmp, file, order).and_then(|()| std::fs::rename(&tmp, &output).map_err(Into::into));
    match done {
        Ok(()) => {
            eprintln!("{}: written", output.display());
            Ok(())
        }
        Err(e) => {
            let _ = std::fs::remove_file(&tmp);
            Err(e)
        }
    }
}

/// A new file of this run's own beside `output` (`<output>.<pid>.tmp`, `<output>.<pid>.<n>.tmp`
/// when that is taken), made with `create_new` so nothing that is already there is touched.
fn temp_beside(output: &Path) -> anyhow::Result<(PathBuf, File)> {
    let pid = std::process::id();
    for n in 0..1000u32 {
        let mut name = output.as_os_str().to_owned();
        name.push(if n == 0 { format!(".{pid}.tmp") } else { format!(".{pid}.{n}.tmp") });
        let path = PathBuf::from(name);
        match OpenOptions::new().write(true).create_new(true).open(&path) {
            Ok(f) => return Ok((path, f)),
            Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => continue,
            Err(e) => return Err(anyhow::anyhow!("{}: {e}", path.display())),
        }
    }
    anyhow::bail!("{}: no free name for a temporary file beside it", output.display())
}

/// Code `input` into `output` (open as `file`) and read it back.
fn convert(input: &Path, output: &Path, file: File, order: usize) -> anyhow::Result<()> {
    let h = probe(input)?;
    let fl = hifi_engine::dsdiff_dst::frame_bytes(h.rate)
        .ok_or_else(|| anyhow::anyhow!("DST frames exist for DSD64 to DSD512 of the 44.1 kHz family, this is {} ({} Hz)", hifi_engine::dsd::dsd_name(h.rate), h.rate))? as usize;
    anyhow::ensure!((1..=6).contains(&h.channels), "DST codes 1 to 6 channels, this has {}", h.channels);
    let ch = h.channels;
    let threads = std::thread::available_parallelism().map_or(4, |n| n.get());
    let batch = threads * 4;
    eprintln!("{}: {} ch, {:.1} s; coding with order {order} on {threads} threads", input.display(), ch, h.duration_secs());

    let started = Instant::now();
    let ids: Vec<String> = dff_ids(ch, h.speakers.as_deref()).iter().map(|id| String::from_utf8_lossy(id).trim_end().to_string()).collect();
    match h.speakers.as_deref() {
        Some(s) if dff_names(s) => eprintln!("speakers {:?} kept: channel IDs {}", s, ids.join(" ")),
        Some(s) => eprintln!("speakers {:?} can't be named with DSDIFF channel IDs: written as {} (positions lost)", s, ids.join(" ")),
        None => eprintln!("the source doesn't name its speakers: channel IDs {}", ids.join(" ")),
    }
    let mut w = DstDffWriter::from_file(file, h.rate, ch, h.speakers.as_deref())?;
    let mut pending: Vec<Vec<u8>> = vec![Vec::new(); ch];
    let mut hashes = vec![0xcbf2_9ce4_8422_2325u64; ch];
    let mut total = 0u64; // bytes per channel read
    let (mut frames, mut coded_bytes, mut plain) = (0usize, 0usize, 0usize);
    let mut failure = None;
    let mut flush = |pending: &mut Vec<Vec<u8>>, last: bool| -> std::io::Result<()> {
        if last && !pending[0].is_empty() {
            let whole = pending[0].len().div_ceil(fl) * fl;
            pending.iter_mut().for_each(|p| p.resize(whole, 0x69));
        }
        let n = pending[0].len() / fl;
        if n == 0 {
            return Ok(());
        }
        let signals: Vec<Vec<Vec<u8>>> = (0..n).map(|k| pending.iter().map(|p| p[k * fl..(k + 1) * fl].to_vec()).collect()).collect();
        let mut out: Vec<Vec<u8>> = vec![Vec::new(); n];
        std::thread::scope(|s| {
            for (sig, o) in signals.chunks(n.div_ceil(threads)).zip(out.chunks_mut(n.div_ceil(threads))) {
                s.spawn(move || {
                    for (sig, o) in sig.iter().zip(o) {
                        *o = dst_enc::encode_frame(sig, order);
                    }
                });
            }
        });
        for (sig, f) in signals.iter().zip(&out) {
            w.frame(f, Some(&dst_enc::interleave(sig)))?;
            frames += 1;
            coded_bytes += f.len();
            plain += usize::from(f[0] & 0x80 == 0);
        }
        pending.iter_mut().for_each(|p| {
            p.drain(..n * fl);
        });
        Ok(())
    };
    read_runs(input, |runs| {
        total += runs[0].len() as u64;
        for ((p, r), hash) in pending.iter_mut().zip(runs).zip(&mut hashes) {
            p.extend_from_slice(r);
            fnv(hash, r);
        }
        if pending[0].len() >= batch * fl {
            if let Err(e) = flush(&mut pending, false) {
                failure = Some(e);
                return false;
            }
            eprint!("\r{} frames", total / fl as u64);
        }
        true
    })?;
    if let Some(e) = failure {
        return Err(e.into());
    }
    flush(&mut pending, true)?;
    w.finish(true)?;
    let took = started.elapsed().as_secs_f64();
    let raw = frames * ch * fl;
    eprintln!(
        "\r{frames} frames ({plain} stored plain), {:.1} MB → {:.1} MB ({:.0} %), {took:.1} s",
        raw as f64 / 1e6,
        coded_bytes as f64 / 1e6,
        100.0 * coded_bytes as f64 / raw as f64
    );

    // Read it back the way the player does and compare (the padded tail aside).
    let mut back = vec![0xcbf2_9ce4_8422_2325u64; ch];
    let mut left = total;
    let h2 = read_runs(output, |runs| {
        let n = (runs[0].len() as u64).min(left) as usize;
        for (hash, r) in back.iter_mut().zip(runs) {
            fnv(hash, &r[..n]);
        }
        left -= n as u64;
        left > 0
    })?;
    anyhow::ensure!(h2.channels == ch && back == hashes, "{}: read back, it differs from the input", output.display());
    eprintln!("reads back bit for bit ({:.1} s)", h2.duration_secs());
    Ok(())
}
