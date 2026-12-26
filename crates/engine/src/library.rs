//! Music library: scan folders for audio files, read tags without decoding, group into albums.

use std::collections::HashMap;
use std::fs::File;
use std::path::{Path, PathBuf};
use std::sync::Mutex;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::time::UNIX_EPOCH;

use anyhow::{Context, Result, anyhow};
use serde::{Deserialize, Serialize};
use symphonia::core::codecs::audio::{AudioCodecId, AudioCodecParameters};
use symphonia::core::codecs::audio::well_known::{
    CODEC_ID_AAC, CODEC_ID_ALAC, CODEC_ID_MP1, CODEC_ID_MP2, CODEC_ID_MP3, CODEC_ID_OPUS, CODEC_ID_PCM_F32BE,
    CODEC_ID_PCM_F32BE_PLANAR, CODEC_ID_PCM_F32LE, CODEC_ID_PCM_F32LE_PLANAR, CODEC_ID_PCM_F64BE,
    CODEC_ID_PCM_F64BE_PLANAR, CODEC_ID_PCM_F64LE, CODEC_ID_PCM_F64LE_PLANAR, CODEC_ID_VORBIS,
};
use symphonia::core::formats::probe::Hint;
use symphonia::core::formats::{FormatOptions, TrackType};
use symphonia::core::io::MediaSourceStream;
use symphonia::core::meta::MetadataOptions;

use crate::decode::read_meta;

pub const AUDIO_EXTENSIONS: [&str; 18] = ["flac", "wav", "aif", "aiff", "m4a", "alac", "mp3", "ogg", "opus", "caf", "mka", "dsf", "dff", "ape", "wv", "tta", "iso", "dts"];

pub fn is_audio(p: &Path) -> bool {
    p.extension()
        .and_then(|e| e.to_str())
        .is_some_and(|e| AUDIO_EXTENSIONS.contains(&e.to_ascii_lowercase().as_str()))
}

/// Everything the library knows about one file. Cheap to (de)serialise for the on-disk index.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TrackInfo {
    pub path: String,
    pub title: String,
    pub artist: Option<String>,
    pub album_artist: Option<String>,
    pub album: Option<String>,
    pub genre: Option<String>,
    pub year: Option<String>,
    pub track_number: Option<u64>,
    pub disc_number: Option<u64>,
    pub duration: f64,
    pub sample_rate: u32,
    pub bits: Option<u32>,
    pub channels: usize,
    /// Container/codec as the user knows it: FLAC, ALAC, WAV, AIFF, MP3, AAC…
    pub format: String,
    pub lossless: bool,
    pub has_cover: bool,
    /// For incremental rescans: unchanged size + mtime ⇒ reuse this entry.
    pub size: u64,
    pub mtime: u64,
    /// The [`SCANNER`] that read the file: an entry from an older one is read again where
    /// that one missed something (see [`TrackInfo::stale`]). 0: saved before there was one.
    #[serde(default)]
    pub scanner: u32,
}

/// Goes up when [`scan_file`] comes to make more of some files: 1, DTS-CDs found;
/// 2, Cyrillic tags in Windows-1251.
pub const SCANNER: u32 = 2;

impl TrackInfo {
    /// Read by an older [`SCANNER`] that may have missed something in this file, though it
    /// hasn't changed: before 1, a DTS-CD listed as the stereo PCM it hides in; before 2,
    /// Cyrillic tags listed as Western letters.
    pub fn stale(&self) -> bool {
        (self.scanner < 1 && crate::dts::may_hide_dts(self.sample_rate, self.channels, self.bits, !self.lossless))
            || (self.scanner < 2 && crate::cyrillic::misread(self.words()))
    }

    /// What its tags say, in words.
    fn words(&self) -> impl Iterator<Item = &str> {
        let more = [&self.artist, &self.album_artist, &self.album, &self.genre];
        std::iter::once(self.title.as_str()).chain(more.into_iter().filter_map(|w| w.as_deref()))
    }

    /// The entry of a file whose PCM turned out to be a DTS stream (DTS-CD): listed as what
    /// that decodes to.
    pub(crate) fn is_dts_cd(&mut self, found: &crate::dts::Found) {
        self.channels = found.channels();
        self.bits = None;
        self.lossless = false;
        self.format = crate::dts::CD_FORMAT.to_string();
    }

    /// The bytes the entry takes in memory, its words with it.
    pub(crate) fn weight(&self) -> usize {
        let more = [&self.artist, &self.album_artist, &self.album, &self.genre, &self.year];
        size_of::<Self>() + self.path.len() + self.title.len() + self.format.len() + more.into_iter().flatten().map(String::len).sum::<usize>()
    }

    /// Above CD quality: more than 16 bits or faster than 48 kHz.
    pub fn hi_res(&self) -> bool {
        self.lossless && (self.sample_rate > 48_000 || self.bits.is_some_and(|b| b > 16))
        // (DSD: its 1-bit rate is in the MHz, so it always counts.)
    }
}

pub type Cover = (String, Vec<u8>);

fn file_stamp(p: &Path) -> Option<(u64, u64)> {
    let m = std::fs::metadata(p).ok()?;
    let mtime = m.modified().ok()?.duration_since(UNIX_EPOCH).ok()?.as_secs();
    Some((m.len(), mtime))
}

/// Read tags and stream parameters only — no audio is decoded, so this takes milliseconds.
/// A file's length in seconds from its header alone, its tags and audio left unread (what a
/// CUE sheet's guess is checked against). None when the header doesn't say, or for DSD.
pub(crate) fn header_duration(path: &Path) -> Option<f64> {
    if crate::dsd::is_dsd_path(path) {
        return None;
    }
    if crate::dts::is_dts_path(path) {
        return crate::dts::header_duration(path);
    }
    if crate::lossless::is_lossless_extra(path) {
        let (frames, rate) = crate::lossless::header_length(path)?;
        return (rate > 0).then(|| frames as f64 / rate as f64);
    }
    source_header_duration(Box::new(File::open(path).ok()?), path.extension().and_then(|e| e.to_str()))
}

/// [`header_duration`] of a file read through `source` (one on a share), for the formats the
/// PCM decoders read and APE (`ext` its extension): None for the others, and when the header doesn't say.
pub fn source_header_duration(source: Box<dyn symphonia::core::io::MediaSource>, ext: Option<&str>) -> Option<f64> {
    if ext.is_some_and(crate::lossless::streams) {
        return crate::lossless::source_seconds(source);
    }
    let mss = MediaSourceStream::new(source, Default::default());
    let mut hint = Hint::new();
    if let Some(ext) = ext {
        hint.with_extension(&ext.to_ascii_lowercase());
    }
    let format = symphonia::default::get_probe().probe(&hint, mss, FormatOptions::default(), MetadataOptions::default()).ok()?;
    let track = format.default_track(TrackType::Audio)?;
    let (frames, rate) = (track.num_frames?, track.codec_params.as_ref().and_then(|p| p.audio())?.sample_rate?);
    (rate > 0).then(|| frames as f64 / rate as f64)
}

pub fn scan_file(path: &Path) -> Result<(TrackInfo, Option<Cover>)> {
    // A track inside an archive: read from where it is (see `crate::archive`).
    if let Some((archive, inside)) = path.to_str().and_then(crate::archive::split) {
        return crate::archive::scan_one(Path::new(archive), inside);
    }
    let (size, mtime) = file_stamp(path).ok_or_else(|| anyhow!("cannot stat {}", path.display()))?;
    if crate::dsd::is_dsd_path(path) {
        return scan_dsd(path, size, mtime);
    }
    if crate::dts::is_dts_path(path) {
        return scan_dts(path, size, mtime);
    }
    let (mut info, cover) = scan_pcm(path, size, mtime)?;
    // DTS hidden in 16-bit PCM (DTS-CD): listed as what it decodes to.
    if crate::dts::may_hide_dts(info.sample_rate, info.channels, info.bits, !info.lossless)
        && let Some(found) = crate::dts::sniff_file(path, info.sample_rate)
    {
        info.is_dts_cd(&found);
    }
    Ok((info, cover))
}

