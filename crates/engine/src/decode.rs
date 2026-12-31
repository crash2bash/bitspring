//! Decoding into RAM, progressively.
//!
//! Like Audirvana's "preload in memory" mode, every sample ends up decoded in RAM so the
//! realtime callback only ever reads plain memory — no disk, no network, no codec, no locks.
//! Unlike a plain preload, playback can start as soon as the first second is decoded: a
//! decoder thread keeps appending while the player reads behind it. That is what makes
//! network streams (and very long hi-res files) start instantly.

use std::fs::File;
use std::path::Path;
use std::sync::atomic::{AtomicBool, AtomicPtr, AtomicU32, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use anyhow::{Context, Result, anyhow, bail};
use symphonia::core::audio::sample::Sample;
use symphonia::core::audio::{Audio, GenericAudioBufferRef};
use symphonia::core::codecs::audio::well_known::{CODEC_ID_AAC, CODEC_ID_OPUS};
use symphonia::core::codecs::audio::{AudioDecoder, AudioDecoderOptions};
use symphonia::core::errors::Error as SymError;
use symphonia::core::formats::probe::Hint;
use symphonia::core::formats::{FormatOptions, FormatReader, TrackType};
use symphonia::core::io::{MediaSource, MediaSourceStream};
use symphonia::core::meta::well_known::{METADATA_ID_ID3V1, METADATA_ID_ID3V2};
use symphonia::core::meta::{MetadataOptions, MetadataRevision, StandardTag, StandardVisualKey};

use crate::cue::Range;
use crate::memory::Block;
use crate::dsp::loudness::{Follow, Level, Measured, Meter, Running};

/// Frames per storage chunk. Chunks never move once allocated, so a reader holding a frame
/// index below `ready` can always find its sample — the buffer grows without reallocating.
pub(crate) const CHUNK_FRAMES: usize = 1 << 16;

/// Longest track we make room for (24 h) — caps what a forged header can make us allocate.
const MAX_TRACK_SECS: usize = 24 * 3600;

/// Highest PCM sample rate we accept (8 × 192 kHz); beyond it a header is lying.
pub(crate) const MAX_PCM_RATE: u32 = 1_536_000;

/// A decoded (or still decoding) track in memory.
///
/// Samples are `f32`, interleaved, normalised to [-1.0, 1.0). For sources up to 24 bits this
/// is lossless: an f32 mantissa holds 24 bits, and symphonia converts `i24 -> f32` by dividing
/// by 2^23 (an exact power-of-two scale), so the float -> int conversion on the way to the DAC
/// reproduces the original integers bit for bit.
///
/// One writer (the decoder) appends; readers read frames below
/// [`ready_frames`](Self::ready_frames). The writer fills a region first and only then
/// publishes it with a release store of `ready`, so readers never see a half-written sample.
///
/// A local file is held in a window (see [`Window`]): the decoder stays a few minutes ahead of
/// the one reader that plays it, and frees what lies well behind. The reader announces where
/// it reads with [`claim`](Self::claim) before every read; only frames at or after the
/// announced position are ever touched, and the writer never frees a chunk at or after it.
pub struct Track {
    pub sample_rate: u32,
    pub channels: usize,
    /// Which speaker each channel is for (from the file, else the usual order for its count).
    pub layout: Vec<crate::channels::Speaker>,
    /// Bit depth of the source as stored in the file (16, 24, ...), when the codec reports it.
    /// What of it carries the signal: [`significant_bits`](Self::significant_bits).
    pub bits_per_sample: Option<u32>,
    /// The file's samples are floating point, not integers.
    pub float: bool,
    /// Lossy codec (MP3, AAC, Vorbis, Opus): decoded peaks may exceed full scale.
    pub lossy: bool,
    /// What the audio is where the file's type doesn't say it: "DTS-CD" for a DTS stream
    /// hidden in a FLAC or WAV. None = what the file's type says.
    pub format: Option<&'static str>,
    pub meta: TrackMeta,
    /// Storage, CHUNK_FRAMES frames each: f32 samples (PCM) or 2 bytes per channel (DoP).
    /// Allocated as the decoder gets there, freed (null again) once behind the window.
    chunks: Box<[AtomicPtr<u8>]>,
    /// First frame held (frames below it are freed, or were never decoded: see `origin`).
    base: AtomicUsize,
    /// Where decoding started (0, or the position a file was opened at).
    origin: usize,
    /// Where the reader reads (see `claim`).
    playhead: AtomicUsize,
    window: Option<Window>,
    ready: AtomicUsize,
    /// Frames the container says the track has (0 = unknown); a guess until `complete`.
    expected: AtomicUsize,
    complete: AtomicBool,
    error: Mutex<Option<String>>,
    /// Largest |sample| decoded so far, as f32 bits (lossy decodes can exceed 1.0).
    peak: AtomicU32,
    /// A 32-bit integer source: the low bytes of all samples decoded so far, ORed. A 32-bit
    /// float source: [`OFF_24`] once a sample was seen off the 24-bit integer grid, and
    /// [`OFF_32`] once one was seen off the 32-bit grid. And for both, how many of those
    /// samples weren't zero (see `significant_bits`).
    low_bits: AtomicU32,
    nonzero: AtomicUsize,
    /// The source is DSD (see [`crate::dsd`]): its bit rate, and whether this track carries the
    /// raw bitstream for DoP or a PCM conversion of it.
    pub dsd: Option<DsdSource>,
    /// Carries raw DSD for DoP: 2 bytes per channel per frame, oldest bit in the MSB.
    dop: bool,
    /// The gain this track plays at when levelling or headroom is on (see `set_level`).
    level: Mutex<Option<Level>>,
    /// `level`'s linear gain as f32 bits, for the render thread (1.0 when there is none).
    gain: AtomicU32,
    /// A live meter is attached (see [`measure`](Self::measure)): the decoder feeds it. The
    /// one thing the decoder looks at per `push` when nobody measures.
    live_on: AtomicBool,
    /// Every frame below this has been through the live meter, and `gain` already reflects
    /// it; it only grows. `usize::MAX` when nothing holds a renderer back: no live meter, or
    /// its measurement is over. (See [`level_limit`](Self::level_limit).)
    metered: AtomicUsize,
    /// The live meter and what follows it. The level is only ever worked out by the thread
    /// holding this lock.
    live: Mutex<LiveSlot>,
}

/// Nonzero samples a 32-bit source must have shown, every one with a zero low byte (integer)
/// or on the 24-bit or 32-bit grid (float), before it counts as 24 (or 32) bits (see
/// [`Track::significant_bits`]).
pub(crate) const PADDED_AFTER: usize = 4096;

/// [`Track::significant_bits`] of a 32-bit float source whose samples no 32-bit integer holds
/// exactly (or not known yet to be held): more than any integer output carries, so such a
/// source is whole only where its f32 samples stay float all the way to the device.
pub const BEYOND_32_BITS: u32 = 33;

/// A 32-bit float source's grid flags (in `Track::low_bits`): a sample was seen that isn't
/// `n / 2^23`, and one that isn't `n / 2^31` (n a whole number, -1 <= the sample < 1).
const OFF_24: u32 = 1;
const OFF_32: u32 = 2;

/// Frames a playback that applies a track's gain stays behind what the track's live meter has
/// measured (see [`Track::level_limit`]). No less than the render thread's block: a gain that
/// falls does so within one block, and every frame of that block must already have been
/// measured when the gain it falls from was worked out (see `output::render_loop`). And the
/// true-peak filter's length on top: a peak between two samples shows in the meter only once
/// the samples after it have gone in (half that length of them).
pub const LEVEL_LOOKAHEAD: usize = 2048 + crate::dsp::loudness::TP_TAPS;

/// A track's live meter, behind its lock.
#[derive(Default)]
struct LiveSlot {
    /// The decoder has finished (`finish` ran): nobody frees chunks any more, so any thread
    /// may read back what is held.
    decoded: bool,
    /// Decoding stopped before the end because nobody wanted the rest: what was measured is
    /// not the whole track.
    cut: bool,
    /// Gets the whole-track measurement once it is there (see `Track::on_measured`).
    on_measured: Option<Box<dyn FnOnce(Measured) + Send>>,
    state: Option<LiveState>,
}

struct LiveState {
    /// None once the measurement is over.
    meter: Option<Meter>,
    /// Next frame to meter.
    pos: usize,
    /// Metered from frame 0 with nothing skipped.
    whole: bool,
    /// The rule the gain follows (see `Track::follow`); None: a fixed level, or none.
    follow: Option<Follow>,
    /// The loudness, frozen: from here on only a higher peak can lower the gain.
    settled: Option<Option<f64>>,
    /// The meter's last true peak, kept once the meter is gone.
    peak: f64,
    /// The level last stored by the rule (None: nothing stored since the rule was set).
    applied: Option<Option<Level>>,
    /// The whole-track measurement, once there.
    result: Option<Measured>,
}

impl LiveState {
    fn running(&self) -> Running {
        let peak = self.meter.as_ref().map_or(self.peak, Meter::peak);
        match self.settled {
            Some(lufs) => Running { lufs, peak, settled: true },
            None => Running { lufs: self.meter.as_ref().and_then(Meter::so_far), peak, settled: false },
        }
    }
}

/// A callback and what it gets, to call once the lock is released.
type Delivery = (Box<dyn FnOnce(Measured) + Send>, Measured);

/// How much of a local file is kept decoded, in frames.
#[derive(Debug, Clone, Copy)]
struct Window {
    /// The decoder pauses this far ahead of the reader.
    ahead: usize,
    /// What is kept behind the reader (an instant seek back).
    behind: usize,
}

/// Memory for one track's window. Most CD-quality tracks fit whole (about 12 minutes); a
/// 24/192 file keeps about 2 minutes ahead and 40 s behind; DSD256 as DoP about 70 s ahead.
pub const WINDOW_BYTES: usize = 256 << 20;

/// How far beyond what is decoded a seek may land and still be waited for (the decoder runs
/// many times faster than real time); further, the file is opened anew there.
const SEEK_AHEAD_SECS: usize = 10;

/// Where a track's DSD came from and how it is carried.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct DsdSource {
    /// 1-bit samples per second per channel (2 822 400 for DSD64).
    pub rate: u32,
    /// true: the bitstream itself, sent to the DAC packed as DoP. false: converted to PCM.
    pub dop: bool,
}

impl std::fmt::Debug for Track {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Track")
            .field("sample_rate", &self.sample_rate)
            .field("channels", &self.channels)
            .field("bits_per_sample", &self.bits_per_sample)
            .field("ready", &self.ready_frames())
            .field("complete", &self.is_complete())
            .finish()
    }
}

impl Drop for Track {
    fn drop(&mut self) {
        for c in self.chunks.iter() {
            // SAFETY: nobody else holds the track any more.
            unsafe { self.free_chunk(c) };
        }
    }
}

/// Tags and cover art, as far as the file has them.
#[derive(Debug, Clone, Default)]
pub struct TrackMeta {
    pub title: Option<String>,
    pub artist: Option<String>,
    pub album: Option<String>,
    pub album_artist: Option<String>,
    pub genre: Option<String>,
    pub year: Option<String>,
    pub track_number: Option<u64>,
    pub disc_number: Option<u64>,
    /// (MIME type, image bytes) — front cover if tagged as such, else the first picture.
    pub cover: Option<(String, Vec<u8>)>,
    /// ReplayGain / R128 values from the tags, for volume levelling.
    pub gain: crate::dsp::loudness::TagGain,
}

pub(crate) fn read_meta(format: &mut dyn FormatReader) -> TrackMeta {
    let mut log = format.metadata();
    match log.skip_to_latest() {
        Some(rev) => meta_from_revision(rev),
        None => TrackMeta::default(),
    }
}

pub(crate) fn meta_from_revision(rev: &MetadataRevision) -> TrackMeta {
    use crate::dsp::loudness::{parse_gain, parse_peak, parse_r128};
    let mut m = TrackMeta::default();
    // R128 tags (Opus-style) count only where there is no ReplayGain one.
    let (mut r128_track, mut r128_album) = (None, None);
    for tag in &rev.media.tags {
        let g = &mut m.gain;
        match &tag.std {
            Some(StandardTag::ReplayGainTrackGain(v)) => g.track_db = g.track_db.or_else(|| parse_gain(v)),
            Some(StandardTag::ReplayGainTrackPeak(v)) => g.track_peak = g.track_peak.or_else(|| parse_peak(v)),
            Some(StandardTag::ReplayGainAlbumGain(v)) => g.album_db = g.album_db.or_else(|| parse_gain(v)),
            Some(StandardTag::ReplayGainAlbumPeak(v)) => g.album_peak = g.album_peak.or_else(|| parse_peak(v)),
            _ => {
                if let symphonia::core::meta::RawValue::String(v) = &tag.raw.value {
                    if tag.raw.key.eq_ignore_ascii_case("R128_TRACK_GAIN") {
                        r128_track = r128_track.or_else(|| parse_r128(v));
                    } else if tag.raw.key.eq_ignore_ascii_case("R128_ALBUM_GAIN") {
                        r128_album = r128_album.or_else(|| parse_r128(v));
                    }
                }
            }
        }
        match &tag.std {
            Some(StandardTag::TrackTitle(v)) => m.title.get_or_insert_with(|| v.to_string()),
            Some(StandardTag::Artist(v)) => m.artist.get_or_insert_with(|| v.to_string()),
            Some(StandardTag::Album(v)) => m.album.get_or_insert_with(|| v.to_string()),
            Some(StandardTag::AlbumArtist(v)) => m.album_artist.get_or_insert_with(|| v.to_string()),
            Some(StandardTag::Genre(v)) => m.genre.get_or_insert_with(|| v.to_string()),
            Some(StandardTag::ReleaseDate(v)) | Some(StandardTag::RecordingDate(v)) => {
                m.year.get_or_insert_with(|| v.chars().take(4).collect())
            }
            Some(StandardTag::ReleaseYear(y)) | Some(StandardTag::RecordingYear(y)) => {
                m.year.get_or_insert_with(|| y.to_string())
            }
            Some(StandardTag::TrackNumber(n)) => {
                m.track_number.get_or_insert(*n);
                continue;
            }
            Some(StandardTag::DiscNumber(n)) => {
                m.disc_number.get_or_insert(*n);
                continue;
            }
            _ => continue,
        };
    }
    // The encoding ID3 names can't be trusted; the other kinds of tags are UTF-8.
    if matches!(rev.info.metadata, METADATA_ID_ID3V1 | METADATA_ID_ID3V2) {
        crate::cyrillic::fix(&mut m);
    }
    m.gain.track_db = m.gain.track_db.or(r128_track);
    m.gain.album_db = m.gain.album_db.or(r128_album);
    let visuals = &rev.media.visuals;
    m.cover = visuals
        .iter()
        .find(|v| v.usage == Some(StandardVisualKey::FrontCover))
        .or(visuals.first())
        .map(|v| (v.media_type.clone().unwrap_or_else(|| "image/jpeg".into()), v.data.to_vec()));
    m
}

