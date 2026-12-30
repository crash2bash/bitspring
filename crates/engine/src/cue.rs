//! CUE sheets: a whole album ripped to one file ("image + cue", the way EAC rips a CD), played
//! track by track.
//!
//! Each track of such an album becomes a library entry of its own whose path names the image
//! and the part of it that is the track: `<image>#cue:<start>-<end>`, in CD frames (1/75 s,
//! the unit the sheet itself counts in, exact at every common sample rate). The end is empty
//! for the last track, which runs to the end of the file. Queues, playlists and the player pass
//! that path around like any other; [`split`] turns it back into the file and the range.
//!
//! A track starts at its INDEX 01 and runs to the next track's INDEX 01, so a pregap
//! (INDEX 00) plays at the end of the track before, as on the CD and as other players do.
//! Sheets that list one file per track (made next to an already split rip) change nothing.

use std::collections::HashMap;
use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};

use crate::decode::TrackMeta;

/// CD frames per second.
pub const FRAMES_PER_SEC: u64 = 75;

const MARK: &str = "#cue:";

/// What is read of one sheet: at most this many files and as many tracks (a CD has 99), and this
/// many characters of a name or a tag. Every track carries its album's words, so without limits a
/// sheet of a few megabytes, made to do it, would take gigabytes once its tracks are listed.
const MOST: usize = 999;
const LONGEST: usize = 500;

/// The part of an image file one track is, in CD frames.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct Range {
    pub start: u64,
    /// None: to the end of the file.
    pub end: Option<u64>,
}

impl Range {
    /// First sample frame at `rate`.
    pub fn start_at(self, rate: u32) -> usize {
        (self.start * rate as u64 / FRAMES_PER_SEC) as usize
    }

    /// Sample frames the track has at `rate`; None when it runs to the end of the file.
    pub fn len_at(self, rate: u32) -> Option<usize> {
        self.end.map(|e| Range { start: e, end: None }.start_at(rate).saturating_sub(self.start_at(rate)))
    }
}

/// The library path of a track that is `range` of `file`.
pub fn track_path(file: &str, range: Range) -> String {
    match range.end {
        Some(e) => format!("{file}{MARK}{}-{e}", range.start),
        None => format!("{file}{MARK}{}-", range.start),
    }
}

/// A library path, split into the file it reads and the range of it (None: the whole file).
pub fn split(path: &str) -> (&str, Option<Range>) {
    let Some(at) = path.rfind(MARK) else { return (path, None) };
    let (file, rest) = (&path[..at], &path[at + MARK.len()..]);
    let Some((a, b)) = rest.split_once('-') else { return (path, None) };
    let Ok(start) = a.parse() else { return (path, None) };
    let end = match b {
        "" => None,
        b => match b.parse() {
            Ok(e) if e > start => Some(e),
            _ => return (path, None),
        },
    };
    // A real file whose name happens to end like this stays a file.
    if Path::new(path).exists() {
        return (path, None);
    }
    (file, Some(Range { start, end }))
}

/// One track as the sheet describes it.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct CueTrack {
    pub number: u64,
    pub title: Option<String>,
    pub performer: Option<String>,
    /// INDEX 01, in CD frames from the start of the file.
    pub start: u64,
}

/// The tracks a sheet places in one file, and the album they belong to.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct CueFile {
    /// The file name as written in the sheet.
    pub name: String,
    pub album: Option<String>,
    pub performer: Option<String>,
    pub genre: Option<String>,
    pub date: Option<String>,
    pub disc: Option<u64>,
    pub tracks: Vec<CueTrack>,
}

/// "mm:ss:ff" → whole seconds and the last field as written. That field counts CD frames
/// (0–74), but sheets made by hand or by vinyl tools often count hundredths of a second there
/// (0–99); which one a sheet means shows only when all its indexes are read ([`parse`]).
fn msf(s: &str) -> Option<(u64, u64)> {
    let mut it = s.split(':').map(|p| p.trim().parse::<u64>().ok());
    let (m, s, f) = (it.next()??, it.next()??, it.next()??);
    (s < 60 && f < 100 && it.next().is_none()).then_some((m * 60 + s, f))
}

/// The value after a keyword: `"quoted text"` or a bare word, as much of it as is read.
fn value(rest: &str) -> String {
    let rest = rest.trim();
    let whole = match rest.strip_prefix('"') {
        Some(r) => r.rfind('"').map_or(r, |e| &r[..e]),
        None => rest,
    };
    clipped(whole)
}

pub(crate) fn clipped(s: &str) -> String {
    s.chars().take(LONGEST).collect()
}

/// Read a sheet (any encoding [`crate::playlist::decode_text`] knows: rippers write UTF-8,
/// or the Windows code page of the day; a sheet edited later may hold both).
pub fn parse(bytes: &[u8]) -> Vec<CueFile> {
    let text = crate::playlist::decode_text(bytes);
    let mut head = CueFile::default();
    let mut files: Vec<CueFile> = Vec::new();
    // Whether a TRACK has begun: TITLE/PERFORMER before it are the album's.
    let mut in_track = false;
    // Each track's INDEX 01 as written (seconds, last field), in the order of `files`' tracks;
    // turned into CD frames once the whole sheet is read.
    let mut written: Vec<Vec<Option<(u64, u64)>>> = Vec::new();
    let mut count = 0;
    for line in text.lines() {
        let line = line.trim().trim_start_matches('\u{FEFF}');
        let (key, rest) = line.split_once(char::is_whitespace).unwrap_or((line, ""));
        let nonempty = |v: String| (!v.trim().is_empty()).then(|| v.trim().to_string());
        match key.to_ascii_uppercase().as_str() {
            "FILE" => {
                if files.len() == MOST {
                    break;
                }
                // The file type (WAVE, MP3…) follows the name.
                let rest = rest.trim();
                let name = if rest.starts_with('"') { value(rest) } else { rest.rsplit_once(' ').map_or_else(|| clipped(rest), |(n, _)| clipped(n)) };
                files.push(CueFile { name, tracks: Vec::new(), ..head.clone() });
                written.push(Vec::new());
                in_track = false;
            }
            "TRACK" => {
                let Some(file) = files.last_mut() else { continue };
                let number = rest.split_whitespace().next().and_then(|n| n.parse().ok()).unwrap_or(file.tracks.len() as u64 + 1);
                // Data tracks (enhanced CDs) have no audio to play.
                let audio = rest.split_whitespace().nth(1).is_none_or(|k| k.eq_ignore_ascii_case("AUDIO"));
                if audio {
                    if count == MOST {
                        break;
                    }
                    count += 1;
                    file.tracks.push(CueTrack { number, start: u64::MAX, ..Default::default() });
                    if let Some(w) = written.last_mut() {
                        w.push(None);
                    }
                    in_track = true;
                } else {
                    in_track = false;
                }
            }
            "INDEX" => {
                let mut p = rest.split_whitespace();
                let (Some(n), Some(at)) = (p.next(), p.next()) else { continue };
                let Some(w) = written.last_mut().and_then(|w| w.last_mut()).filter(|_| in_track) else { continue };
                if n.parse::<u32>() == Ok(1) && let Some(at) = msf(at) {
                    *w = Some(at);
                }
            }
            "TITLE" | "PERFORMER" => {
                let v = nonempty(value(rest));
                let title = key.eq_ignore_ascii_case("TITLE");
                match files.last_mut().and_then(|f| f.tracks.last_mut()).filter(|_| in_track) {
                    Some(t) if title => t.title = v,
                    Some(t) => t.performer = v,
                    None => {
                        let target = match files.last_mut() {
                            Some(f) => f,
                            None => &mut head,
                        };
                        if title { target.album = v } else { target.performer = v }
                    }
                }
            }
            "REM" if !in_track => {
                let (k, v) = rest.trim().split_once(char::is_whitespace).unwrap_or((rest.trim(), ""));
                let v = nonempty(value(v));
                let target = match files.last_mut() {
                    Some(f) => f,
                    None => &mut head,
                };
                match k.to_ascii_uppercase().as_str() {
                    "GENRE" => target.genre = v,
                    "DATE" => target.date = v,
                    "DISCNUMBER" => target.disc = v.and_then(|d| d.split('/').next()?.trim().parse().ok()),
                    _ => {}
                }
            }
            _ => {}
        }
    }
    // One index past 74 in the last field and the sheet is counting hundredths of a second, not
    // CD frames: read all of it that way, or the tracks it places there would be lost and the
    // rest would start a fraction of a second off.
    let hundredths = written.iter().flatten().flatten().any(|&(_, f)| f >= FRAMES_PER_SEC);
    for (f, w) in files.iter_mut().zip(&written) {
        for (t, at) in f.tracks.iter_mut().zip(w) {
            if let Some((secs, last)) = *at {
                let frames = if hundredths { (last * FRAMES_PER_SEC + 50) / 100 } else { last };
                t.start = secs * FRAMES_PER_SEC + frames;
            }
        }
    }
    for f in &mut files {
        f.tracks.retain(|t| t.start != u64::MAX);
        f.tracks.sort_by_key(|t| t.start);
    }
    files
}