/// Everything but DSD and `.dts`: what symphonia or [`crate::lossless`] reads.
fn scan_pcm(path: &Path, size: u64, mtime: u64) -> Result<(TrackInfo, Option<Cover>)> {
    if crate::lossless::is_lossless_extra(path) {
        let i = crate::lossless::probe(path)?;
        let title = i.meta.title.clone().unwrap_or_else(|| path.file_stem().map(|s| s.to_string_lossy().into_owned()).unwrap_or_default());
        let m = i.meta.clone();
        let info = TrackInfo {
            path: path.to_string_lossy().into_owned(),
            title,
            artist: m.artist,
            album_artist: m.album_artist,
            album: m.album,
            genre: m.genre,
            year: m.year,
            track_number: m.track_number,
            disc_number: m.disc_number,
            duration: i.duration_secs(),
            sample_rate: i.sample_rate,
            bits: Some(i.bits),
            channels: i.channels,
            format: i.kind.name().to_string(),
            lossless: true,
            has_cover: m.cover.is_some(),
            size,
            mtime,
            scanner: SCANNER,
        };
        return Ok((info, i.meta.cover));
    }
    let file = File::open(path).with_context(|| format!("open {}", path.display()))?;
    scan_source(Box::new(file), path, size, mtime, true)
}

/// [`scan_pcm`] of what `source` holds, for the formats symphonia reads: `path` is the entry's
/// path (its name gives the format and, without a title tag, the title), `size` and `mtime`
/// its stamp. `on_disk`: `path` is a file of its own, so what the decoder doesn't read of it
/// can be read from there (a WAV's tags); false for a file inside an archive.
pub(crate) fn scan_source(
    source: Box<dyn symphonia::core::io::MediaSource>,
    path: &Path,
    size: u64,
    mtime: u64,
    on_disk: bool,
) -> Result<(TrackInfo, Option<Cover>)> {
    let mss = MediaSourceStream::new(source, Default::default());
    let mut hint = Hint::new();
    let ext = path.extension().and_then(|e| e.to_str()).unwrap_or("").to_ascii_lowercase();
    hint.with_extension(&ext);
    let mut format = symphonia::default::get_probe()
        .probe(&hint, mss, FormatOptions::default(), MetadataOptions::default())
        .context("unrecognised format")?;
    let mut meta = read_meta(&mut *format);
    if on_disk {
        crate::tags::fill_from_file(path, &mut meta);
    }
    let track = format.default_track(TrackType::Audio).ok_or_else(|| anyhow!("no audio track"))?;
    let audio = track.codec_params.as_ref().and_then(|p| p.audio()).ok_or_else(|| anyhow!("no audio params"))?;
    let sample_rate = audio.sample_rate.unwrap_or(0);
    let bits = source_bit_depth(audio);
    // Opus' length counts its encoder delay, which playback cuts (see `decode::open`).
    let delay = if audio.codec == CODEC_ID_OPUS { crate::opus::delay(track.delay, audio) as u64 } else { 0 };
    let duration = match (track.num_frames, sample_rate) {
        (Some(n), r) if r > 0 => n.saturating_sub(delay) as f64 / r as f64,
        _ => 0.0,
    };

    // MP4 containers hold either ALAC (lossless) or AAC, and Ogg or MKA may hold Opus; only
    // the codec id tells them apart.
    let (format_name, lossless) = match ext.as_str() {
        _ if audio.codec == CODEC_ID_ALAC => ("ALAC", true),
        _ if audio.codec == CODEC_ID_AAC => ("AAC", false),
        _ if audio.codec == CODEC_ID_OPUS => ("Opus", false),
        "flac" => ("FLAC", true),
        "wav" => ("WAV", true),
        "aif" | "aiff" => ("AIFF", true),
        "caf" => ("CAF", bits.is_some()),
        "mp3" => ("MP3", false),
        "ogg" => ("Vorbis", false),
        "mka" => ("MKA", bits.is_some()),
        _ => ("?", false),
    };

    let title = meta.title.clone().unwrap_or_else(|| {
        path.file_stem().map(|s| s.to_string_lossy().into_owned()).unwrap_or_default()
    });
    let info = TrackInfo {
        path: path.to_string_lossy().into_owned(),
        title,
        artist: meta.artist,
        album_artist: meta.album_artist,
        album: meta.album,
        genre: meta.genre,
        year: meta.year,
        track_number: meta.track_number,
        disc_number: meta.disc_number,
        duration,
        sample_rate,
        bits,
        channels: audio.channels.as_ref().map_or(2, |c| c.count()),
        format: format_name.to_string(),
        lossless,
        has_cover: meta.cover.is_some(),
        size,
        mtime,
        scanner: SCANNER,
    };
    Ok((info, meta.cover))
}

/// `.dts` files: tags they have none, the title is the file's name.
fn scan_dts(path: &Path, size: u64, mtime: u64) -> Result<(TrackInfo, Option<Cover>)> {
    let i = crate::dts::probe(path)?;
    let info = TrackInfo {
        path: path.to_string_lossy().into_owned(),
        title: path.file_stem().map(|s| s.to_string_lossy().into_owned()).unwrap_or_default(),
        artist: None,
        album_artist: None,
        album: None,
        genre: None,
        year: None,
        track_number: None,
        disc_number: None,
        duration: i.duration_secs(),
        sample_rate: i.sample_rate(),
        bits: None,
        channels: i.found.channels(),
        format: crate::dts::FILE_FORMAT.to_string(),
        lossless: false,
        has_cover: false,
        size,
        mtime,
        scanner: SCANNER,
    };
    Ok((info, None))
}

/// DSD files: the rate is the 1-bit rate (2 822 400 for DSD64) and `bits` is 1, which the UI
/// shows as "DSD64".
fn scan_dsd(path: &Path, size: u64, mtime: u64) -> Result<(TrackInfo, Option<Cover>)> {
    let h = crate::dsd::probe(path)?;
    let meta = h.meta.clone();
    let title = meta.title.clone().unwrap_or_else(|| {
        path.file_stem().map(|s| s.to_string_lossy().into_owned()).unwrap_or_default()
    });
    let info = TrackInfo {
        path: path.to_string_lossy().into_owned(),
        title,
        artist: meta.artist,
        album_artist: meta.album_artist,
        album: meta.album,
        genre: meta.genre,
        year: meta.year,
        track_number: meta.track_number,
        disc_number: meta.disc_number,
        duration: h.duration_secs(),
        sample_rate: h.rate,
        bits: Some(1),
        channels: h.channels,
        format: h.container.to_string(),
        lossless: true,
        has_cover: meta.cover.is_some(),
        size,
        mtime,
        scanner: SCANNER,
    };
    Ok((info, meta.cover))
}

/// Source precision for both the library index and the playing track.
pub(crate) fn source_bit_depth(audio: &AudioCodecParameters) -> Option<u32> {
    match (audio.bits_per_sample, audio.codec) {
        (None, CODEC_ID_ALAC) => alac_bit_depth(audio.extra_data.as_deref()?),
        // A plain float WAV states no width: its samples' own.
        (None, c) if F32_CODECS.contains(&c) => Some(32),
        (None, c) if F64_CODECS.contains(&c) => Some(64),
        (bits, _) => bits,
    }
}

const F32_CODECS: [AudioCodecId; 4] = [CODEC_ID_PCM_F32LE, CODEC_ID_PCM_F32BE, CODEC_ID_PCM_F32LE_PLANAR, CODEC_ID_PCM_F32BE_PLANAR];
const F64_CODECS: [AudioCodecId; 4] = [CODEC_ID_PCM_F64LE, CODEC_ID_PCM_F64BE, CODEC_ID_PCM_F64LE_PLANAR, CODEC_ID_PCM_F64BE_PLANAR];

/// The source's samples are floating point (float WAV, AIFF, CAF), not integers.
pub(crate) fn source_is_float(audio: &AudioCodecParameters) -> bool {
    use symphonia::core::audio::sample::SampleFormat;
    !codec_is_lossy(audio.codec)
        && (F32_CODECS.contains(&audio.codec)
            || F64_CODECS.contains(&audio.codec)
            || matches!(audio.sample_format, Some(SampleFormat::F32 | SampleFormat::F64)))
}

/// Bit depth from an ALAC magic cookie (Apple's ALACSpecificConfig: frameLength u32,
/// compatibleVersion u8, bitDepth u8, …), optionally preceded by `frma` and `alac` atom headers.
/// Symphonia parses this too but doesn't expose it before decoding.
fn alac_bit_depth(cookie: &[u8]) -> Option<u32> {
    let cookie = if cookie.get(4..8) == Some(b"frma") { cookie.get(12..)? } else { cookie };
    let config = match cookie.get(4..8) {
        Some(b"alac") => cookie.get(12..)?,
        _ => cookie,
    };
    let depth = *config.get(5)? as u32;
    matches!(depth, 16 | 20 | 24 | 32).then_some(depth)
}