impl Track {
    pub(crate) fn new(sample_rate: u32, channels: usize, bits: Option<u32>, lossy: bool, meta: TrackMeta, expected: usize) -> Self {
        // Room for 1.5x what the container announces, and at least an hour — the chunk table
        // is only pointers (8 bytes per 64k frames), the samples themselves are allocated lazily.
        // The container's figure is untrusted: never size the table for more than a day of audio.
        let expected = expected.min(sample_rate as usize * MAX_TRACK_SECS);
        let max_frames = (expected + expected / 2).max(sample_rate as usize * 3600);
        let n = max_frames.div_ceil(CHUNK_FRAMES) + 1;
        Self {
            sample_rate,
            channels: channels.max(1),
            layout: crate::channels::default_layout(channels.max(1)),
            bits_per_sample: bits,
            float: false,
            lossy,
            format: None,
            meta,
            chunks: (0..n).map(|_| AtomicPtr::new(std::ptr::null_mut())).collect(),
            base: AtomicUsize::new(0),
            origin: 0,
            playhead: AtomicUsize::new(0),
            window: None,
            ready: AtomicUsize::new(0),
            expected: AtomicUsize::new(expected),
            complete: AtomicBool::new(false),
            error: Mutex::new(None),
            peak: AtomicU32::new(0),
            low_bits: AtomicU32::new(0),
            nonzero: AtomicUsize::new(0),
            dsd: None,
            dop: false,
            level: Mutex::new(None),
            gain: AtomicU32::new(1f32.to_bits()),
            live_on: AtomicBool::new(false),
            metered: AtomicUsize::new(usize::MAX),
            live: Mutex::new(LiveSlot::default()),
        }
    }

    /// A DoP track: `frames` DoP frames (16 DSD bits per channel each) at `dsd_rate / 16`.
    pub(crate) fn new_dop(dsd_rate: u32, channels: usize, meta: TrackMeta, frames: usize) -> Self {
        let channels = channels.max(1);
        Self {
            sample_rate: dsd_rate / 16,
            channels,
            layout: crate::channels::default_layout(channels),
            bits_per_sample: Some(1),
            float: false,
            lossy: false,
            format: None,
            meta,
            chunks: (0..frames.div_ceil(CHUNK_FRAMES) + 1).map(|_| AtomicPtr::new(std::ptr::null_mut())).collect(),
            base: AtomicUsize::new(0),
            origin: 0,
            playhead: AtomicUsize::new(0),
            window: None,
            ready: AtomicUsize::new(0),
            expected: AtomicUsize::new(frames),
            complete: AtomicBool::new(false),
            error: Mutex::new(None),
            peak: AtomicU32::new(0),
            low_bits: AtomicU32::new(0),
            nonzero: AtomicUsize::new(0),
            dsd: Some(DsdSource { rate: dsd_rate, dop: true }),
            dop: true,
            level: Mutex::new(None),
            gain: AtomicU32::new(1f32.to_bits()),
            live_on: AtomicBool::new(false),
            metered: AtomicUsize::new(usize::MAX),
            live: Mutex::new(LiveSlot::default()),
        }
    }

    /// Decoding starts at `frame` (a file opened at a position): nothing below it is held.
    pub(crate) fn starting_at(mut self, frame: usize) -> Self {
        let frame = frame.min((self.chunks.len().saturating_sub(1)) * CHUNK_FRAMES);
        self.origin = frame;
        *self.base.get_mut() = frame;
        *self.ready.get_mut() = frame;
        *self.playhead.get_mut() = frame;
        self
    }

    /// Keep only a window of about `bytes` decoded (local files; a stream can't be re-read).
    pub(crate) fn windowed(mut self, bytes: usize) -> Self {
        let frames = (bytes / self.frame_bytes()).max(4 * CHUNK_FRAMES);
        self.window = Some(Window { ahead: frames / 4 * 3, behind: frames / 4 });
        self
    }

    fn frame_bytes(&self) -> usize {
        self.channels * if self.dop { 2 } else { 4 }
    }

    /// Allocate chunk `ci` if it isn't yet. Writer only.
    fn chunk_for_writing(&self, ci: usize) -> Option<*mut u8> {
        let slot = self.chunks.get(ci)?;
        let mut p = slot.load(Ordering::Relaxed);
        if p.is_null() {
            // Mapped from the system, so the memory goes back to it when the chunk is freed.
            p = if self.dop {
                Block::<u8>::zeroed(CHUNK_FRAMES * self.channels * 2).into_raw()
            } else {
                Block::<f32>::zeroed(CHUNK_FRAMES * self.channels).into_raw() as *mut u8
            };
            slot.store(p, Ordering::Release);
        }
        Some(p)
    }

    /// # Safety
    /// No reader may touch the chunk any more (it is behind the window, or the track is gone).
    unsafe fn free_chunk(&self, slot: &AtomicPtr<u8>) {
        let p = slot.swap(std::ptr::null_mut(), Ordering::AcqRel);
        if p.is_null() {
            return;
        }
        // SAFETY: a block made in `chunk_for_writing` (or handed to `from_chunks`) with exactly
        // this type and length.
        unsafe {
            if self.dop {
                drop(Block::<u8>::from_raw(p, CHUNK_FRAMES * self.channels * 2));
            } else {
                drop(Block::<f32>::from_raw(p as *mut f32, CHUNK_FRAMES * self.channels));
            }
        }
    }

    /// The bits of each sample that carry the signal, as far as decoding has got: what the f32
    /// samples must hold for the file's own samples to come out as they are stored.
    ///
    /// - 32-bit integer: 32 as soon as one decoded sample has a low byte that isn't zero. 24
    ///   once [`PADDED_AFTER`] nonzero samples have been decoded and every sample's low byte
    ///   was zero (24-bit audio padded out to 32). Until then (nothing decoded yet, or only
    ///   silence) 32, the safe answer. Decoding runs ahead of playback, so this can settle
    ///   from 32 to 24 a moment after the start.
    /// - 32-bit float: the integer precision its samples need, decided by the same rule.
    ///   Every f32 sample is kept exactly as it is (our f32 samples are the file's own), so
    ///   this is what an integer output must carry for the samples to come out unchanged:
    ///   24 once [`PADDED_AFTER`] nonzero samples were decoded, all on the 24-bit grid
    ///   (`v * 2^23` a whole number, -1 <= v < 1: 24-bit audio stored as float); 32 once as
    ///   many were decoded, all on the 32-bit grid (`v * 2^31` whole) but not all on the
    ///   24-bit one. [`BEYOND_32_BITS`] as soon as one sample is off the 32-bit grid (finer,
    ///   full scale or more, not a number), and until then (nothing decoded, only silence):
    ///   no integer output holds it, only a float one (see `output::fits_bits`).
    /// - 64-bit float: its width; f32 can't hold that.
    /// - Anything else: the stored width ([`bits_per_sample`](Self::bits_per_sample)).
    ///
    /// None where the width isn't known (lossy codecs).
    pub fn significant_bits(&self) -> Option<u32> {
        let bits = self.bits_per_sample?;
        if self.int32() || self.float32() {
            // (The count first: a count that went past the mark comes with the low bytes of
            // the samples it counted.)
            let enough = self.nonzero.load(Ordering::Acquire) >= PADDED_AFTER;
            let low = self.low_bits.load(Ordering::Relaxed);
            if self.int32() {
                return Some(if enough && low == 0 { 24 } else { 32 });
            }
            return Some(match (enough, low) {
                (true, 0) => 24,
                (true, OFF_24) => 32,
                _ => BEYOND_32_BITS,
            });
        }
        if self.float {
            return Some(if bits < 32 { bits.min(24) } else { bits });
        }
        Some(bits)
    }

    /// A 32-bit integer source, whose low byte decoding watches.
    fn int32(&self) -> bool {
        !self.float && !self.dop && self.bits_per_sample == Some(32)
    }

    /// A 32-bit float source, whose samples decoding checks against the 24- and 32-bit grids.
    pub(crate) fn float32(&self) -> bool {
        self.float && !self.dop && self.bits_per_sample == Some(32)
    }

