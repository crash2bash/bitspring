//! hifi-engine — the audio core: decoding, device control and bit-perfect output.
//!
//! UI-agnostic: the CLI, the Tauri desktop app and (later) the phone remote all drive it.

pub mod abx;
pub mod archive;
#[cfg(any(test, target_os = "linux"))]
mod asound;
pub mod boot_clock;
pub mod channels;
pub mod cue;
mod cyrillic;
pub mod decode;
pub mod dsd;
pub mod dsdiff_dst;
pub mod dst_dec;
#[cfg(test)]
mod dst_enc;
pub mod dsp;
pub mod dts;
pub mod dts_core;
mod dts_tables;
pub mod error;
#[cfg(any(test, target_os = "macos"))]
mod fixed_volume;
pub mod fpu;
#[cfg(any(test, target_os = "ios"))]
pub mod interruptions;
pub mod library;
pub mod lyrics;
pub mod lossless;
pub mod marks;
mod memory;
pub mod native_rate;
pub mod net;
pub mod opus;
pub mod output;
#[cfg(any(test, target_os = "macos", windows, target_os = "linux"))]
pub mod output_watch;
#[cfg(any(test, target_os = "android"))]
mod native_feed;
mod perf_hint;
mod render_helper;
pub mod player;
pub mod playlist;
pub mod quality;
pub mod rate;
pub mod ripcheck;
#[cfg(any(test, target_os = "ios"))]
mod route_watch;
pub mod sacd;
pub mod secrets;
pub mod smart;
pub mod ring;
pub mod store;
pub mod tags;
pub mod testsignal;
pub mod usb_audio;
pub mod wavpack_dsd;

#[cfg(target_os = "macos")]
pub mod coreaudio;
#[cfg(windows)]
pub mod wasapi_out;
#[cfg(target_os = "ios")]
pub mod ios_out;
#[cfg(target_os = "android")]
pub mod android_out;
#[cfg(target_os = "linux")]
pub mod linux_out;

pub use error::UserError;
pub use decode::{CoverFallback, DsdSource, Reopen, Track, TrackMeta, load_track, open_seekable_at, open_seekable_range_at, open_source, open_stream, open_range_at, open_track, open_track_at};
pub use symphonia::core::formats::probe::Hint;
pub use symphonia::core::io::MediaSource;

use std::path::Path;
use std::sync::Arc;

/// The file a library path reads: an image's, for a track of a CUE image
/// (`…#cue:<start>-<end>`) or a SACD image (`…#sacd:<n>`); the archive's, for a track inside
/// a zip or rar archive (`…/Album.zip/01.flac`).
pub fn source_file(path: &str) -> &str {
    archive::file_of(sacd::split(cue::split(path).0).0)
}

/// Open any supported file for playback: DSD files (and CUE tracks of DSD images) in the given
/// mode, everything else through
/// the PCM decoders. Returns as soon as the headers are read; the rest loads in the background.
pub fn open_file(path: &Path, dsd: dsd::DsdMode) -> anyhow::Result<Arc<Track>> {
    open_file_at(path, dsd, 0.0)
}

/// [`open_file`], decoding from `start_secs` on: for a seek the track in memory can't serve
/// (see [`Track::can_seek_to`]), or a restart in the middle.
pub fn open_file_at(path: &Path, dsd: dsd::DsdMode, start_secs: f64) -> anyhow::Result<Arc<Track>> {
    // A track inside an archive (a CUE track of an image there too) is read from where it is.
    if let Some(p) = path.to_str() {
        let (file, range) = cue::split(p);
        if let Some((archive, inside)) = archive::split(file) {
            return archive::open_at(Path::new(archive), inside, range, start_secs);
        }
    }
    // A CUE track's path names its image file and its part of it.
    if let Some((file, Some(range))) = path.to_str().map(cue::split) {
        let file = Path::new(file);
        let meta = cue::track_meta(file, range).unwrap_or_default();
        if dsd::is_dsd_path(file) {
            return dsd::open_range_at(file, dsd, Some(range), start_secs, meta);
        }
        if lossless::is_lossless_extra(file) {
            return lossless::open_range_at(file, Some(range), start_secs, meta);
        }
        if dts::is_dts_path(file) {
            return dts::open_range_at(file, Some(range), start_secs, meta);
        }
        return decode::open_range_at(file, Some(range), start_secs, meta);
    }
    if dsd::is_dsd_path(path) {
        dsd::open_dsd_at(path, dsd, start_secs)
    } else if lossless::is_lossless_extra(path) {
        lossless::open_at(path, start_secs)
    } else if dts::is_dts_path(path) {
        dts::open_at(path, start_secs)
    } else {
        decode::open_track_at(path, start_secs)
    }
}

/// [`open_file_at`] for a file (or `range` of it: a CUE track) whose tags come (partly) from
/// elsewhere, as a media server's or a sheet on a share do: those set in `meta`, the cover
/// included, win over the file's own.
pub fn open_file_with(path: &Path, range: Option<cue::Range>, dsd: dsd::DsdMode, start_secs: f64, meta: TrackMeta) -> anyhow::Result<Arc<Track>> {
    if dsd::is_dsd_path(path) {
        dsd::open_range_at(path, dsd, range, start_secs, meta)
    } else if lossless::is_lossless_extra(path) {
        lossless::open_range_at(path, range, start_secs, meta)
    } else if dts::is_dts_path(path) {
        dts::open_range_at(path, range, start_secs, meta)
    } else {
        decode::open_range_at(path, range, start_secs, meta)
    }
}