/// All audio files under `folders`, recursively, skipping hidden entries.
pub fn find_audio_files(folders: &[PathBuf]) -> Vec<PathBuf> {
    find_files(folders, &[]).audio
}

/// The folders under `folders` (less the `skip` ones) that hold audio files: where a sheet
/// the file system hides may be (see [`crate::cue::keep_hidden_sheets_in`]).
pub fn audio_dirs(folders: &[PathBuf], skip: &[PathBuf]) -> Vec<PathBuf> {
    let mut dirs: Vec<PathBuf> = find_files(folders, skip).audio.iter().filter_map(|f| f.parent().map(Path::to_path_buf)).collect();
    dirs.sort();
    dirs.dedup();
    dirs
}

/// What [`find_files`] found, each list sorted, a file once.
#[derive(Default)]
struct Found {
    audio: Vec<PathBuf>,
    sheets: Vec<PathBuf>,
    /// Zip and rar archives, whose music the library lists as a folder's (see
    /// [`crate::archive`]).
    archives: Vec<PathBuf>,
}

/// All audio files, CUE sheets and archives under `folders`, recursively, skipping hidden
/// entries and the `skip` folders with everything in them.
///
/// The walk never enters a folder that is on the skip list, so the nearest listed folder
/// decides: a folder added inside a skipped one is scanned (it is walked as a root of its
/// own), a folder skipped inside that one is not. A folder on both lists is skipped.
fn find_files(folders: &[PathBuf], skip: &[PathBuf]) -> Found {
    find_files_counting(folders, skip, |_| {})
}

/// [`find_files`], telling `on_found` how many files (music, archives) it has found so far.
///
/// Made for a network drive, where every question to the disk is a round trip: what an entry
/// is comes with the folder's listing (a file's own look only for a link, which may lead to a
/// folder), and several folders are listed at once.
fn find_files_counting(
    folders: &[PathBuf],
    skip: &[PathBuf],
    on_found: impl Fn(usize) + Sync,
) -> Found {
    /// One folder's files, and the folders in it to walk next.
    fn list(dir: &Path, skip: &[PathBuf]) -> (Vec<PathBuf>, Found) {
        let (mut subdirs, mut found) = (Vec::new(), Found::default());
        // `Path` compares by components: "/a/b/" and "/a/b" are the same folder, "/a/bc" is not.
        if skip.iter().any(|s| s == dir) {
            return (subdirs, found);
        }
        let Ok(entries) = std::fs::read_dir(dir) else { return (subdirs, found) };
        for e in entries.filter_map(|e| e.ok()) {
            if e.file_name().to_str().is_some_and(|n| n.starts_with('.')) {
                continue;
            }
            let p = e.path();
            let is_dir = match e.file_type() {
                Ok(t) if !t.is_symlink() => t.is_dir(),
                _ => p.is_dir(),
            };
            if is_dir {
                subdirs.push(p);
            } else if is_audio(&p) {
                found.audio.push(p);
            } else if crate::cue::is_sheet(&p) {
                found.sheets.push(p);
            } else if crate::archive::is_archive(&p) && !skip.contains(&p) {
                // (an archive is a folder of the library: skipped as one)
                found.archives.push(p);
            }
        }
        // (and the ones the file system hides, as copies: see cue::keep_hidden_sheets_in)
        found.sheets.extend(crate::cue::hidden_in(dir));
        (subdirs, found)
    }

    /// The folders waiting to be listed, and how many are being listed now (more may come
    /// from those: the walk is over when none wait and none are being listed). A folder is
    /// listed once, though a library folder inside another is reached twice.
    struct Walk {
        waiting: Vec<PathBuf>,
        listing: usize,
        seen: std::collections::HashSet<PathBuf>,
    }
    /// A folder being listed: done with, even by a panic, it lets the others see whether the
    /// walk is over (else they would wait for it for ever).
    struct Listing<'a>(&'a Mutex<Walk>, &'a std::sync::Condvar, Vec<PathBuf>);
    impl Drop for Listing<'_> {
        fn drop(&mut self) {
            let mut w = self.0.lock().unwrap_or_else(|e| e.into_inner());
            let more = std::mem::take(&mut self.2);
            w.waiting.extend(more.into_iter().rev());
            w.listing -= 1;
            self.1.notify_all();
        }
    }
    let walk = Mutex::new(Walk { waiting: folders.iter().rev().cloned().collect(), listing: 0, seen: Default::default() });
    let turn = std::sync::Condvar::new();
    let found = Mutex::new(Found::default());
    let workers = std::thread::available_parallelism().map_or(4, |n| n.get()).clamp(4, 8);
    std::thread::scope(|s| {
        for _ in 0..workers {
            s.spawn(|| loop {
                let dir = {
                    let mut w = walk.lock().unwrap_or_else(|e| e.into_inner());
                    loop {
                        if let Some(d) = w.waiting.pop() {
                            if !w.seen.insert(d.clone()) {
                                continue;
                            }
                            w.listing += 1;
                            break Some(d);
                        }
                        if w.listing == 0 {
                            break None;
                        }
                        w = turn.wait(w).unwrap_or_else(|e| e.into_inner());
                    }
                };
                let Some(dir) = dir else {
                    turn.notify_all();
                    break;
                };
                let mut listing = Listing(&walk, &turn, Vec::new());
                let (subdirs, here) = list(&dir, skip);
                listing.2 = subdirs;
                if !here.audio.is_empty() || !here.sheets.is_empty() || !here.archives.is_empty() {
                    let mut f = found.lock().unwrap();
                    f.audio.extend(here.audio);
                    f.sheets.extend(here.sheets);
                    f.archives.extend(here.archives);
                    on_found(f.audio.len() + f.archives.len());
                }
            });
        }
    });
    let mut found = found.into_inner().unwrap();
    for v in [&mut found.audio, &mut found.sheets, &mut found.archives] {
        v.sort();
        v.dedup();
    }
    found
}

/// The file a library path names: itself, or the image a CUE or SACD track is part of. For a
/// track inside an archive that is its path there (`…/Album.zip/CD1/01.flac`), so the folder it
/// is in is the archive, or a folder inside it; [`crate::source_file`] gives the archive.
pub fn file_of(path: &str) -> &str {
    crate::sacd::split(crate::cue::split(path).0).0
}

/// The tracks a CUE sheet makes of one image file: the image's stream parameters and tags,
/// with the sheet's titles, numbers and lengths.
pub(crate) fn image_tracks(sheet: &crate::cue::CueFile, file: &TrackInfo) -> Vec<TrackInfo> {
    // (The image's own words are copied into each track: no longer than a sheet's may be.)
    let clip = |s: &Option<String>| s.as_deref().map(crate::cue::clipped);
    let file = &TrackInfo {
        path: file.path.clone(),
        title: crate::cue::clipped(&file.title),
        artist: clip(&file.artist),
        album_artist: clip(&file.album_artist),
        album: clip(&file.album),
        genre: clip(&file.genre),
        year: clip(&file.year),
        format: file.format.clone(),
        ..*file
    };
    let total = (file.duration * crate::cue::FRAMES_PER_SEC as f64).round() as u64;
    sheet
        .ranges()
        .into_iter()
        .enumerate()
        .filter(|(_, r)| r.start < total || total == 0)
        .map(|(i, r)| {
            let m = sheet.meta(i);
            let end = r.end.unwrap_or(total).max(r.start);
            TrackInfo {
                path: crate::cue::track_path(&file.path, r),
                title: m.title.unwrap_or_else(|| format!("{} {:02}", file.title, sheet.tracks[i].number)),
                artist: m.artist.or_else(|| file.artist.clone()),
                album_artist: m.album_artist.or_else(|| file.album_artist.clone()),
                album: m.album.or_else(|| file.album.clone()),
                genre: m.genre.or_else(|| file.genre.clone()),
                year: m.year.or_else(|| file.year.clone()),
                track_number: m.track_number,
                disc_number: m.disc_number.or(file.disc_number),
                duration: (end - r.start) as f64 / crate::cue::FRAMES_PER_SEC as f64,
                ..file.clone()
            }
        })
        .collect()
}

pub struct ScanResult {
    pub tracks: Vec<TrackInfo>,
    /// Files that couldn't be read, with the reason.
    pub failed: Vec<(String, String)>,
    /// Tracks of `tracks` that now play as another format or number of channels than
    /// `previous` had them (a DTS-CD found in a file listed before as stereo PCM): what was
    /// measured of them before (loudness, the quality check) is of something else.
    pub redecoded: Vec<String>,
}