    /// Decoders of a 32-bit float source: whether a block of decoded samples (each plane of
    /// it) lies on the 24-bit and on the 32-bit integer grid, for
    /// [`significant_bits`](Self::significant_bits). As [`note_int32`](Self::note_int32): one
    /// pass with no branch per sample, one store per block, nothing for other sources or once
    /// a sample was seen off the 32-bit grid. Decoder thread only.
    pub(crate) fn note_f32<'a>(&self, planes: impl IntoIterator<Item = &'a [f32]>) {
        let seen = self.low_bits.load(Ordering::Relaxed);
        if !self.float32() || seen & OFF_32 != 0 {
            return;
        }
        let (mut off24, mut off32, mut nonzero) = (false, false, 0usize);
        for plane in planes {
            for &s in plane {
                // (Power-of-two scales: exact. NaN and infinities fail the tests too.)
                let (x24, x32) = (s * 8_388_608.0, s * 2_147_483_648.0);
                let out = !(-1.0..1.0).contains(&s);
                off24 |= (x24 != x24.trunc()) | out;
                off32 |= (x32 != x32.trunc()) | out;
                nonzero += (s != 0.0) as usize;
            }
        }
        // (Off the 32-bit grid is off the 24-bit one too.)
        let off = seen | if off32 { OFF_24 | OFF_32 } else if off24 { OFF_24 } else { 0 };
        self.low_bits.store(off, Ordering::Relaxed);
        let seen = self.nonzero.load(Ordering::Relaxed).saturating_add(nonzero);
        self.nonzero.store(seen, Ordering::Release);
    }

    /// Decoders of a 32-bit integer source: what a block of decoded samples (each plane of it)
    /// says about their low byte, for [`significant_bits`](Self::significant_bits). One pass
    /// with no branch per sample and one store per block; nothing for other sources, or once a
    /// low byte was seen set. Decoder thread only.
    pub(crate) fn note_int32<'a>(&self, planes: impl IntoIterator<Item = &'a [i32]>) {
        if !self.int32() || self.low_bits.load(Ordering::Relaxed) != 0 {
            return;
        }
        let (mut or, mut nonzero) = (0u32, 0usize);
        for plane in planes {
            for &s in plane {
                or |= s as u32;
                nonzero += (s != 0) as usize;
            }
        }
        self.low_bits.store(or & 0xff, Ordering::Relaxed);
        let seen = self.nonzero.load(Ordering::Relaxed).saturating_add(nonzero);
        self.nonzero.store(seen, Ordering::Release);
    }

    /// Carries the raw DSD bitstream (play only as DoP, never through processing).
    #[inline]
    pub fn is_dop(&self) -> bool {
        self.dop
    }

    /// Append whole DoP frames (`channels * 2` bytes each). Only the reader thread may call this.
    pub(crate) fn push_dop(&self, mut data: &[u8]) -> bool {
        let fb = self.channels * 2;
        let mut frame = self.ready.load(Ordering::Relaxed);
        while data.len() >= fb {
            let (ci, off) = (frame / CHUNK_FRAMES, frame % CHUNK_FRAMES);
            let Some(p) = self.chunk_for_writing(ci) else { return false };
            let n = (CHUNK_FRAMES - off).min(data.len() / fb);
            // SAFETY: frames >= `ready` belong to the writer until the release store.
            unsafe { std::ptr::copy_nonoverlapping(data.as_ptr(), p.add(off * fb), n * fb) };
            data = &data[n * fb..];
            frame += n;
            self.ready.store(frame, Ordering::Release);
        }
        true
    }

    /// The 16 DSD bits of one channel in one DoP frame, oldest bit in the MSB.
    /// `frame` must be claimed and below `ready_frames()`. Realtime-safe.
    #[inline(always)]
    pub fn dop_payload(&self, frame: usize, channel: usize) -> u16 {
        let p = self.chunks[frame / CHUNK_FRAMES].load(Ordering::Acquire);
        if p.is_null() {
            return crate::dsd::DOP_IDLE;
        }
        let i = ((frame % CHUNK_FRAMES) * self.channels + channel) * 2;
        // SAFETY: a claimed frame below `ready` is written, published and not freed.
        unsafe { u16::from_be_bytes([*p.add(i), *p.add(i + 1)]) }
    }

    /// A finished track from samples already in memory (test signals, tests).
    pub fn from_samples(sample_rate: u32, channels: usize, bits: Option<u32>, samples: &[f32], meta: TrackMeta) -> Self {
        let t = Self::new(sample_rate, channels, bits, false, meta, samples.len() / channels.max(1));
        t.push(samples);
        t.finish(None);
        t
    }

    /// A finished track of `frames` frames made of `chunks` as they are, without a copy: each
    /// exactly [`CHUNK_FRAMES`] frames long, the last one padded with zeros. For audio built in
    /// memory a chunk at a time (the blind test's upsampled versions, hundreds of MB).
    pub(crate) fn from_chunks(sample_rate: u32, channels: usize, bits: Option<u32>, chunks: Vec<Block<f32>>, frames: usize, meta: TrackMeta) -> Self {
        let t = Self::new(sample_rate, channels, bits, false, meta, frames);
        assert!(frames <= chunks.len() * CHUNK_FRAMES && chunks.len() <= t.chunks.len());
        let mut peak = 0f32;
        for (slot, c) in t.chunks.iter().zip(chunks) {
            assert_eq!(c.len(), CHUNK_FRAMES * t.channels);
            peak = c.iter().fold(peak, |m, v| m.max(v.abs()));
            // (Freed in `free_chunk` as the same type and length it was allocated as.)
            slot.store(c.into_raw() as *mut u8, Ordering::Release);
        }
        t.peak.store(peak.to_bits(), Ordering::Relaxed);
        t.ready.store(frames, Ordering::Release);
        t.finish(None);
        t
    }

    /// Append interleaved samples. Only the single decoder thread may call this.
    pub(crate) fn push(&self, mut data: &[f32]) -> bool {
        let ch = self.channels;
        let peak = data.iter().fold(0f32, |m, v| m.max(v.abs()));
        self.peak.fetch_max(peak.to_bits(), Ordering::Relaxed);
        let mut frame = self.ready.load(Ordering::Relaxed);
        if self.live_on.load(Ordering::Relaxed) {
            // Measured before it is published, so whatever a reader can see is already in the
            // gain. Only what fits in the sample table: the rest is never published.
            let fits = (self.chunks.len() * CHUNK_FRAMES).saturating_sub(frame);
            let n = (data.len() / ch).min(fits);
            self.feed_live(frame, &data[..n * ch]);
        }
        while data.len() >= ch {
            let (ci, off) = (frame / CHUNK_FRAMES, frame % CHUNK_FRAMES);
            let Some(p) = self.chunk_for_writing(ci) else {
                log::warn!("track longer than its sample table, truncating");
                return false;
            };
            let p = p as *mut f32;
            let n = (CHUNK_FRAMES - off).min(data.len() / ch);
            // SAFETY: frames >= `ready` are owned by the writer; readers never touch them
            // until the release store below publishes them.
            unsafe { std::ptr::copy_nonoverlapping(data.as_ptr(), p.add(off * ch), n * ch) };
            data = &data[n * ch..];
            frame += n;
            self.ready.store(frame, Ordering::Release);
        }
        true
    }

    pub(crate) fn finish(&self, error: Option<String>) {
        if let Some(e) = error {
            // Never panics: this also runs while a decoding thread unwinds (FinishOnPanic).
            *self.error.lock().unwrap_or_else(|p| p.into_inner()) = Some(e);
        }
        let failed = self.error().is_some();
        // The live meter's measurement ends before `complete` is stored: a reader that sees
        // the track complete also sees `metered` at usize::MAX, never held back by it.
        let delivery = {
            let mut slot = self.live();
            if slot.decoded {
                None
            } else {
                slot.decoded = true;
                self.finalize(&mut slot, failed)
            }
        };
        self.complete.store(true, Ordering::Release);
        // Outside the lock: the callback takes its own locks and writes files.
        if let Some((f, m)) = delivery {
            f(m);
        }
    }

    fn live(&self) -> std::sync::MutexGuard<'_, LiveSlot> {
        // Never panics, as `finish` must not.
        self.live.lock().unwrap_or_else(|p| p.into_inner())
    }

    /// Measure this track as it is decoded: no separate pass, no wait. Its gain can then
    /// follow what the meter finds ([`follow`](Self::follow)), and the whole track's figure
    /// arrives once decoding ends ([`on_measured`](Self::on_measured)) when it was measured
    /// from its first frame. False for a DoP track, which is never measured. Calling it again
    /// changes nothing.
    ///
    /// Call it before the track plays: a playback that applies the gain renders only what is
    /// measured (see [`level_limit`](Self::level_limit)), so attaching while it plays holds it
    /// back until the decoder has measured what was already decoded.
    pub fn measure(&self) -> bool {
        if self.dop {
            return false;
        }
        let delivery = {
            let mut slot = self.live();
            if slot.state.is_some() {
                return true;
            }
            let pos = self.base.load(Ordering::Acquire);
            slot.state = Some(LiveState {
                meter: Some(Meter::new(self.sample_rate, self.channels, &self.layout)),
                pos,
                whole: pos == 0 && !slot.cut,
                follow: None,
                settled: None,
                peak: 0.0,
                applied: None,
                result: None,
            });
            if slot.decoded {
                // The decoder is gone (a short track, or one built in memory): nobody frees
                // anything any more, so the measurement is done here and now. `metered` stays
                // at usize::MAX: the track is complete, and a reader must never be held back
                // from a complete track (it would take the hold for its end).
                let failed = self.error().is_some();
                self.finalize(&mut slot, failed)
            } else {
                // Held back from here until the decoder has measured its way up (`metered`
                // before `live_on`: a decoder that doesn't see the meter yet publishes frames
                // nobody may render).
                self.metered.store(pos, Ordering::Release);
                self.live_on.store(true, Ordering::Release);
                None
            }
        };
        if let Some((f, m)) = delivery {
            f(m);
        }
        true
    }

    /// The gain follows the live meter by `rule` from now on: worked out from what is
    /// measured so far, then again as more is (see [`Follow::level`]). Calling it again
    /// replaces the rule (the settings changed). Without [`measure`](Self::measure) first
    /// there is nothing to follow: the track plays as it is.
    pub fn follow(&self, rule: Follow) {
        let mut slot = self.live();
        if let Some(st) = &mut slot.state {
            st.follow = Some(rule);
            st.applied = None;
            self.relevel(st);
            return;
        }
        drop(slot);
        self.set_level(None);
    }

    /// `f` gets the whole track's measurement, once: from the decoder thread when decoding
    /// ends, or right away when it is already there. Never for a partial one (not measured
    /// from the first frame, something skipped, decoding cut short or failed), nor for a DoP
    /// track. Setting another replaces one not yet called.
    pub fn on_measured(&self, f: impl FnOnce(Measured) + Send + 'static) {
        let mut slot = self.live();
        let Some(m) = slot.state.as_ref().and_then(|s| s.result.clone()) else {
            slot.on_measured = Some(Box::new(f));
            return;
        };
        drop(slot);
        f(m);
    }

    /// The whole track's measurement, once there (see [`on_measured`](Self::on_measured)).
    pub fn measured(&self) -> Option<Measured> {
        self.live().state.as_ref().and_then(|s| s.result.clone())
    }

    /// The live meter has (so far) been through every frame from the first: decoded to its
    /// end like this, the track gets its whole figure. False for one opened in the middle, one
    /// whose meter was attached after its start had left memory, or with no live meter.
    pub fn measures_whole(&self) -> bool {
        self.live().state.as_ref().is_some_and(|s| s.whole)
    }

    /// The frame below which a playback that applies this track's gain may render:
    /// [`LEVEL_LOOKAHEAD`] behind what the live meter has measured, or `usize::MAX` when
    /// nothing holds it back (no live meter, or its measurement is over).
    #[inline]
    pub fn level_limit(&self) -> usize {
        match self.metered.load(Ordering::Acquire) {
            usize::MAX => usize::MAX,
            m => m.saturating_sub(LEVEL_LOOKAHEAD),
        }
    }

    // The live meter's side of the decoder. The invariant: every frame below `metered` has
    // been through the meter, and `gain` already reflects it (the gain is stored before
    // `metered`, which is stored before `ready` publishes the frames); `metered` only grows;
    // the level is worked out only by the thread holding the `live` lock.

    /// Meter what is decoded and not yet metered, read back from the chunks (a meter attached
    /// late), `budget` frames of it at most. True when nothing decoded is left unmetered. Only
    /// on the decoder thread while it runs, or on any thread once it has finished: then
    /// nothing frees chunks under it.
    fn catch_up(&self, st: &mut LiveState, budget: usize) -> bool {
        let Some(meter) = &mut st.meter else { return true };
        let base = self.base.load(Ordering::Acquire);
        if st.pos < base {
            // The window moved on before the meter got there.
            st.pos = base;
            st.whole = false;
        }
        let mut left = budget;
        loop {
            let s = self.slice(st.pos, left.max(1));
            if s.is_empty() {
                return true;
            }
            if left == 0 {
                return false;
            }
            meter.push(s);
            st.pos += s.len() / self.channels;
            left -= s.len() / self.channels;
        }
    }

    /// What a meter attached late takes of its backlog in one go (a second of audio): it
    /// lets go of the lock between such pieces, publishing how far it has got, so that
    /// neither a caller of `follow` nor a playback already waiting behind it has to wait for
    /// the whole backlog (minutes of audio for a long track).
    fn catch_up_piece(&self) -> usize {
        self.sample_rate as usize
    }

    /// The decoder's `push`: `data` goes in at `frame`, after anything not yet metered.
    fn feed_live(&self, frame: usize, data: &[f32]) {
        loop {
            let mut slot = self.live();
            let Some(st) = &mut slot.state else { return };
            if st.meter.is_none() {
                return;
            }
            let caught_up = self.catch_up(st, self.catch_up_piece());
            if caught_up {
                if st.pos != frame {
                    // (Never: what is decoded and held was just read back.) What lies
                    // between is missing from the measurement.
                    st.pos = frame;
                    st.whole = false;
                }
                if let Some(meter) = &mut st.meter {
                    meter.push(data);
                }
                st.pos += data.len() / self.channels;
            }
            self.relevel(st);
            self.metered.store(st.pos, Ordering::Release);
            if caught_up {
                return;
            }
            drop(slot);
            std::thread::yield_now();
        }
    }

    /// The decoder between packets (see `make_room`): catch up with what is decoded, and once
    /// the window is full freeze the loudness — a long track must not drift in level for its
    /// whole length as later minutes come in.
    fn serve_live(&self, settle: bool) {
        if !self.live_on.load(Ordering::Relaxed) {
            return;
        }
        if !settle && self.metered.load(Ordering::Relaxed) >= self.ready.load(Ordering::Relaxed) {
            return;
        }
        loop {
            let mut slot = self.live();
            let Some(st) = &mut slot.state else { return };
            if st.meter.is_none() {
                return;
            }
            let caught_up = self.catch_up(st, self.catch_up_piece());
            if caught_up && settle && st.settled.is_none() {
                st.settled = Some(st.meter.as_ref().and_then(Meter::so_far));
            }
            self.relevel(st);
            self.metered.store(st.pos, Ordering::Release);
            if caught_up {
                return;
            }
            drop(slot);
            std::thread::yield_now();
        }
    }

    /// Decoding stops short: what is measured is not the whole track.
    fn cut_live(&self) {
        let mut slot = self.live();
        slot.cut = true;
        if let Some(st) = &mut slot.state {
            st.whole = false;
        }
    }

    /// End the measurement (decoding is over): the whole track's figure when it was measured
    /// whole, the level worked out a last time with the loudness settled, and nothing held
    /// back any more. Returns the callback to call once the lock is released.
    fn finalize(&self, slot: &mut LiveSlot, failed: bool) -> Option<Delivery> {
        let st = slot.state.as_mut()?;
        self.catch_up(st, usize::MAX);
        let meter = st.meter.take()?;
        st.peak = meter.peak();
        // (A loudness that settled earlier, when the window was first full, stays what this
        // playback goes by: the level of a long track must not move when its last minutes
        // are decoded, well before they play. The whole track's figure is for the next time.)
        if st.whole && !failed && !slot.cut && st.pos == self.ready_frames() {
            let m = meter.finish();
            st.settled.get_or_insert(m.lufs);
            st.result = Some(m);
        } else {
            let so_far = meter.so_far();
            st.settled.get_or_insert(so_far);
        }
        self.relevel(st);
        self.metered.store(usize::MAX, Ordering::Release);
        let m = st.result.clone()?;
        let f = slot.on_measured.take()?;
        Some((f, m))
    }

    /// Store the level the rule gives for what is measured, when it changed.
    fn relevel(&self, st: &mut LiveState) {
        let Some(rule) = st.follow else { return };
        let level = rule.level(&st.running());
        if st.applied != Some(level) {
            self.store_level(level);
            st.applied = Some(level);
        }
    }

    fn store_level(&self, level: Option<Level>) {
        self.gain.store(level.map_or(1.0, |l| l.gain as f32).to_bits(), Ordering::Release);
        *self.level.lock().unwrap_or_else(|p| p.into_inner()) = level;
    }

    /// Frames decoded so far — everything below this index is readable.
    #[inline]
    pub fn ready_frames(&self) -> usize {
        self.ready.load(Ordering::Acquire)
    }

    /// Decoding has ended (successfully or not): `ready_frames` is final.
    #[inline]
    pub fn is_complete(&self) -> bool {
        self.complete.load(Ordering::Acquire)
    }

    /// Largest |sample| decoded so far (1.0 = full scale; above = the decode clips).
    pub fn peak(&self) -> f32 {
        f32::from_bits(self.peak.load(Ordering::Relaxed))
    }

    /// Set the gain this track plays at (volume levelling, peak headroom — see
    /// [`crate::dsp::loudness::resolve`]), before it is started or lined up. It is applied only
    /// by a playback whose settings have levelling or headroom on. None = as it is. A fixed
    /// level: the gain no longer follows the live meter (see [`follow`](Self::follow)).
    pub fn set_level(&self, level: Option<Level>) {
        // Under the meter's lock, so the decoder can't store a level by the old rule after it.
        let mut slot = self.live();
        if let Some(st) = &mut slot.state {
            st.follow = None;
            st.applied = None;
        }
        self.store_level(level);
    }

    pub fn level(&self) -> Option<Level> {
        *self.level.lock().unwrap_or_else(|p| p.into_inner())
    }

    /// Linear gain of [`level`](Self::level). Lock-free, for the render thread.
    #[inline]
    pub fn gain(&self) -> f32 {
        f32::from_bits(self.gain.load(Ordering::Acquire))
    }

    /// Why decoding stopped early, if it did.
    pub fn error(&self) -> Option<String> {
        self.error.lock().unwrap_or_else(|p| p.into_inner()).clone()
    }

    /// Total length in frames: exact once complete, the container's figure before that.
    pub fn frames(&self) -> usize {
        let ready = self.ready_frames();
        if self.is_complete() { ready } else { ready.max(self.expected.load(Ordering::Relaxed)) }
    }

    pub fn duration_secs(&self) -> f64 {
        self.frames() as f64 / self.sample_rate as f64
    }

    /// One sample. `frame` must be claimed and below `ready_frames()`. Realtime-safe: two
    /// loads, no locks.
    #[inline(always)]
    pub fn sample(&self, frame: usize, channel: usize) -> f32 {
        let p = self.chunks[frame / CHUNK_FRAMES].load(Ordering::Acquire) as *const f32;
        if p.is_null() {
            return 0.0; // never for a claimed frame; a slip costs silence, not memory safety
        }
        // SAFETY: the chunk was published (pointer stored) before `ready` moved past `frame`,
        // and it isn't freed while the frame is claimed.
        unsafe { *p.add((frame % CHUNK_FRAMES) * self.channels + channel) }
    }

    /// The longest contiguous run of decoded frames starting at `start`, capped at `max` frames
    /// (it ends at a chunk boundary or at `ready_frames`). Empty if nothing is ready there yet.
    pub fn slice(&self, start: usize, max: usize) -> &[f32] {
        let ready = self.ready_frames();
        if start >= ready || self.is_dop() {
            return &[];
        }
        let off = start % CHUNK_FRAMES;
        let n = (CHUNK_FRAMES - off).min(ready - start).min(max);
        let p = self.chunks[start / CHUNK_FRAMES].load(Ordering::Acquire) as *const f32;
        if p.is_null() {
            return &[];
        }
        // SAFETY: as in `sample`; the run stays inside one chunk and below `ready`.
        unsafe { std::slice::from_raw_parts(p.add(off * self.channels), n * self.channels) }
    }

    /// Copy every decoded sample out (tests and tools — playback never needs this).
    pub fn to_vec(&self) -> Vec<f32> {
        let mut out = Vec::with_capacity(self.ready_frames() * self.channels);
        let mut f = self.base.load(Ordering::Acquire);
        loop {
            let s = self.slice(f, usize::MAX);
            if s.is_empty() {
                break out;
            }
            f += s.len() / self.channels;
            out.extend_from_slice(s);
        }
    }

    /// The reader is about to read from `frame` on (and only from there on). Returns the frame
    /// it may read from: `frame`, or the start of what is held if `frame` was already freed
    /// (a seek that raced the window moving on). Realtime-safe.
    ///
    /// The reader stores its position and then looks at `base`; the writer raises `base` and
    /// then looks at the position (both SeqCst), so one of them always sees the other: the
    /// writer never frees what the reader is about to read.
    #[inline]
    pub fn claim(&self, frame: usize) -> usize {
        if self.window.is_none() {
            return frame;
        }
        self.playhead.store(frame, Ordering::SeqCst);
        let base = self.base.load(Ordering::SeqCst);
        if frame < base {
            self.playhead.store(base, Ordering::SeqCst);
            return base;
        }
        frame
    }

    /// First frame still held in memory.
    pub fn held_from(&self) -> usize {
        self.base.load(Ordering::Acquire)
    }

    /// Whether playback can move to `frame` in this track as it is (else the file has to be
    /// opened anew there): it is held, or decoding will get there in a moment.
    pub fn can_seek_to(&self, frame: usize) -> bool {
        if self.window.is_none() {
            return true;
        }
        let base = self.base.load(Ordering::Acquire);
        // Just above `base` the window may move past it any moment: keep a chunk's margin.
        let held = frame >= base && (base == self.origin || frame >= base + CHUNK_FRAMES);
        let ready = self.ready_frames();
        held && (frame <= ready + SEEK_AHEAD_SECS * self.sample_rate as usize || self.is_complete() && frame <= ready)
    }

    /// Whether the whole track will be in memory once decoding ends (so it can be measured
    /// there): decoded from its first frame, and no longer than what the window lets the
    /// decoder get ahead of a reader that hasn't started. A length the container didn't state
    /// counts as fitting.
    pub fn loads_whole(&self) -> bool {
        !self.dop && self.origin == 0 && self.window.is_none_or(|w| self.expected.load(Ordering::Relaxed) <= w.ahead)
    }

    /// The decoder has decoded as far ahead of the reader as the window allows.
    fn window_full(&self) -> bool {
        self.window.is_some_and(|w| self.ready_frames() >= self.playhead.load(Ordering::Relaxed) + w.ahead)
    }

    /// Writer side, before decoding more: free what is well behind the reader, then wait while
    /// the window ahead is full. False when `alive` says to stop.
    pub(crate) fn make_room(&self, alive: impl Fn() -> bool) -> bool {
        let go = self.wait_for_room(alive);
        if !go {
            self.cut_live();
        }
        go
    }

    fn wait_for_room(&self, alive: impl Fn() -> bool) -> bool {
        let Some(w) = self.window else { return alive() };
        loop {
            // The live meter first, before anything is freed; and here too, not only in
            // `push`: with the window full the decoder can sit in this loop for minutes, and
            // a meter attached meanwhile must not wait that long.
            self.serve_live(self.window_full());
            self.free_behind(w);
            if !self.window_full() {
                return alive();
            }
            if !alive() {
                return false;
            }
            // (Room comes a chunk at a time, every second or so of music, and never in a pause:
            // looking more often only wakes the processor.)
            std::thread::sleep(Duration::from_millis(100));
        }
    }

    fn free_behind(&self, w: Window) {
        let base = self.base.load(Ordering::Relaxed);
        let want = self.playhead.load(Ordering::SeqCst).saturating_sub(w.behind) / CHUNK_FRAMES * CHUNK_FRAMES;
        if want <= base {
            return;
        }
        self.base.store(want, Ordering::SeqCst);
        // The reader may have moved back before seeing the new base: never free from there on.
        let reader = self.playhead.load(Ordering::SeqCst) / CHUNK_FRAMES * CHUNK_FRAMES;
        let upto = if reader < want {
            let upto = reader.max(base);
            self.base.store(upto, Ordering::SeqCst);
            upto
        } else {
            want
        };
        for slot in &self.chunks[base / CHUNK_FRAMES..upto / CHUNK_FRAMES] {
            // SAFETY: below `base`, which the reader has seen or will see before reading (claim).
            unsafe { self.free_chunk(slot) };
        }
    }

    /// Bytes of decoded audio held now (tests, diagnostics).
    pub fn held_bytes(&self) -> usize {
        let per_chunk = CHUNK_FRAMES * self.frame_bytes();
        self.chunks.iter().filter(|c| !c.load(Ordering::Relaxed).is_null()).count() * per_chunk
    }

    /// Block until `frames` are decoded (or decoding ends, or `timeout` passes).
    pub fn wait_for(&self, frames: usize, timeout: Duration) -> bool {
        let deadline = Instant::now() + timeout;
        loop {
            if self.ready_frames() >= frames || self.is_complete() || self.window_full() {
                return true;
            }
            if Instant::now() >= deadline {
                return false;
            }
            std::thread::sleep(Duration::from_millis(5));
        }
    }
}