impl CueFile {
    /// Each track's range: up to the next track's start, the last one to the end.
    pub fn ranges(&self) -> Vec<Range> {
        let starts: Vec<u64> = self.tracks.iter().map(|t| t.start).collect();
        starts.iter().enumerate().map(|(i, &s)| Range { start: s, end: starts.get(i + 1).copied().filter(|&e| e > s) }).collect()
    }
}

impl CueFile {
    /// The tags of track `i` as the sheet gives them (the image's own tags fill the gaps).
    pub fn meta(&self, i: usize) -> TrackMeta {
        let t = &self.tracks[i];
        TrackMeta {
            title: t.title.clone(),
            artist: t.performer.clone().or_else(|| self.performer.clone()),
            album: self.album.clone(),
            album_artist: self.performer.clone(),
            genre: self.genre.clone(),
            year: self.date.clone(),
            track_number: Some(t.number),
            disc_number: self.disc,
            cover: None,
            gain: Default::default(),
        }
    }
}

/// Where copies of sheets the file system hides are kept (see [`keep_hidden_sheets_in`]).
static HIDDEN: std::sync::OnceLock<PathBuf> = std::sync::OnceLock::new();

/// Android shows an app only the audio and image files of shared storage: a CUE sheet next to
/// its image is there, but not to us. The app copies such sheets out through the folder access
/// the user gave it, each to `root` + the sheet's own path; from then on a sheet is found and
/// read either where it is or as that copy, under its own path either way.
pub fn keep_hidden_sheets_in(root: PathBuf) {
    let _ = HIDDEN.set(root);
}

/// Where the copy of what is at `path` is kept, if copies are kept at all.
pub fn copy_of(path: &Path) -> Option<PathBuf> {
    Some(HIDDEN.get()?.join(path.strip_prefix("/").ok()?))
}

/// The sheets in `dir` that are seen only as copies.
pub(crate) fn hidden_in(dir: &Path) -> Vec<PathBuf> {
    let Some(Ok(entries)) = copy_of(dir).map(std::fs::read_dir) else { return Vec::new() };
    entries
        .filter_map(|e| e.ok())
        .filter(|e| e.file_type().is_ok_and(|t| t.is_file()))
        .map(|e| dir.join(e.file_name()))
        .filter(|p| is_sheet(p))
        .collect()
}

/// A sheet's bytes, from where it is or else from its copy.
fn read_sheet(path: &Path) -> std::io::Result<Vec<u8>> {
    std::fs::read(path).or_else(|e| copy_of(path).map_or(Err(e), std::fs::read))
}

/// The CUE sheets in `dir` (not in its subfolders).
pub fn sheets_in(dir: &Path) -> Vec<PathBuf> {
    let mut out: Vec<PathBuf> = match std::fs::read_dir(dir) {
        Ok(entries) => entries.filter_map(|e| e.ok().map(|e| e.path())).filter(|p| is_sheet(p)).collect(),
        Err(_) => Vec::new(),
    };
    for p in hidden_in(dir) {
        if !out.contains(&p) {
            out.push(p);
        }
    }
    out
}

/// A `.cue` file (macOS's `._` resource-fork shadows on other drives excluded).
pub fn is_sheet(p: &Path) -> bool {
    p.extension().is_some_and(|e| e.eq_ignore_ascii_case("cue"))
        && !p.file_name().and_then(|n| n.to_str()).is_some_and(|n| n.starts_with('.'))
}

/// What the sheet next to `file` says about its track at `range` (for the player, which gets
/// only the path). The folder's other audio files take part as in the library scan, so the
/// same sheet is found for the file (see [`images`]). `file` itself isn't measured: a range of
/// it comes from a scan or a drop that already found it long enough; another file is, when a
/// guess gets to it before `file`, as the scan measured it.
pub fn track_meta(file: &Path, range: Range) -> Option<TrackMeta> {
    let dir = file.parent()?;
    let files = merge([file.to_path_buf()], audio_in(dir));
    let found = images_with(&files, &sheets_in(dir), &|p, sheet| p == file || holds(p, sheet), &read_sheet, &named_on_disk);
    let image = &found[find_same(found.iter().map(|i| i.file.as_path()), file)?];
    let i = image.sheet.tracks.iter().position(|t| t.start == range.start)?;
    Some(image.sheet.meta(i))
}

/// `files` (in order) with each image replaced by its tracks, and each archive by the music in
/// it: what dropping a folder queues.
/// Returns the paths (as `files` spells them), and the sheet's tags for the tracks that came
/// from one.
pub fn expand(files: Vec<PathBuf>) -> Vec<(String, Option<TrackMeta>)> {
    let loose: Vec<&PathBuf> = files.iter().filter(|f| !crate::archive::is_archive(f)).collect();
    let mut dirs: Vec<&Path> = loose.iter().filter_map(|f| f.parent()).collect();
    dirs.sort_by_cached_key(|d| path_key(d));
    dirs.dedup_by_key(|d| path_key(d));
    let sheets: Vec<PathBuf> = dirs.iter().flat_map(|d| sheets_in(d)).collect();
    // The folders' other files too: which file a sheet is of doesn't depend on what was picked.
    let all = merge(loose.into_iter().cloned(), dirs.iter().flat_map(|d| audio_in(d)));
    let images = images(&all, &sheets);
    let mut out = Vec::new();
    for f in &files {
        if crate::archive::is_archive(f) {
            out.extend(crate::archive::expand_readable(f));
            continue;
        }
        let name = f.to_string_lossy();
        match find_same(images.iter().map(|i| i.file.as_path()), f).map(|i| &images[i]) {
            Some(img) => {
                for (i, r) in img.sheet.ranges().into_iter().enumerate() {
                    out.push((track_path(&name, r), Some(img.sheet.meta(i))));
                }
            }
            None => out.push((name.into_owned(), None)),
        }
    }
    // (Nothing but archives that can't be read: what is in them, for playing it to say why.)
    if out.is_empty() {
        out = files.iter().filter(|f| crate::archive::is_archive(f)).flat_map(|f| crate::archive::expand(f)).collect();
    }
    out
}

/// An image file a sheet splits into tracks.
#[derive(Debug, Clone)]
pub struct Image {
    pub file: PathBuf,
    pub sheet: CueFile,
}