/// Scan `folders` without the `skip` ones (see [`find_files`] for how the two lists meet),
/// reusing entries from `previous` whose size and mtime are unchanged (unless an older
/// [`SCANNER`] read them, see [`TrackInfo::stale`]). A track that was in `previous` and now
/// sits in a skipped folder is simply not in the result.
/// Runs on all cores. `on_progress(done, total)` is called as files complete, and before that,
/// while the files are still being looked for, with `total` 0 and `done` the number found so
/// far; `on_cover` gets the embedded artwork of each newly scanned file that has one.
pub fn scan(
    folders: &[PathBuf],
    skip: &[PathBuf],
    previous: &[TrackInfo],
    on_progress: impl Fn(usize, usize) + Sync,
    on_cover: impl Fn(&TrackInfo, Cover) + Sync,
) -> ScanResult {
    let Found { audio: files, sheets, archives } = find_files_counting(folders, skip, |n| on_progress(n, 0));
    // Albums ripped to one file with a CUE sheet: the file gives way to the sheet's tracks.
    let images = crate::cue::images(&files, &sheets);
    let files: Vec<PathBuf> = files.into_iter().filter(|f| !images.iter().any(|i| &i.file == f)).collect();
    let known: HashMap<&str, &TrackInfo> = previous.iter().map(|t| (t.path.as_str(), t)).collect();
    // An image scanned before (same size and time) needs no new look for its cover.
    let known_images: std::collections::HashSet<(&str, u64, u64)> =
        previous.iter().filter_map(|t| match crate::cue::split(&t.path) {
            (file, Some(_)) => Some((file, t.size, t.mtime)),
            _ => None,
        }).collect();
    // What was listed before of each archive (by how the paths are spelled: asked about only
    // for the archives found now).
    let mut known_archives: HashMap<&str, Vec<&TrackInfo>> = HashMap::new();
    if !archives.is_empty() {
        for t in previous {
            for (archive, _) in crate::archive::spelled(&t.path) {
                known_archives.entry(archive).or_default().push(t);
            }
        }
    }
    let total = files.len() + images.len() + archives.len();
    let next = AtomicUsize::new(0);
    let done = AtomicUsize::new(0);
    let results: Mutex<Vec<Vec<TrackInfo>>> = Mutex::new(vec![Vec::new(); total]);
    let failed = Mutex::new(Vec::new());
    let workers = std::thread::available_parallelism().map_or(4, |n| n.get()).min(8);

    std::thread::scope(|s| {
        for _ in 0..workers {
            s.spawn(|| loop {
                let i = next.fetch_add(1, Ordering::Relaxed);
                if i >= total {
                    break;
                }
                if let Some(path) = i.checked_sub(files.len() + images.len()).map(|a| &archives[a]) {
                    // An archive: its tracks (read again only when the archive has changed).
                    let key = path.to_string_lossy();
                    let before = known_archives.get(key.as_ref()).map_or(&[][..], |ts| ts.as_slice());
                    let listed = file_stamp(path)
                        .ok_or_else(|| anyhow!("cannot stat"))
                        .and_then(|(size, mtime)| crate::archive::scan(path, size, mtime, skip, before, &on_cover));
                    let entry = match listed {
                        Ok(found) => {
                            failed.lock().unwrap().extend(found.failed);
                            found.tracks
                        }
                        Err(e) => {
                            failed.lock().unwrap().push((key.into_owned(), format!("{e:#}")));
                            Vec::new()
                        }
                    };
                    results.lock().unwrap()[i] = entry;
                    on_progress(done.fetch_add(1, Ordering::Relaxed) + 1, total);
                    continue;
                }
                let Some(path) = files.get(i) else {
                    // An image: its header (milliseconds), then the sheet's tracks.
                    let image = &images[i - files.len()];
                    let key = image.file.to_string_lossy();
                    let entry = match scan_file(&image.file) {
                        Ok((t, cover)) => {
                            let tracks = image_tracks(&image.sheet, &t);
                            if let (Some(c), Some(first)) = (cover, tracks.first())
                                && !known_images.contains(&(key.as_ref(), t.size, t.mtime))
                            {
                                on_cover(first, c);
                            }
                            tracks
                        }
                        Err(e) => {
                            failed.lock().unwrap().push((key.into_owned(), format!("{e:#}")));
                            Vec::new()
                        }
                    };
                    results.lock().unwrap()[i] = entry;
                    on_progress(done.fetch_add(1, Ordering::Relaxed) + 1, total);
                    continue;
                };
                // A SACD image: its tracks (all again only when the image has changed).
                if crate::sacd::is_iso(path) {
                    let key = path.to_string_lossy();
                    let stamp = file_stamp(path);
                    let before: Vec<TrackInfo> = previous
                        .iter()
                        .filter(|t| crate::sacd::split(&t.path).0 == key && Some((t.size, t.mtime)) == stamp)
                        .cloned()
                        .collect();
                    let entry = if !before.is_empty() {
                        before
                    } else {
                        match stamp.ok_or_else(|| anyhow!("cannot stat")).and_then(|(size, mtime)| crate::sacd::scan(path, size, mtime)) {
                            Ok(v) => v,
                            Err(e) => {
                                failed.lock().unwrap().push((key.into_owned(), format!("{e:#}")));
                                Vec::new()
                            }
                        }
                    };
                    results.lock().unwrap()[i] = entry;
                    on_progress(done.fetch_add(1, Ordering::Relaxed) + 1, total);
                    continue;
                }
                let key = path.to_string_lossy();
                let reused = known
                    .get(key.as_ref())
                    .filter(|t| file_stamp(path) == Some((t.size, t.mtime)) && !t.stale())
                    .map(|t| TrackInfo { scanner: SCANNER, ..(*t).clone() });
                let entry = match reused {
                    Some(t) => Some(t),
                    None => match scan_file(path) {
                        Ok((t, cover)) => {
                            if let Some(c) = cover {
                                on_cover(&t, c);
                            }
                            Some(t)
                        }
                        Err(e) => {
                            failed.lock().unwrap().push((key.into_owned(), format!("{e:#}")));
                            None
                        }
                    },
                };
                results.lock().unwrap()[i] = entry.into_iter().collect();
                on_progress(done.fetch_add(1, Ordering::Relaxed) + 1, total);
            });
        }
    });

    let tracks: Vec<TrackInfo> = results.into_inner().unwrap().into_iter().flatten().collect();
    let redecoded = tracks
        .iter()
        .filter(|t| known.get(t.path.as_str()).is_some_and(|p| (&p.format, p.channels) != (&t.format, t.channels)))
        .map(|t| t.path.clone())
        .collect();
    ScanResult { tracks, failed: failed.into_inner().unwrap(), redecoded }
}

// ---------------------------------------------------------------------------------------------
// Albums
// ---------------------------------------------------------------------------------------------

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Album {
    /// Stable id derived from artist + title (survives rescans).
    pub id: String,
    pub title: String,
    pub artist: String,
    pub year: Option<String>,
    pub genre: Option<String>,
    /// Indices into the track list, in play order (disc, track number, path).
    pub tracks: Vec<usize>,
    pub duration: f64,
    /// Best format on the album, e.g. 24 bit / 96 kHz.
    pub max_rate: u32,
    pub max_bits: Option<u32>,
    pub format: String,
    pub hi_res: bool,
    /// Path of a track that has embedded art, if any.
    pub cover_track: Option<String>,
}

/// FNV-1a: tiny, stable across runs and platforms (unlike std's randomised hasher).
fn stable_id(s: &str) -> String {
    let mut h: u64 = 0xcbf29ce484222325;
    for b in s.bytes() {
        h ^= b as u64;
        h = h.wrapping_mul(0x100000001b3);
    }
    format!("{h:016x}")
}

pub const UNKNOWN_ARTIST: &str = "Unknown artist";

/// Album identity: album artist (or artist), and album title — or, for untagged files, the
/// folder they sit in, so a folder of loose files still reads as one album.
fn album_key(t: &TrackInfo) -> (String, String) {
    let artist = t.album_artist.clone().or_else(|| t.artist.clone()).unwrap_or_else(|| UNKNOWN_ARTIST.into());
    let title = t.album.clone().unwrap_or_else(|| {
        Path::new(&t.path)
            .parent()
            .and_then(|p| p.file_name())
            .map(|n| n.to_string_lossy().into_owned())
            .unwrap_or_default()
    });
    (artist, title)
}

/// Id of the album a track belongs to (same as `Album::id`).
pub fn album_id(t: &TrackInfo) -> String {
    let (artist, title) = album_key(t);
    stable_id(&format!("{}\u{1f}{}", artist.to_lowercase(), title.to_lowercase()))
}