/// Everything needed to decode, set up before the first sample — so format errors surface
/// to the caller instead of a background thread.
struct Opened {
    format: Box<dyn FormatReader>,
    decoder: Box<dyn AudioDecoder>,
    track_id: u32,
    track: Track,
    trim: Trim,
    /// Frames of `trim.skip` the container's timestamps already leave out (see `seek_decoder`).
    ts_delay: usize,
    /// Frames to decode before a seek point and drop, so the decoder is in step by then.
    pre_roll: usize,
}

/// Encoder delay and padding to cut, so an album of AAC files plays gapless: an AAC encoder
/// adds ~2112 frames of silence at the start ("priming") and pads the end to a whole frame.
/// Opus' pre-skip is cut here too; MP3 (LAME/Xing tag) and Vorbis are trimmed by symphonia.
#[derive(Debug, Clone, Copy, Default, PartialEq)]
pub(crate) struct Trim {
    /// Decoded frames to drop at the start.
    pub skip: usize,
    /// Frames to keep after those (None: all).
    pub keep: Option<usize>,
}

impl Trim {
    /// From iTunes' `iTunSMPB` tag (iTunes, Apple Music, XLD, qaac, dBpoweramp):
    /// " 00000000 <delay> <padding> <original length> ..." in hex.
    fn from_itunsmpb(v: &str) -> Option<Self> {
        let f: Vec<u64> = v.split_whitespace().take(4).map(|x| u64::from_str_radix(x, 16)).collect::<Result<_, _>>().ok()?;
        let (&delay, &length) = (f.get(1)?, f.get(3)?);
        Some(Self { skip: delay as usize, keep: (length > 0).then_some(length as usize) })
    }

    /// Plausible for a track at `rate`: a delay under a second.
    fn sane(self, rate: u32) -> Option<Self> {
        (self.skip < rate as usize && self.keep != Some(0)).then_some(self)
    }
}

/// An MP4 audio track's single edit (ffmpeg, Nero): where the music starts, in the track's
/// time scale, and how long it lasts, in the movie's.
#[derive(Debug, Clone, Copy)]
pub(crate) struct Mp4Edit {
    start: u64,
    media_scale: u64,
    duration: u64,
    movie_scale: u64,
}

impl Mp4Edit {
    fn at(self, rate: u32) -> Option<Trim> {
        let skip = (self.start as u128 * rate as u128 / self.media_scale as u128) as usize;
        let keep = (self.duration as u128 * rate as u128 / self.movie_scale as u128) as usize;
        Trim { skip, keep: Some(keep) }.sane(rate)
    }
}

/// The edit list of an MP4 file's audio track, if it has exactly one edit into the media.
fn mp4_edit(path: &Path) -> Option<Mp4Edit> {
    let f = File::open(path).ok()?;
    let len = f.metadata().ok()?.len();
    mp4_edit_in(f, len)
}

/// [`mp4_edit`] of `len` bytes read through `f` (a file elsewhere: on a share, a server).
fn mp4_edit_in(mut f: impl std::io::Read + std::io::Seek, len: u64) -> Option<Mp4Edit> {
    use std::io::SeekFrom;
    let be32 = |b: &[u8], i: usize| b.get(i..i + 4).map(|x| u32::from_be_bytes(x.try_into().unwrap()));
    let be64 = |b: &[u8], i: usize| b.get(i..i + 8).map(|x| u64::from_be_bytes(x.try_into().unwrap()));
    // Child atoms of `b`: (type, body).
    fn atoms(b: &[u8]) -> impl Iterator<Item = (&[u8], &[u8])> {
        let mut at = 0;
        std::iter::from_fn(move || {
            let size = u32::from_be_bytes(b.get(at..at + 4)?.try_into().ok()?) as usize;
            let kind = b.get(at + 4..at + 8)?;
            let (head, size) = match size {
                1 => (16, u64::from_be_bytes(b.get(at + 8..at + 16)?.try_into().ok()?) as usize),
                0 => (8, b.len() - at),
                n => (8, n),
            };
            let body = b.get(at + head..at.checked_add(size)?)?;
            at += size;
            Some((kind, body))
        })
    }
    fn child<'a>(b: &'a [u8], kind: &[u8]) -> Option<&'a [u8]> {
        atoms(b).find(|(k, _)| *k == kind).map(|(_, v)| v)
    }
    // Find `moov` among the top-level atoms (it may sit after the audio data).
    let mut pos = 0u64;
    // Every read is checked: this runs on whatever file the user adds, damaged or forged.
    let moov = loop {
        if pos.checked_add(8)? > len {
            return None;
        }
        f.seek(SeekFrom::Start(pos)).ok()?;
        let mut h = [0u8; 16];
        f.read_exact(&mut h[..8]).ok()?;
        let (mut size, head) = (u32::from_be_bytes(h[..4].try_into().unwrap()) as u64, 8u64);
        let head = if size == 1 {
            f.read_exact(&mut h[8..]).ok()?;
            size = u64::from_be_bytes(h[8..].try_into().unwrap());
            16
        } else {
            head
        };
        if size == 0 {
            size = len - pos;
        }
        // An atom must at least hold its header and end inside the file, so each step moves on.
        if size < head || pos.checked_add(size)? > len {
            return None;
        }
        if &h[4..8] == b"moov" {
            if size > 64 << 20 {
                return None;
            }
            let mut b = vec![0u8; (size - head) as usize];
            f.read_exact(&mut b).ok()?;
            break b;
        }
        pos += size;
    };
    let mvhd = child(&moov, b"mvhd")?;
    let movie_scale = be32(mvhd, if *mvhd.first()? == 1 { 20 } else { 12 })? as u64;
    for (kind, trak) in atoms(&moov) {
        if kind != b"trak" {
            continue;
        }
        let mdia = child(trak, b"mdia")?;
        if child(mdia, b"hdlr").and_then(|h| h.get(8..12)) != Some(b"soun") {
            continue;
        }
        let mdhd = child(mdia, b"mdhd")?;
        let media_scale = be32(mdhd, if *mdhd.first()? == 1 { 20 } else { 12 })? as u64;
        let elst = child(child(trak, b"edts")?, b"elst")?;
        let v1 = *elst.first()? == 1;
        // Real files have one or two edits; a forged count must not make us allocate.
        let n = (be32(elst, 4)? as usize).min(elst.len() / 12);
        let step = if v1 { 20 } else { 12 };
        let edits: Vec<(u64, i64)> = (0..n)
            .map(|i| {
                let at = 8 + i * step;
                Some(if v1 {
                    (be64(elst, at)?, be64(elst, at + 8)? as i64)
                } else {
                    (be32(elst, at)? as u64, be32(elst, at + 4)? as i32 as i64)
                })
            })
            .collect::<Option<_>>()?;
        // One edit into the media (empty edits, media time −1, would add silence: leave
        // those files alone).
        let [(duration, start)] = edits[..] else { return None };
        if start < 0 || movie_scale == 0 || media_scale == 0 {
            return None;
        }
        return Some(Mp4Edit { start: start as u64, media_scale, duration, movie_scale });
    }
    None
}

/// symphonia's decoders, and ours for what it only demuxes (Opus).
fn codecs() -> &'static symphonia::core::codecs::registry::CodecRegistry {
    use symphonia::core::codecs::registry::CodecRegistry;
    static CODECS: std::sync::LazyLock<CodecRegistry> = std::sync::LazyLock::new(|| {
        let mut r = CodecRegistry::new();
        symphonia::default::register_enabled_codecs(&mut r);
        r.register_audio_decoder::<crate::opus::OpusDecoder>();
        r
    });
    &CODECS
}

fn open(source: Box<dyn MediaSource>, hint: &Hint, expected_frames: Option<usize>, edit: Option<Mp4Edit>, range: Option<Range>) -> Result<Opened> {
    let mss = MediaSourceStream::new(source, Default::default());
    let mut format = symphonia::default::get_probe()
        .probe(hint, mss, FormatOptions::default(), MetadataOptions::default())
        .context("unsupported or unrecognised format")?;

    let smpb = format.metadata().skip_to_latest().and_then(|rev| {
        rev.media.tags.iter().find(|t| t.raw.key.ends_with("iTunSMPB")).and_then(|t| match &t.raw.value {
            symphonia::core::meta::RawValue::String(s) => Trim::from_itunsmpb(s),
            _ => None,
        })
    });
    let meta = read_meta(&mut *format);
    let t = format.default_track(TrackType::Audio).ok_or_else(|| anyhow!("no audio track"))?;
    let track_id = t.id;
    let num_frames = t.num_frames.map(|n| n as usize);
    let delay = t.delay;
    let params = t
        .codec_params
        .as_ref()
        .and_then(|p| p.audio())
        .ok_or_else(|| anyhow!("track has no audio codec parameters"))?
        .clone();
    let decoder = codecs()
        .make_audio_decoder(&params, &AudioDecoderOptions::default())
        .context("no decoder for this codec")?;

    let sample_rate = params.sample_rate.ok_or_else(|| anyhow!("unknown sample rate"))?;
    if sample_rate == 0 || sample_rate > MAX_PCM_RATE {
        bail!("implausible sample rate {sample_rate} Hz");
    }
    let channels = params.channels.as_ref().map(|c| c.count()).ok_or_else(|| anyhow!("unknown channel count"))?;
    if channels == 0 || channels > 32 {
        bail!("implausible channel count {channels}");
    }
    let lossy = crate::library::codec_is_lossy(params.codec);
    // A lossy decoder needs the frame before to get its first output right (MDCT overlap).
    // Opus predicts from much further back.
    let pre_roll = match params.codec {
        CODEC_ID_OPUS => crate::opus::PRE_ROLL,
        _ if lossy => 4096,
        _ => 0,
    };
    let mut ts_delay = 0;
    // AAC carries its delay in a tag or the edit list; symphonia doesn't apply either.
    let trim = if params.codec == CODEC_ID_AAC && t_delay_unknown(&*format, track_id) {
        smpb.and_then(|t| t.sane(sample_rate)).or_else(|| edit.and_then(|e| e.at(sample_rate))).unwrap_or_default()
    } else if params.codec == CODEC_ID_OPUS {
        // Opus' pre-skip: the Ogg demuxer states it but leaves it in (its timestamps and
        // length count it). Matroska states it only in the OpusHead, and symphonia takes it
        // off the timestamps there; it doesn't report the end padding either, so Opus in MKA
        // keeps up to 20 ms of the encoder's silence at the end.
        let skip = crate::opus::delay(delay, &params);
        if delay.is_none() {
            ts_delay = skip;
        }
        Trim { skip, keep: num_frames.map(|n| n.saturating_sub(skip)) }
    } else {
        Trim::default()
    };
    let trim = match range {
        Some(r) => ranged(trim, r, sample_rate, num_frames),
        None => trim,
    };
    let expected = trim.keep.or(num_frames).or(expected_frames).unwrap_or(0);
    let mut track = Track::new(sample_rate, channels, crate::library::source_bit_depth(&params), lossy, meta, expected);
    track.float = crate::library::source_is_float(&params);
    // Where the file says its speakers are (a WAVE channel mask, FLAC's layouts).
    if let Some(symphonia::core::audio::Channels::Positioned(p)) = &params.channels {
        let layout = crate::channels::from_mask(p.bits());
        if layout.len() == channels {
            track.layout = layout;
        }
    }
    Ok(Opened { format, decoder, track_id, track, trim, ts_delay, pre_roll })
}