/// A name compared the way a person reads it: the same letters match however they are
/// encoded (a sheet's "й" is one code point, a macOS file name's often two).
fn same_name(s: &str) -> String {
    use unicode_normalization::UnicodeNormalization;
    s.nfc().collect::<String>()
}

/// A path the way [`same_name`] reads it: one key for every spelling of the same file.
fn path_key(p: &Path) -> String {
    same_name(&p.to_string_lossy())
}

/// A file's stem the way [`same_name`] reads it, lowercased: what rule 2 of [`images`] and the
/// sheet's own name compare.
fn stem_key(p: &Path) -> Option<String> {
    p.file_stem().map(|s| same_name(&s.to_string_lossy()).to_lowercase())
}

/// Which of `paths` is `want`: the very same path, else the only one spelled like it (see
/// [`same_name`]). A file asked about in one encoding and listed in another is one file where
/// the disk treats the two alike (APFS); two files there that differ only so (ext4) stay two,
/// and then only the exact spelling finds one.
fn find_same<'a>(paths: impl Iterator<Item = &'a Path> + Clone, want: &Path) -> Option<usize> {
    if let Some(i) = paths.clone().position(|p| p == want) {
        return Some(i);
    }
    let key = path_key(want);
    let mut same = paths.enumerate().filter(|(_, p)| path_key(p) == key).map(|(i, _)| i);
    match (same.next(), same.next()) {
        (Some(i), None) => Some(i),
        _ => None,
    }
}

/// `first` (the files asked about) and `more` (the files on disk) as one sorted list with each
/// file once. A file of `first` spelled otherwise in `more` is the same file when it is the only
/// one of `more` spelled like it (see [`find_same`]), and keeps the spelling of `first`.
fn merge(first: impl IntoIterator<Item = PathBuf>, more: impl IntoIterator<Item = PathBuf>) -> Vec<PathBuf> {
    use std::collections::HashSet;
    let mut seen = HashSet::new();
    let mut out: Vec<PathBuf> = first.into_iter().filter(|p| seen.insert(p.clone())).collect();
    let mut on_disk = HashSet::new();
    let more: Vec<PathBuf> = more.into_iter().filter(|p| on_disk.insert(p.clone())).collect();
    let mut by_key: HashMap<String, Vec<usize>> = HashMap::new();
    for (i, p) in more.iter().enumerate() {
        by_key.entry(path_key(p)).or_default().push(i);
    }
    let mut taken: Vec<bool> = more.iter().map(|p| seen.contains(p)).collect();
    for p in out.iter().filter(|p| !on_disk.contains(*p)) {
        if let Some(&[i]) = by_key.get(&path_key(p)).map(Vec::as_slice) {
            taken[i] = true;
        }
    }
    out.extend(more.into_iter().zip(taken).filter(|(_, t)| !t).map(|(p, _)| p));
    out.sort();
    out
}

/// The audio files in `dir` (not in its subfolders), hidden ones and folders left out as the
/// library scan leaves them out: what a sheet there may be the sheet of.
fn audio_in(dir: &Path) -> Vec<PathBuf> {
    let Ok(entries) = std::fs::read_dir(dir) else { return Vec::new() };
    let mut out: Vec<PathBuf> = entries
        .filter_map(|e| e.ok().map(|e| e.path()))
        .filter(|p| crate::library::is_audio(p) && !p.file_name().and_then(|n| n.to_str()).is_some_and(|n| n.starts_with('.')) && p.is_file())
        .collect();
    out.sort();
    out
}

/// Whether a file may be a sheet's image: not a SACD image, which has tracks of its own. (A
/// DSD file may: its tracks play as parts of it, see [`crate::dsd::open_range_at`].)
fn may_be_image(p: &Path) -> bool {
    !crate::sacd::is_iso(p)
}

/// Whether `file` is long enough for the sheet's last track to start in it, by the length its
/// header gives (see [`crate::library::header_duration`], and for DSD [`crate::dsd::probe`]:
/// the file isn't read through). A file whose header doesn't say passes: the scan reports what
/// it can't read.
fn holds(file: &Path, sheet: &CueFile) -> bool {
    let Some(last) = sheet.tracks.iter().map(|t| t.start).max() else { return false };
    let secs = if crate::dsd::is_dsd_path(file) {
        crate::dsd::probe(file).ok().map(|h| h.duration_secs())
    } else {
        crate::library::header_duration(file)
    };
    match secs {
        Some(secs) if secs > 0.0 => (last as f64) < secs * FRAMES_PER_SEC as f64,
        _ => true,
    }
}

/// Whether the file a sheet in `dir` names is on disk, by its name or by its stem with another
/// audio extension (rules 1–2 of [`images`]), in the sheet's folder or the subfolder the name
/// gives, whether or not it is among the files asked about. Such a sheet is that file's and
/// guesses no other.
fn named_on_disk(dir: &Path, name: &str) -> bool {
    let wanted = dir.join(name.replace('\\', "/"));
    if wanted.is_file() {
        return true;
    }
    let (Some(folder), Some(stem)) = (wanted.parent(), stem_key(&wanted)) else { return false };
    audio_in(folder).iter().any(|p| stem_key(p).as_ref() == Some(&stem))
}

/// The image files the sheets among `files` split into tracks. Only files a sheet gives two or
/// more tracks count, a file is one sheet's image at most, and a SACD image (which has tracks of
/// its own) is never one; a DSD file is one as a PCM file is. A sheet's file is found, in this
/// order:
///
/// 1. by the name its FILE line gives;
/// 2. by that name with another audio extension (a sheet written for the WAV that was
///    compressed to FLAC afterwards);
/// 3. by the sheet's own name ("Album.cue" → "Album.flac", whatever FILE says: "CDImage.wav",
///    or a name the image had before it was renamed), long enough for the sheet;
/// 4. as the only audio file in its folder no sheet has or names, long enough for the sheet.
///
/// Rules 1–2 are tried for every sheet before 3, and 3 before 4, so a guess never takes a file
/// any sheet names, even one it gives a single track (a track ripped on its own, next to a
/// stale album sheet). A sheet with several FILE lines (one per side, one per track, or an
/// audio file and a data track's) goes by its names alone, and so does one whose named file is
/// on disk but not among `files`. A sheet that names a file (or is named like one) that is
/// someone else's image, or a SACD image, is done there: it guesses no further. When two
/// sheets describe the same file (EAC's plain and ReplayGain ones), the first one wins. A
/// sheet's name finds the file spelled so, else the only one spelled like it (see
/// [`find_same`]).
pub fn images(files: &[PathBuf], sheets: &[PathBuf]) -> Vec<Image> {
    images_with(files, sheets, &holds, &read_sheet, &named_on_disk)
}

/// [`images`] for one folder known only by its listing (a folder on a share): `files` the
/// names of its audio files (SACD images too: a sheet naming one guesses no other file),
/// `sheets` its sheets' names and bytes, and `seconds` a file's length when it can be told
/// (asked only for a guess, by the sheet's name or as the only file left: a file that can't
/// be told isn't guessed). Returns each image's name with its sheet. A sheet naming a file in a
/// subfolder, which the listing doesn't show, guesses nothing.
pub fn images_listed(files: &[String], sheets: &[(String, Vec<u8>)], seconds: &dyn Fn(&str) -> Option<f64>) -> Vec<(String, CueFile)> {
    // (Paths in a folder of their own: only their names, and how they compare, count.)
    let dir = Path::new("/");
    let paths: Vec<PathBuf> = files.iter().map(|f| dir.join(f)).collect();
    let sheet_paths: Vec<PathBuf> = sheets.iter().map(|(n, _)| dir.join(n)).collect();
    let read = |p: &Path| {
        let i = sheet_paths.iter().position(|s| s == p).ok_or(std::io::ErrorKind::NotFound)?;
        Ok(sheets[i].1.clone())
    };
    let named = |_: &Path, name: &str| name.contains(['/', '\\']);
    let holds = |p: &Path, sheet: &CueFile| {
        let last = sheet.tracks.iter().map(|t| t.start).max();
        match (p.file_name().and_then(|n| n.to_str()).and_then(seconds), last) {
            (Some(secs), Some(last)) => (last as f64) < secs * FRAMES_PER_SEC as f64,
            _ => false,
        }
    };
    images_with(&paths, &sheet_paths, &holds, &read, &named)
        .into_iter()
        .filter_map(|i| Some((i.file.file_name()?.to_str()?.to_string(), i.sheet)))
        .collect()
}