/// Picture files rippers commonly leave next to the tracks: cover.jpg and the like first,
/// else a numbered or suffixed one ("Cover 1.jpg", "folder-01.png", "Front (Large).jpg"),
/// else the folder's only picture ("scan.JPG") unless it is a back or inlay scan.
pub fn folder_image(track_path: &Path) -> Option<PathBuf> {
    let dir = track_path.parent()?;
    exact_cover_names().map(|n| dir.join(n)).find(|p| p.is_file()).or_else(|| loose_folder_image(dir))
}

/// The names a cover picture has most often, the likeliest first.
fn exact_cover_names() -> impl Iterator<Item = String> {
    ["cover", "folder", "front", "Cover", "Folder", "Front", "AlbumArt"].iter().flat_map(|n| ["jpg", "jpeg", "png"].map(|e| format!("{n}.{e}")))
}

/// [`folder_image`] for a folder known only by the names of the files in it (one inside an
/// archive): which of `names` is its cover picture.
pub(crate) fn pick_folder_image(names: &[String]) -> Option<usize> {
    let pictures: Vec<usize> = (0..names.len())
        .filter(|&i| !names[i].starts_with('.') && Path::new(&names[i]).extension().and_then(|x| x.to_str()).is_some_and(is_picture_ext))
        .collect();
    exact_cover_names()
        .find_map(|n| pictures.iter().copied().find(|&i| names[i] == n))
        .or_else(|| loose_pick(pictures.iter().map(|&i| names[i].as_str())).map(|k| pictures[k]))
}

fn is_picture_ext(ext: &str) -> bool {
    matches!(ext.to_ascii_lowercase().as_str(), "jpg" | "jpeg" | "png")
}

/// The best picture in `dir` whose name starts with cover, folder or front followed by
/// nothing, a space, a digit or punctuation (so "Coverage.jpg" is not one), in any case.
/// Cover beats folder beats front; a back or inlay scan comes last; then the lowest number.
/// With none of those, the one picture in `dir` if there is exactly one and it is not a back
/// or inlay scan (one of those words standing alone in its name, so "Backstreet Boys.jpg" is
/// picked and "scan_back.jpg" is not); two or more odd ones are not guessed between. Hidden
/// files ("._x.jpg") and folders are skipped. One pass over the folder.
fn loose_folder_image(dir: &Path) -> Option<PathBuf> {
    let mut pictures: Vec<PathBuf> = Vec::new();
    for e in std::fs::read_dir(dir).ok()?.flatten() {
        if e.file_name().to_string_lossy().starts_with('.') {
            continue;
        }
        let p = e.path();
        if p.extension().and_then(|x| x.to_str()).is_some_and(is_picture_ext) && p.is_file() {
            pictures.push(p);
        }
    }
    let names: Vec<String> = pictures.iter().map(|p| p.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default()).collect();
    loose_pick(names.iter().map(String::as_str)).map(|i| pictures.swap_remove(i))
}

/// [`loose_folder_image`]'s choice among a folder's `pictures` (their file names, in the
/// folder's order): which one, if any.
fn loose_pick<'a>(pictures: impl Iterator<Item = &'a str>) -> Option<usize> {
    const WORDS: [&str; 3] = ["cover", "folder", "front"];
    const OTHER_SIDE: [&str; 5] = ["back", "inlay", "inside", "rear", "tray"];
    let mut best: Option<((bool, usize, u64, String), usize)> = None;
    let (mut count, mut only) = (0, None);
    for (i, name) in pictures.enumerate() {
        let Some(stem) = Path::new(name).file_stem().map(|s| s.to_string_lossy().to_lowercase()) else { continue };
        count += 1;
        // Whole words here, as nothing else in the name vouches for it ("back2" is still one).
        let other_side_word = |t: &str| {
            OTHER_SIDE.iter().any(|w| t.strip_prefix(w).is_some_and(|r| r.chars().all(|c| c.is_ascii_digit())))
        };
        only = (!stem.split(|c: char| !c.is_alphanumeric()).any(other_side_word)).then_some(i);
        let Some((rank, rest)) = WORDS.iter().enumerate().find_map(|(i, w)| Some((i, stem.strip_prefix(w)?))) else {
            continue;
        };
        if rest.chars().next().is_some_and(|c| c.is_alphabetic()) {
            continue;
        }
        let other_side = OTHER_SIDE.iter().any(|w| rest.contains(w));
        let digits: String = rest.chars().skip_while(|c| !c.is_ascii_digit()).take_while(char::is_ascii_digit).collect();
        let number = if digits.is_empty() { 0 } else { digits.parse::<u64>().unwrap_or(u64::MAX) };
        let key = (other_side, rank, number, stem);
        if best.as_ref().is_none_or(|(k, _)| key < *k) {
            best = Some((key, i));
        }
    }
    best.map(|(_, i)| i).or(if count == 1 { only } else { None })
}

pub fn group_albums(tracks: &[TrackInfo]) -> Vec<Album> {
    let mut groups: HashMap<String, (String, String, Vec<usize>)> = HashMap::new();
    for (i, t) in tracks.iter().enumerate() {
        let (artist, title) = album_key(t);
        let key = format!("{}\u{1f}{}", artist.to_lowercase(), title.to_lowercase());
        groups.entry(key).or_insert_with(|| (artist, title, Vec::new())).2.push(i);
    }
    let mut albums: Vec<Album> = groups
        .into_iter()
        .map(|(key, (artist, title, mut idx))| {
            idx.sort_by(|&a, &b| {
                let (ta, tb) = (&tracks[a], &tracks[b]);
                (ta.disc_number.unwrap_or(1), ta.track_number.unwrap_or(u64::MAX), &ta.path)
                    .cmp(&(tb.disc_number.unwrap_or(1), tb.track_number.unwrap_or(u64::MAX), &tb.path))
            });
            let ts: Vec<&TrackInfo> = idx.iter().map(|&i| &tracks[i]).collect();
            let best = ts.iter().max_by_key(|t| (t.bits.unwrap_or(0), t.sample_rate)).unwrap();
            let mut formats: Vec<&str> = ts.iter().map(|t| t.format.as_str()).collect();
            formats.sort();
            formats.dedup();
            Album {
                id: stable_id(&key),
                title,
                artist,
                year: ts.iter().find_map(|t| t.year.clone()),
                genre: ts.iter().find_map(|t| t.genre.clone()),
                duration: ts.iter().map(|t| t.duration).sum(),
                max_rate: best.sample_rate,
                max_bits: best.bits,
                format: formats.join("/"),
                hi_res: ts.iter().any(|t| t.hi_res()),
                cover_track: ts.iter().find(|t| t.has_cover).map(|t| t.path.clone()),
                tracks: idx,
            }
        })
        .collect();
    albums.sort_by(|a, b| {
        (a.artist.to_lowercase(), a.year.clone(), a.title.to_lowercase())
            .cmp(&(b.artist.to_lowercase(), b.year.clone(), b.title.to_lowercase()))
    });
    albums
}

/// Embedded artwork of one file (front cover preferred).
pub fn read_cover(path: &Path) -> Option<Cover> {
    scan_file(path).ok()?.1
}

#[cfg(test)]
mod tests {
    use super::*;

    fn t(path: &str, artist: Option<&str>, album: Option<&str>, n: Option<u64>) -> TrackInfo {
        TrackInfo {
            path: path.into(),
            title: path.into(),
            artist: artist.map(Into::into),
            album_artist: None,
            album: album.map(Into::into),
            genre: None,
            year: None,
            track_number: n,
            disc_number: None,
            duration: 100.0,
            sample_rate: 44_100,
            bits: Some(16),
            channels: 2,
            format: "FLAC".into(),
            lossless: true,
            has_cover: false,
            size: 0,
            mtime: 0,
            scanner: SCANNER,
        }
    }

    #[test]
    fn groups_by_artist_and_album_in_track_order() {
        let tracks = vec![
            t("/m/kob/02.flac", Some("Miles Davis"), Some("Kind of Blue"), Some(2)),
            t("/m/kob/01.flac", Some("Miles Davis"), Some("Kind of Blue"), Some(1)),
            t("/m/other/01.flac", Some("Bill Evans"), Some("Kind of Blue"), Some(1)),
        ];
        let albums = group_albums(&tracks);
        assert_eq!(albums.len(), 2);
        let kob = albums.iter().find(|a| a.artist == "Miles Davis").unwrap();
        assert_eq!(kob.tracks, vec![1, 0]);
        assert_eq!(kob.duration, 200.0);
    }