/// One CUE track of an image file: its part of the file, on top of what the codec trims.
fn ranged(trim: Trim, range: Range, rate: u32, total: Option<usize>) -> Trim {
    let start = range.start_at(rate);
    let keep = range.len_at(rate).or_else(|| trim.keep.or(total.map(|t| t.saturating_sub(trim.skip))).map(|k| k.saturating_sub(start)));
    Trim { skip: trim.skip + start, keep }
}

/// The demuxer stated no delay for this track (else the decoder trims it already).
fn t_delay_unknown(format: &dyn FormatReader, track_id: u32) -> bool {
    format.tracks().iter().find(|t| t.id == track_id).is_none_or(|t| t.delay.is_none() && t.padding.is_none())
}

/// Ends `track` with an error if the decoding thread panics (a decoder bug on a malformed
/// file). Without it the track never completes: playback reaches the last decoded frame and
/// waits in "buffering" forever, and the queue never moves on.
pub(crate) struct FinishOnPanic<'a>(pub(crate) &'a Track);

impl Drop for FinishOnPanic<'_> {
    fn drop(&mut self) {
        if std::thread::panicking() {
            self.0.finish(Some("decode: the decoder crashed on this file".into()));
        }
    }
}

/// Move the demuxer to `secs` (in the trimmed timeline). Returns the frame decoding resumes
/// at and the trim that now applies (the frames before it to drop, and what is left to keep).
/// None when the format can't seek: then decoding starts from the beginning.
///
/// Decoding starts `pre_roll` frames earlier (see `open`), and those frames are dropped.
///
/// `ts_delay`: frames of `trim.skip` the container's timestamps already leave out.
#[allow(clippy::too_many_arguments)]
fn seek_decoder(format: &mut dyn FormatReader, decoder: &mut dyn AudioDecoder, track_id: u32, rate: u32, pre_roll: usize, trim: Trim, ts_delay: usize, secs: f64) -> Option<(usize, Trim)> {
    use symphonia::core::formats::{SeekMode, SeekTo};
    use symphonia::core::units::Time;
    let start = (secs * rate as f64) as usize;
    // Track timestamps count the encoder delay too (when we trim it ourselves), unless the
    // container took it off them: below, frames count from the first decoded one.
    let wanted = start + trim.skip;
    let from = wanted.saturating_sub(pre_roll);
    let time = Time::try_from_secs_f64(from.saturating_sub(ts_delay) as f64 / rate as f64)?;
    let tb = format.tracks().iter().find(|t| t.id == track_id).and_then(|t| t.time_base);
    let to_frames = |ts: i64| -> i64 {
        match tb {
            Some(tb) => (ts as i128 * tb.numer.get() as i128 * rate as i128 / tb.denom.get() as i128) as i64,
            None => ts,
        }
    };
    let seeked = match format.seek(SeekMode::Accurate, SeekTo::Time { time, track_id: Some(track_id) }) {
        Ok(s) => s,
        Err(e) => {
            log::warn!("can't seek this file, decoding from the start: {e}");
            return None;
        }
    };
    decoder.reset();
    let actual = (to_frames(seeked.actual_ts.get()) + ts_delay as i64).max(0) as usize;
    if actual > wanted {
        // Landed past the point (shouldn't): start where it landed.
        let start = actual.saturating_sub(trim.skip);
        return Some((start, Trim { skip: 0, keep: trim.keep.map(|k| k.saturating_sub(start)) }));
    }
    Some((start, Trim { skip: wanted - actual, keep: trim.keep.map(|k| k.saturating_sub(start)) }))
}

/// Decode packets into `track` until the end, an error, or `alive()` says stop. `cd`: the
/// PCM is a DTS-CD, and what goes into the track is what its DTS stream decodes to.
fn run(format: &mut dyn FormatReader, decoder: &mut dyn AudioDecoder, track_id: u32, track: &Track, trim: Trim, mut cd: Option<crate::dts::Cd>, alive: impl Fn() -> bool) {
    let mut scratch: Vec<f32> = Vec::new();
    let ch = track.channels;
    let (mut skip, mut left) = (trim.skip, trim.keep.unwrap_or(usize::MAX));
    // Into the track, past what the trim cuts. False once nothing more is wanted.
    let mut take = |data: &[f32]| -> bool {
        let s = skip.min(data.len() / ch);
        skip -= s;
        let data = &data[s * ch..];
        let k = (data.len() / ch).min(left);
        left -= k;
        if !data.is_empty() && !track.push(&data[..k * ch]) {
            return false;
        }
        left > 0 // (else the rest is the encoder's padding)
    };
    let mut finished = false;
    let error = loop {
        // Local files: wait while the window ahead is full (and free what's well behind).
        if !track.make_room(&alive) {
            break None;
        }
        // (A DTS-CD's long silences come a part at a time.)
        if let Some(cd) = cd.as_mut().filter(|cd| cd.pending()) {
            if !take(cd.drain()) {
                break None;
            }
            continue;
        }
        if finished {
            break None;
        }
        let packet = match format.next_packet() {
            Ok(Some(p)) => Some(p),
            // (A truncated tail shouldn't throw away everything decoded so far.)
            Ok(None) => None,
            Err(SymError::IoError(e)) if e.kind() == std::io::ErrorKind::UnexpectedEof => None,
            Err(e) => break Some(format!("demux: {e}")),
        };
        let Some(packet) = packet else {
            if let Some(cd) = cd.as_mut().filter(|_| !finished) {
                finished = true;
                if take(cd.finish()) {
                    continue;
                }
            }
            break None;
        };
        if packet.track_id != track_id {
            continue;
        }
        match decoder.decode(&packet) {
            Ok(buf) => {
                // (32-bit integers: their low byte, before they become f32.)
                // (32-bit floats: whether they hold 24-bit integers.)
                match &buf {
                    GenericAudioBufferRef::S32(b) => track.note_int32(b.iter_planes()),
                    GenericAudioBufferRef::F32(b) => track.note_f32(b.iter_planes()),
                    _ => {}
                }
                scratch.resize(buf.samples_interleaved(), f32::MID);
                buf.copy_to_slice_interleaved(&mut scratch);
                let data = match &mut cd {
                    Some(cd) => cd.feed_f32(&scratch),
                    None => &scratch[..],
                };
                if !take(data) {
                    break None;
                }
            }
            // A single corrupt frame: skip it, as every player does.
            Err(SymError::DecodeError(msg)) => log::warn!("decode error, skipping packet: {msg}"),
            Err(e) => break Some(format!("decode: {e}")),
        }
    };
    if let Some(e) = &error {
        log::warn!("{e}");
    }
    track.finish(error);
}

/// A file's PCM from the start as 16-bit samples (interleaved), to `each` in the pieces it
/// decodes in, until `each` has had enough (returns false) or the file ends.
pub(crate) fn pcm16(path: &Path, each: impl FnMut(&[i16]) -> bool) -> Result<()> {
    let file = File::open(path).with_context(|| format!("open {}", path.display()))?;
    pcm16_of(Box::new(file), &hint_for(path), each)
}

/// [`pcm16`] of what `source` holds.
pub(crate) fn pcm16_of(source: Box<dyn MediaSource>, hint: &Hint, mut each: impl FnMut(&[i16]) -> bool) -> Result<()> {
    let Opened { mut format, mut decoder, track_id, .. } = open(source, hint, None, None, None)?;
    let mut pcm: Vec<i16> = Vec::new();
    loop {
        let packet = match format.next_packet() {
            Ok(Some(p)) => p,
            Ok(None) => return Ok(()),
            Err(SymError::IoError(e)) if e.kind() == std::io::ErrorKind::UnexpectedEof => return Ok(()),
            Err(e) => bail!("demux: {e}"),
        };
        if packet.track_id != track_id {
            continue;
        }
        match decoder.decode(&packet) {
            Ok(buf) => {
                buf.copy_to_vec_interleaved(&mut pcm);
                if !each(&pcm) {
                    return Ok(());
                }
            }
            Err(SymError::DecodeError(_)) => {}
            Err(e) => bail!("decode: {e}"),
        }
    }
}

/// Open any byte source and start decoding it in the background. Returns as soon as the
/// headers are parsed; samples keep arriving in the returned track. The decoder stops by
/// itself once every `Arc` to the track is dropped (switching tracks cancels a download).
///
/// `expected_secs` sizes the buffer when the container doesn't state its length (streams).
pub fn open_source(source: Box<dyn MediaSource>, hint: Hint, expected_secs: Option<f64>) -> Result<Arc<Track>> {
    open_stream(source, hint, expected_secs, TrackMeta::default())
}

/// [`open_source`] for a stream whose tags come from elsewhere (a streaming service's
/// catalogue): fields set in `meta` win over what the stream itself carries.
pub fn open_stream(source: Box<dyn MediaSource>, hint: Hint, expected_secs: Option<f64>, meta: TrackMeta) -> Result<Arc<Track>> {
    open_stream_trimmed(source, hint, expected_secs, meta, Local::No)
}

/// [`open_stream`] for a source that can be read again from any point (a file on a share or a
/// media server): decoded from `start_secs` on and held in a window, as a local file is. A
/// seek outside the window opens the source again at the new place.
/// `cover`: where to get a picture if neither `meta` nor the file has one (asked only then:
/// a folder's cover.jpg on a share, a media server's album art).
///
/// `ext`: what the file is (its extension, or what its server says it is). `reopen` opens
/// the file afresh from its start, for what a local file is read for besides decoding: an
/// MP4 edit list (gapless AAC), DTS hidden in a CD rip's PCM.
pub fn open_seekable_at(source: Box<dyn MediaSource>, ext: Option<&str>, start_secs: f64, meta: TrackMeta, cover: Option<CoverFallback>, reopen: Option<Reopen>) -> Result<Arc<Track>> {
    open_seekable_range_at(source, ext, None, start_secs, meta, cover, reopen)
}

/// [`open_seekable_at`] for part of the file (a CUE track of an image on a share): `start_secs`
/// counts from the start of `range`, as [`open_range_at`]'s does.
pub fn open_seekable_range_at(
    source: Box<dyn MediaSource>,
    ext: Option<&str>,
    range: Option<Range>,
    start_secs: f64,
    meta: TrackMeta,
    cover: Option<CoverFallback>,
    reopen: Option<Reopen>,
) -> Result<Arc<Track>> {
    if ext.is_some_and(crate::lossless::streams) {
        return crate::lossless::open_source_at(source, range, start_secs, meta, cover);
    }
    let mut hint = Hint::new();
    if let Some(e) = ext {
        hint.with_extension(e);
    }
    let mp4 = ext.is_some_and(|e| ["m4a", "mp4", "m4b"].contains(&e.to_ascii_lowercase().as_str()));
    let edit = reopen.as_ref().filter(|_| mp4).and_then(|r| r()).and_then(|s| {
        let len = s.byte_len()?;
        mp4_edit_in(s, len)
    });
    open_stream_trimmed(source, hint, None, meta, Local::File { path: None, edit, start_secs, range, cover: cover.map(CoverSlot::new), reopen })
}

/// Opens a file elsewhere afresh, from its start (None: it can't be now).
pub type Reopen = Arc<dyn Fn() -> Option<Box<dyn MediaSource>> + Send + Sync>;

/// Fetches a cover picture (MIME type, bytes) for a track that has none.
pub type CoverFallback = Box<dyn FnOnce() -> Option<(String, Vec<u8>)> + Send>;

/// A [`CoverFallback`] carried in [`Local`] (which is Clone): taken out once.
#[derive(Clone)]
struct CoverSlot(Arc<std::sync::Mutex<Option<CoverFallback>>>);

impl CoverSlot {
    fn new(f: CoverFallback) -> Self {
        Self(Arc::new(std::sync::Mutex::new(Some(f))))
    }
    fn fetch(&self) -> Option<(String, Vec<u8>)> {
        let f = self.0.lock().unwrap().take()?;
        f()
    }
}

/// How a source is read: a stream once and whole; a file in a window, from any point.
#[derive(Clone)]
enum Local {
    No,
    /// `path`: a local file, for a cover.jpg-style picture next to it when it has none inside
    /// (None: a file elsewhere, read through its source alone).
    /// `reopen`: for a file elsewhere, how to read it again (see [`open_seekable_at`]).
    File { path: Option<std::path::PathBuf>, edit: Option<Mp4Edit>, start_secs: f64, range: Option<Range>, cover: Option<CoverSlot>, reopen: Option<Reopen> },
}

fn open_stream_trimmed(source: Box<dyn MediaSource>, hint: Hint, expected_secs: Option<f64>, meta: TrackMeta, local: Local) -> Result<Arc<Track>> {
    let (edit, range, path, cover_slot, reopen) = match &local {
        Local::File { edit, range, path, cover, reopen, .. } => (*edit, *range, path.clone(), cover.clone(), reopen.clone()),
        Local::No => (None, None, None, None, None),
    };
    let Opened { mut format, mut decoder, track_id, mut track, mut trim, ts_delay, mut pre_roll } = open(source, &hint, None, edit, range)?;
    let cd = match (&path, &reopen) {
        (Some(p), _) => dts_cd(p, &mut track),
        (None, Some(r)) => crate::dts::sniff_track_with(&track, |each| pcm16_of(r().ok_or_else(|| anyhow!("can't open it again"))?, &hint, each))
            .map(|found| crate::dts::Cd::new(found, &mut track)),
        (None, None) => None,
    };
    if let Some(cd) = &cd {
        pre_roll = pre_roll.max(cd.pre_roll());
    }
    if let Local::File { start_secs, .. } = local {
        // Seek to the start: one asked for, or a CUE track's place in its image.
        if (start_secs > 0.0 || trim.skip >= track.sample_rate as usize)
            && let Some((start, rest)) = seek_decoder(&mut *format, &mut *decoder, track_id, track.sample_rate, pre_roll, trim, ts_delay, start_secs)
        {
            trim = rest;
            track = track.starting_at(start);
        }
        track = track.windowed(WINDOW_BYTES);
    }
    let mut own = std::mem::take(&mut track.meta);
    if let Some(p) = &path {
        crate::tags::fill_from_file(p, &mut own);
    }
    track.meta = TrackMeta {
        title: meta.title.or(own.title),
        artist: meta.artist.or(own.artist),
        album: meta.album.or(own.album),
        album_artist: meta.album_artist.or(own.album_artist),
        genre: meta.genre.or(own.genre),
        year: meta.year.or(own.year),
        track_number: meta.track_number.or(own.track_number),
        disc_number: meta.disc_number.or(own.disc_number),
        cover: meta.cover.or(own.cover).or_else(|| path.as_deref().and_then(folder_cover)).or_else(|| cover_slot.and_then(|c| c.fetch())),
        gain: match (meta.gain.is_empty(), range.is_some()) {
            (false, _) => meta.gain,
            (true, true) => own.gain.of_image(),
            (true, false) => own.gain,
        },
    };
    if track.expected.load(Ordering::Relaxed) == 0 {
        if let Some(s) = expected_secs {
            track.expected.store((s * track.sample_rate as f64) as usize, Ordering::Relaxed);
        }
    }
    let track = Arc::new(track);
    let mine = track.clone();
    std::thread::Builder::new().name("hifi-decode".into()).spawn(move || {
        // Once ours is the only reference left, nobody will play this track: stop decoding
        // (and stop downloading, for a stream).
        let alive = || Arc::strong_count(&mine) > 1;
        let _guard = FinishOnPanic(&mine);
        run(&mut *format, &mut *decoder, track_id, &mine, trim, cd, alive);
    })?;
    Ok(track)
}