/// [`images`], with `holds` telling whether a file is long enough for a sheet, `read` reading
/// a sheet, and `named` whether the file a sheet in a folder names is there (see
/// [`named_on_disk`]).
fn images_with(
    files: &[PathBuf],
    sheets: &[PathBuf],
    holds: &dyn Fn(&Path, &CueFile) -> bool,
    read: &dyn Fn(&Path) -> std::io::Result<Vec<u8>>,
    named_there: &dyn Fn(&Path, &str) -> bool,
) -> Vec<Image> {
    use std::collections::HashSet;
    // Each file's folder, as [`same_name`] reads it.
    let folders: Vec<Option<String>> = files.iter().map(|f| f.parent().map(path_key)).collect();
    // Each path (where it is listed first), and the files spelled like each key.
    let mut exact: HashMap<&Path, usize> = HashMap::new();
    let mut by_key: HashMap<String, Vec<usize>> = HashMap::new();
    let mut first = vec![false; files.len()];
    for (i, f) in files.iter().enumerate() {
        if !exact.contains_key(f.as_path()) {
            exact.insert(f, i);
            by_key.entry(path_key(f)).or_default().push(i);
            first[i] = true;
        }
    }
    let find = |p: &Path| {
        exact.get(p).copied().or_else(|| match by_key.get(&path_key(p)).map(Vec::as_slice) {
            Some(&[i]) => Some(i),
            _ => None,
        })
    };
    // (folder, lowercased stem) → audio files
    let mut by_stem: HashMap<(&str, String), Vec<usize>> = HashMap::new();
    for (i, f) in files.iter().enumerate().filter(|&(i, _)| first[i]) {
        if let (Some(dir), Some(stem)) = (folders[i].as_deref(), stem_key(f)) {
            by_stem.entry((dir, stem)).or_default().push(i);
        }
    }
    let mut out: Vec<Image> = Vec::new();
    // The files that have a sheet, and those any sheet names, split or not.
    let mut claimed: HashSet<usize> = HashSet::new();
    let mut named: HashSet<usize> = HashSet::new();
    let claim = |out: &mut Vec<Image>, claimed: &mut HashSet<usize>, i: usize, sheet: CueFile| {
        if may_be_image(&files[i]) && claimed.insert(i) {
            out.push(Image { file: files[i].clone(), sheet });
        }
    };
    let mut sheets = sheets.to_vec();
    // Plain sheets before their variants ("Cue.cue" before "Cue_RepG.cue").
    sheets.sort_by_key(|p| (p.parent().map(Path::to_path_buf), p.as_os_str().len(), p.clone()));
    // Sheets with one FILE line whose file isn't there by name: (folder, sheet's stem, sheet).
    let mut unnamed: Vec<(String, Option<String>, CueFile)> = Vec::new();
    // The files rules 1–2 found, with their sheets, claimed once every name is known.
    let mut by_name: Vec<(usize, CueFile)> = Vec::new();
    for sheet in &sheets {
        let Ok(bytes) = read(sheet) else { continue };
        // A sheet is text of a few kilobytes; anything big is something else.
        if bytes.len() > 1 << 20 {
            continue;
        }
        let Some(dir) = sheet.parent() else { continue };
        let dir_key = path_key(dir);
        let parsed = parse(&bytes);
        // By its FILE lines, playable or not: a data track's file makes a sheet multi-file too.
        let single = parsed.len() == 1;
        for f in parsed {
            let wanted = dir.join(f.name.replace('\\', "/"));
            let file = find(&wanted).or_else(|| {
                let s = stem_key(&wanted)?;
                by_stem.get(&(dir_key.as_str(), s))?.first().copied()
            });
            if let Some(i) = file {
                named.insert(i);
            }
            if f.tracks.len() < 2 {
                continue;
            }
            match file {
                Some(i) => by_name.push((i, f)),
                None if single && !named_there(dir, &f.name) => unnamed.push((dir_key.clone(), stem_key(sheet), f)),
                None => {}
            }
        }
    }
    for (i, f) in by_name {
        claim(&mut out, &mut claimed, i, f);
    }
    // 3: the sheet's own name.
    let mut lone: Vec<(String, CueFile)> = Vec::new();
    for (dir, stem, f) in unnamed {
        match stem.and_then(|s| by_stem.get(&(dir.as_str(), s))) {
            Some(c) => {
                let free = |&&i: &&usize| !claimed.contains(&i) && !named.contains(&i);
                if let Some(&i) = c.iter().filter(free).find(|&&i| may_be_image(&files[i]) && holds(&files[i], &f)) {
                    claim(&mut out, &mut claimed, i, f);
                }
            }
            None => lone.push((dir, f)),
        }
    }
    // 4: the only file left in the folder.
    let starts = |f: &CueFile| f.tracks.iter().map(|t| t.start).collect::<Vec<_>>();
    for (dir, f) in lone {
        // A variant of a sheet that already has its image (the same tracks): nothing to guess.
        if out.iter().any(|i| i.file.parent().map(path_key).as_deref() == Some(dir.as_str()) && starts(&i.sheet) == starts(&f)) {
            continue;
        }
        let mut left =
            (0..files.len()).filter(|&i| first[i] && folders[i].as_deref() == Some(dir.as_str()) && !claimed.contains(&i) && !named.contains(&i));
        let (Some(i), None) = (left.next(), left.next()) else { continue };
        if may_be_image(&files[i]) && holds(&files[i], &f) {
            claim(&mut out, &mut claimed, i, f);
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    const EAC: &str = "REM GENRE Rock\r\nREM DATE 2001\r\nREM DISCID B30D6C0C\r\nPERFORMER \"Би-2\"\r\nTITLE \"Мяу Кисс Ми\"\r\nFILE \"Image_CD.flac\" WAVE\r\n  TRACK 01 AUDIO\r\n    TITLE \"Мяу Кисс Ми\"\r\n    PERFORMER \"Би-2\"\r\n    INDEX 01 00:00:00\r\n  TRACK 02 AUDIO\r\n    TITLE \"Моя любовь\"\r\n    INDEX 01 03:50:16\r\n  TRACK 03 AUDIO\r\n    TITLE \"Ёлочный сок\"\r\n    INDEX 00 14:06:62\r\n    INDEX 01 14:07:62\r\n";

    #[test]
    fn a_sheet_made_to_take_memory_is_read_only_so_far() {
        let long = "й".repeat(100_000);
        let mut sheet = format!("PERFORMER \"{long}\"\nTITLE \"{long}\"\nFILE \"a.flac\" WAVE\n");
        for i in 0..5000 {
            sheet += &format!("TRACK {i} AUDIO\nINDEX 01 {}:00:00\n", i);
        }
        let files = parse(sheet.as_bytes());
        assert_eq!(files.len(), 1);
        assert_eq!(files[0].tracks.len(), MOST);
        let first = files[0].meta(0);
        assert_eq!(first.artist.unwrap().chars().count(), LONGEST);
        assert_eq!(first.album.unwrap().chars().count(), LONGEST);

        let many = "FILE a.flac WAVE\nTRACK 1 AUDIO\nINDEX 01 00:00:00\n".repeat(5000);
        assert_eq!(parse(many.as_bytes()).len(), MOST);
    }

    #[test]
    fn a_sheet_finds_its_file_however_the_name_is_encoded() {
        let dir = std::env::temp_dir().join(format!("bitspring-cue-nfd-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        // The file as macOS often names it: "й" as "и" + combining breve.
        let file = dir.join("Гудбаи\u{306}.wv");
        let sheet = dir.join("LP.cue");
        std::fs::write(&sheet, "FILE \"Гудбай.wv\" WAVE\n  TRACK 01 AUDIO\n    INDEX 01 00:00:00\n  TRACK 02 AUDIO\n    INDEX 01 01:00:00\n").unwrap();
        let found = images(std::slice::from_ref(&file), &[sheet]);
        assert_eq!(found.len(), 1);
        assert_eq!(found[0].file, file);
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_listed_folder_finds_its_images_as_a_disk_does() {
        let names = |v: &[&str]| v.iter().map(|s| s.to_string()).collect::<Vec<_>>();
        // Two tracks, the second from a minute in.
        let sheet = |name: &str, file: &str| {
            (name.to_string(), format!("FILE \"{file}\" WAVE\n TRACK 01 AUDIO\n  INDEX 01 00:00:00\n TRACK 02 AUDIO\n  INDEX 01 01:00:00\n").into_bytes())
        };
        let found_in = |files: &[&str], sheets: &[(String, Vec<u8>)], seconds: &dyn Fn(&str) -> Option<f64>| {
            let mut got: Vec<String> = images_listed(&names(files), sheets, seconds).into_iter().map(|(n, _)| n).collect();
            got.sort();
            got
        };
        let unknown = |_: &str| None;
        let long = |_: &str| Some(120.0);
        let short = |_: &str| Some(30.0);
        // By the name the sheet gives, spelled otherwise ("й" in two code points), and by that
        // name with another extension (a WAV compressed to FLAC after the rip): no length asked.
        let named = [sheet("A.cue", "Гудбай.wv"), sheet("B.cue", "Image.wav")];
        assert_eq!(found_in(&["Гудбаи\u{306}.wv", "Image.flac", "Single.flac"], &named, &unknown), ["Image.flac", "Гудбаи\u{306}.wv"]);
        let found = images_listed(&names(&["Image.flac"]), &named, &unknown);
        assert_eq!(found[0].1.tracks.len(), 2);
        // By the sheet's own name, and as the only audio file there: when the file is long
        // enough for the sheet, and only when that can be told.
        for (files, sheet) in [(&["Album.flac", "Other.flac"][..], sheet("Album.cue", "CDImage.wav")), (&["Rip.flac"][..], sheet("Whatever.cue", "CDImage.wav"))] {
            let sheets = [sheet];
            assert_eq!(found_in(files, &sheets, &long), [files[0]]);
            assert!(found_in(files, &sheets, &short).is_empty());
            assert!(found_in(files, &sheets, &unknown).is_empty());
        }
        // A sheet of a file in a subfolder the listing doesn't show guesses nothing here; a
        // sheet of one track splits nothing.
        assert!(found_in(&["Rip.flac"], &[sheet("Rip2.cue", "CD1\\Disc.wav")], &long).is_empty());
        let one = ("One.cue".to_string(), b"FILE \"One.flac\" WAVE\n TRACK 01 AUDIO\n  INDEX 01 00:00:00\n".to_vec());
        assert!(found_in(&["One.flac"], &[one], &long).is_empty());
        // A SACD image is never one, and the sheet naming it is its: the other file isn't taken.
        assert!(found_in(&["Bonus.flac", "Disc.iso"], &[sheet("Disc.cue", "Disc.iso")], &long).is_empty());
    }

    #[test]
    fn reads_an_eac_sheet_in_windows_1251() {
        let (bytes, _, _) = encoding_rs::WINDOWS_1251.encode(EAC);
        let files = parse(&bytes);
        assert_eq!(files.len(), 1);
        let f = &files[0];
        assert_eq!(f.name, "Image_CD.flac");
        assert_eq!(f.album.as_deref(), Some("Мяу Кисс Ми"));
        assert_eq!(f.performer.as_deref(), Some("Би-2"));
        assert_eq!((f.genre.as_deref(), f.date.as_deref()), (Some("Rock"), Some("2001")));
        assert_eq!(f.tracks.len(), 3);
        assert_eq!(f.tracks[1].title.as_deref(), Some("Моя любовь"));
        assert_eq!(f.tracks[1].performer, None);
        assert_eq!(f.tracks[1].start, (3 * 60 + 50) * 75 + 16);
        // The pregap (INDEX 00) belongs to the track before.
        assert_eq!(f.tracks[2].start, (14 * 60 + 7) * 75 + 62);
        let r = f.ranges();
        assert_eq!(r[1], Range { start: f.tracks[1].start, end: Some(f.tracks[2].start) });
        assert_eq!(r[2].end, None);
    }

    #[test]
    fn reads_a_sheet_with_its_head_in_utf_8_and_its_tracks_in_windows_1251() {
        // A sheet whose head a tag editor has rewritten: album, file and first track are UTF-8.
        let at = EAC.find("  TRACK 02").unwrap();
        let bytes = [EAC[..at].replace("Image_CD", "Би-2 - Мяу Кисс Ми").as_bytes(), &encoding_rs::WINDOWS_1251.encode(&EAC[at..]).0].concat();
        let f = &parse(&bytes)[0];
        assert_eq!(f.name, "Би-2 - Мяу Кисс Ми.flac");
        assert_eq!((f.album.as_deref(), f.performer.as_deref()), (Some("Мяу Кисс Ми"), Some("Би-2")));
        let titles: Vec<_> = f.tracks.iter().map(|t| t.title.as_deref().unwrap()).collect();
        assert_eq!(titles, ["Мяу Кисс Ми", "Моя любовь", "Ёлочный сок"]);
    }

    #[test]
    fn a_sheet_counting_hundredths_keeps_every_track() {
        // A vinyl rip's sheet: the last field runs past 74, so it is not CD frames.
        let s = "FILE \"LP.flac\" WAVE\n TRACK 01 AUDIO\n  INDEX 01 00:00:00\n TRACK 02 AUDIO\n  INDEX 01 00:38:40\n TRACK 03 AUDIO\n  INDEX 01 23:03:77\n TRACK 04 AUDIO\n  INDEX 01 26:34:32\n";
        let f = &parse(s.as_bytes())[0];
        assert_eq!(f.tracks.iter().map(|t| t.number).collect::<Vec<_>>(), [1, 2, 3, 4]);
        // 0.40 s is 30 frames, 0.77 s is 58 (57.75 rounded), 0.32 s is 24.
        assert_eq!(f.tracks[1].start, 38 * 75 + 30);
        assert_eq!(f.tracks[2].start, (23 * 60 + 3) * 75 + 58);
        assert_eq!(f.tracks[3].start, (26 * 60 + 34) * 75 + 24);
        // A sheet that stays within 0–74 is in frames, as before; three digits are no time at all.
        let cd = "FILE \"CD.flac\" WAVE\n TRACK 01 AUDIO\n  INDEX 01 00:00:00\n TRACK 02 AUDIO\n  INDEX 01 00:38:40\n TRACK 03 AUDIO\n  INDEX 01 01:00:100\n";
        let f = &parse(cd.as_bytes())[0];
        assert_eq!(f.tracks.len(), 2);
        assert_eq!(f.tracks[1].start, 38 * 75 + 40);
    }

    #[test]
    fn a_file_type_glued_to_the_name_is_not_part_of_it() {
        let s = "   FILE \"Side A.flac\"WAVE\n    TRACK 01 AUDIO\n    INDEX 01 00:00:00\n    TRACK 02 AUDIO\n    INDEX 01  07:19:00\n   FILE \"Side B.flac\"WAVE\n    TRACK 03 AUDIO\n    INDEX 01 00:00:00\n    TRACK 04 AUDIO\n    INDEX 01 02:33:00\n";
        let files = parse(s.as_bytes());
        assert_eq!(files.iter().map(|f| f.name.as_str()).collect::<Vec<_>>(), ["Side A.flac", "Side B.flac"]);
        assert_eq!(files[0].tracks[1].start, (7 * 60 + 19) * 75);
        assert_eq!(files[1].tracks.iter().map(|t| t.number).collect::<Vec<_>>(), [3, 4]);
    }

    #[test]
    fn one_file_per_track_sheets_name_each_file() {
        let s = "FILE \"01 - A.wav\" WAVE\n TRACK 01 AUDIO\n  INDEX 01 00:00:00\nFILE \"02 - B.wav\" WAVE\n TRACK 02 AUDIO\n  INDEX 00 00:00:00\n  INDEX 01 00:01:00\n";
        let files = parse(s.as_bytes());
        assert_eq!(files.len(), 2);
        assert!(files.iter().all(|f| f.tracks.len() == 1));
    }

    #[test]
    fn paths_round_trip() {
        let r = Range { start: 17266, end: Some(39553) };
        let p = track_path("/m/a #1/Image.flac", r);
        assert_eq!(p, "/m/a #1/Image.flac#cue:17266-39553");
        assert_eq!(split(&p), ("/m/a #1/Image.flac", Some(r)));
        let last = track_path("/m/Image.flac", Range { start: 5, end: None });
        assert_eq!(split(&last), ("/m/Image.flac", Some(Range { start: 5, end: None })));
        assert_eq!(split("/m/plain.flac"), ("/m/plain.flac", None));
        assert_eq!(split("/m/x#cue:abc"), ("/m/x#cue:abc", None));
    }

    #[test]
    fn ranges_in_samples() {
        let r = Range { start: 75, end: Some(150) };
        assert_eq!(r.start_at(44_100), 44_100);
        assert_eq!(r.len_at(44_100), Some(44_100));
        assert_eq!(r.len_at(96_000), Some(96_000));
        assert_eq!(Range { start: 75, end: None }.len_at(44_100), None);
    }

    #[test]
    fn finds_images_by_name_or_by_stem() {
        let dir = std::env::temp_dir().join(format!("bitspring-cue-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let flac = dir.join("Album.flac");
        // Written for the WAV; the FLAC sits there instead.
        let sheet = "TITLE \"A\"\nFILE \"Album.wav\" WAVE\n TRACK 01 AUDIO\n  INDEX 01 00:00:00\n TRACK 02 AUDIO\n  INDEX 01 01:00:00\n";
        std::fs::write(dir.join("Album.cue"), sheet).unwrap();
        std::fs::write(dir.join("Album_RepG.cue"), sheet).unwrap();
        let found = images(std::slice::from_ref(&flac), &[dir.join("Album_RepG.cue"), dir.join("Album.cue")]);
        assert_eq!(found.len(), 1);
        assert_eq!(found[0].file, flac);
        assert_eq!(found[0].sheet.tracks.len(), 2);
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn a_sheet_the_file_system_hides_is_read_from_its_copy() {
        let base = std::env::temp_dir().join(format!("bitspring-cue-hidden-{}", std::process::id()));
        let dir = base.join("Music/Album");
        std::fs::create_dir_all(&dir).unwrap();
        let flac = dir.join("Image_CD.flac");
        std::fs::write(&flac, b"").unwrap();
        // Only the copy exists, at the sheet's own path under the copies' root.
        let root = base.join("copies");
        keep_hidden_sheets_in(root.clone());
        let copy = copy_of(&dir.join("Cue.cue")).unwrap();
        assert!(copy.starts_with(&root));
        std::fs::create_dir_all(copy.parent().unwrap()).unwrap();
        std::fs::write(&copy, "FILE \"Image_CD.wav\" WAVE\n TRACK 01 AUDIO\n  INDEX 01 00:00:00\n TRACK 02 AUDIO\n  INDEX 01 03:00:00\n").unwrap();
        let sheets = sheets_in(&dir);
        assert_eq!(sheets, [dir.join("Cue.cue")]);
        let found = images(std::slice::from_ref(&flac), &sheets);
        assert_eq!(found.len(), 1);
        assert_eq!(found[0].file, flac);
        let _ = std::fs::remove_dir_all(&base);
    }

    /// A fresh folder for one test, and a sheet of two tracks (the second at `second`) for `file`.
    fn folder(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("bitspring-cue-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    fn sheet_at(dir: &Path, sheet: &str, file: &str, second: &str) -> PathBuf {
        let p = dir.join(sheet);
        std::fs::write(&p, format!("TITLE \"{sheet}\"\nFILE \"{file}\" WAVE\n TRACK 01 AUDIO\n  INDEX 01 00:00:00\n TRACK 02 AUDIO\n  INDEX 01 {second}\n")).unwrap();
        p
    }

    fn sheet(dir: &Path, sheet: &str, file: &str) -> PathBuf {
        sheet_at(dir, sheet, file, "01:00:00")
    }

    /// Which file each found image is, and the sheet (by its TITLE) it was found for.
    fn pairs(found: &[Image]) -> Vec<(String, String)> {
        let mut v: Vec<(String, String)> = found
            .iter()
            .map(|i| (i.file.file_name().unwrap().to_string_lossy().into_owned(), i.sheet.album.clone().unwrap_or_default()))
            .collect();
        v.sort();
        v
    }

    fn pair(file: &str, sheet: &str) -> (String, String) {
        (file.to_string(), sheet.to_string())
    }

    #[test]
    fn the_name_in_the_sheet_comes_before_the_sheets_own_name() {
        let dir = folder("exact");
        let files = [dir.join("Album.flac"), dir.join("CDImage.flac")];
        let s = sheet(&dir, "Album.cue", "CDImage.flac");
        assert_eq!(pairs(&images(&files, &[s])), [pair("CDImage.flac", "Album.cue")]);
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn a_sheet_naming_another_file_finds_the_image_named_like_itself() {
        let dir = folder("sheet-stem");
        let files = [dir.join("Album.flac"), dir.join("Bonus.flac")];
        let plain = sheet(&dir, "Album.cue", "CDImage.wav");
        let repg = sheet(&dir, "Album_RepG.cue", "CDImage.wav");
        assert_eq!(pairs(&images(&files, &[repg, plain])), [pair("Album.flac", "Album.cue")]);
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn a_sheet_alone_with_one_image_takes_it_whatever_the_names() {
        let dir = folder("lone");
        let files = [dir.join("Artist - Album.flac")];
        let plain = sheet(&dir, "Rip.cue", "Range.ape");
        let repg = sheet(&dir, "Rip (ReplayGain).cue", "Range.ape");
        assert_eq!(pairs(&images(&files, &[repg, plain])), [pair("Artist - Album.flac", "Rip.cue")]);
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn two_images_and_no_name_to_go_by_are_no_guess() {
        let dir = folder("two");
        let files = [dir.join("A.flac"), dir.join("B.flac")];
        let s = sheet(&dir, "Rip.cue", "CDImage.wav");
        assert!(images(&files, &[s]).is_empty());
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn a_guess_never_takes_the_image_another_sheet_names() {
        let dir = folder("claimed");
        // "A.cue" is read first, and alone with "One.flac" it would take it; "One.flac" is the
        // other sheet's by name. (Another album: other tracks, or it would pass for a variant.)
        let guess = sheet_at(&dir, "A.cue", "CDImage.wav", "02:00:00");
        let named = sheet(&dir, "Named sheet.cue", "One.flac");
        let sheets = [guess.clone(), named.clone()];
        assert_eq!(pairs(&images(&[dir.join("One.flac")], &sheets)), [pair("One.flac", "Named sheet.cue")]);
        // With a second file, that one is the only one left for the guess.
        let both = [dir.join("One.flac"), dir.join("Two.flac")];
        assert_eq!(pairs(&images(&both, &sheets)), [pair("One.flac", "Named sheet.cue"), pair("Two.flac", "A.cue")]);
        // A sheet named like an image another sheet has goes no further.
        let same_name = sheet(&dir, "One.cue", "CDImage.wav");
        assert_eq!(pairs(&images(&both, &[same_name, named])), [pair("One.flac", "Named sheet.cue")]);
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn a_dsd_file_is_an_image_as_a_pcm_file_is() {
        let dir = folder("dsd");
        let named = sheet(&dir, "Named.cue", "Album.dff");
        assert_eq!(pairs(&images(&[dir.join("Album.dff"), dir.join("Other.flac")], &[named])), [pair("Album.dff", "Named.cue")]);
        let by_stem = sheet(&dir, "Album.cue", "CDImage.wav");
        assert_eq!(pairs(&images(&[dir.join("Album.dsf"), dir.join("Other.flac")], std::slice::from_ref(&by_stem))), [pair("Album.dsf", "Album.cue")]);
        let lone = sheet(&dir, "Rip.cue", "CDImage.wav");
        assert_eq!(pairs(&images(&[dir.join("Image.dff")], std::slice::from_ref(&lone))), [pair("Image.dff", "Rip.cue")]);
        // A DSD file beside a FLAC: two files left, so no guess.
        assert!(images(&[dir.join("Image.dff"), dir.join("Image CD.flac")], &[lone]).is_empty());
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn a_guessed_dsd_image_must_be_long_enough_for_the_sheet() {
        let dir = folder("dsd-length");
        let file = dir.join("Image.dsf");
        crate::dsd::write_dsf(&file, crate::dsd::DSD64, &crate::dsd::modulate(crate::dsd::DSD64, 2, 1.0, |_, _| 0.0)).unwrap();
        let long = sheet_at(&dir, "Rip.cue", "CDImage.wav", "00:02:00");
        assert!(images(std::slice::from_ref(&file), &[long]).is_empty());
        let short = sheet_at(&dir, "Rip.cue", "CDImage.wav", "00:00:30");
        assert_eq!(pairs(&images(std::slice::from_ref(&file), &[short])), [pair("Image.dsf", "Rip.cue")]);
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn a_sacd_image_is_never_taken_for_a_cue_image() {
        let dir = folder("iso");
        // Named, named like the sheet, or alone: it has tracks of its own.
        let named = sheet(&dir, "Named.cue", "Disc.iso");
        assert!(images(&[dir.join("Disc.iso")], &[named]).is_empty());
        let by_stem = sheet(&dir, "Album.cue", "CDImage.wav");
        assert!(images(&[dir.join("Album.iso")], std::slice::from_ref(&by_stem)).is_empty());
        // Named like the sheet but a SACD image: no other file is guessed instead.
        assert!(images(&[dir.join("Album.iso"), dir.join("Other.flac")], std::slice::from_ref(&by_stem)).is_empty());
        let lone = sheet(&dir, "Rip.cue", "CDImage.wav");
        assert!(images(&[dir.join("Disc.iso")], &[lone]).is_empty());
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn a_sheet_of_several_files_goes_by_their_names_alone() {
        let dir = folder("multi");
        let s = dir.join("Other.cue");
        std::fs::write(&s, "FILE \"Side A.flac\" WAVE\n TRACK 01 AUDIO\n  INDEX 01 00:00:00\n TRACK 02 AUDIO\n  INDEX 01 01:00:00\nFILE \"Side B.flac\" WAVE\n TRACK 03 AUDIO\n  INDEX 01 00:00:00\n TRACK 04 AUDIO\n  INDEX 01 01:00:00\n").unwrap();
        let found = images(&[dir.join("Side A.flac"), dir.join("Other.flac")], std::slice::from_ref(&s));
        assert_eq!(found.iter().map(|i| i.file.clone()).collect::<Vec<_>>(), [dir.join("Side A.flac")]);
        // Neither side there: the file named like the sheet, or the only one, isn't taken.
        assert!(images(&[dir.join("Other.flac")], std::slice::from_ref(&s)).is_empty());
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn a_guessed_image_must_be_long_enough_for_the_sheet() {
        let dir = folder("length");
        let file = dir.join("Image.wav");
        crate::decode::tests::ramp_wav(&file, 44_100, 44_100);
        // One second of audio: a track at 2 s isn't in it, one at 0.4 s is.
        let long = sheet_at(&dir, "Rip.cue", "CDImage.wav", "00:02:00");
        assert!(images(std::slice::from_ref(&file), &[long]).is_empty());
        let short = sheet_at(&dir, "Rip.cue", "CDImage.wav", "00:00:30");
        assert_eq!(pairs(&images(std::slice::from_ref(&file), &[short])), [pair("Image.wav", "Rip.cue")]);
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn a_guess_by_the_sheets_own_name_must_be_long_enough_too() {
        let dir = folder("stem-length");
        let file = dir.join("Image.wav");
        crate::decode::tests::ramp_wav(&file, 44_100, 44_100);
        // A second file: only the sheet's name can find the image.
        let files = [file.clone(), dir.join("Bonus.flac")];
        let long = sheet_at(&dir, "Image.cue", "CDImage.wav", "00:02:00");
        assert!(images(&files, &[long]).is_empty());
        let short = sheet_at(&dir, "Image.cue", "CDImage.wav", "00:00:30");
        assert_eq!(pairs(&images(&files, &[short])), [pair("Image.wav", "Image.cue")]);
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn a_file_any_sheet_names_is_never_guessed_even_unsplit() {
        let dir = folder("named-single");
        let one_track = |name: &str, file: &str| {
            let p = dir.join(name);
            std::fs::write(&p, format!("TITLE \"{name}\"\nFILE \"{file}\" WAVE\n TRACK 01 AUDIO\n  INDEX 01 00:00:00\n")).unwrap();
            p
        };
        // A track ripped on its own, its sheet beside a stale album sheet.
        let single = one_track("Single.cue", "Single.wav");
        let stale = sheet(&dir, "Stale.cue", "CDImage.wav");
        assert!(images(&[dir.join("Single.flac")], &[stale.clone(), single.clone()]).is_empty());
        // The album's image beside it is the only file left for the guess.
        let both = [dir.join("Single.flac"), dir.join("Image.flac")];
        assert_eq!(pairs(&images(&both, &[stale, single.clone()])), [pair("Image.flac", "Stale.cue")]);
        // Nor by the sheet's own name.
        let by_stem = sheet(&dir, "Single.cue", "CDImage.wav");
        let other = one_track("Other.cue", "Single.flac");
        assert!(images(&[dir.join("Single.flac"), dir.join("B.flac")], &[by_stem, other]).is_empty());
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn a_file_spelled_otherwise_is_still_the_folders_one_file() {
        let dir = folder("spelling");
        // On disk as one code point per letter; asked about with "й" as "и" + combining breve.
        std::fs::write(dir.join("Гудбай.flac"), b"").unwrap();
        let asked = dir.join("Гудбаи\u{306}.flac");
        sheet(&dir, "Rip.cue", "CDImage.wav");
        let meta = track_meta(&asked, Range { start: 60 * 75, end: None }).unwrap();
        assert_eq!(meta.track_number, Some(2));
        let tracks = expand(vec![asked.clone()]);
        assert_eq!(tracks.len(), 2);
        assert!(tracks.iter().all(|(p, _)| split(p).0 == asked.to_string_lossy()));
        assert_eq!(merge([asked.clone()], [dir.join("Гудбай.flac")]), [asked]);
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn a_folder_named_like_audio_is_not_a_file() {
        let dir = folder("subfolder");
        let file = dir.join("Artist - Album.flac");
        std::fs::write(&file, b"").unwrap();
        std::fs::create_dir(dir.join("Extras.flac")).unwrap();
        sheet(&dir, "Rip.cue", "CDImage.wav");
        assert_eq!(audio_in(&dir), std::slice::from_ref(&file));
        assert!(track_meta(&file, Range { start: 60 * 75, end: None }).is_some());
        assert_eq!(expand(vec![file]).len(), 2);
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn the_player_finds_a_guessed_sheet_and_ignores_another_folders_files() {
        let dir = folder("player");
        let file = dir.join("Artist - Album.flac");
        std::fs::write(&file, b"").unwrap();
        sheet(&dir, "Rip.cue", "CDImage.wav");
        let meta = track_meta(&file, Range { start: 60 * 75, end: None }).unwrap();
        assert_eq!((meta.album.as_deref(), meta.track_number), (Some("Rip.cue"), Some(2)));
        assert_eq!(expand(vec![file.clone()]).len(), 2);
        // A second file in the folder: no guess, whichever file the player or a drop asks about.
        let other = dir.join("Bonus.flac");
        std::fs::write(&other, b"").unwrap();
        assert!(track_meta(&file, Range { start: 60 * 75, end: None }).is_none());
        assert_eq!(expand(vec![file]).len(), 1);
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn a_sheet_whose_file_is_on_disk_guesses_nothing_even_unasked() {
        let dir = folder("on-disk");
        let other = dir.join("Other.flac");
        std::fs::write(&other, b"").unwrap();
        // By its name, by its stem with another extension, and in the subfolder it names.
        std::fs::write(dir.join("CDImage.wav"), b"").unwrap();
        let exact = sheet(&dir, "Rip.cue", "CDImage.wav");
        assert!(images(std::slice::from_ref(&other), std::slice::from_ref(&exact)).is_empty());
        std::fs::remove_file(&exact).unwrap();
        std::fs::remove_file(dir.join("CDImage.wav")).unwrap();
        std::fs::write(dir.join("Album.flac"), b"").unwrap();
        let by_stem = sheet(&dir, "Rip.cue", "Album.wav");
        assert!(images(std::slice::from_ref(&other), std::slice::from_ref(&by_stem)).is_empty());
        std::fs::remove_file(dir.join("Album.flac")).unwrap();
        std::fs::create_dir(dir.join("Disc 1")).unwrap();
        std::fs::write(dir.join("Disc 1/Image.flac"), b"").unwrap();
        let sub = sheet(&dir, "Rip.cue", "Disc 1\\Image.wav");
        assert!(images(std::slice::from_ref(&other), std::slice::from_ref(&sub)).is_empty());
        // A drop of the one file beside it doesn't split it either.
        assert_eq!(expand(vec![other.clone()]).len(), 1);
        // Gone from disk: the only file there is the image again.
        std::fs::remove_dir_all(dir.join("Disc 1")).unwrap();
        assert_eq!(pairs(&images(std::slice::from_ref(&other), &[sub])), [pair("Other.flac", "Rip.cue")]);
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn a_sheet_with_a_data_track_file_is_multi_file() {
        let dir = folder("mixed-mode");
        let s = dir.join("Rip.cue");
        std::fs::write(&s, "FILE \"Data.bin\" BINARY\n TRACK 01 MODE1/2352\n  INDEX 01 00:00:00\nFILE \"CDImage.wav\" WAVE\n TRACK 02 AUDIO\n  INDEX 01 00:00:00\n TRACK 03 AUDIO\n  INDEX 01 01:00:00\n").unwrap();
        let parsed = parse(&std::fs::read(&s).unwrap());
        assert_eq!(parsed.iter().map(|f| f.tracks.len()).collect::<Vec<_>>(), [0, 2]);
        // The audio file isn't there: the folder's only file is not guessed for it.
        assert!(images(&[dir.join("Artist - Album.flac")], std::slice::from_ref(&s)).is_empty());
        // By its name it is found as before.
        assert_eq!(images(&[dir.join("CDImage.wav")], &[s]).len(), 1);
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn files_spelled_alike_stay_apart_when_both_are_listed() {
        let dir = folder("twins");
        let (nfc, nfd) = (dir.join("Гудбай.flac"), dir.join("Гудбаи\u{306}.flac"));
        // Asked in one spelling, listed in the other only: one file (APFS).
        assert_eq!(merge([nfd.clone()], [nfc.clone()]), std::slice::from_ref(&nfd));
        // Listed in both (ext4 keeps two such files): two, whichever one is asked about.
        let mut both = vec![nfc.clone(), nfd.clone()];
        both.sort();
        assert_eq!(merge([nfd.clone()], [nfc.clone(), nfd.clone()]), both);
        assert_eq!(merge([nfc.clone()], [nfc.clone(), nfd.clone()]), both);
        // Each sheet finds the file spelled as it says, and both are split.
        let a = sheet(&dir, "A.cue", "Гудбай.flac");
        let b = sheet_at(&dir, "B.cue", "Гудбаи\u{306}.flac", "02:00:00");
        let found = images(&both, &[a.clone(), b]);
        let file_of = |album: &str| found.iter().find(|i| i.sheet.album.as_deref() == Some(album)).map(|i| i.file.clone());
        assert_eq!((file_of("A.cue"), file_of("B.cue")), (Some(nfc.clone()), Some(nfd.clone())));
        // One of them listed, the sheet spelling the other: still found, in the listed spelling.
        assert_eq!(images(std::slice::from_ref(&nfd), &[a]).iter().map(|i| i.file.clone()).collect::<Vec<_>>(), std::slice::from_ref(&nfd));
        assert_eq!(find_same([nfc.as_path(), nfd.as_path()].into_iter(), &nfd), Some(1));
        assert_eq!(find_same([nfc.as_path()].into_iter(), &nfd), Some(0));
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn playback_measures_only_what_the_scan_had_to() {
        let dir = folder("play-length");
        // One second of audio, too short for a track at 2 s: the scan doesn't split it. The
        // player isn't asked about such a range, and doesn't measure the file it is asked about.
        let short = dir.join("Album.wav");
        crate::decode::tests::ramp_wav(&short, 44_100, 44_100);
        let s = sheet_at(&dir, "Album.cue", "CDImage.wav", "00:02:00");
        assert!(images(std::slice::from_ref(&short), std::slice::from_ref(&s)).is_empty());
        assert!(track_meta(&short, Range { start: 150, end: None }).is_some());
        // A second file named like the sheet, of no length the header tells: the scan passes
        // over the short one to it, and so does the player (which measures the short one).
        let other = dir.join("Album.wv");
        std::fs::write(&other, b"").unwrap();
        let files = audio_in(&dir);
        assert_eq!(pairs(&images(&files, std::slice::from_ref(&s))), [pair("Album.wv", "Album.cue")]);
        assert_eq!(track_meta(&other, Range { start: 150, end: None }).and_then(|m| m.track_number), Some(2));
        std::fs::remove_dir_all(&dir).unwrap();
    }
}