    #[test]
    fn untagged_files_group_by_folder() {
        let tracks = vec![t("/m/Loose Rip/a.wav", None, None, None), t("/m/Loose Rip/b.wav", None, None, None)];
        let albums = group_albums(&tracks);
        assert_eq!(albums.len(), 1);
        assert_eq!(albums[0].title, "Loose Rip");
        assert_eq!(albums[0].artist, UNKNOWN_ARTIST);
    }

    #[test]
    fn album_ids_are_stable_and_case_insensitive() {
        let a = group_albums(&[t("/x/1.flac", Some("Miles Davis"), Some("Kind of Blue"), None)]);
        let b = group_albums(&[t("/y/1.flac", Some("miles davis"), Some("KIND OF BLUE"), None)]);
        assert_eq!(a[0].id, b[0].id);
    }

    #[test]
    fn reads_alac_bit_depth_from_cookie() {
        let bare = [0, 0, 16, 0, 0, 24, 40, 10, 14, 2];
        assert_eq!(alac_bit_depth(&bare), Some(24));
        let mut wrapped = vec![0, 0, 0, 36];
        wrapped.extend_from_slice(b"alac");
        wrapped.extend_from_slice(&[0, 0, 0, 0]);
        wrapped.extend_from_slice(&[0, 0, 16, 0, 0, 16, 40, 10, 14, 2]);
        assert_eq!(alac_bit_depth(&wrapped), Some(16));
        let mut with_format = b"\x00\x00\x00\x0cfrmaalac".to_vec();
        with_format.extend_from_slice(&wrapped);
        assert_eq!(alac_bit_depth(&with_format), Some(16));
        assert_eq!(alac_bit_depth(&[1, 2]), None);
    }