/// DTS hidden in the PCM of the file `track` was opened on (DTS-CD): the track becomes what
/// the DTS stream decodes to, and what [`run`] feeds it goes through the returned converter.
fn dts_cd(path: &Path, track: &mut Track) -> Option<crate::dts::Cd> {
    crate::dts::sniff_track(path, track).map(|found| crate::dts::Cd::new(found, track))
}

/// The picture rippers leave next to the tracks (cover.jpg and the like), as cover art: for
/// files without art inside, so network players and lock screens have something to show.
pub(crate) fn folder_cover(track_path: &Path) -> Option<(String, Vec<u8>)> {
    let f = crate::library::folder_image(track_path)?;
    let bytes = std::fs::read(&f).ok().filter(|b| b.len() <= 16 << 20)?;
    let png = f.extension().is_some_and(|e| e.eq_ignore_ascii_case("png"));
    Some((if png { "image/png" } else { "image/jpeg" }.to_string(), bytes))
}

/// Open a file and decode it progressively (see [`open_source`]).
pub fn open_track(path: &Path) -> Result<Arc<Track>> {
    open_track_at(path, 0.0)
}

/// [`open_track`], decoding from `start_secs` on (a seek far from what is held).
pub fn open_track_at(path: &Path, start_secs: f64) -> Result<Arc<Track>> {
    open_range_at(path, None, start_secs, TrackMeta::default())
}

/// [`open_track_at`] for part of a file (a CUE track of an image): `start_secs` counts from
/// the start of that part, and decoding stops at its end. Tags set in `meta` (the sheet's)
/// win over the file's own.
pub fn open_range_at(path: &Path, range: Option<Range>, start_secs: f64, meta: TrackMeta) -> Result<Arc<Track>> {
    let file = File::open(path).with_context(|| format!("open {}", path.display()))?;
    open_stream_trimmed(Box::new(file), hint_for(path), None, meta, Local::File { path: Some(path.to_path_buf()), edit: file_edit(path), start_secs, range, cover: None, reopen: None })
}

/// The edit list of a local MP4/M4A file (looked for only in those).
fn file_edit(path: &Path) -> Option<Mp4Edit> {
    let ext = path.extension()?.to_str()?.to_ascii_lowercase();
    if !["m4a", "mp4", "m4b"].contains(&ext.as_str()) {
        return None;
    }
    mp4_edit(path)
}

fn hint_for(path: &Path) -> Hint {
    let mut hint = Hint::new();
    if let Some(ext) = path.extension().and_then(|e| e.to_str()) {
        hint.with_extension(ext);
    }
    hint
}

/// Decode a whole file before returning (CLI tools, tests).
pub fn load_track(path: &Path) -> Result<Track> {
    let track = if crate::dts::is_dts_path(path) {
        crate::dts::load(path)?
    } else {
        let file = File::open(path).with_context(|| format!("open {}", path.display()))?;
        let Opened { mut format, mut decoder, track_id, mut track, trim, .. } = open(Box::new(file), &hint_for(path), None, file_edit(path), None)?;
        let cd = dts_cd(path, &mut track);
        run(&mut *format, &mut *decoder, track_id, &track, trim, cd, || true);
        track
    };
    match track.error() {
        Some(e) if track.ready_frames() == 0 => Err(anyhow!(e)),
        _ => Ok(track),
    }
}

/// A local file decoded in a window of `bytes` (tests elsewhere in the crate).
#[cfg(test)]
pub(crate) fn open_windowed(path: &Path, bytes: usize) -> Arc<Track> {
    let file = File::open(path).unwrap();
    let Opened { mut format, mut decoder, track_id, track, trim, .. } = open(Box::new(file), &hint_for(path), None, None, None).unwrap();
    let t = Arc::new(track.windowed(bytes));
    let mine = t.clone();
    std::thread::spawn(move || run(&mut *format, &mut *decoder, track_id, &mine, trim, None, || Arc::strong_count(&mine) > 1));
    t
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;

    /// A 16-bit stereo WAV whose every frame is distinct: left = frame % 30000, right = −left.
    pub(crate) fn ramp_wav(path: &Path, rate: u32, frames: usize) {
        let data: Vec<u8> = (0..frames).flat_map(|i| {
            let v = (i % 30_000) as i16;
            [v.to_le_bytes(), (-v).to_le_bytes()].concat()
        }).collect();
        let mut w = Vec::new();
        w.extend_from_slice(b"RIFF");
        w.extend_from_slice(&(36 + data.len() as u32).to_le_bytes());
        w.extend_from_slice(b"WAVEfmt ");
        w.extend_from_slice(&16u32.to_le_bytes());
        w.extend_from_slice(&1u16.to_le_bytes());
        w.extend_from_slice(&2u16.to_le_bytes());
        w.extend_from_slice(&rate.to_le_bytes());
        w.extend_from_slice(&(rate * 4).to_le_bytes());
        w.extend_from_slice(&4u16.to_le_bytes());
        w.extend_from_slice(&16u16.to_le_bytes());
        w.extend_from_slice(b"data");
        w.extend_from_slice(&(data.len() as u32).to_le_bytes());
        w.extend_from_slice(&data);
        std::fs::write(path, w).unwrap();
    }

    fn value(frame: usize) -> f32 {
        (frame % 30_000) as f32 / 32_768.0
    }

    /// A stereo 44.1 kHz WAV of `samples` (little-endian, `bits` each): `tag` 1 for integers,
    /// 3 for float.
    pub(crate) fn wav_of(name: &str, tag: u16, bits: u16, samples: &[u8]) -> std::path::PathBuf {
        let path = std::env::temp_dir().join(format!("hifi-{name}-{}.wav", std::process::id()));
        let block = 2 * bits / 8;
        let mut w = Vec::new();
        w.extend_from_slice(b"RIFF");
        w.extend_from_slice(&(36 + samples.len() as u32).to_le_bytes());
        w.extend_from_slice(b"WAVEfmt ");
        w.extend_from_slice(&16u32.to_le_bytes());
        w.extend_from_slice(&tag.to_le_bytes());
        w.extend_from_slice(&2u16.to_le_bytes());
        w.extend_from_slice(&44_100u32.to_le_bytes());
        w.extend_from_slice(&(44_100 * block as u32).to_le_bytes());
        w.extend_from_slice(&block.to_le_bytes());
        w.extend_from_slice(&bits.to_le_bytes());
        w.extend_from_slice(b"data");
        w.extend_from_slice(&(samples.len() as u32).to_le_bytes());
        w.extend_from_slice(samples);
        std::fs::write(&path, w).unwrap();
        path
    }

    /// `n` samples of a busy signal (none of them zero), as 24-bit integers.
    fn busy(n: usize) -> impl Iterator<Item = i32> {
        (0..n as i32).map(|i| ((i * 7919) % 8_000_000 + 1) * if i % 2 == 0 { 1 } else { -1 })
    }

    fn decoded(name: &str, tag: u16, bits: u16, samples: &[u8]) -> Track {
        let path = wav_of(name, tag, bits, samples);
        let t = load_track(&path).unwrap();
        let _ = std::fs::remove_file(&path);
        t
    }

    /// A DTS-CD decoded whole (the CLI's `info`) is what it plays as: its DTS stream's 5.1.
    #[test]
    fn a_dts_cd_loads_whole_as_5_1() {
        use crate::dts_core::tests::{CD, cd_pcm, decoded};
        let (lead, frames) = (141, 100);
        let pcm: Vec<u8> = cd_pcm(lead, frames).iter().flat_map(|s| s.to_le_bytes()).collect();
        let path = wav_of("dts-cd-whole", 1, 16, &pcm);
        let t = load_track(&path).unwrap();
        let _ = std::fs::remove_file(&path);
        assert_eq!((t.channels, t.bits_per_sample, t.lossy), (6, None, true));
        let mut want = vec![0.0; lead * 6];
        want.extend(decoded(CD, frames));
        let mut got = Vec::new();
        crate::quality::read_all(&t, |s| got.extend_from_slice(s)).unwrap();
        assert_eq!(got, want);
    }

    #[test]
    fn a_dts_cd_on_the_network_is_found_by_reading_it_again() {
        use crate::dts_core::tests::{CD, cd_pcm, decoded};
        let (lead, frames) = (141, 100);
        let pcm: Vec<u8> = cd_pcm(lead, frames).iter().flat_map(|s| s.to_le_bytes()).collect();
        let path = wav_of("dts-cd-remote", 1, 16, &pcm);
        let bytes = Arc::new(std::fs::read(&path).unwrap());
        let _ = std::fs::remove_file(&path);
        let b = bytes.clone();
        let reopen: Reopen = Arc::new(move || Some(Box::new(std::io::Cursor::new(b.to_vec())) as Box<dyn MediaSource>));
        let t = open_seekable_at(Box::new(std::io::Cursor::new(bytes.to_vec())), Some("wav"), 0.0, TrackMeta::default(), None, Some(reopen)).unwrap();
        assert!(t.wait_for(usize::MAX, Duration::from_secs(10)));
        assert_eq!((t.channels, t.lossy), (6, true));
        let want = decoded(CD, frames);
        for (i, w) in want.iter().enumerate().step_by(97) {
            let f = lead + i / 6;
            assert_eq!(t.sample(f, i % 6), *w, "frame {f} channel {}", i % 6);
        }
        // Without a way to read it again, it stays the PCM it looks like.
        let t = open_seekable_at(Box::new(std::io::Cursor::new(bytes.to_vec())), Some("wav"), 0.0, TrackMeta::default(), None, None).unwrap();
        assert_eq!(t.channels, 2);
    }

    #[test]
    fn float_files_carry_the_bits_f32_holds() {
        let f32s: Vec<u8> = busy(20_000).flat_map(|v| (v as f32 / 8_388_608.0).to_le_bytes()).collect();
        let t = decoded("f32", 3, 32, &f32s);
        // (A plain float WAV states no width: its samples' own.)
        assert_eq!((t.bits_per_sample, t.float, t.significant_bits()), (Some(32), true, Some(24)));
        // Finer than 24 bits: the f32 samples keep it, a 24-bit output wouldn't, a 32-bit one
        // would.
        let fine: Vec<u8> = busy(20_000).flat_map(|v| (v as f32 / 8_388_608.0 + 2f32.powi(-25)).to_le_bytes()).collect();
        assert_eq!(decoded("f32fine", 3, 32, &fine).significant_bits(), Some(32));
        // Finer than 32 bits: no integer output keeps it.
        let finer: Vec<u8> = busy(20_000).flat_map(|v| (v as f32 / 8_388_608.0 + 2f32.powi(-35)).to_le_bytes()).collect();
        assert_eq!(decoded("f32finer", 3, 32, &finer).significant_bits(), Some(BEYOND_32_BITS));
        let f64s: Vec<u8> = busy(20_000).flat_map(|v| (v as f64 / 8_388_608.0).to_le_bytes()).collect();
        let t = decoded("f64", 3, 64, &f64s);
        assert_eq!((t.bits_per_sample, t.float, t.significant_bits()), (Some(64), true, Some(64)));
    }

    #[test]
    fn a_32_bit_file_padded_from_24_bits_counts_as_24() {
        let padded: Vec<u8> = busy(20_000).flat_map(|v| (v << 8).to_le_bytes()).collect();
        let t = decoded("pad32", 1, 32, &padded);
        assert_eq!((t.bits_per_sample, t.float, t.significant_bits()), (Some(32), false, Some(24)));
        // Low bits in use: 32, however few of them.
        let mut full = padded.clone();
        full[4 * 15_000] = 1;
        assert_eq!(decoded("full32", 1, 32, &full).significant_bits(), Some(32));
        let random: Vec<u8> = busy(20_000).flat_map(|v| ((v << 8) | (v & 0xff)).to_le_bytes()).collect();
        assert_eq!(decoded("rand32", 1, 32, &random).significant_bits(), Some(32));
        // Silence decides nothing: still 32.
        assert_eq!(decoded("quiet32", 1, 32, &[0; 4 * 20_000]).significant_bits(), Some(32));
    }

    #[test]
    fn narrower_files_keep_their_width() {
        let s16: Vec<u8> = busy(20_000).flat_map(|v| ((v >> 8) as i16).to_le_bytes()).collect();
        let t = decoded("s16", 1, 16, &s16);
        assert_eq!((t.bits_per_sample, t.significant_bits()), (Some(16), Some(16)));
        let s24: Vec<u8> = busy(20_000).flat_map(|v| v.to_le_bytes()[..3].to_vec()).collect();
        let t = decoded("s24", 1, 24, &s24);
        assert_eq!((t.bits_per_sample, t.significant_bits()), (Some(24), Some(24)));
    }

    /// Decoding runs ahead: a padded file that starts with silence says 32 until enough music
    /// has been through, then 24; one low bit later and it is 32 for good.
    #[test]
    fn padding_is_decided_once_enough_music_is_decoded() {
        let t = Track::new(44_100, 2, Some(32), false, TrackMeta::default(), 0);
        assert_eq!(t.significant_bits(), Some(32), "nothing decoded");
        t.note_int32([&[0; 50_000][..]]);
        assert_eq!(t.significant_bits(), Some(32), "only silence");
        let music: Vec<i32> = busy(PADDED_AFTER).map(|v| v << 8).collect();
        t.note_int32([&music[..PADDED_AFTER - 1]]);
        assert_eq!(t.significant_bits(), Some(32), "not enough yet");
        t.note_int32([&music[PADDED_AFTER - 1..], &[0; 10][..]]);
        assert_eq!(t.significant_bits(), Some(24));
        t.note_int32([&[0x100, 0x2201][..]]);
        assert_eq!(t.significant_bits(), Some(32));
        t.note_int32([&music[..]]);
        assert_eq!(t.significant_bits(), Some(32));
        // Not a 32-bit integer source: its low bytes aren't watched.
        let mut f = Track::new(44_100, 2, Some(32), false, TrackMeta::default(), 0);
        f.float = true;
        f.note_int32([&vec![1; PADDED_AFTER][..]]);
        assert_eq!(f.significant_bits(), Some(BEYOND_32_BITS));
    }

    /// A 32-bit float source goes by the 24-bit and 32-bit grids, decided as a 32-bit integer
    /// one is.
    #[test]
    fn a_float_file_goes_by_the_24_and_32_bit_grids() {
        let float = || {
            let mut t = Track::new(44_100, 2, Some(32), false, TrackMeta::default(), 0);
            t.float = true;
            t
        };
        let music: Vec<f32> = busy(PADDED_AFTER).map(|v| v as f32 / 8_388_608.0).collect();
        // Silence first, then music on the grid.
        let t = float();
        assert_eq!(t.significant_bits(), Some(BEYOND_32_BITS), "nothing decoded");
        t.note_f32([&[0.0; 50_000][..]]);
        assert_eq!(t.significant_bits(), Some(BEYOND_32_BITS), "only silence");
        t.note_f32([&music[..PADDED_AFTER - 1]]);
        assert_eq!(t.significant_bits(), Some(BEYOND_32_BITS), "not enough yet");
        t.note_f32([&music[PADDED_AFTER - 1..], &[-1.0, 0.0][..]]);
        assert_eq!(t.significant_bits(), Some(24));
        // One sample finer than 24 bits, on the 32-bit grid: 32 from then on.
        t.note_f32([&[2f32.powi(-25), -2f32.powi(-31)][..]]);
        assert_eq!(t.significant_bits(), Some(32));
        t.note_f32([&music[..]]);
        assert_eq!(t.significant_bits(), Some(32));
        // One off the 32-bit grid too: beyond 32 for good.
        t.note_f32([&[2f32.powi(-32)][..]]);
        assert_eq!(t.significant_bits(), Some(BEYOND_32_BITS));
        t.note_f32([&music[..]]);
        assert_eq!(t.significant_bits(), Some(BEYOND_32_BITS));
        // On the 32-bit grid from the start: 32 once enough was seen, not before.
        let fine: Vec<f32> = busy(PADDED_AFTER).map(|v| v as f32 / 8_388_608.0 + 2f32.powi(-25)).collect();
        let t = float();
        t.note_f32([&fine[..PADDED_AFTER - 1]]);
        assert_eq!(t.significant_bits(), Some(BEYOND_32_BITS), "not enough yet");
        t.note_f32([&fine[PADDED_AFTER - 1..]]);
        assert_eq!(t.significant_bits(), Some(32));
        // Off the 32-bit grid: decided at once, however few samples.
        let t = float();
        t.note_f32([&[2f32.powi(-33)][..]]);
        t.note_f32([&music[..]]);
        assert_eq!(t.significant_bits(), Some(BEYOND_32_BITS));
        // Full scale and beyond, or not a number: off both grids.
        for odd in [1.0, -1.5, f32::NAN, f32::INFINITY] {
            let t = float();
            t.note_f32([&music[..], &[odd][..]]);
            assert_eq!(t.significant_bits(), Some(BEYOND_32_BITS), "{odd}");
        }
        // Not a 32-bit float source: nothing is watched.
        let i = Track::new(44_100, 2, Some(32), false, TrackMeta::default(), 0);
        i.note_f32([&[0.1; PADDED_AFTER][..]]);
        assert_eq!(i.significant_bits(), Some(32));
        i.note_int32([&vec![0x100; PADDED_AFTER][..]]);
        assert_eq!(i.significant_bits(), Some(24));
    }

    #[test]
    fn a_file_opened_in_the_middle_starts_exactly_there() {
        let path = std::env::temp_dir().join(format!("hifi-mid-{}.wav", std::process::id()));
        ramp_wav(&path, 44_100, 44_100 * 3);
        let t = open_track_at(&path, 1.5).unwrap();
        assert!(t.wait_for(usize::MAX, Duration::from_secs(10)));
        let at = 66_150;
        assert_eq!(t.held_from(), at);
        assert_eq!(t.frames(), 44_100 * 3);
        for f in [at, at + 1, at + 12_345, t.frames() - 1] {
            assert_eq!(t.sample(f, 0), value(f), "frame {f}");
            assert_eq!(t.sample(f, 1), -value(f));
        }
        // Before the start nothing is held: a seek there needs the file opened anew.
        assert!(!t.can_seek_to(at - 10_000));
        assert!(t.can_seek_to(at + 1_000));
        let _ = std::fs::remove_file(&path);
    }

    #[test]
    fn a_seekable_source_opens_in_the_middle_and_takes_a_fallback_cover() {
        let path = std::env::temp_dir().join(format!("hifi-seekable-{}.wav", std::process::id()));
        ramp_wav(&path, 44_100, 44_100 * 3);
        let bytes = std::fs::read(&path).unwrap();
        let _ = std::fs::remove_file(&path);
        let asked = Arc::new(std::sync::atomic::AtomicBool::new(false));
        let a = asked.clone();
        let cover: CoverFallback = Box::new(move || {
            a.store(true, Ordering::Relaxed);
            Some(("image/png".into(), vec![1, 2, 3]))
        });
        let meta = TrackMeta { title: Some("From the server".into()), ..Default::default() };
        let t = open_seekable_at(Box::new(std::io::Cursor::new(bytes)), Some("wav"), 1.5, meta, Some(cover), None).unwrap();
        assert!(t.wait_for(usize::MAX, Duration::from_secs(10)));
        let at = 66_150;
        assert_eq!(t.held_from(), at);
        assert_eq!(t.frames(), 44_100 * 3);
        for f in [at, at + 12_345, t.frames() - 1] {
            assert_eq!(t.sample(f, 0), value(f), "frame {f}");
        }
        assert!(!t.loads_whole());
        assert_eq!(t.meta.title.as_deref(), Some("From the server"));
        assert_eq!(t.meta.cover.as_ref().map(|c| c.1.clone()), Some(vec![1, 2, 3]));
        assert!(asked.load(Ordering::Relaxed));
    }

    #[test]
    fn a_cue_track_is_exactly_its_part_of_the_image() {
        let path = std::env::temp_dir().join(format!("hifi-cue-{}.wav", std::process::id()));
        let rate = 44_100;
        ramp_wav(&path, rate, rate as usize * 5);
        // Seconds 2 to 3.
        let r = Range { start: 150, end: Some(225) };
        let t = open_range_at(&path, Some(r), 0.0, TrackMeta::default()).unwrap();
        assert!(t.wait_for(usize::MAX, Duration::from_secs(10)));
        assert_eq!(t.frames(), 44_100);
        assert!(t.is_complete());
        for f in [0, 1, 20_000, 44_099] {
            assert_eq!(t.sample(f, 0), value(2 * 44_100 + f), "frame {f}");
        }
        // Started half a second in (a resume, or a seek far ahead).
        let t = open_range_at(&path, Some(r), 0.5, TrackMeta::default()).unwrap();
        assert!(t.wait_for(usize::MAX, Duration::from_secs(10)));
        assert_eq!((t.held_from(), t.frames()), (22_050, 44_100));
        assert_eq!(t.sample(22_050, 0), value(2 * 44_100 + 22_050));
        // The last track: from its start to the end of the file.
        let t = open_range_at(&path, Some(Range { start: 300, end: None }), 0.0, TrackMeta::default()).unwrap();
        assert!(t.wait_for(usize::MAX, Duration::from_secs(10)));
        assert_eq!(t.frames(), 44_100);
        assert_eq!(t.sample(0, 0), value(4 * 44_100));
        let _ = std::fs::remove_file(&path);
    }

    #[test]
    fn a_cue_track_of_an_image_elsewhere_is_its_part_of_it() {
        // An image on a share: read through its source, not as a file of this device.
        let path = std::env::temp_dir().join(format!("hifi-cue-src-{}.wav", std::process::id()));
        ramp_wav(&path, 44_100, 44_100 * 5);
        let bytes = std::fs::read(&path).unwrap();
        let _ = std::fs::remove_file(&path);
        let open = |range, at| {
            let t = open_seekable_range_at(Box::new(std::io::Cursor::new(bytes.clone())), Some("wav"), Some(range), at, TrackMeta::default(), None, None).unwrap();
            assert!(t.wait_for(usize::MAX, Duration::from_secs(10)));
            t
        };
        let t = open(Range { start: 150, end: Some(225) }, 0.0);
        assert_eq!(t.frames(), 44_100);
        assert_eq!((t.sample(0, 0), t.sample(44_099, 0)), (value(2 * 44_100), value(3 * 44_100 - 1)));
        // A restart half a second in counts from the track's start.
        let t = open(Range { start: 150, end: Some(225) }, 0.5);
        assert_eq!((t.held_from(), t.sample(22_050, 0)), (22_050, value(2 * 44_100 + 22_050)));
        // The last track runs to the end of the file.
        let t = open(Range { start: 300, end: None }, 0.0);
        assert_eq!((t.frames(), t.sample(0, 0)), (44_100, value(4 * 44_100)));
    }

    /// The decoder stays a window ahead of the reader and frees what is well behind it, so a
    /// long file never sits whole in memory — and every frame the reader reads is right.
    #[test]
    fn only_a_track_that_fits_from_its_top_loads_whole() {
        let path = std::env::temp_dir().join(format!("hifi-whole-{}.wav", std::process::id()));
        ramp_wav(&path, 48_000, 48_000 * 20);
        // As the app opens it: 20 s of 48 kHz stereo is far inside the window.
        assert!(open_track(&path).unwrap().loads_whole());
        // Opened in the middle: what came before is never decoded.
        assert!(!open_track_at(&path, 5.0).unwrap().loads_whole());
        // A window of about 5 s: the decoder stops ahead of the reader long before the end.
        assert!(!open_windowed(&path, 2 << 20).loads_whole());
        let _ = std::fs::remove_file(&path);
    }

    #[test]
    fn a_long_file_is_held_in_a_window() {
        let path = std::env::temp_dir().join(format!("hifi-window-{}.wav", std::process::id()));
        let rate = 48_000;
        ramp_wav(&path, rate, rate as usize * 120); // 2 minutes = 46 MB as f32
        let file = File::open(&path).unwrap();
        // A small window for the test: 8 MB (≈ 22 s of 48 kHz stereo).
        let Opened { mut format, mut decoder, track_id, track, trim, .. } = open(Box::new(file), &hint_for(&path), None, None, None).unwrap();
        let t = Arc::new(track.windowed(8 << 20));
        let mine = t.clone();
        let decoding = std::thread::spawn(move || run(&mut *format, &mut *decoder, track_id, &mine, trim, None, || true));
        let mut most = 0;
        let mut frame = 0;
        let step = 4_800; // 0.1 s
        while frame + step < rate as usize * 120 {
            let at = t.claim(frame);
            assert_eq!(at, frame);
            while t.ready_frames() < frame + step {
                std::thread::sleep(Duration::from_millis(1));
            }
            for f in [frame, frame + step - 1] {
                assert_eq!(t.sample(f, 0), value(f), "frame {f}");
            }
            most = most.max(t.held_bytes());
            frame += step * 5; // play faster than real time
        }
        decoding.join().unwrap();
        assert!(most <= (8 << 20) + 3 * CHUNK_FRAMES * 8, "held {} MB", most >> 20);
        assert!(t.held_from() > 0, "old audio freed");
        // Far behind: gone, so a seek there reopens the file; near the reader: fine.
        assert!(!t.can_seek_to(0));
        assert!(t.can_seek_to(frame - 1_000));
        let _ = std::fs::remove_file(&path);
    }

    #[test]
    fn itunes_gapless_tag_gives_delay_and_length() {
        let t = Trim::from_itunsmpb(" 00000000 00000840 0000026C 0000000000035D54 00000000 00000000").unwrap();
        assert_eq!(t, Trim { skip: 2112, keep: Some(220_500) });
        assert_eq!(Trim::from_itunsmpb("garbage"), None);
        // A length of 0 (unknown): only the start is cut.
        assert_eq!(Trim::from_itunsmpb(" 0 840 0 0").unwrap().keep, None);
    }

    /// An MP4 file as ffmpeg writes it, reduced to the atoms the edit list lives in.
    #[test]
    fn mp4_edit_list_is_found_after_the_audio_data() {
        fn atom(kind: &[u8], body: &[u8]) -> Vec<u8> {
            let mut v = ((body.len() + 8) as u32).to_be_bytes().to_vec();
            v.extend_from_slice(kind);
            v.extend_from_slice(body);
            v
        }
        let mut mvhd = vec![0u8; 100];
        mvhd[12..16].copy_from_slice(&1000u32.to_be_bytes()); // movie: ms
        let mut mdhd = vec![0u8; 24];
        mdhd[12..16].copy_from_slice(&44_100u32.to_be_bytes());
        let mut hdlr = vec![0u8; 24];
        hdlr[8..12].copy_from_slice(b"soun");
        let mut elst = vec![0u8, 0, 0, 0];
        elst.extend_from_slice(&1u32.to_be_bytes());
        elst.extend_from_slice(&5000u32.to_be_bytes()); // 5 s
        elst.extend_from_slice(&1024i32.to_be_bytes()); // music starts at sample 1024
        elst.extend_from_slice(&[0, 1, 0, 0]);
        let mdia = atom(b"mdia", &[atom(b"mdhd", &mdhd), atom(b"hdlr", &hdlr)].concat());
        let trak = atom(b"trak", &[atom(b"tkhd", &[0; 84]), atom(b"edts", &atom(b"elst", &elst)), mdia].concat());
        let moov = atom(b"moov", &[atom(b"mvhd", &mvhd), trak].concat());
        let file = [atom(b"ftyp", b"M4A \0\0\0\0"), atom(b"mdat", &[0; 5000]), moov].concat();
        let path = std::env::temp_dir().join(format!("hifi-elst-{}.m4a", std::process::id()));
        std::fs::write(&path, file).unwrap();
        let edit = file_edit(&path).unwrap();
        let _ = std::fs::remove_file(&path);
        assert_eq!(edit.at(44_100), Some(Trim { skip: 1024, keep: Some(220_500) }));
    }

    /// Damaged or forged headers end the search instead of panicking or looping.
    #[test]
    fn hostile_mp4_headers_are_refused() {
        let path = std::env::temp_dir().join(format!("hifi-bad-{}.m4a", std::process::id()));
        let huge = [&1u32.to_be_bytes()[..], b"free", &u64::MAX.to_be_bytes()].concat();
        let tiny = [&3u32.to_be_bytes()[..], b"free"].concat();
        let empty_mvhd = [&16u32.to_be_bytes()[..], b"moov", &8u32.to_be_bytes(), b"mvhd"].concat();
        for bytes in [huge, tiny, empty_mvhd, vec![0; 3]] {
            std::fs::write(&path, &bytes).unwrap();
            assert!(file_edit(&path).is_none());
        }
        let _ = std::fs::remove_file(&path);
    }

    #[test]
    fn samples_survive_chunk_boundaries() {
        let n = CHUNK_FRAMES * 2 + 123;
        let data: Vec<f32> = (0..n * 2).map(|i| i as f32).collect();
        let t = Track::new(48_000, 2, Some(24), false, TrackMeta::default(), 0);
        // Odd-sized pushes, like decoder packets.
        for part in data.chunks(2 * 1151) {
            t.push(part);
        }
        t.finish(None);
        assert_eq!(t.frames(), n);
        assert_eq!(t.sample(CHUNK_FRAMES - 1, 1), ((CHUNK_FRAMES - 1) * 2 + 1) as f32);
        assert_eq!(t.sample(CHUNK_FRAMES, 0), (CHUNK_FRAMES * 2) as f32);
        // A slice never crosses a chunk.
        assert_eq!(t.slice(CHUNK_FRAMES - 10, 100).len(), 10 * 2);
        assert_eq!(t.to_vec(), data);
    }

    #[test]
    fn a_crashing_decoder_still_ends_the_track() {
        let t = Arc::new(Track::new(48_000, 2, Some(24), false, TrackMeta::default(), 0));
        let mine = t.clone();
        let joined = std::thread::spawn(move || {
            let _guard = FinishOnPanic(&mine);
            mine.push(&[0.0; 64]);
            panic!("decoder bug");
        })
        .join();
        assert!(joined.is_err());
        assert!(t.is_complete());
        assert_eq!(t.frames(), 32);
        assert!(t.error().is_some_and(|e| e.contains("crashed")));
    }

    /// The live meter: a track measured as it is decoded.
    mod live {
        use super::*;
        use crate::dsp::loudness::{CEILING, Known, LevelMode, LevelSettings, analyze};
        use crate::net::encode::{Codec, Encoder, Format};

        /// A 16-bit stereo FLAC of something like music: two tones whose level moves, and in
        /// the last fifth a stretch that peaks near full scale.
        fn music_flac(name: &str, rate: u32, secs: f64) -> std::path::PathBuf {
            let n = (rate as f64 * secs) as usize;
            let samples: Vec<i32> = (0..n)
                .flat_map(|i| {
                    let t = i as f64 / rate as f64;
                    let env = if i > n / 5 * 4 { 0.66 } else { 0.12 + 0.08 * (2.0 * std::f64::consts::PI * 0.3 * t).sin() };
                    let tone = |f: f64, ph: f64| (2.0 * std::f64::consts::PI * f * t + ph).sin();
                    let l = env * (tone(220.0, 0.0) + 0.5 * tone(1375.0, 0.3));
                    let r = env * (0.8 * tone(220.0, 0.1) + 0.5 * tone(2750.0, 0.0));
                    [(l * 32_767.0).round() as i32, (r * 32_767.0).round() as i32]
                })
                .collect();
            let mut enc = Encoder::new(Format { codec: Codec::Flac, rate, channels: 2, bits: 16 });
            let mut bytes = enc.header();
            for block in samples.chunks(4096 * 2) {
                enc.encode(block, &mut bytes);
            }
            let path = std::env::temp_dir().join(format!("hifi-live-{name}-{}.flac", std::process::id()));
            std::fs::write(&path, bytes).unwrap();
            path
        }

        fn sine(rate: u32, frames: usize, amp: f64) -> Vec<f32> {
            (0..frames).flat_map(|i| [(amp * (2.0 * std::f64::consts::PI * 1000.0 * i as f64 / rate as f64).sin()) as f32; 2]).collect()
        }

        fn until(what: impl Fn() -> bool) {
            let deadline = Instant::now() + Duration::from_secs(30);
            while !what() {
                assert!(Instant::now() < deadline, "timed out");
                std::thread::sleep(Duration::from_millis(1));
            }
        }

        fn headroom() -> Follow {
            Follow { settings: LevelSettings { mode: LevelMode::Off, headroom: true }, processing: true, known: Known::default() }
        }

        /// Collects what `on_measured` delivers.
        fn collect(t: &Track) -> Arc<Mutex<Vec<Measured>>> {
            let got = Arc::new(Mutex::new(Vec::new()));
            let g = got.clone();
            t.on_measured(move |m| g.lock().unwrap().push(m));
            got
        }

        #[test]
        fn a_track_measured_as_it_decodes_gets_the_figure_of_a_separate_pass() {
            let path = music_flac("pass", 44_100, 30.0);
            let want = analyze(&path).unwrap();
            // Attached right after opening.
            let t = open_track(&path).unwrap();
            assert!(t.measure());
            assert!(t.measure(), "again: changes nothing");
            let got = collect(&t);
            until(|| t.is_complete());
            assert_eq!(t.measured().as_ref(), Some(&want));
            until(|| !got.lock().unwrap().is_empty());
            assert_eq!(*got.lock().unwrap(), std::slice::from_ref(&want));
            assert_eq!(t.level_limit(), usize::MAX);
            // Its gain by headroom, once measured, is what the finished figure gives.
            t.follow(headroom());
            let whole = Known { track: want.loudness(), album: None };
            assert_eq!(t.level(), crate::dsp::loudness::resolve(&headroom().settings, true, &whole));
            assert!(t.level().is_some_and(|l| l.limited), "the loud stretch overshoots the ceiling");

            // Attached only once decoding is over: measured there and then.
            let t = open_track(&path).unwrap();
            let early = collect(&t);
            until(|| t.is_complete());
            assert!(t.measure());
            assert_eq!(t.measured().as_ref(), Some(&want));
            assert_eq!(*early.lock().unwrap(), std::slice::from_ref(&want), "a callback set before");
            // A callback set after the figure is there gets it at once.
            assert_eq!(*collect(&t).lock().unwrap(), std::slice::from_ref(&want));
            assert_eq!(*early.lock().unwrap(), std::slice::from_ref(&want), "and only once");
            let _ = std::fs::remove_file(&path);
        }

        /// A long track held in a window gets its whole figure too, though its first minutes
        /// are long gone from memory by the end.
        #[test]
        fn a_windowed_track_is_measured_whole_by_the_time_it_has_played() {
            let path = music_flac("window", 44_100, 30.0);
            let want = analyze(&path).unwrap();
            let t = open_windowed(&path, 2 << 20);
            assert!(t.measure());
            let got = collect(&t);
            // A reader that plays it through, faster than real time.
            let mut pos = 0;
            loop {
                pos = t.claim(pos);
                let s = t.slice(pos, 4_410);
                if s.is_empty() {
                    if t.is_complete() && pos >= t.ready_frames() {
                        break;
                    }
                    std::thread::sleep(Duration::from_millis(1));
                    continue;
                }
                pos += s.len() / 2;
            }
            assert!(t.held_from() > 0, "the start was freed long ago");
            assert_eq!(t.measured().as_ref(), Some(&want));
            until(|| !got.lock().unwrap().is_empty());
            assert_eq!(*got.lock().unwrap(), [want]);
            let _ = std::fs::remove_file(&path);
        }

        #[test]
        fn a_track_opened_in_the_middle_follows_its_peak_but_has_no_figure() {
            let path = music_flac("middle", 44_100, 20.0);
            let t = crate::open_file_at(&path, crate::dsd::DsdMode::Pcm, 10.0).unwrap();
            assert!(t.held_from() > 0);
            assert!(t.measure());
            let got = collect(&t);
            t.follow(headroom());
            until(|| t.is_complete());
            assert_eq!(t.measured(), None);
            assert_eq!(t.level_limit(), usize::MAX);
            // The gain went by what was decoded, from where it started.
            let mut m = Meter::new(t.sample_rate, t.channels, &t.layout);
            m.push(&t.to_vec());
            let own = Running { lufs: m.so_far(), peak: m.peak(), settled: true };
            assert_eq!(t.level(), headroom().level(&own));
            assert!(t.level().is_some_and(|l| l.limited));
            std::thread::sleep(Duration::from_millis(50));
            assert!(got.lock().unwrap().is_empty(), "no figure for part of a track");
            let _ = std::fs::remove_file(&path);
        }

        /// Whatever a reader can see is already measured and in the gain; a playback that
        /// applies it stays LEVEL_LOOKAHEAD behind until decoding ends.
        #[test]
        fn the_gain_covers_everything_a_reader_can_see() {
            let rate = 48_000;
            let t = Track::new(rate, 2, Some(24), false, TrackMeta::default(), 0);
            assert!(t.measure());
            assert_eq!(t.level_limit(), 0);
            t.follow(headroom());
            let quiet = sine(rate, rate as usize, 0.3);
            let loud = sine(rate, rate as usize / 2, 1.2);
            let mut all: Vec<f32> = Vec::new();
            for (i, piece) in quiet.chunks(2 * 4_000).chain(loud.chunks(2 * 4_000)).enumerate() {
                t.push(piece);
                all.extend_from_slice(piece);
                let ready = t.ready_frames();
                let mut m = Meter::new(rate, 2, &t.layout);
                m.push(&all[..ready * 2]);
                assert!(t.gain() as f64 * m.peak() <= CEILING + 1e-6, "piece {i}: gain {} for a peak of {}", t.gain(), m.peak());
                assert_eq!(t.level_limit(), ready - LEVEL_LOOKAHEAD);
                if ready <= rate as usize {
                    assert_eq!(t.gain(), 1.0, "under the ceiling");
                } else {
                    assert_eq!(t.gain(), (CEILING / m.peak()) as f32, "lowered by exactly the overshoot");
                }
            }
            t.finish(None);
            assert_eq!(t.level_limit(), usize::MAX);
            assert!(t.measured().is_some());
        }

        /// Once the window is full the loudness holds: louder audio later on no longer turns
        /// the track down by its loudness, only a higher peak can.
        #[test]
        fn the_loudness_settles_once_the_window_is_full() {
            let rate = 48_000;
            let t = Track::new(rate, 2, Some(24), false, TrackMeta::default(), 0).windowed(1);
            let ahead = t.window.unwrap().ahead;
            assert!(t.measure());
            let rule = Follow { settings: LevelSettings { mode: LevelMode::Track, headroom: false }, processing: false, known: Known::default() };
            t.follow(rule);
            // About 12 dB under the target, until the decoder has to wait.
            t.push(&sine(rate, ahead, 0.0316));
            assert_eq!(t.gain(), 1.0, "never boosted on a guess");
            assert!(t.window_full());
            assert!(!t.make_room(|| false));
            let settled = t.gain();
            assert!(settled > 3.5, "{settled}");
            // Ten dB louder, the peak still well inside: the gain holds.
            t.push(&sine(rate, 2 * rate as usize, 0.1));
            assert_eq!(t.gain(), settled);
            // A higher peak lowers it, to exactly what fits.
            t.push(&sine(rate, rate as usize / 2, 0.5));
            let l = t.level().unwrap();
            assert!(l.limited);
            let mut m = Meter::new(rate, 2, &t.layout);
            m.push(&t.to_vec());
            assert_eq!(t.gain(), (CEILING / m.peak()) as f32);
            // The end of decoding doesn't move it either: the level a long track settled at
            // holds for this playback, whatever its last minutes turned out to be. (By the
            // loudness of all of it, this one would be turned down by some 5 dB.)
            let held = t.level();
            t.finish(None);
            assert_eq!(t.level(), held);
            assert_eq!(t.level_limit(), usize::MAX);
        }

        /// A meter attached to a track that is already being decoded (processing switched on
        /// while it plays) works through what is decoded a piece at a time, saying how far
        /// it has got, and then goes on as if it had been there from the start.
        #[test]
        fn a_meter_attached_late_catches_up_and_measures_the_whole() {
            let rate = 48_000;
            let t = Track::new(rate, 2, Some(24), false, TrackMeta::default(), 0);
            let got = collect(&t);
            // Three and a half seconds decoded before anyone measures: quiet, then over the
            // ceiling.
            t.push(&sine(rate, 3 * rate as usize, 0.25));
            t.push(&sine(rate, rate as usize / 2, 0.99));
            assert_eq!(t.level_limit(), usize::MAX);
            assert!(t.measure());
            t.follow(Follow { settings: LevelSettings { mode: LevelMode::Off, headroom: true }, processing: true, known: Known::default() });
            // Nothing of it may be rendered at the gain a playback would start with…
            assert_eq!((t.level_limit(), t.gain()), (0, 1.0));
            assert!(t.measures_whole());
            // …until the decoder, at its next packet, has been through all of it.
            t.push(&sine(rate, 1_000, 0.25));
            assert_eq!(t.level_limit(), t.ready_frames() - LEVEL_LOOKAHEAD);
            let mut m = Meter::new(rate, 2, &t.layout);
            m.push(&t.to_vec());
            assert!(m.peak() > CEILING);
            assert_eq!(t.gain(), (CEILING / m.peak()) as f32);
            t.finish(None);
            let whole = m.finish();
            assert_eq!(t.measured(), Some(whole.clone()));
            assert_eq!(*got.lock().unwrap(), vec![whole]);
        }

        #[test]
        fn dop_is_never_measured() {
            let t = Track::new_dop(2_822_400, 2, TrackMeta::default(), 1_000);
            assert!(!t.measure());
            assert_eq!(t.level_limit(), usize::MAX);
        }

        /// Without a live meter nothing changes: nothing held back, nothing measured.
        #[test]
        fn a_track_nobody_measures_is_as_it_was() {
            let t = Track::new(48_000, 2, Some(24), false, TrackMeta::default(), 0);
            let got = collect(&t);
            t.push(&sine(48_000, 10_000, 0.5));
            assert_eq!(t.level_limit(), usize::MAX);
            t.finish(None);
            assert_eq!((t.level_limit(), t.measured(), t.gain()), (usize::MAX, None, 1.0));
            assert!(got.lock().unwrap().is_empty());
            let built = Track::from_samples(48_000, 2, Some(24), &sine(48_000, 1_000, 0.5), TrackMeta::default());
            assert_eq!(built.level_limit(), usize::MAX);
        }

        /// A decoder that crashes or is stopped short leaves no figure, and holds nothing back.
        #[test]
        fn a_track_cut_short_has_no_figure() {
            let t = Arc::new(Track::new(48_000, 2, Some(24), false, TrackMeta::default(), 0));
            assert!(t.measure());
            let mine = t.clone();
            let joined = std::thread::spawn(move || {
                let _guard = FinishOnPanic(&mine);
                mine.push(&sine(48_000, 10_000, 0.5));
                panic!("decoder bug");
            })
            .join();
            assert!(joined.is_err());
            assert_eq!((t.level_limit(), t.measured()), (usize::MAX, None));
            // Nobody wanted the rest.
            let t = Track::new(48_000, 2, Some(24), false, TrackMeta::default(), 0);
            assert!(t.measure());
            t.push(&sine(48_000, 10_000, 0.5));
            assert!(!t.make_room(|| false));
            t.finish(None);
            assert_eq!((t.level_limit(), t.measured()), (usize::MAX, None));
        }
    }

    #[test]
    fn progressive_decode_matches_full_decode() {
        let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../testdata/library");
        let Some(file) = std::fs::read_dir(&dir).ok().and_then(|mut d| {
            d.find_map(|e| {
                let p = e.ok()?.path();
                (p.is_dir()).then(|| std::fs::read_dir(&p).ok()?.filter_map(|e| e.ok()).map(|e| e.path()).find(|p| p.extension().is_some_and(|x| x == "flac")))?
            })
        }) else {
            eprintln!("no test FLAC in {}, skipping", dir.display());
            return;
        };
        let full = load_track(&file).unwrap();
        let prog = open_track(&file).unwrap();
        assert!(prog.wait_for(usize::MAX, Duration::from_secs(20)));
        assert!(prog.is_complete());
        assert_eq!(prog.frames(), full.frames());
        assert!(prog.to_vec() == full.to_vec(), "samples differ");
    }
}