    #[test]
    fn an_image_with_a_sheet_becomes_its_tracks() {
        let dir = std::env::temp_dir().join(format!("bitspring-image-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        crate::decode::tests::ramp_wav(&dir.join("Image_CD.wav"), 44_100, 44_100 * 10);
        std::fs::write(dir.join("loose.txt"), "").unwrap();
        let sheet = "PERFORMER \"Band\"\nTITLE \"Record\"\nREM DATE 2001\nFILE \"Image_CD.wav\" WAVE\n TRACK 01 AUDIO\n  TITLE \"One\"\n  INDEX 01 00:00:00\n TRACK 02 AUDIO\n  TITLE \"Two\"\n  PERFORMER \"Guest\"\n  INDEX 00 00:03:00\n  INDEX 01 00:04:00\n";
        std::fs::write(dir.join("Cue.cue"), sheet).unwrap();
        std::fs::write(dir.join("Cue_RepG.cue"), sheet).unwrap();
        let r = scan(std::slice::from_ref(&dir), &[], &[], |_, _| {}, |_, _| {});
        assert!(r.failed.is_empty(), "{:?}", r.failed);
        let ts = &r.tracks;
        assert_eq!(ts.iter().map(|t| t.title.as_str()).collect::<Vec<_>>(), ["One", "Two"]);
        assert_eq!((ts[0].duration, ts[1].duration), (4.0, 6.0));
        assert_eq!(ts[1].artist.as_deref(), Some("Guest"));
        assert_eq!(ts[1].album_artist.as_deref(), Some("Band"));
        assert_eq!((ts[1].album.as_deref(), ts[1].year.as_deref(), ts[1].track_number), (Some("Record"), Some("2001"), Some(2)));
        assert_eq!((ts[0].sample_rate, ts[0].format.as_str()), (44_100, "WAV"));
        let albums = group_albums(ts);
        assert_eq!(albums.len(), 1);
        assert_eq!((albums[0].title.as_str(), albums[0].artist.as_str(), albums[0].duration), ("Record", "Band", 10.0));
        // A track plays as its part of the image.
        let t = crate::open_file(Path::new(&ts[1].path), crate::dsd::DsdMode::Pcm).unwrap();
        assert!(t.wait_for(usize::MAX, std::time::Duration::from_secs(10)));
        assert_eq!(t.frames(), 6 * 44_100);
        assert_eq!(t.meta.title.as_deref(), Some("Two"));
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn numbered_folder_art_is_found_lowest_number_first() {
        let dir = std::env::temp_dir().join(format!("bitspring-folder-art-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let track = dir.join("01.flac");
        let touch = |names: &[&str]| names.iter().for_each(|n| std::fs::write(dir.join(n), b"x").unwrap());
        let pick = || folder_image(&track).map(|p| p.file_name().unwrap().to_string_lossy().into_owned());
        touch(&["01.flac", "Coverage.jpg", "Frontier.png", "notes.txt"]);
        assert_eq!(pick(), None);
        // The "9 (2006)" case: only numbered scans, back scans among them.
        touch(&["Cover 5.jpg", "Cover 12.jpg", "Cover 2.jpg", "Cover 1 (Back).jpg", "Folder-1.jpg"]);
        assert_eq!(pick().as_deref(), Some("Cover 2.jpg"));
        touch(&["COVER 1.JPG"]);
        assert_eq!(pick().as_deref(), Some("COVER 1.JPG"));
        // An exact name still wins.
        touch(&["folder.jpg"]);
        assert_eq!(pick().as_deref(), Some("folder.jpg"));
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn a_lone_picture_is_the_cover_when_nothing_is_named_so() {
        let dir = std::env::temp_dir().join(format!("bitspring-lone-art-{}", std::process::id()));
        let fresh = |names: &[&str]| {
            let _ = std::fs::remove_dir_all(&dir);
            std::fs::create_dir_all(dir.join("Scans.jpg")).unwrap();
            names.iter().for_each(|n| std::fs::write(dir.join(n), b"x").unwrap());
        };
        let pick = || folder_image(&dir.join("01.flac")).map(|p| p.file_name().unwrap().to_string_lossy().into_owned());
        // Tracks, text, a PDF and a folder named like a picture do not count.
        fresh(&["01.flac", "notes.txt", "cover.pdf"]);
        assert_eq!(pick(), None);
        fresh(&["01.flac", "notes.txt", "cover.pdf", "scan.JPG"]);
        assert_eq!(pick().as_deref(), Some("scan.JPG"));
        // Two odd pictures: no guess.
        fresh(&["01.flac", "scan.jpg", "booklet.png"]);
        assert_eq!(pick(), None);
        // A named cover wins over an odd picture.
        fresh(&["01.flac", "scan.jpg", "Cover 1.jpg"]);
        assert_eq!(pick().as_deref(), Some("Cover 1.jpg"));
        fresh(&["01.flac", "scan.jpg", "folder.png"]);
        assert_eq!(pick().as_deref(), Some("folder.png"));
        // macOS AppleDouble files neither count nor get picked.
        fresh(&["01.flac", "._scan.jpg"]);
        assert_eq!(pick(), None);
        fresh(&["01.flac", "._scan.jpg", "scan.jpg"]);
        assert_eq!(pick().as_deref(), Some("scan.jpg"));
        // A lone back scan is not a cover, and it still counts as a second picture.
        fresh(&["01.flac", "back.jpg"]);
        assert_eq!(pick(), None);
        fresh(&["01.flac", "Inlay Rear.PNG"]);
        assert_eq!(pick(), None);
        fresh(&["01.flac", "back.jpg", "scan.jpg"]);
        assert_eq!(pick(), None);
        fresh(&["01.flac", "scan_back.jpg"]);
        assert_eq!(pick(), None);
        fresh(&["01.flac", "Inlay 2.jpg"]);
        assert_eq!(pick(), None);
        // Only as whole words: a band or a title that starts with one is still the cover.
        fresh(&["01.flac", "Backstreet Boys.jpg"]);
        assert_eq!(pick().as_deref(), Some("Backstreet Boys.jpg"));
        fresh(&["01.flac", "Rearview.png"]);
        assert_eq!(pick().as_deref(), Some("Rearview.png"));
        std::fs::remove_dir_all(&dir).unwrap();
    }

    /// A fresh folder under the temp dir holding these files (short WAVs), by relative path.
    fn tree(name: &str, files: &[&str]) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("bitspring-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        for f in files {
            let p = dir.join(f);
            std::fs::create_dir_all(p.parent().unwrap()).unwrap();
            crate::decode::tests::ramp_wav(&p, 44_100, 4_410);
        }
        dir
    }

    /// What a scan found, as paths relative to `root`, sorted.
    fn found(root: &Path, folders: &[PathBuf], skip: &[PathBuf], previous: &[TrackInfo]) -> (Vec<String>, ScanResult) {
        let r = scan(folders, skip, previous, |_, _| {}, |_, _| {});
        assert!(r.failed.is_empty(), "{:?}", r.failed);
        let mut names: Vec<String> = r
            .tracks
            .iter()
            .map(|t| Path::new(&t.path).strip_prefix(root).unwrap().to_string_lossy().replace('\\', "/"))
            .collect();
        names.sort();
        (names, r)
    }

    #[test]
    fn the_walk_counts_what_it_finds_before_the_scan_counts_what_it_reads() {
        let dir = tree("walk-count", &["a.wav", "A/b.wav", "A/B/c.wav", "A/B/C/d.wav", "E/e.wav", "E/.hidden/f.wav"]);
        let seen = Mutex::new(Vec::new());
        let r = scan(std::slice::from_ref(&dir), &[], &[], |done, total| seen.lock().unwrap().push((done, total)), |_, _| {});
        assert_eq!(r.tracks.len(), 5);
        let seen = seen.into_inner().unwrap();
        // First what was found (total 0), up to all of it; then the files read, out of all.
        let walk: Vec<usize> = seen.iter().take_while(|p| p.1 == 0).map(|p| p.0).collect();
        assert!(walk.windows(2).all(|w| w[0] < w[1]), "{seen:?}");
        assert_eq!(walk.last(), Some(&5), "{seen:?}");
        let read = &seen[walk.len()..];
        assert_eq!(read.len(), 5, "{seen:?}");
        assert!(read.iter().all(|p| p.1 == 5), "{seen:?}");
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn a_library_folder_inside_another_is_counted_once() {
        let dir = tree("walk-nested", &["a.wav", "In/b.wav", "In/c.wav"]);
        let last = Mutex::new(0);
        let Found { audio, .. } = find_files_counting(&[dir.clone(), dir.join("In"), dir.clone()], &[], |n| *last.lock().unwrap() = n);
        assert_eq!(audio.len(), 3);
        assert_eq!(*last.lock().unwrap(), 3);
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[cfg(unix)]
    #[test]
    fn a_linked_folder_is_walked_and_a_linked_file_found() {
        let dir = tree("walk-link", &["Real/a.wav", "Other/b.wav"]);
        std::os::unix::fs::symlink(dir.join("Real"), dir.join("Link")).unwrap();
        std::os::unix::fs::symlink(dir.join("Other/b.wav"), dir.join("c.wav")).unwrap();
        let (names, _) = found(&dir, std::slice::from_ref(&dir), &[], &[]);
        assert_eq!(names, ["Link/a.wav", "Other/b.wav", "Real/a.wav", "c.wav"]);
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn a_skipped_folder_is_left_out_with_everything_in_it() {
        let dir = tree("skip-nested", &["a.wav", "Rec/b.wav", "Rec/Calls/c.wav", "Rec/Calls/2024/d.wav", "Recordings/e.wav"]);
        let roots = [dir.clone()];
        assert_eq!(found(&dir, &roots, &[], &[]).0.len(), 5);
        // Everything under Rec goes, at any depth; a folder that only starts with the same
        // letters stays.
        assert_eq!(found(&dir, &roots, &[dir.join("Rec")], &[]).0, ["Recordings/e.wav", "a.wav"]);
        // The same folder written with a trailing slash.
        let slashed = PathBuf::from(format!("{}/", dir.join("Rec").display()));
        assert_eq!(found(&dir, &roots, &[slashed], &[]).0, ["Recordings/e.wav", "a.wav"]);
        // Only the inner folder.
        assert_eq!(found(&dir, &roots, &[dir.join("Rec/Calls")], &[]).0, ["Rec/b.wav", "Recordings/e.wav", "a.wav"]);
        // A skipped folder that isn't there (or holds no music) changes nothing.
        assert_eq!(found(&dir, &roots, &[dir.join("Nope"), PathBuf::from("/nowhere/at/all")], &[]).0.len(), 5);
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn a_folder_added_inside_a_skipped_one_is_scanned() {
        let dir = tree("skip-inside", &["a.wav", "Rec/b.wav", "Rec/Live/c.wav", "Rec/Live/Bad/d.wav", "Rec/Live/Good/e.wav"]);
        // Music, without Rec, but with Rec/Live, without Rec/Live/Bad: the nearest listed
        // folder decides for each file.
        let (names, _) = found(&dir, &[dir.clone(), dir.join("Rec/Live")], &[dir.join("Rec"), dir.join("Rec/Live/Bad")], &[]);
        assert_eq!(names, ["Rec/Live/Good/e.wav", "Rec/Live/c.wav", "a.wav"]);
        // An added folder inside another added one brings no file twice.
        assert_eq!(found(&dir, &[dir.clone(), dir.join("Rec/Live")], &[], &[]).0.len(), 5);
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn a_folder_on_both_lists_is_skipped() {
        let dir = tree("skip-both", &["Music/a.wav", "Music/Albums/b.wav", "Own/c.wav"]);
        // How a phone turns off a built-in folder: it can't be removed, only skipped.
        let roots = [dir.join("Music"), dir.join("Own")];
        assert_eq!(found(&dir, &roots, &[dir.join("Music")], &[]).0, ["Own/c.wav"]);
        // …and still take one album folder out of it.
        let roots = [dir.join("Music"), dir.join("Own"), dir.join("Music/Albums")];
        assert_eq!(found(&dir, &roots, &[dir.join("Music")], &[]).0, ["Music/Albums/b.wav", "Own/c.wav"]);
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn folders_on_separate_volumes_keep_their_own_skips() {
        // Two trees with nothing in common above them, like internal storage and a memory card.
        let phone = tree("skip-phone", &["Music/a.wav", "Music/Ringtones/b.wav"]);
        let card = tree("skip-card", &["Albums/c.wav", "Albums/Podcasts/d.wav", "Ringtones/e.wav"]);
        let roots = [phone.join("Music"), card.join("Albums")];
        let all = scan(&roots, &[], &[], |_, _| {}, |_, _| {});
        assert_eq!(all.tracks.len(), 4, "the card's Ringtones was never added");
        let r = scan(&roots, &[card.join("Albums/Podcasts")], &[], |_, _| {}, |_, _| {});
        let mut names: Vec<&str> = r.tracks.iter().map(|t| Path::new(&t.path).file_name().unwrap().to_str().unwrap()).collect();
        names.sort();
        assert_eq!(names, ["a.wav", "b.wav", "c.wav"]);
        // A skip on one volume says nothing about a folder of the same name on the other.
        let r = scan(&roots, &[card.join("Music/Ringtones"), phone.join("Albums/Podcasts")], &[], |_, _| {}, |_, _| {});
        assert_eq!(r.tracks.len(), 4);
        // A volume that is gone (card pulled out) costs only its own tracks.
        let r = scan(&[phone.join("Music"), PathBuf::from("/storage/0000-0000/Albums")], &[phone.join("Music/Ringtones")], &all.tracks, |_, _| {}, |_, _| {});
        assert_eq!(r.tracks.len(), 1);
        std::fs::remove_dir_all(&phone).unwrap();
        std::fs::remove_dir_all(&card).unwrap();
    }

    #[test]
    fn a_rescan_drops_newly_skipped_tracks_and_brings_them_back() {
        let dir = tree("skip-rescan", &["a.wav", "Calls/b.wav", "Calls/c.wav"]);
        let roots = [dir.clone()];
        let (_, first) = found(&dir, &roots, &[], &[]);
        // What the library knew before: marked, to tell a kept entry from a fresh read.
        let mut before = first.tracks.clone();
        for t in &mut before {
            t.title = format!("known {}", t.title);
        }
        let (names, second) = found(&dir, &roots, &[dir.join("Calls")], &before);
        assert_eq!(names, ["a.wav"]);
        assert!(second.tracks[0].title.starts_with("known "), "an untouched file is not read again");
        // Skip lifted: the folder is back, read from the files (the library forgot it).
        let (names, third) = found(&dir, &roots, &[], &second.tracks);
        assert_eq!(names, ["Calls/b.wav", "Calls/c.wav", "a.wav"]);
        assert_eq!(third.tracks.iter().filter(|t| t.title.starts_with("known ")).count(), 1);
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn a_skipped_folder_takes_its_cue_image_along() {
        let dir = tree("skip-image", &["a.wav", "Rip/Image.wav"]);
        std::fs::write(dir.join("Rip/Image.cue"), "FILE \"Image.wav\" WAVE\n TRACK 01 AUDIO\n  TITLE \"One\"\n  INDEX 01 00:00:00\n TRACK 02 AUDIO\n  TITLE \"Two\"\n  INDEX 01 00:00:03\n").unwrap();
        let r = scan(std::slice::from_ref(&dir), &[], &[], |_, _| {}, |_, _| {});
        assert_eq!(r.tracks.len(), 3);
        let image = r.tracks.iter().find(|t| t.title == "One").unwrap();
        assert_eq!(Path::new(file_of(&image.path)), dir.join("Rip/Image.wav"));
        let (names, _) = found(&dir, std::slice::from_ref(&dir), &[dir.join("Rip")], &r.tracks);
        assert_eq!(names, ["a.wav"]);
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn a_cue_image_renamed_after_the_rip_is_still_split() {
        // EAC's sheet names "CDImage.wav"; the image was renamed. A folder with two files and
        // such a sheet is left as files.
        let dir = tree("cue-renamed", &["Rip/Artist - Album.wav", "Two/A.wav", "Two/B.wav"]);
        let sheet = "FILE \"CDImage.wav\" WAVE\n TRACK 01 AUDIO\n  TITLE \"One\"\n  INDEX 01 00:00:00\n TRACK 02 AUDIO\n  TITLE \"Two\"\n  INDEX 01 00:00:03\n";
        std::fs::write(dir.join("Rip/Rip.cue"), sheet).unwrap();
        std::fs::write(dir.join("Two/Rip.cue"), sheet).unwrap();
        let (names, r) = found(&dir, std::slice::from_ref(&dir), &[], &[]);
        assert_eq!(names.iter().filter(|n| n.starts_with("Two/")).collect::<Vec<_>>(), ["Two/A.wav", "Two/B.wav"]);
        let split: Vec<&TrackInfo> = r.tracks.iter().filter(|t| t.path.contains("Rip/")).collect();
        assert_eq!(split.iter().map(|t| t.title.as_str()).collect::<Vec<_>>(), ["One", "Two"]);
        assert!(split.iter().all(|t| Path::new(file_of(&t.path)) == dir.join("Rip/Artist - Album.wav")));
        std::fs::remove_dir_all(&dir).unwrap();
    }

    /// An index saved before DTS-CDs were looked for: the files that could be one are read
    /// once more (and the DTS-CD found is told, for what was measured of it to go), the rest
    /// are kept; after that, all are kept.
    #[test]
    fn an_older_index_has_its_dts_cds_found() {
        let dir = tree("dts-upgrade", &["music.wav"]);
        let bytes = |samples: Vec<i16>| samples.iter().flat_map(|s| s.to_le_bytes()).collect::<Vec<u8>>();
        let cd = crate::decode::tests::wav_of("library-dts-cd", 1, 16, &bytes(crate::dts_core::tests::cd_pcm(141, 100)));
        std::fs::rename(cd, dir.join("cd.wav")).unwrap();
        let hi: Vec<u8> = (0..8_820i32).flat_map(|i| (i * 997 % 4_000_000).to_le_bytes()[..3].to_vec()).collect();
        std::fs::rename(crate::decode::tests::wav_of("library-24", 1, 24, &hi), dir.join("hi.wav")).unwrap();
        let roots = [dir.clone()];
        let (names, first) = found(&dir, &roots, &[], &[]);
        assert_eq!(names, ["cd.wav", "hi.wav", "music.wav"]);
        let shape = |r: &ScanResult, name: &str| {
            let t = r.tracks.iter().find(|t| t.path.ends_with(name)).unwrap();
            (t.format.clone(), t.channels, t.scanner, t.title.starts_with("known "))
        };
        assert_eq!(shape(&first, "cd.wav"), (crate::dts::CD_FORMAT.to_string(), 6, SCANNER, false));

        // As an older index had them: the DTS-CD as the stereo PCM it hides in, no scanner
        // named; marked, to tell a kept entry from a fresh read.
        let old: Vec<TrackInfo> = first
            .tracks
            .iter()
            .map(|t| {
                let t = TrackInfo { title: format!("known {}", t.title), scanner: 0, ..t.clone() };
                if t.channels == 6 { TrackInfo { channels: 2, bits: Some(16), lossless: true, format: "WAV".into(), ..t } } else { t }
            })
            .collect();
        let (_, second) = found(&dir, &roots, &[], &old);
        assert_eq!(shape(&second, "cd.wav"), (crate::dts::CD_FORMAT.to_string(), 6, SCANNER, false));
        assert_eq!(shape(&second, "music.wav"), ("WAV".to_string(), 2, SCANNER, false), "16-bit stereo: looked at once more");
        assert_eq!(shape(&second, "hi.wav"), ("WAV".to_string(), 2, SCANNER, true), "24-bit: can't be a DTS-CD, kept");
        assert_eq!(second.redecoded, [dir.join("cd.wav").to_string_lossy()]);

        // Read by this scanner: nothing to look at again.
        let known: Vec<TrackInfo> = second.tracks.iter().map(|t| TrackInfo { title: format!("known {}", t.title), ..t.clone() }).collect();
        let (_, third) = found(&dir, &roots, &[], &known);
        assert!(third.tracks.iter().all(|t| t.title.starts_with("known ")));
        assert!(third.redecoded.is_empty());
        std::fs::remove_dir_all(&dir).unwrap();
    }

    /// An entry of library.json from before the scanner was named: scanner 0, and stale where
    /// it could be a DTS-CD.
    #[test]
    fn an_entry_saved_before_the_scanner_was_named() {
        let mut v = serde_json::to_value(t("/a.flac", None, None, None)).unwrap();
        v.as_object_mut().unwrap().remove("scanner");
        let mut old: TrackInfo = serde_json::from_value(v).unwrap();
        assert_eq!(old.scanner, 0);
        (old.sample_rate, old.channels, old.bits, old.lossless) = (44_100, 2, Some(16), true);
        assert!(old.stale());
        old.bits = Some(24);
        assert!(!old.stale());
        (old.bits, old.scanner) = (Some(16), SCANNER);
        assert!(!old.stale());
    }

    /// An index saved before Windows-1251 tags were told: the files listed in Western letters
    /// are read once more, though they haven't changed; the rest are kept.
    #[test]
    fn an_older_index_has_its_cyrillic_tags_read_again() {
        use crate::cyrillic::tests::{garbled, mp3};
        let dir = tree("cyrillic-upgrade", &[]);
        std::fs::create_dir_all(&dir).unwrap();
        let latin = |s: &str| s.chars().map(|c| c as u8).collect::<Vec<u8>>();
        std::fs::write(dir.join("ru.mp3"), mp3(&[("TIT2", &latin(&garbled("Группа крови"))), ("TPE1", &latin(&garbled("Кино")))])).unwrap();
        std::fs::write(dir.join("fr.mp3"), mp3(&[("TIT2", &latin("Année créée")), ("TPE1", &latin("Zaz"))])).unwrap();
        let roots = [dir.clone()];
        let (_, first) = found(&dir, &roots, &[], &[]);
        // As an older index had them; the year marks a kept entry.
        let old: Vec<TrackInfo> = first
            .tracks
            .iter()
            .map(|t| {
                let t = TrackInfo { scanner: 1, year: Some("kept".into()), ..t.clone() };
                if t.path.ends_with("ru.mp3") { TrackInfo { title: garbled("Группа крови"), artist: Some(garbled("Кино")), ..t } } else { t }
            })
            .collect();
        let (_, second) = found(&dir, &roots, &[], &old);
        let get = |r: &ScanResult, name: &str| r.tracks.iter().find(|t| t.path.ends_with(name)).unwrap().clone();
        let ru = get(&second, "ru.mp3");
        assert_eq!((ru.title.as_str(), ru.artist.as_deref(), ru.year, ru.scanner), ("Группа крови", Some("Кино"), None, SCANNER));
        assert_eq!((get(&second, "fr.mp3").year.as_deref(), get(&second, "fr.mp3").scanner), (Some("kept"), SCANNER));
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn hi_res_needs_lossless_and_more_than_cd() {
        let mut x = t("/a.flac", None, None, None);
        assert!(!x.hi_res());
        x.bits = Some(24);
        assert!(x.hi_res());
        x.lossless = false;
        assert!(!x.hi_res());
    }
}

/// Perceptual codecs: they discard audio, and their decoded peaks can overshoot full scale.
pub fn codec_is_lossy(codec: AudioCodecId) -> bool {
    [CODEC_ID_MP1, CODEC_ID_MP2, CODEC_ID_MP3, CODEC_ID_AAC, CODEC_ID_VORBIS, CODEC_ID_OPUS].contains(&codec)
}
