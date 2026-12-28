//! Music inside zip and rar archives, played from where it is: the listener unpacks nothing.
//!
//! To the library an archive is a folder. A track in one has the path
//! `<archive>/<its path inside>` (`/music/Album.zip/CD1/01 Song.flac`), which queues, playlists
//! and the player pass around like any other; [`split`] turns it back into the archive and the
//! entry. An album ripped to one file with a CUE sheet beside it in the archive is its tracks,
//! as it is on disk (`…/Album.zip/Image.flac#cue:…`).
//!
//! What plays from an archive is what the PCM decoders read from any byte source: FLAC, WAV,
//! AIFF, ALAC and AAC in MP4, MP3, Vorbis, Opus, CAF, MKA. DSD files, APE, WavPack, TTA, DTS
//! and SACD images are read by path and are left out. Encrypted entries can't be read.
//!
//! Zip: stored and deflated entries, zip64. RAR: what `rar-reader` reads, a port of
//! libarchive's readers with nothing of unRAR in it (RAR 2.9 to 4.x and RAR 5, volume sets
//! too; of a RAR 4 solid archive only the first file, RAR 7's own compression not).
//!
//! Nothing is read whole into memory, and an archive is never unpacked to disk as files. An
//! entry stored as it is (how music is mostly packed: it doesn't compress) is read in place.
//! A compressed one unpacks in order only, and a decoder seeks: it is unpacked once by a
//! thread of its own into a [`Spool`], a scratch file with no name that readers seek in, gone
//! with its last reader. A scan reads only as far into an entry as its tags and header go.

use std::collections::{BTreeMap, HashMap, VecDeque};
use std::fs::File;
use std::io::{self, BufReader, Read, Seek, SeekFrom, Write};
use std::path::{MAIN_SEPARATOR, Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Condvar, Mutex, MutexGuard, OnceLock, Weak};

use anyhow::{Context, Result, anyhow, bail};
use symphonia::core::io::MediaSource;

use crate::cue;
use crate::decode::{CoverFallback, Reopen, Track};
use crate::library::{Cover, TrackInfo};

/// The formats played from an archive, by extension (see the module notes).
const PLAYED: [&str; 11] = ["flac", "wav", "aif", "aiff", "m4a", "alac", "mp3", "ogg", "opus", "caf", "mka"];

/// A CUE sheet is text of a few kilobytes, a cover a few megabytes: anything bigger is
/// something else.
const SHEET_LIMIT: u64 = 1 << 20;
const PICTURE_LIMIT: u64 = 16 << 20;

/// The most sheets read in one folder of an archive (an album has one, or one a disc), and
/// what they may weigh together: an archive can hold thousands that unpack to a megabyte each.
const SHEETS_LIMIT: usize = 32;
const SHEETS_BYTES_LIMIT: usize = 4 << 20;

// ---------------------------------------------------------------------------------------------
// Paths
// ---------------------------------------------------------------------------------------------

fn is_separator(c: char) -> bool {
    c == '/' || (cfg!(windows) && c == '\\')
}

fn extension(name: &str) -> String {
    Path::new(name).extension().and_then(|e| e.to_str()).unwrap_or("").to_ascii_lowercase()
}

/// A name an archive has: `x.zip`, `x.rar`. Not a later volume of a rar set (`x.part2.rar`):
/// the set is read from its first.
fn archive_name(name: &str) -> bool {
    let lower = name.to_ascii_lowercase();
    let Some(stem) = lower.strip_suffix(".zip").or_else(|| lower.strip_suffix(".rar")) else { return false };
    if stem.is_empty() {
        return false;
    }
    let later_volume = lower.ends_with(".rar")
        && stem.rsplit_once(".part").is_some_and(|(_, n)| !n.is_empty() && n.bytes().all(|b| b.is_ascii_digit()) && n.parse() != Ok(1u32));
    !later_volume
}

/// A zip or rar archive, by its name (hidden files are not: macOS's `._x.zip` shadows).
pub fn is_archive(p: &Path) -> bool {
    p.file_name().and_then(|n| n.to_str()).is_some_and(|n| !n.starts_with('.') && archive_name(n))
}

/// Every way to read `path` as `<archive>/<path inside>` by its spelling alone (a folder may
/// be named like an archive, and an archive may hold one that is): the archive and the rest.
pub(crate) fn spelled(path: &str) -> impl Iterator<Item = (&str, &str)> {
    path.char_indices().filter(|&(_, c)| is_separator(c)).filter_map(move |(i, _)| {
        let (head, rest) = (&path[..i], &path[i + 1..]);
        let name = head.rsplit(is_separator).next()?;
        (!rest.is_empty() && !name.starts_with('.') && archive_name(name)).then_some((head, rest))
    })
}

/// A library path split into the archive it goes into and the path inside; None for any other
/// path. A folder named like an archive stays a folder: the archive must be a file.
pub fn split(path: &str) -> Option<(&str, &str)> {
    spelled(path).find(|(archive, _)| Path::new(archive).is_file())
}

/// Whether the file at `path`, on disk or in an archive, is there.
pub fn is_there(path: &str) -> bool {
    Path::new(path).is_file() || split(path).is_some_and(|(archive, inside)| listing(Path::new(archive)).is_ok_and(|l| l.find(inside).is_some()))
}

/// The archive a track inside one is read from; any other path as it is.
pub fn file_of(path: &str) -> &str {
    split(path).map_or(path, |(archive, _)| archive)
}

/// The library path of the entry `name` (its path inside, `/` between folders) of `archive`.
fn track_path(archive: &Path, name: &str) -> String {
    let inside = if MAIN_SEPARATOR == '/' { name.to_string() } else { name.replace('/', std::path::MAIN_SEPARATOR_STR) };
    format!("{}{MAIN_SEPARATOR}{inside}", archive.to_string_lossy())
}

/// An entry's name as the archive wrote it, as a path inside with `/` between its folders:
/// None for a name that leads out of the archive (`../x`) or is nothing.
fn clean_name(raw: &str) -> Option<String> {
    let mut parts = Vec::new();
    for part in raw.split(['/', '\\']) {
        match part {
            "" | "." => {}
            ".." => return None,
            p => parts.push(p),
        }
    }
    (!parts.is_empty()).then(|| parts.join("/")).filter(|name| name.len() <= LONGEST_NAME)
}

/// Longer than any file system's path: a name past it was made to take memory (a zip's may have
/// 64 KB, and every track of an image in it repeats it).
const LONGEST_NAME: usize = 4096;

/// Entries a scan passes, as it passes hidden files on disk: dot files (macOS's `._Song.flac`
/// shadows among them) and what macOS adds to the zips it makes.
fn hidden(name: &str) -> bool {
    name.split('/').any(|p| p.starts_with('.') || p == "__MACOSX")
}

fn dir_of(name: &str) -> &str {
    name.rsplit_once('/').map_or("", |(d, _)| d)
}

fn base_name(name: &str) -> &str {
    name.rsplit_once('/').map_or(name, |(_, n)| n)
}

fn plays(name: &str) -> bool {
    PLAYED.contains(&extension(name).as_str())
}

// ---------------------------------------------------------------------------------------------
// What an archive holds
// ---------------------------------------------------------------------------------------------

/// A file in an archive.
struct Entry {
    /// Its path inside, `/` between folders.
    name: String,
    /// Unpacked.
    size: u64,
    data: Data,
}

/// Where an entry's bytes are.
#[derive(Clone, Copy)]
enum Data {
    /// `header`: where its local header starts. `method`: 0 stored, 8 deflated.
    Zip { header: u64, packed: u64, method: u16, encrypted: bool },
    /// `index`: its place among `rar_reader`'s entries. `refused`: packed in a way it doesn't read.
    Rar { index: usize, encrypted: bool, refused: Option<&'static str> },
}

/// An archive's files, as they were when it had this size and time.
struct Listing {
    path: PathBuf,
    stamp: (u64, u64),
    entries: Vec<Entry>,
}

fn stamp_of(m: &std::fs::Metadata) -> (u64, u64) {
    let mtime = m.modified().ok().and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok()).map_or(0, |d| d.as_secs());
    (m.len(), mtime)
}

/// The archive at `path` listed: read from it, unless it was a moment ago and hasn't changed
/// since (a track opening asks several times: for its bytes, its sheet, its cover).
fn listing(path: &Path) -> Result<Arc<Listing>> {
    static RECENT: Mutex<VecDeque<Arc<Listing>>> = Mutex::new(VecDeque::new());
    let meta = std::fs::metadata(path).with_context(|| format!("open {}", path.display()))?;
    let stamp = stamp_of(&meta);
    if let Some(l) = lock(&RECENT).iter().find(|l| l.path == path && l.stamp == stamp) {
        return Ok(l.clone());
    }
    let mut f = File::open(path).with_context(|| format!("open {}", path.display()))?;
    let mut magic = [0u8; 4];
    let got = f.read(&mut magic).unwrap_or(0);
    // By what it starts with (archives get renamed), else by its name (one with a
    // self-extractor in front starts as a program).
    let rar = match &magic[..got] {
        b"Rar!" => true,
        [b'P', b'K', ..] => false,
        _ => extension(&path.to_string_lossy()) == "rar",
    };
    let mut entries = if rar { list_rar(path) } else { list_zip(&mut f, meta.len()) }.with_context(|| format!("read {}", path.display()))?;
    // A name listed twice (a file put into the archive again, or two spellings of one path) is
    // one file here, the last one, as unpacking would leave it: every entry has a path of its
    // own in the library, and opens as what it was listed as.
    let mut last: HashMap<&str, usize> = HashMap::new();
    for (i, e) in entries.iter().enumerate() {
        last.insert(&e.name, i);
    }
    if last.len() < entries.len() {
        let keep: Vec<bool> = entries.iter().enumerate().map(|(i, e)| last[e.name.as_str()] == i).collect();
        drop(last);
        let mut keep = keep.into_iter();
        entries.retain(|_| keep.next().unwrap_or(true));
    }
    let l = Arc::new(Listing { path: path.to_path_buf(), stamp, entries });
    let mut recent = lock(&RECENT);
    recent.retain(|r| r.path != path);
    recent.push_back(l.clone());
    while recent.len() > 4 {
        recent.pop_front();
    }
    Ok(l)
}

fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|e| e.into_inner())
}

// ---- zip ----

fn le16(b: &[u8], at: usize) -> u64 {
    u16::from_le_bytes([b[at], b[at + 1]]) as u64
}

fn le32(b: &[u8], at: usize) -> u64 {
    u32::from_le_bytes([b[at], b[at + 1], b[at + 2], b[at + 3]]) as u64
}

fn le64(b: &[u8], at: usize) -> u64 {
    u64::from_le_bytes(b[at..at + 8].try_into().unwrap())
}

fn read_at(f: &mut File, at: u64, buf: &mut [u8]) -> io::Result<()> {
    f.seek(SeekFrom::Start(at))?;
    f.read_exact(buf)
}

/// The most a zip's directory may weigh and list: far beyond any album, and nothing that
/// says otherwise is believed.
const ZIP_DIRECTORY_LIMIT: u64 = 256 << 20;
const ZIP_ENTRIES_LIMIT: u64 = 1_000_000;

/// The files a zip archive lists in its central directory (the directory is what counts: the
/// headers before each file may lack its size). `len`: the archive's.
fn list_zip(f: &mut File, len: u64) -> Result<Vec<Entry>> {
    const END: [u8; 4] = [b'P', b'K', 5, 6];
    const END64: [u8; 4] = [b'P', b'K', 6, 6];
    const LOCATOR64: [u8; 4] = [b'P', b'K', 6, 7];
    const FILE: [u8; 4] = [b'P', b'K', 1, 2];
    // The end record is the last thing in the file but for a comment of at most 64 KiB.
    let tail_len = len.min(22 + 0xFFFF);
    let tail_at = len - tail_len;
    let mut tail = vec![0u8; tail_len as usize];
    read_at(f, tail_at, &mut tail)?;
    let end = (0..tail.len().saturating_sub(21))
        .rev()
        .find(|&i| tail[i..i + 4] == END && i + 22 + le16(&tail, i + 20) as usize <= tail.len())
        .ok_or_else(|| anyhow!("not a zip archive"))?;
    let end_at = tail_at + end as u64;
    let (mut count, mut size, mut at) = (le16(&tail, end + 10), le32(&tail, end + 12), le32(&tail, end + 16));
    // Where the directory ends.
    let mut after = end_at;
    // Zip64: the real numbers are in a record of their own, which a locator before the end
    // record points at.
    if end >= 20 && tail[end - 20..end - 16] == LOCATOR64 {
        let said = le64(&tail, end - 12);
        // (Where the locator says, else right before it: an archive with something in front
        // of it has every place shifted.)
        for record_at in [Some(said), (end_at - 20).checked_sub(56)].into_iter().flatten() {
            let mut record = [0u8; 56];
            if record_at.checked_add(56).is_some_and(|e| e <= len) && read_at(f, record_at, &mut record).is_ok() && record[..4] == END64 {
                (count, size, at, after) = (le64(&record, 32), le64(&record, 40), le64(&record, 48), record_at);
                break;
            }
        }
    }
    if size > ZIP_DIRECTORY_LIMIT || count > ZIP_ENTRIES_LIMIT {
        bail!("too much in this zip archive");
    }
    if size > len {
        bail!("a damaged zip archive: its list of files is bigger than it is");
    }
    // An archive with something in front of it (a self-extractor) counts its places from its
    // own start: the directory ends where it ends, so it starts `size` before that.
    let mut shift = after.checked_sub(size).and_then(|s| s.checked_sub(at)).unwrap_or(0);
    let mut dir = vec![0u8; size as usize];
    let read = |f: &mut File, shift: u64, dir: &mut [u8]| {
        at.checked_add(shift).is_some_and(|a| a.checked_add(size).is_some_and(|e| e <= len) && read_at(f, a, dir).is_ok())
            && (dir.len() < 4 || dir[..4] == FILE)
    };
    if !read(f, shift, &mut dir) {
        shift = 0;
        if !read(f, 0, &mut dir) {
            bail!("a damaged zip archive: its list of files isn't where it says");
        }
    }
    let mut entries = Vec::new();
    let mut p = 0usize;
    // (To the directory's end, not by the count: past 65 535 files some writers wrap it.)
    while dir.len() >= p + 46 && dir[p..p + 4] == FILE {
        let (flags, method) = (le16(&dir, p + 8), le16(&dir, p + 10) as u16);
        let (mut packed, mut unpacked, mut header) = (le32(&dir, p + 20), le32(&dir, p + 24), le32(&dir, p + 42));
        let (n, m, k) = (le16(&dir, p + 28) as usize, le16(&dir, p + 30) as usize, le16(&dir, p + 32) as usize);
        let Some(fields) = dir.get(p + 46..p + 46 + n + m) else { break };
        let (raw, extra) = fields.split_at(n);
        p += 46 + n + m + k;
        // The fields after the name: sizes too big for the header's 32 bits, and the name in
        // Unicode for readers that take the header's as the system's code page.
        let mut unicode = None;
        let mut x = 0;
        while x + 4 <= extra.len() {
            let (id, len) = (le16(extra, x), le16(extra, x + 2) as usize);
            let Some(body) = extra.get(x + 4..x + 4 + len) else { break };
            x += 4 + len;
            match id {
                0x0001 => {
                    let mut b = body;
                    for field in [&mut unpacked, &mut packed, &mut header] {
                        if *field == 0xFFFF_FFFF && b.len() >= 8 {
                            *field = le64(b, 0);
                            b = &b[8..];
                        }
                    }
                }
                // (Good only for the name it was written for: its checksum is in it.)
                0x7075 if body.len() > 5 && body[0] == 1 && le32(body, 1) == crc32(raw) as u64 => unicode = std::str::from_utf8(&body[5..]).ok(),
                _ => {}
            }
        }
        // A folder is listed as an entry with a slash at its end.
        if matches!(raw.last(), Some(b'/' | b'\\') | None) {
            continue;
        }
        let name = unicode.map_or_else(|| zip_name(raw, flags & 0x800 != 0), str::to_string);
        let (Some(name), Some(header)) = (clean_name(&name), header.checked_add(shift)) else { continue };
        // (Counted here too: the count the archive gives isn't what the loop goes by.)
        if entries.len() as u64 >= ZIP_ENTRIES_LIMIT {
            bail!("too much in this zip archive");
        }
        entries.push(Entry { name, size: unpacked, data: Data::Zip { header, packed, method, encrypted: flags & 1 != 0 } });
    }
    Ok(entries)
}

/// CRC-32 as zip counts it (of names only here: a few bytes).
fn crc32(data: &[u8]) -> u32 {
    let mut c = !0u32;
    for &b in data {
        c ^= b as u32;
        for _ in 0..8 {
            c = (c >> 1) ^ (0xEDB8_8320 & 0u32.wrapping_sub(c & 1));
        }
    }
    !c
}

/// A zip entry's name as text. `utf8`: the archive says it is UTF-8. Otherwise it is in the
/// code page of the computer that made the archive, which the archive doesn't name: UTF-8 if
/// it reads as such (what macOS writes without saying), else the DOS code page for Cyrillic
/// (866: what Windows in Russian writes) when the bytes look like Cyrillic words, else the
/// one zip was born with (437).
fn zip_name(raw: &[u8], utf8: bool) -> String {
    if utf8 || raw.is_ascii() {
        return String::from_utf8_lossy(raw).into_owned();
    }
    if let Ok(s) = std::str::from_utf8(raw) {
        return s.to_string();
    }
    // Cyrillic letters in 866 (Ё and ё among them). Written in a Western language, a name has
    // an accented letter here and there between plain ones; in Russian, runs of them.
    let letter = |b: u8| matches!(b, 0x80..=0xAF | 0xE0..=0xF1);
    let cyrillic = raw.iter().all(|&b| b < 0x80 || letter(b)) && raw.windows(2).any(|w| letter(w[0]) && letter(w[1]));
    if cyrillic {
        return encoding_rs::IBM866.decode_without_bom_handling(raw).0.into_owned();
    }
    let high: Vec<char> = CP437_HIGH.chars().collect();
    raw.iter().map(|&b| if b < 0x80 { b as char } else { high[b as usize - 0x80] }).collect()
}

/// Code page 437, its upper half.
const CP437_HIGH: &str = "ÇüéâäàåçêëèïîìÄÅÉæÆôöòûùÿÖÜ¢£¥₧ƒáíóúñÑªº¿⌐¬½¼¡«»░▒▓│┤╡╢╖╕╣║╗╝╜╛┐└┴┬├─┼╞╟╚╔╩╦╠═╬╧╨╤╥╙╘╒╓╫╪┘┌█▄▌▐▀αßΓπΣσµτΦΘΩδ∞φε∩≡±≥≤⌠⌡÷≈°∙·√ⁿ²■\u{a0}";

/// Where a zip entry's bytes start: after its local header, whose name and extra fields may
/// be longer than the directory's.
fn zip_data_start(f: &mut File, header: u64) -> Result<u64> {
    let mut h = [0u8; 30];
    read_at(f, header, &mut h).context("a damaged zip archive")?;
    if h[..4] != [b'P', b'K', 3, 4] {
        bail!("a damaged zip archive: no file where it says");
    }
    Ok(header + 30 + le16(&h, 26) + le16(&h, 28))
}

// ---- rar ----

/// What a rar archive may ask of the reader: `rar_reader`'s bounds for archives it doesn't
/// trust, with less memory for the decoder (a phone has less; RAR 5's usual dictionary is
/// 32 MiB, and one up to 256 MiB is still read).
fn rar_limits() -> rar_reader::Limits {
    let mut l = rar_reader::Limits::default();
    l.max_memory = 288 << 20;
    l
}

fn list_rar(path: &Path) -> Result<Vec<Entry>> {
    let a = rar_reader::Archive::open_path(path, rar_limits()).map_err(|e| anyhow!("{e}"))?;
    let rar4 = a.format() == rar_reader::Format::Rar4;
    Ok(a.entries()
        .iter()
        .enumerate()
        .filter(|(_, e)| e.is_file())
        .filter_map(|(index, e)| Some(Entry { name: clean_name(&e.name)?, size: e.size, data: Data::Rar { index, encrypted: e.encrypted, refused: rar_refuses(rar4, e.method, e.solid, e.unpack_version) } }))
        .collect())
}

/// What `rar_reader` doesn't unpack, told from a file's header: the rules of its `extract`, so
/// that a queue leaves such files out instead of stopping at them.
fn rar_refuses(rar4: bool, method: rar_reader::Method, solid: bool, version: u8) -> Option<&'static str> {
    match method {
        rar_reader::Method::Store => None,
        rar_reader::Method::Unknown(_) => Some("unknown method"),
        _ if rar4 && solid => Some("a solid RAR 4 archive: only its first file is"),
        _ if rar4 && version < 29 => Some("RAR before 2.9"),
        _ if !rar4 && version != 50 => Some("RAR 7"),
        _ => None,
    }
}

/// How many rar entries unpack at once: each holds its dictionary, and a scan runs on every
/// core.
const RAR_AT_ONCE: usize = 2;

/// A turn at unpacking a rar entry (see [`RAR_AT_ONCE`]), held until dropped.
struct RarTurn;

static RAR_TURNS: (Mutex<usize>, Condvar) = (Mutex::new(0), Condvar::new());

impl RarTurn {
    fn take() -> Self {
        let mut busy = lock(&RAR_TURNS.0);
        while *busy >= RAR_AT_ONCE {
            busy = RAR_TURNS.1.wait(busy).unwrap_or_else(|e| e.into_inner());
        }
        *busy += 1;
        RarTurn
    }
}

impl Drop for RarTurn {
    fn drop(&mut self) {
        *lock(&RAR_TURNS.0) -= 1;
        RAR_TURNS.1.notify_one();
    }
}

// ---------------------------------------------------------------------------------------------
// Reading an entry
// ---------------------------------------------------------------------------------------------

/// A part of a file read as a file of its own: an entry stored as it is.
struct Window {
    file: File,
    start: u64,
    len: u64,
    pos: u64,
}

impl Window {
    fn new(mut file: File, start: u64, len: u64) -> io::Result<Self> {
        file.seek(SeekFrom::Start(start))?;
        Ok(Self { file, start, len, pos: 0 })
    }
}

impl Read for Window {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        let left = self.len.saturating_sub(self.pos);
        let n = buf.len().min(usize::try_from(left).unwrap_or(usize::MAX));
        if n == 0 {
            return Ok(0);
        }
        let n = self.file.read(&mut buf[..n])?;
        self.pos += n as u64;
        Ok(n)
    }
}

/// Where a seek in something `len` long, now at `pos`, leads.
fn sought(to: SeekFrom, pos: u64, len: u64) -> io::Result<u64> {
    match to {
        SeekFrom::Start(n) => Some(n),
        SeekFrom::Current(d) => pos.checked_add_signed(d),
        SeekFrom::End(d) => len.checked_add_signed(d),
    }
    .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidInput, "a seek to before the start"))
}

impl Seek for Window {
    fn seek(&mut self, to: SeekFrom) -> io::Result<u64> {
        let pos = sought(to, self.pos, self.len)?;
        self.file.seek(SeekFrom::Start(self.start.saturating_add(pos)))?;
        self.pos = pos;
        Ok(pos)
    }
}

impl MediaSource for Window {
    fn is_seekable(&self) -> bool {
        true
    }
    fn byte_len(&self) -> Option<u64> {
        Some(self.len)
    }
}

/// Up to this much of an unpacked entry is kept in memory (a scan's look at a file's tags
/// stays there); more goes to a scratch file.
const SPILL: usize = 4 << 20;

/// How far past what was asked for an entry unpacks when only its start is wanted (a scan).
const AHEAD: u64 = 256 << 10;

/// The most a compressed entry may unpack to. What an archive says about its files isn't
/// trusted: a few kilobytes of deflate can say they are terabytes, and would fill the phone
/// with a scratch file. Music is under this (a WAV can't be bigger), and what an entry
/// unpacks to never goes past the size its archive gives it (see [`SpoolWriter`]).
const SPOOL_LIMIT: u64 = 4 << 30;

/// Deflate at its best packs 1032 bytes into one: an entry said to unpack to more than that
/// is not what it says.
const DEFLATE_BEST: u64 = 1032;

/// What makes a spool one entry's: the archive, its size and time, the entry.
type SpoolKey = (PathBuf, (u64, u64), usize);

/// An entry that unpacks in order only, being unpacked by a thread of its own to where every
/// reader of it can read again and seek: see the module notes.
struct Spool {
    key: SpoolKey,
    /// The entry's size unpacked.
    len: u64,
    state: Mutex<Spooled>,
    /// More is unpacked, or no more will be.
    more: Condvar,
    /// More is wanted, or none is any longer.
    wanted: Condvar,
}

struct Spooled {
    store: Store,
    /// Unpacked so far.
    have: u64,
    /// Unpack up to here, and wait.
    want: u64,
    readers: usize,
    /// How unpacking ended, once it has: Ok when all of it is here.
    end: Option<Result<(), String>>,
}

enum Store {
    Memory(Vec<u8>),
    Disk(Scratch),
}

impl Store {
    /// Put `data` at `at`, where what is kept ends.
    fn append(&mut self, at: u64, data: &[u8]) -> io::Result<()> {
        if let Store::Memory(v) = self {
            if v.len() + data.len() <= SPILL {
                v.extend_from_slice(data);
                return Ok(());
            }
            let mut scratch = Scratch::new()?;
            scratch.file.write_all(v)?;
            scratch.file.write_all(data)?;
            *self = Store::Disk(scratch);
            return Ok(());
        }
        let Store::Disk(s) = self else { return Ok(()) };
        s.file.seek(SeekFrom::Start(at))?;
        s.file.write_all(data)
    }

    fn read(&mut self, at: u64, buf: &mut [u8]) -> io::Result<()> {
        match self {
            Store::Memory(v) => {
                let at = at as usize;
                buf.copy_from_slice(&v[at..at + buf.len()]);
                Ok(())
            }
            Store::Disk(s) => {
                s.file.seek(SeekFrom::Start(at))?;
                s.file.read_exact(buf)
            }
        }
    }
}

/// Where scratch files are made (see [`keep_scratch_in`]).
static SCRATCH_DIR: OnceLock<PathBuf> = OnceLock::new();

const SCRATCH_PREFIX: &str = "bitspring-unpack-";

/// Make the scratch files of compressed entries in `dir` (the app's cache folder: on a phone
/// the system's temporary folder isn't the app's to write in). Files left there by a run that
/// was killed are removed.
pub fn keep_scratch_in(dir: PathBuf) {
    if let Ok(entries) = std::fs::read_dir(&dir) {
        for e in entries.flatten() {
            if e.file_name().to_string_lossy().starts_with(SCRATCH_PREFIX) {
                let _ = std::fs::remove_file(e.path());
            }
        }
    }
    let _ = SCRATCH_DIR.set(dir);
}

/// A file to keep an unpacked entry in while it plays. It has no name where the system lets
/// an open file lose its name (so nothing is left behind whatever happens to the app); where
/// it can't, the name goes with the file.
struct Scratch {
    file: File,
    named: Option<PathBuf>,
}

impl Scratch {
    fn new() -> io::Result<Self> {
        static NEXT: AtomicU64 = AtomicU64::new(0);
        let dir = SCRATCH_DIR.get().cloned().unwrap_or_else(std::env::temp_dir);
        std::fs::create_dir_all(&dir)?;
        let path = dir.join(format!("{SCRATCH_PREFIX}{}-{}", std::process::id(), NEXT.fetch_add(1, Ordering::Relaxed)));
        let file = File::options().read(true).write(true).create_new(true).open(&path)?;
        let named = std::fs::remove_file(&path).is_err().then_some(path);
        Ok(Self { file, named })
    }
}

impl Drop for Scratch {
    fn drop(&mut self) {
        if let Some(p) = &self.named {
            let _ = std::fs::remove_file(p);
        }
    }
}

/// One reader of a [`Spool`], at its own place in the entry.
struct SpoolReader {
    spool: Arc<Spool>,
    pos: u64,
}

impl Read for SpoolReader {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        let spool = &*self.spool;
        if buf.is_empty() {
            return Ok(0);
        }
        let mut s = lock(&spool.state);
        let want = (self.pos + buf.len() as u64).saturating_add(AHEAD);
        if s.want < want {
            s.want = want;
            spool.wanted.notify_all();
        }
        // (At the entry's end too: it is the end only once the unpacker says all of it was
        // good. A rar's checksum is looked at after its last byte.)
        while s.have <= self.pos || self.pos >= spool.len {
            match &s.end {
                Some(Ok(())) => return Ok(0),
                Some(Err(e)) => return Err(io::Error::other(e.clone())),
                None => s = spool.more.wait(s).unwrap_or_else(|e| e.into_inner()),
            }
        }
        let n = buf.len().min(usize::try_from(s.have - self.pos).unwrap_or(usize::MAX));
        s.store.read(self.pos, &mut buf[..n])?;
        self.pos += n as u64;
        Ok(n)
    }
}

impl Seek for SpoolReader {
    fn seek(&mut self, to: SeekFrom) -> io::Result<u64> {
        self.pos = sought(to, self.pos, self.spool.len)?;
        Ok(self.pos)
    }
}

impl MediaSource for SpoolReader {
    fn is_seekable(&self) -> bool {
        true
    }
    fn byte_len(&self) -> Option<u64> {
        Some(self.spool.len)
    }
}

impl Drop for SpoolReader {
    fn drop(&mut self) {
        let mut s = lock(&self.spool.state);
        s.readers -= 1;
        // Nobody reads it: unpacking stops where it is, for good.
        if s.readers == 0 && s.end.is_none() {
            s.end = Some(Err("nobody reads it any more".into()));
            self.spool.wanted.notify_all();
        }
    }
}

/// What the unpacking thread writes into: the spool's end, as far as is wanted.
struct SpoolWriter<'a>(&'a Spool);

impl Write for SpoolWriter<'_> {
    fn write(&mut self, data: &[u8]) -> io::Result<usize> {
        let spool = self.0;
        let mut s = lock(&spool.state);
        loop {
            if s.end.is_some() {
                return Err(io::ErrorKind::BrokenPipe.into());
            }
            if s.have < s.want {
                break;
            }
            s = spool.wanted.wait(s).unwrap_or_else(|e| e.into_inner());
        }
        let room = spool.len - s.have;
        if room == 0 && !data.is_empty() {
            return Err(io::Error::other("more in it than the archive says"));
        }
        // (In pieces: readers get a turn between them.)
        let n = data.len().min(usize::try_from(room).unwrap_or(usize::MAX)).min(256 << 10);
        let at = s.have;
        s.store.append(at, &data[..n])?;
        s.have += n as u64;
        drop(s);
        spool.more.notify_all();
        Ok(n)
    }

    fn flush(&mut self) -> io::Result<()> {
        Ok(())
    }
}

/// The spools being read, and the last few read (a track opens its entry again for a far
/// seek, and each track of an image in an archive opens the image).
static SPOOLS: Mutex<(Vec<Weak<Spool>>, VecDeque<Arc<Spool>>)> = Mutex::new((Vec::new(), VecDeque::new()));

const SPOOLS_KEPT: usize = 2;

/// The most the kept spools hold together, the newest aside (it is the one in use): a kept
/// album image is a scratch file of its size, and a phone may not have room for two.
const SPOOLS_KEPT_BYTES: u64 = 256 << 20;

/// A reader of the entry `key` names, `len` unpacked, which `unpack` writes out from its
/// start: of the spool it is in already, else of a new one. `whole`: unpack all of it now (to
/// play it); otherwise only as far as is read (a scan's look at the tags).
fn spool(key: SpoolKey, len: u64, whole: bool, unpack: impl FnOnce(&mut dyn Write) -> Result<(), String> + Send + 'static) -> io::Result<SpoolReader> {
    let mut spools = lock(&SPOOLS);
    let (live, kept) = &mut *spools;
    live.retain(|w| w.strong_count() > 0);
    let mut joined = None;
    for spool in live.iter().filter_map(Weak::upgrade) {
        if spool.key != key {
            continue;
        }
        let mut s = lock(&spool.state);
        // (One that stopped short is of no use to a new reader.)
        if matches!(s.end, Some(Err(_))) {
            continue;
        }
        s.readers += 1;
        if whole && s.want != u64::MAX {
            s.want = u64::MAX;
            spool.wanted.notify_all();
        }
        drop(s);
        joined = Some(spool);
        break;
    }
    let spool = match joined {
        Some(s) => s,
        None => {
            let s = Arc::new(Spool {
                key,
                len,
                state: Mutex::new(Spooled { store: Store::Memory(Vec::new()), have: 0, want: if whole { u64::MAX } else { AHEAD }, readers: 1, end: None }),
                more: Condvar::new(),
                wanted: Condvar::new(),
            });
            live.push(Arc::downgrade(&s));
            let theirs = s.clone();
            let started = std::thread::Builder::new().name("hifi-unpack".into()).spawn(move || {
                // However the thread ends (a panic in a decoder too), readers are told.
                struct End<'a>(&'a Spool, Result<(), String>);
                impl Drop for End<'_> {
                    fn drop(&mut self) {
                        let mut s = lock(&self.0.state);
                        if s.end.is_none() {
                            s.end = Some(std::mem::replace(&mut self.1, Ok(())));
                        }
                        drop(s);
                        self.0.more.notify_all();
                    }
                }
                let mut end = End(&theirs, Err("unpacking stopped".into()));
                let done = unpack(&mut SpoolWriter(&theirs));
                let have = lock(&theirs.state).have;
                end.1 = match done {
                    Ok(()) if have == theirs.len => Ok(()),
                    Ok(()) => Err("less in it than the archive says".into()),
                    Err(e) => Err(e),
                };
            });
            if let Err(e) = started {
                lock(&s.state).end = Some(Err(e.to_string()));
                return Err(e);
            }
            s
        }
    };
    kept.retain(|k| !Arc::ptr_eq(k, &spool) && !matches!(lock(&k.state).end, Some(Err(_))));
    kept.push_back(spool.clone());
    while kept.len() > SPOOLS_KEPT || (kept.len() > 1 && kept.iter().map(|k| k.len).sum::<u64>() > SPOOLS_KEPT_BYTES) {
        kept.pop_front();
    }
    Ok(SpoolReader { spool, pos: 0 })
}

/// Write out the deflated bytes at `start` of the zip at `path`, `packed` long.
fn inflate(path: &Path, start: u64, packed: u64, out: &mut dyn Write) -> io::Result<()> {
    let packed = Window::new(File::open(path)?, start, packed)?;
    let mut unpacked = flate2::read::DeflateDecoder::new(BufReader::with_capacity(64 << 10, packed));
    let mut buf = vec![0u8; 128 << 10];
    loop {
        match unpacked.read(&mut buf) {
            Ok(0) => return Ok(()),
            Ok(n) => out.write_all(&buf[..n])?,
            Err(e) if e.kind() == io::ErrorKind::Interrupted => {}
            Err(e) => return Err(e),
        }
    }
}

impl Listing {
    fn find(&self, inside: &str) -> Option<usize> {
        let name = if MAIN_SEPARATOR == '/' { std::borrow::Cow::Borrowed(inside) } else { std::borrow::Cow::Owned(inside.replace(MAIN_SEPARATOR, "/")) };
        self.entries.iter().position(|e| e.name == *name)
    }

    /// The entries in the same folder of the archive as entry `i`, itself among them, less
    /// the hidden ones.
    fn beside(&self, i: usize) -> Vec<usize> {
        let dir = dir_of(&self.entries[i].name);
        (0..self.entries.len()).filter(|&j| dir_of(&self.entries[j].name) == dir && !hidden(&self.entries[j].name)).collect()
    }

    /// Why entry `i` can't be read, as far as the archive's own list of files says.
    fn readable(&self, i: usize) -> Result<()> {
        let e = &self.entries[i];
        match e.data {
            Data::Zip { encrypted: true, .. } | Data::Rar { encrypted: true, .. } => bail!("it is encrypted: a password-protected archive can't be read"),
            Data::Rar { refused: Some(why), .. } => bail!("packed in a way that isn't read ({why})"),
            // (Stored: as long packed as not.)
            Data::Zip { packed, method: 0, .. } if packed != e.size => bail!("a damaged zip archive: a file in it isn't where it says"),
            Data::Zip { method: 0, .. } => Ok(()),
            Data::Zip { method: 8, .. } | Data::Rar { .. } if e.size > SPOOL_LIMIT => {
                bail!("too big to play from a compressed archive ({} GB): unpack it first", e.size >> 30)
            }
            Data::Zip { packed, method: 8, .. } if e.size > packed.saturating_mul(DEFLATE_BEST).saturating_add(64) => {
                bail!("a damaged zip archive: a file in it can't be as big as it says")
            }
            Data::Zip { method: 8, .. } | Data::Rar { .. } => Ok(()),
            Data::Zip { method, .. } => bail!("packed in a way that isn't read (zip method {method})"),
        }
    }

    /// Entry `i`'s bytes, to read and seek in. `whole`: all of it will be read (it plays);
    /// otherwise its start (see [`spool`]).
    fn source(&self, i: usize, whole: bool) -> Result<Box<dyn MediaSource>> {
        self.readable(i)?;
        let e = &self.entries[i];
        let key = || (self.path.clone(), self.stamp, i);
        Ok(match e.data {
            Data::Zip { header, method: 0, .. } => {
                let mut f = File::open(&self.path)?;
                let start = zip_data_start(&mut f, header)?;
                // (All of it inside the archive. Otherwise a reader would be given what follows
                // it there.)
                if start.checked_add(e.size).is_none_or(|end| end > self.stamp.0) {
                    bail!("a damaged zip archive: a file in it isn't where it says");
                }
                Box::new(Window::new(f, start, e.size)?)
            }
            Data::Zip { header, packed, .. } => {
                let start = zip_data_start(&mut File::open(&self.path)?, header)?;
                let path = self.path.clone();
                Box::new(spool(key(), e.size, whole, move |out| inflate(&path, start, packed, out).map_err(|e| e.to_string()))?)
            }
            Data::Rar { index, .. } => {
                let path = self.path.clone();
                Box::new(spool(key(), e.size, whole, move |out| {
                    let _turn = RarTurn::take();
                    let mut a = rar_reader::Archive::open_path(&path, rar_limits()).map_err(|e| e.to_string())?;
                    a.extract(index, out).map(drop).map_err(|e| e.to_string())
                })?)
            }
        })
    }

    /// All of entry `i`, if it is no bigger than `limit`.
    fn read(&self, i: usize, limit: u64) -> Result<Vec<u8>> {
        let size = self.entries[i].size;
        if size > limit {
            bail!("too big");
        }
        let mut bytes = Vec::with_capacity(size as usize);
        self.source(i, true)?.read_to_end(&mut bytes)?;
        Ok(bytes)
    }

    /// The images among the entries `here` (one folder's) that a sheet there splits into
    /// tracks, each with its sheet: found as [`cue::images_listed`] finds them.
    fn images(&self, here: &[usize]) -> HashMap<usize, cue::CueFile> {
        let name = |i: usize| base_name(&self.entries[i].name);
        let mut sheets: Vec<(String, Vec<u8>)> = Vec::new();
        let mut weight = 0;
        for &i in here.iter().filter(|&&i| cue::is_sheet(Path::new(name(i)))).take(SHEETS_LIMIT) {
            let Ok(text) = self.read(i, SHEET_LIMIT) else { continue };
            weight += text.len();
            if weight > SHEETS_BYTES_LIMIT {
                break;
            }
            sheets.push((name(i).to_string(), text));
        }
        if sheets.is_empty() {
            return HashMap::new();
        }
        // Every audio file there, the ones that don't play from an archive too: a sheet
        // names its own file, and one for an image that isn't played here must not be taken
        // for the sheet of a file that is.
        let audio: Vec<usize> = here.iter().copied().filter(|&i| crate::library::is_audio(Path::new(name(i)))).collect();
        let names: Vec<String> = audio.iter().map(|&i| name(i).to_string()).collect();
        let of = |n: &str| audio.iter().copied().find(|&i| name(i) == n);
        let seconds = |n: &str| {
            let i = of(n).filter(|_| plays(n))?;
            crate::library::source_header_duration(self.source(i, false).ok()?, Some(&extension(n)))
        };
        cue::images_listed(&names, &sheets, &seconds).into_iter().filter(|(n, _)| plays(n)).filter_map(|(n, sheet)| Some((of(&n)?, sheet))).collect()
    }

    /// The cover picture among the entries `here` (one folder's), as
    /// [`crate::library::folder_image`] picks one on disk.
    fn picture(&self, here: &[usize]) -> Option<Cover> {
        let names: Vec<String> = here.iter().map(|&i| base_name(&self.entries[i].name).to_string()).collect();
        let i = here[crate::library::pick_folder_image(&names)?];
        let bytes = self.read(i, PICTURE_LIMIT).ok()?;
        let mime = if extension(&self.entries[i].name) == "png" { "image/png" } else { "image/jpeg" };
        Some((mime.to_string(), bytes))
    }

    /// Entry `i` as a library entry at `path`, with the picture inside it, read as
    /// [`crate::library::scan_file`] reads a file. `size`, `mtime`: the archive's.
    fn scan_entry(&self, i: usize, path: &str, size: u64, mtime: u64) -> Result<(TrackInfo, Option<Cover>)> {
        let source = self.source(i, false)?;
        // (A second reader, taken while the first one lives: a compressed entry then unpacks
        // once for both looks at its start.)
        let again = self.source(i, false).ok();
        let (mut info, cover) = crate::library::scan_source(source, Path::new(path), size, mtime, false)?;
        // DTS hidden in 16-bit PCM (DTS-CD): listed as what it decodes to.
        if crate::dts::may_hide_dts(info.sample_rate, info.channels, info.bits, !info.lossless)
            && let Some(found) = again.and_then(|s| crate::dts::sniff_source(s, &extension(path), info.sample_rate))
        {
            info.is_dts_cd(&found);
        }
        Ok((info, cover))
    }
}

// ---------------------------------------------------------------------------------------------
// The library and the player
// ---------------------------------------------------------------------------------------------

/// What a scan made of an archive.
#[derive(Default)]
pub(crate) struct Scanned {
    pub tracks: Vec<TrackInfo>,
    /// Entries that couldn't be read, with the reason.
    pub failed: Vec<(String, String)>,
}

/// The tracks in `archive` (`size`, `mtime`: its stamp, which its tracks carry), less what is
/// under a `skip` folder: the archive as a folder, or a folder inside it. `on_cover`: as
/// [`crate::library::scan`]'s.
///
/// `known`: what the library listed of this archive before. An entry listed while the archive
/// had this stamp is taken from there, not read again, so a rescan of an archive that hasn't
/// changed only lists it; an entry that isn't there (it couldn't be read then, or its folder
/// was skipped) is read now.
///
/// A track without a picture inside takes the cover picture in its folder of the archive, and
/// is listed as having one: an archive's folder isn't one the app can look into for a
/// cover.jpg, as it does on disk.
///
/// What would take more than [`MOST_LISTED`] is left out, and the archive is among the failed.
pub(crate) fn scan(archive: &Path, size: u64, mtime: u64, skip: &[PathBuf], known: &[&TrackInfo], on_cover: &dyn Fn(&TrackInfo, Cover)) -> Result<Scanned> {
    // Archives with no music in them (a phone's storage has more of those: backups, documents)
    // have no tracks to say they were read: remembered here, while the app runs, so that each
    // rescan doesn't list them again.
    static WITHOUT_MUSIC: Mutex<Option<HashMap<PathBuf, (u64, u64)>>> = Mutex::new(None);
    if lock(&WITHOUT_MUSIC).as_ref().and_then(|m| m.get(archive)) == Some(&(size, mtime)) {
        return Ok(Scanned::default());
    }
    let list = listing(archive)?;
    let mut folders: BTreeMap<&str, Vec<usize>> = BTreeMap::new();
    for (i, e) in list.entries.iter().enumerate().filter(|(_, e)| !hidden(&e.name)) {
        folders.entry(dir_of(&e.name)).or_default().push(i);
    }
    let music = folders.values().flatten().any(|&i| plays(&list.entries[i].name));
    {
        let mut without = lock(&WITHOUT_MUSIC);
        let without = without.get_or_insert_with(HashMap::new);
        if !music {
            without.insert(archive.to_path_buf(), (size, mtime));
            return Ok(Scanned::default());
        }
        without.remove(archive);
    }
    // What was listed before, by the file inside (an image with a sheet is several tracks).
    let mut before: HashMap<&str, Vec<&TrackInfo>> = HashMap::new();
    for t in known.iter().copied().filter(|t| (t.size, t.mtime) == (size, mtime)) {
        before.entry(crate::library::file_of(&t.path)).or_default().push(t);
    }
    // A file is read again whole: kept in part, the rest of an image's tracks would be gone.
    before.retain(|_, tracks| !tracks.iter().any(|t| t.stale()));
    let mut out = Scanned::default();
    let mut left = MOST_LISTED;
    let full = |mut out: Scanned| {
        out.failed.push((archive.to_string_lossy().into_owned(), "there is more in it than can be listed".into()));
        Ok(out)
    };
    for (dir, here) in folders {
        // (`Path` compares by components: a skipped "A.zip/CD" isn't "A.zip/CD 2".)
        let folder = if dir.is_empty() { archive.to_path_buf() } else { PathBuf::from(track_path(archive, dir)) };
        if skip.iter().any(|s| s.starts_with(archive) && folder.starts_with(s)) {
            continue;
        }
        let mut audio: Vec<usize> = here.iter().copied().filter(|&i| plays(&list.entries[i].name)).collect();
        if audio.is_empty() {
            continue;
        }
        audio.sort_by(|&a, &b| list.entries[a].name.cmp(&list.entries[b].name));
        // The folder's sheets and its picture: looked for once, when a track is read, and the
        // picture told once.
        let mut images: Option<HashMap<usize, cue::CueFile>> = None;
        let mut picture: Option<Option<Cover>> = None;
        let mut told = false;
        for i in audio {
            let path = track_path(archive, &list.entries[i].name);
            if let Some(listed) = before.get(path.as_str()) {
                match left.checked_sub(listed.iter().map(|t| t.weight()).sum()) {
                    Some(rest) => left = rest,
                    None => return full(out),
                }
                out.tracks.extend(listed.iter().map(|t| TrackInfo { scanner: crate::library::SCANNER, ..(*t).clone() }));
                continue;
            }
            let (mut info, own) = match list.scan_entry(i, &path, size, mtime) {
                Ok(found) => found,
                Err(e) => {
                    let failed = (path, format!("{e:#}"));
                    match left.checked_sub(size_of_val(&failed) + failed.0.len() + failed.1.len()) {
                        Some(rest) => left = rest,
                        None => return full(out),
                    }
                    out.failed.push(failed);
                    continue;
                }
            };
            let cover = own.or_else(|| {
                let p = picture.get_or_insert_with(|| list.picture(&here));
                info.has_cover = p.is_some();
                // (Told once: it is the same for every track of the folder.)
                if p.is_some() && !std::mem::replace(&mut told, true) { p.clone() } else { None }
            });
            let tracks = match images.get_or_insert_with(|| list.images(&here)).get(&i) {
                Some(sheet) => crate::library::image_tracks(sheet, &info),
                None => vec![info],
            };
            match left.checked_sub(tracks.iter().map(TrackInfo::weight).sum()) {
                Some(rest) => left = rest,
                None => return full(out),
            }
            if let (Some(c), Some(first)) = (cover, tracks.first()) {
                on_cover(first, c);
            }
            out.tracks.extend(tracks);
        }
    }
    Ok(out)
}

/// The music in `archive` as a queue takes it (the archive dropped on the window, opened, or in a
/// folder that was): its tracks in path order (a folder's where its name stands among the files
/// beside it), an image with a CUE sheet as the sheet's, with the titles and artists the sheet
/// gives. What [`cue::expand`] is for files on disk. Nothing for an archive that can't be read or
/// has no music in it. The files in it that can't be read (encrypted, packed in an unknown way)
/// are left out, unless that is all there is: playing one then says why. A list that would take
/// more than [`MOST_LISTED`] stops there.
pub fn expand(archive: &Path) -> Vec<(String, Option<crate::TrackMeta>)> {
    let found = expand_readable(archive);
    if found.is_empty() { listed(archive, false) } else { found }
}

/// [`expand`], with nothing for an archive whose files can't be read: for one among other music.
pub(crate) fn expand_readable(archive: &Path) -> Vec<(String, Option<crate::TrackMeta>)> {
    listed(archive, true)
}

fn listed(archive: &Path, readable: bool) -> Vec<(String, Option<crate::TrackMeta>)> {
    let Ok(list) = listing(archive) else { return Vec::new() };
    let mut folders: BTreeMap<&str, Vec<usize>> = BTreeMap::new();
    for (i, e) in list.entries.iter().enumerate().filter(|(_, e)| !hidden(&e.name)) {
        folders.entry(dir_of(&e.name)).or_default().push(i);
    }
    // Each track with its entry: a folder at a time (its sheets are let go before the next
    // one's are read), in path order once all are there.
    let mut out: Vec<(usize, (String, Option<crate::TrackMeta>))> = Vec::new();
    let mut left = MOST_LISTED;
    'folders: for here in folders.into_values() {
        let audio: Vec<usize> = here.iter().copied().filter(|&i| plays(&list.entries[i].name) && (!readable || list.readable(i).is_ok())).collect();
        if audio.is_empty() {
            continue;
        }
        let images = list.images(&here);
        for i in audio {
            let path = track_path(archive, &list.entries[i].name);
            let ranges = images.get(&i).map_or_else(|| vec![None], |sheet| sheet.ranges().into_iter().map(Some).collect());
            for (n, range) in ranges.into_iter().enumerate() {
                let track = match range {
                    Some(r) => (cue::track_path(&path, r), images.get(&i).map(|sheet| sheet.meta(n))),
                    None => (path.clone(), None),
                };
                let words = track.1.iter().flat_map(|m| [&m.title, &m.artist, &m.album, &m.album_artist, &m.genre, &m.year]).flatten().map(String::len).sum::<usize>();
                match left.checked_sub(size_of_val(&track) + track.0.len() + words) {
                    Some(rest) => left = rest,
                    None => break 'folders,
                }
                out.push((i, track));
            }
        }
    }
    // (Stable: a sheet's tracks stay in its order. `Path` compares folder by folder, as a walk of
    // the same files on disk goes.)
    out.sort_by(|(a, _), (b, _)| Path::new(&list.entries[*a].name).cmp(Path::new(&list.entries[*b].name)));
    out.into_iter().map(|(_, track)| track).collect()
}

/// The most bytes of paths and tags one archive gives the library or a queue: room for a hundred
/// thousand tracks as they come, and a bound on what an archive made to take memory can ask for.
const MOST_LISTED: usize = 64 << 20;

/// The library entry and the cover of one file in an archive: what
/// [`crate::library::scan_file`] gives for a file on disk (the cover: the picture inside the
/// file, else the one in its folder of the archive).
pub(crate) fn scan_one(archive: &Path, inside: &str) -> Result<(TrackInfo, Option<Cover>)> {
    let list = listing(archive)?;
    let i = list.find(inside).ok_or_else(|| anyhow!("no {inside} in {}", archive.display()))?;
    let (mut info, cover) = list.scan_entry(i, &track_path(archive, &list.entries[i].name), list.stamp.0, list.stamp.1)?;
    let cover = cover.or_else(|| list.picture(&list.beside(i)));
    info.has_cover = cover.is_some();
    Ok((info, cover))
}

/// Open the file `inside` the `archive` (or `range` of it: a CUE track of an image there) for
/// playback, decoding from `start_secs` on: what [`crate::open_file_at`] does for a file on
/// disk.
pub(crate) fn open_at(archive: &Path, inside: &str, range: Option<cue::Range>, start_secs: f64) -> Result<Arc<Track>> {
    let list = listing(archive)?;
    let i = list.find(inside).ok_or_else(|| anyhow!("no {inside} in {}", archive.display()))?;
    let ext = extension(inside);
    if !PLAYED.contains(&ext.as_str()) {
        bail!("{} files don't play from an archive: unpack it first", ext.to_ascii_uppercase());
    }
    let source = list.source(i, true)?;
    // A CUE track is tagged as its sheet says.
    let meta = range
        .and_then(|r| {
            let images = list.images(&list.beside(i));
            let sheet = images.get(&i)?;
            Some(sheet.meta(sheet.tracks.iter().position(|t| t.start == r.start)?))
        })
        .unwrap_or_default();
    let reopen: Reopen = {
        let list = list.clone();
        Arc::new(move || list.source(i, true).ok())
    };
    let cover: CoverFallback = {
        let list = list.clone();
        Box::new(move || list.picture(&list.beside(i)))
    };
    crate::decode::open_seekable_range_at(source, Some(&ext), range, start_secs, meta, Some(cover), Some(reopen))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::dsd::DsdMode;
    use std::sync::atomic::AtomicBool;
    use std::time::Duration;

    fn temp(name: &str) -> PathBuf {
        let d = std::env::temp_dir().join(format!("bitspring-archive-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&d);
        std::fs::create_dir_all(&d).unwrap();
        d
    }

    /// A stereo 44.1 kHz WAV of `frames` of [`crate::decode::tests::ramp_wav`]'s ramp, as bytes.
    fn wav(frames: usize) -> Vec<u8> {
        static N: AtomicU64 = AtomicU64::new(0);
        let p = std::env::temp_dir().join(format!("bitspring-archive-wav-{}-{}.wav", std::process::id(), N.fetch_add(1, Ordering::Relaxed)));
        crate::decode::tests::ramp_wav(&p, 44_100, frames);
        let bytes = std::fs::read(&p).unwrap();
        let _ = std::fs::remove_file(&p);
        bytes
    }

    /// The ramp's left sample at `frame` (the right one is its negative).
    fn value(frame: usize) -> f32 {
        (frame % 30_000) as f32 / 32_768.0
    }

    /// A zip archive of files given as (name as written, flags, bytes, deflated or stored).
    fn zip_with(files: &[(Vec<u8>, u16, Vec<u8>, bool)]) -> Vec<u8> {
        use flate2::{Compression, write::DeflateEncoder};
        let (mut out, mut dir) = (Vec::new(), Vec::new());
        for (name, flags, data, deflated) in files {
            let packed = if *deflated {
                let mut e = DeflateEncoder::new(Vec::new(), Compression::default());
                e.write_all(data).unwrap();
                e.finish().unwrap()
            } else {
                data.clone()
            };
            let header = out.len() as u32;
            let mut fields = Vec::new();
            fields.extend_from_slice(&20u16.to_le_bytes());
            fields.extend_from_slice(&flags.to_le_bytes());
            fields.extend_from_slice(&(if *deflated { 8u16 } else { 0 }).to_le_bytes());
            fields.extend_from_slice(&[0; 4]); // time, date
            fields.extend_from_slice(&crc32(data).to_le_bytes());
            fields.extend_from_slice(&(packed.len() as u32).to_le_bytes());
            fields.extend_from_slice(&(data.len() as u32).to_le_bytes());
            fields.extend_from_slice(&(name.len() as u16).to_le_bytes());
            out.extend_from_slice(b"PK\x03\x04");
            out.extend_from_slice(&fields);
            // (An extra field in the local header only, as some writers leave one.)
            out.extend_from_slice(&4u16.to_le_bytes());
            out.extend_from_slice(name);
            out.extend_from_slice(&[0xAA, 0xBB, 0, 0]);
            out.extend_from_slice(&packed);
            dir.extend_from_slice(b"PK\x01\x02");
            dir.extend_from_slice(&20u16.to_le_bytes());
            dir.extend_from_slice(&fields);
            dir.extend_from_slice(&[0; 12]); // extra, comment, disk, attributes
            dir.extend_from_slice(&header.to_le_bytes());
            dir.extend_from_slice(name);
        }
        let at = out.len() as u32;
        out.extend_from_slice(&dir);
        out.extend_from_slice(b"PK\x05\x06\0\0\0\0");
        out.extend_from_slice(&(files.len() as u16).to_le_bytes());
        out.extend_from_slice(&(files.len() as u16).to_le_bytes());
        out.extend_from_slice(&(dir.len() as u32).to_le_bytes());
        out.extend_from_slice(&at.to_le_bytes());
        out.extend_from_slice(&7u16.to_le_bytes());
        out.extend_from_slice(b"comment");
        out
    }

    /// [`zip_with`] for names in UTF-8, said to be so.
    fn zip_of(files: &[(&str, &[u8], bool)]) -> Vec<u8> {
        zip_with(&files.iter().map(|(n, d, deflated)| (n.as_bytes().to_vec(), 0x800, d.to_vec(), *deflated)).collect::<Vec<_>>())
    }

    /// A number as RAR 5 writes them: seven bits a byte, the low ones first.
    fn vint(mut n: u64) -> Vec<u8> {
        let mut v = Vec::new();
        loop {
            let b = (n & 0x7f) as u8;
            n >>= 7;
            if n == 0 {
                v.push(b);
                return v;
            }
            v.push(b | 0x80);
        }
    }

    /// A RAR 5 archive of `files`, stored as they are (the way music is mostly packed), as
    /// RARLAB's format note lays one out.
    fn rar5_of(files: &[(&str, &[u8])]) -> Vec<u8> {
        fn block(kind: u64, data: Option<u64>, fields: &[u8]) -> Vec<u8> {
            let mut body = vint(kind);
            body.extend(vint(if data.is_some() { 2 } else { 0 }));
            body.extend(data.map(vint).unwrap_or_default());
            body.extend_from_slice(fields);
            let mut head = vint(body.len() as u64);
            head.extend(body);
            let mut out = crc32(&head).to_le_bytes().to_vec();
            out.extend(head);
            out
        }
        let mut out = b"Rar!\x1a\x07\x01\x00".to_vec();
        out.extend(block(1, None, &vint(0)));
        for (name, data) in files {
            let mut f = vint(0x0004); // its CRC-32 follows
            f.extend(vint(data.len() as u64));
            f.extend(vint(0x20));
            f.extend(crc32(data).to_le_bytes());
            f.extend(vint(0)); // stored
            f.extend(vint(1)); // made on Unix
            f.extend(vint(name.len() as u64));
            f.extend(name.as_bytes());
            out.extend(block(2, Some(data.len() as u64), &f));
            out.extend_from_slice(data);
        }
        out.extend(block(5, None, &vint(0)));
        out
    }

    fn scan_dir(dir: &Path, previous: &[TrackInfo]) -> (crate::library::ScanResult, Vec<(String, usize)>) {
        let covers = Mutex::new(Vec::new());
        let r = crate::library::scan(std::slice::from_ref(&dir.to_path_buf()), &[], previous, |_, _| {}, |t, (_, bytes)| covers.lock().unwrap().push((t.path.clone(), bytes.len())));
        let mut covers = covers.into_inner().unwrap();
        covers.sort();
        (r, covers)
    }

    /// What a scan listed, as paths under `dir` with `/` between folders, sorted.
    fn names(dir: &Path, tracks: &[TrackInfo]) -> Vec<String> {
        let mut v: Vec<String> = tracks.iter().map(|t| Path::new(&t.path).strip_prefix(dir).unwrap().to_string_lossy().replace('\\', "/")).collect();
        v.sort();
        v
    }

    fn opened(path: &str, start_secs: f64) -> Arc<Track> {
        let t = crate::open_file_at(Path::new(path), DsdMode::Pcm, start_secs).unwrap();
        assert!(t.wait_for(usize::MAX, Duration::from_secs(20)), "{path}");
        assert_eq!(t.error(), None, "{path}");
        t
    }

    /// The track at `path` plays as the ramp of `frames` it was made as, from its start and
    /// from the middle.
    fn plays_the_ramp(path: &str, frames: usize) {
        let t = opened(path, 0.0);
        assert_eq!((t.frames(), t.sample_rate, t.channels), (frames, 44_100, 2), "{path}");
        for f in [0, 1, frames / 3, frames - 1] {
            assert_eq!((t.sample(f, 0), t.sample(f, 1)), (value(f), -value(f)), "{path} frame {f}");
        }
        let secs = frames as f64 / 44_100.0 / 2.0;
        let t = opened(path, secs);
        let at = (secs * 44_100.0) as usize;
        assert_eq!((t.held_from(), t.frames()), (at, frames), "{path}");
        for f in [at, at + 1, frames - 1] {
            assert_eq!((t.sample(f, 0), t.sample(f, 1)), (value(f), -value(f)), "{path} frame {f} after a seek");
        }
    }

    #[test]
    fn a_path_splits_at_an_archive_that_is_a_file() {
        let dir = temp("split");
        std::fs::write(dir.join("Album.ZIP"), b"x").unwrap();
        std::fs::create_dir_all(dir.join("Folder.zip/In.rar")).unwrap();
        std::fs::write(dir.join("Folder.zip/Real.rar"), b"x").unwrap();
        let p = |s: &str| dir.join(s).to_string_lossy().into_owned();
        let archive = p("Album.ZIP");
        assert_eq!(split(&p("Album.ZIP/CD 1/01.flac")), Some((archive.as_str(), "CD 1/01.flac")));
        assert_eq!(file_of(&p("Album.ZIP/CD 1/01.flac")), archive);
        assert_eq!(crate::source_file(&format!("{}#cue:0-10", p("Album.ZIP/Image.flac"))), archive);
        // The archive itself, a file beside it, a folder named like one and an archive that
        // isn't there are what they are.
        for plain in ["Album.ZIP", "01.flac", "Folder.zip/In.rar/01.flac", "Gone.zip/01.flac"] {
            assert_eq!(split(&p(plain)), None, "{plain}");
            assert_eq!(file_of(&p(plain)), p(plain));
        }
        // An archive in a folder named like one: the first that is a file.
        let inner = p("Folder.zip/Real.rar");
        assert_eq!(split(&p("Folder.zip/Real.rar/a/b.mp3")), Some((inner.as_str(), "a/b.mp3")));
        assert_eq!(spelled("/m/A.zip/B.rar/c.mp3").collect::<Vec<_>>(), [("/m/A.zip", "B.rar/c.mp3"), ("/m/A.zip/B.rar", "c.mp3")]);

        for (name, is) in [("a.zip", true), ("a.RAR", true), ("a.part1.rar", true), ("a.part01.rar", true), ("a.part2.rar", false), ("a.part10.rar", false), ("my.part.rar", true), ("._a.zip", false), (".zip", false), ("a.7z", false), ("zip", false)] {
            assert_eq!(is_archive(Path::new("/m").join(name).as_path()), is, "{name}");
        }
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn zip_names_without_a_code_page_are_read_as_what_they_look_like() {
        assert_eq!(CP437_HIGH.chars().count(), 128);
        assert_eq!(zip_name("Трек №1.flac".as_bytes(), true), "Трек №1.flac");
        // UTF-8 that doesn't say so (macOS).
        assert_eq!(zip_name("Über/Трек.flac".as_bytes(), false), "Über/Трек.flac");
        // Windows in Russian: code page 866.
        let (cp866, _, _) = encoding_rs::IBM866.encode("Музыка/01 Ёлка.mp3");
        assert_eq!(zip_name(&cp866, false), "Музыка/01 Ёлка.mp3");
        // Western names: code page 437, an accented letter between plain ones.
        assert_eq!(zip_name(b"F\x81r Elise.mp3", false), "Für Elise.mp3");
        assert_eq!(zip_name(b"Caf\x82 del Mar/No\x89l.mp3", false), "Café del Mar/Noël.mp3");
        assert_eq!(clean_name("a\\b//./c.flac").as_deref(), Some("a/b/c.flac"));
        assert_eq!(clean_name("../../etc/passwd"), None);
        assert_eq!(clean_name("/"), None);
    }

    #[test]
    fn a_zip_is_a_folder_of_tracks() {
        let dir = temp("zip");
        let (one, two, long) = (wav(44_100), wav(44_100 * 2), wav(44_100 * 32));
        let (cp866, _, _) = encoding_rs::IBM866.encode("Старое/Песня.wav");
        let files = vec![
            ("Album/01 One.wav".as_bytes().to_vec(), 0x800, one.clone(), false),
            ("Album/02 Two.wav".as_bytes().to_vec(), 0x800, two.clone(), true),
            ("Album/cover.jpg".as_bytes().to_vec(), 0x800, vec![0xFF; 1234], true),
            ("Album/".as_bytes().to_vec(), 0x800, Vec::new(), false),
            ("Музыка/Диск 1/Трек №1.wav".as_bytes().to_vec(), 0x800, one.clone(), true),
            (cp866.to_vec(), 0, two.clone(), false),
            // Over what is kept in memory: unpacked through a scratch file.
            ("Long.wav".as_bytes().to_vec(), 0x800, long, true),
            // What a scan passes: macOS's shadows, hidden folders, other files, formats read by path.
            ("__MACOSX/Album/._01 One.wav".as_bytes().to_vec(), 0x800, vec![0; 100], false),
            (".hidden/x.wav".as_bytes().to_vec(), 0x800, one.clone(), false),
            ("Album/notes.txt".as_bytes().to_vec(), 0x800, b"notes".to_vec(), true),
            ("Album/03 Three.dsf".as_bytes().to_vec(), 0x800, vec![0; 100], false),
            ("../outside.wav".as_bytes().to_vec(), 0x800, one.clone(), false),
        ];
        let mut bytes = b"something in front of the archive, as a self-extractor is".to_vec();
        bytes.extend(zip_with(&files));
        std::fs::write(dir.join("Mix.zip"), &bytes).unwrap();
        crate::decode::tests::ramp_wav(&dir.join("loose.wav"), 44_100, 4_410);

        let (r, covers) = scan_dir(&dir, &[]);
        assert!(r.failed.is_empty(), "{:?}", r.failed);
        assert_eq!(
            names(&dir, &r.tracks),
            ["Mix.zip/Album/01 One.wav", "Mix.zip/Album/02 Two.wav", "Mix.zip/Long.wav", "Mix.zip/Музыка/Диск 1/Трек №1.wav", "Mix.zip/Старое/Песня.wav", "loose.wav"]
        );
        let track = |name: &str| r.tracks.iter().find(|t| t.path.ends_with(name)).unwrap();
        let archive = dir.join("Mix.zip");
        let stamp = std::fs::metadata(&archive).unwrap();
        for t in r.tracks.iter().filter(|t| t.path.contains("Mix.zip")) {
            assert_eq!((t.size, t.format.as_str(), t.sample_rate, t.bits, t.channels), (stamp.len(), "WAV", 44_100, Some(16), 2), "{}", t.path);
            assert_eq!(Path::new(crate::source_file(&t.path)), archive);
            assert!(!crate::tags::can_edit(&t.path));
        }
        assert_eq!((track("01 One.wav").title.as_str(), track("01 One.wav").duration), ("01 One", 1.0));
        assert_eq!((track("02 Two.wav").title.as_str(), track("02 Two.wav").duration), ("02 Two", 2.0));
        assert_eq!(track("Трек №1.wav").title, "Трек №1");
        // The folder's picture stands for the cover of the tracks beside it, told once.
        assert_eq!(covers, [(track("01 One.wav").path.clone(), 1234)]);
        assert_eq!(r.tracks.iter().filter(|t| t.has_cover).map(|t| t.title.as_str()).collect::<Vec<_>>(), ["01 One", "02 Two"]);
        assert_eq!(crate::library::read_cover(Path::new(&track("02 Two.wav").path)).map(|c| (c.0, c.1.len())), Some(("image/jpeg".into(), 1234)));
        assert_eq!(crate::library::read_cover(Path::new(&track("Long.wav").path)), None);
        // Untagged files are an album by their folder: at an archive's top, the archive.
        let albums = crate::library::group_albums(&r.tracks);
        let titles: Vec<&str> = albums.iter().map(|a| a.title.as_str()).collect();
        for want in ["Album", "Mix.zip", "Диск 1", "Старое"] {
            assert!(titles.contains(&want), "{want} in {titles:?}");
        }

        // Stored, deflated, deflated through a scratch file, names in both code pages.
        plays_the_ramp(&track("01 One.wav").path, 44_100);
        plays_the_ramp(&track("02 Two.wav").path, 44_100 * 2);
        plays_the_ramp(&track("Трек №1.wav").path, 44_100);
        plays_the_ramp(&track("Песня.wav").path, 44_100 * 2);
        plays_the_ramp(&track("Long.wav").path, 44_100 * 32);
        // The cover of a track that plays: its folder's picture.
        assert_eq!(opened(&track("02 Two.wav").path, 0.0).meta.cover.as_ref().map(|c| c.1.len()), Some(1234));
        // What isn't in the archive, and what doesn't play from one, says so.
        for gone in ["Mix.zip/Album/04.wav", "Mix.zip/Album/03 Three.dsf"] {
            assert!(crate::open_file(&dir.join(gone), DsdMode::Pcm).is_err(), "{gone}");
        }
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn a_rescan_reads_an_archive_again_only_when_it_has_changed() {
        let dir = temp("rescan");
        let one = wav(4_410);
        std::fs::write(dir.join("A.zip"), zip_of(&[("1.wav", &one, true), ("2.wav", &one, false)])).unwrap();
        std::fs::write(dir.join("Empty.zip"), zip_of(&[("readme.txt", b"no music", true)])).unwrap();
        std::fs::write(dir.join("Broken.zip"), b"PK\x03\x04 not really").unwrap();
        let (first, _) = scan_dir(&dir, &[]);
        assert_eq!(names(&dir, &first.tracks), ["A.zip/1.wav", "A.zip/2.wav"]);
        assert_eq!(first.failed.iter().map(|(p, _)| Path::new(p).file_name().unwrap().to_str().unwrap()).collect::<Vec<_>>(), ["Broken.zip"]);
        // What the library knew before: marked, to tell a kept entry from a fresh read.
        let known: Vec<TrackInfo> = first.tracks.iter().map(|t| TrackInfo { title: format!("known {}", t.title), ..t.clone() }).collect();
        let (second, covers) = scan_dir(&dir, &known);
        assert_eq!(second.tracks.iter().map(|t| t.title.as_str()).collect::<Vec<_>>(), ["known 1", "known 2"]);
        assert!(covers.is_empty());
        // Another archive under the same name: read again, and what is gone from it is gone.
        std::fs::write(dir.join("A.zip"), zip_of(&[("2.wav", &one, true), ("3.wav", &wav(8_820), true)])).unwrap();
        let (third, _) = scan_dir(&dir, &known);
        assert_eq!(third.tracks.iter().map(|t| (t.title.as_str(), t.duration)).collect::<Vec<_>>(), [("2", 0.1), ("3", 0.2)]);
        // One that had no music (remembered as such, not to be listed at every scan) and now has.
        std::fs::write(dir.join("Empty.zip"), zip_of(&[("readme.txt", b"music now", true), ("4.wav", &one, true)])).unwrap();
        let (fourth, _) = scan_dir(&dir, &third.tracks);
        assert_eq!(names(&dir, &fourth.tracks), ["A.zip/2.wav", "A.zip/3.wav", "Empty.zip/4.wav"]);
        std::fs::remove_dir_all(&dir).unwrap();
    }

    /// One track of an image listed as an older scanner misread it: all of the image is read
    /// again, not that track lost.
    #[test]
    fn an_image_listed_partly_wrong_is_read_again_whole() {
        let dir = temp("stale-image");
        let sheet = "FILE \"Image.wav\" WAVE\n TRACK 01 AUDIO\n  TITLE \"One\"\n  INDEX 01 00:00:00\n TRACK 02 AUDIO\n  TITLE \"Two\"\n  INDEX 01 00:01:00\n";
        std::fs::write(dir.join("A.zip"), zip_of(&[("Image.wav", &wav(88_200), true), ("Image.cue", sheet.as_bytes(), true)])).unwrap();
        let (first, _) = scan_dir(&dir, &[]);
        let titles = |r: &crate::library::ScanResult| r.tracks.iter().map(|t| t.title.clone()).collect::<Vec<_>>();
        assert_eq!(titles(&first), ["One", "Two"]);
        let mut known: Vec<TrackInfo> = first.tracks.iter().map(|t| TrackInfo { scanner: 1, ..t.clone() }).collect();
        known[0].artist = Some(crate::cyrillic::tests::garbled("Кино"));
        let (second, _) = scan_dir(&dir, &known);
        assert_eq!(titles(&second), ["One", "Two"]);
        assert!(second.tracks.iter().all(|t| t.artist.is_none() && t.scanner == crate::library::SCANNER));
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn a_skipped_folder_of_an_archive_is_left_out_and_comes_back() {
        let dir = temp("skip");
        let one = wav(4_410);
        std::fs::write(dir.join("A.zip"), zip_of(&[("1.wav", &one, true), ("CD/2.wav", &one, false), ("CD 2/3.wav", &one, false), ("CD/Live/4.wav", &one, false)])).unwrap();
        std::fs::write(dir.join("B.zip"), zip_of(&[("5.wav", &one, false)])).unwrap();
        let scan = |skip: &[PathBuf], previous: &[TrackInfo]| crate::library::scan(std::slice::from_ref(&dir), skip, previous, |_, _| {}, |_, _| {});
        let all = scan(&[], &[]);
        assert_eq!(names(&dir, &all.tracks), ["A.zip/1.wav", "A.zip/CD 2/3.wav", "A.zip/CD/2.wav", "A.zip/CD/Live/4.wav", "B.zip/5.wav"]);
        // A folder inside, with what is under it; and the archive, as the folder it is shown as.
        let less = scan(&[dir.join("A.zip").join("CD"), dir.join("B.zip")], &all.tracks);
        assert_eq!(names(&dir, &less.tracks), ["A.zip/1.wav", "A.zip/CD 2/3.wav"]);
        assert_eq!(names(&dir, &scan(&[dir.join("A.zip")], &all.tracks).tracks), ["B.zip/5.wav"]);
        // Shown again: read again, beside what stayed listed.
        let known: Vec<TrackInfo> = less.tracks.iter().map(|t| TrackInfo { title: format!("known {}", t.title), ..t.clone() }).collect();
        let back = scan(&[], &known);
        assert_eq!(names(&dir, &back.tracks), names(&dir, &all.tracks));
        let mut titles: Vec<&str> = back.tracks.iter().map(|t| t.title.as_str()).collect();
        titles.sort();
        assert_eq!(titles, ["2", "4", "5", "known 1", "known 3"]);
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn a_name_listed_twice_is_one_file_the_last() {
        let dir = temp("twice");
        std::fs::write(dir.join("A.zip"), zip_of(&[("CD/1.wav", &wav(4_410), true), ("2.wav", &wav(4_410), false), ("CD/./1.wav", &wav(8_820), false), ("2.wav", &wav(13_230), true)])).unwrap();
        let (r, _) = scan_dir(&dir, &[]);
        assert!(r.failed.is_empty(), "{:?}", r.failed);
        let mut found: Vec<(String, f64)> = names(&dir, &r.tracks).into_iter().zip(r.tracks.iter().map(|t| t.duration)).collect();
        found.sort_by(|a, b| a.0.cmp(&b.0));
        assert_eq!(found, [("A.zip/2.wav".to_string(), 0.3), ("A.zip/CD/1.wav".to_string(), 0.2)]);
        // Each opens as what it was listed as.
        for t in &r.tracks {
            assert_eq!(opened(&t.path, 0.0).frames() as f64 / 44_100.0, t.duration, "{}", t.path);
        }
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn an_entry_that_could_not_be_read_is_tried_again() {
        let dir = temp("retry");
        let one = wav(4_410);
        std::fs::write(dir.join("A.zip"), zip_of(&[("1.wav", &one, true), ("2.wav", b"RIFF not a wave", true), ("3.wav", &one, true)])).unwrap();
        let (first, _) = scan_dir(&dir, &[]);
        assert_eq!(names(&dir, &first.tracks), ["A.zip/1.wav", "A.zip/3.wav"]);
        assert_eq!(first.failed.len(), 1, "{:?}", first.failed);
        // The archive as it was: what was listed stays as it was, what failed fails again
        // (and is said to again), having been tried.
        let known: Vec<TrackInfo> = first.tracks.iter().map(|t| TrackInfo { title: format!("known {}", t.title), ..t.clone() }).collect();
        let (second, _) = scan_dir(&dir, &known);
        assert_eq!(second.tracks.iter().map(|t| t.title.as_str()).collect::<Vec<_>>(), ["known 1", "known 3"]);
        assert_eq!(second.failed.iter().map(|f| &f.0).collect::<Vec<_>>(), first.failed.iter().map(|f| &f.0).collect::<Vec<_>>());
        // An entry the library lost (a scan cut short) is read, the others not.
        let (third, _) = scan_dir(&dir, &known[..1]);
        assert_eq!(third.tracks.iter().map(|t| t.title.as_str()).collect::<Vec<_>>(), ["known 1", "3"]);
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn a_sheet_for_a_file_that_does_not_play_here_is_not_another_files() {
        let dir = temp("sheet");
        let sheet = "FILE \"Album.ape\" WAVE\n TRACK 01 AUDIO\n  TITLE \"One\"\n  INDEX 01 00:00:00\n TRACK 02 AUDIO\n  TITLE \"Two\"\n  INDEX 01 00:01:00\n";
        std::fs::write(dir.join("A.zip"), zip_of(&[("Album.ape", b"MAC not really", false), ("Album.cue", sheet.as_bytes(), true), ("Unrelated.wav", &wav(44_100 * 3), true)])).unwrap();
        let (r, _) = scan_dir(&dir, &[]);
        assert_eq!(r.tracks.iter().map(|t| (t.title.as_str(), t.duration)).collect::<Vec<_>>(), [("Unrelated", 3.0)]);
        assert_eq!(names(&dir, &r.tracks), ["A.zip/Unrelated.wav"]);
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn a_stored_file_that_is_not_all_there_is_not_read() {
        let dir = temp("short");
        let one = wav(4_410);
        let mut zip = zip_of(&[("1.wav", &one, false), ("2.wav", &one, false)]);
        // The first file's size in the directory, packed and not: past the archive's end.
        let at = zip.windows(4).position(|w| w == b"PK\x01\x02").unwrap();
        let more = (zip.len() as u32 + 1).to_le_bytes();
        zip[at + 20..at + 24].copy_from_slice(&more);
        zip[at + 24..at + 28].copy_from_slice(&more);
        // The second one's: packed and unpacked differ, which stored bytes can't.
        let at = at + 4 + zip[at + 4..].windows(4).position(|w| w == b"PK\x01\x02").unwrap();
        zip[at + 24..at + 28].copy_from_slice(&(one.len() as u32 - 100).to_le_bytes());
        std::fs::write(dir.join("A.zip"), zip).unwrap();
        let (r, _) = scan_dir(&dir, &[]);
        assert!(r.tracks.is_empty(), "{:?}", names(&dir, &r.tracks));
        assert_eq!(r.failed.len(), 2, "{:?}", r.failed);
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn a_file_said_to_be_bigger_than_its_bytes_can_be_is_not_unpacked() {
        let dir = temp("lies");
        let mut zip = zip_of(&[("1.wav", &wav(4_410), true), ("2.wav", &wav(4_410), true)]);
        // The first file's size in the directory: 4 GiB less a little, of a few hundred bytes
        // of deflate.
        let at = zip.windows(4).position(|w| w == b"PK\x01\x02").unwrap();
        zip[at + 24..at + 28].copy_from_slice(&0xFFFF_FF00u32.to_le_bytes());
        std::fs::write(dir.join("A.zip"), zip).unwrap();
        let (r, _) = scan_dir(&dir, &[]);
        assert_eq!(names(&dir, &r.tracks), ["A.zip/2.wav"]);
        assert_eq!(r.failed.len(), 1, "{:?}", r.failed);
        assert!(r.failed[0].0.ends_with("1.wav") && r.failed[0].1.contains("can't be as big"), "{:?}", r.failed);
        assert!(crate::open_file(&dir.join("A.zip").join("1.wav"), DsdMode::Pcm).is_err());
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn an_image_with_a_sheet_in_an_archive_is_its_tracks() {
        let dir = temp("cue");
        let sheet = "PERFORMER \"Band\"\nTITLE \"Record\"\nFILE \"Image.wav\" WAVE\n TRACK 01 AUDIO\n  TITLE \"One\"\n  INDEX 01 00:00:00\n TRACK 02 AUDIO\n  TITLE \"Two\"\n  INDEX 01 00:04:00\n";
        std::fs::write(dir.join("Rip.zip"), zip_of(&[("Rip/Image.wav", &wav(44_100 * 10), true), ("Rip/Image.cue", sheet.as_bytes(), true), ("Rip/folder.png", &[1; 99], false)])).unwrap();
        let (r, covers) = scan_dir(&dir, &[]);
        assert!(r.failed.is_empty(), "{:?}", r.failed);
        assert_eq!(r.tracks.iter().map(|t| (t.title.as_str(), t.duration, t.album.as_deref(), t.has_cover)).collect::<Vec<_>>(), [("One", 4.0, Some("Record"), true), ("Two", 6.0, Some("Record"), true)]);
        assert_eq!(covers, [(r.tracks[0].path.clone(), 99)]);
        let image = dir.join("Rip.zip").join("Rip").join("Image.wav");
        assert_eq!(Path::new(crate::library::file_of(&r.tracks[1].path)), image);
        assert_eq!(Path::new(crate::source_file(&r.tracks[1].path)), dir.join("Rip.zip"));
        // Dropped on the queue, the archive is the same tracks, named by the sheet.
        let queued = expand(&dir.join("Rip.zip"));
        assert_eq!(queued.iter().map(|(p, _)| p.as_str()).collect::<Vec<_>>(), r.tracks.iter().map(|t| t.path.as_str()).collect::<Vec<_>>());
        assert_eq!(queued.iter().map(|(_, m)| m.as_ref().unwrap().title.as_deref()).collect::<Vec<_>>(), [Some("One"), Some("Two")]);
        assert!(expand(&dir.join("none.zip")).is_empty());
        assert_eq!(clean_name(&"n".repeat(5000)), None);
        // A track plays as its part of the image, tagged as the sheet says.
        let t = opened(&r.tracks[1].path, 0.0);
        assert_eq!((t.frames(), t.meta.title.as_deref(), t.meta.artist.as_deref()), (6 * 44_100, Some("Two"), Some("Band")));
        assert_eq!(t.sample(0, 0), value(4 * 44_100));
        assert_eq!(t.meta.cover.as_ref().map(|c| (c.0.as_str(), c.1.len())), Some(("image/png", 99)));
        let t = opened(&r.tracks[1].path, 2.0);
        assert_eq!(t.sample(t.held_from(), 0), value(6 * 44_100));
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn what_an_archive_lists_is_bounded() {
        // Sheets and names made to take memory: some 6 KB a track, 20 sheets of 999.
        let dir = temp("bound");
        let words = "x".repeat(500);
        let mut sheet = format!("PERFORMER \"{words}\"\nTITLE \"{words}\"\nREM GENRE \"{words}\"\nFILE \"Image.wav\" WAVE\n");
        for i in 0..999 {
            sheet += &format!("TRACK {i} AUDIO\nTITLE \"{i}\"\nINDEX 01 {i}:00:00\n");
        }
        assert!((sheet.len() as u64) < SHEET_LIMIT);
        let image = wav(1);
        let deep = "d".repeat(3900);
        let names: Vec<(String, String)> = (0..20).map(|i| (format!("{deep}{i:02}/Image.wav"), format!("{deep}{i:02}/Image.cue"))).collect();
        let entries: Vec<(&str, &[u8], bool)> = names.iter().flat_map(|(w, c)| [(w.as_str(), &image[..], false), (c.as_str(), sheet.as_bytes(), true)]).collect();
        let huge = dir.join("Huge.zip");
        std::fs::write(&huge, zip_of(&entries)).unwrap();
        let queued = expand(&huge);
        assert!(queued.len() > 999 && queued.len() < 20 * 999, "{}", queued.len());
        assert!(queued.iter().all(|(p, m)| p.contains("#cue:") && m.is_some()));
        // In the library too, read now or known from before; it says that not all is there.
        let (first, _) = scan_dir(&dir, &[]);
        assert!(first.tracks.len() >= 999 && first.tracks.len() < 20 * 999, "{}", first.tracks.len());
        assert!(first.tracks.iter().map(TrackInfo::weight).sum::<usize>() <= MOST_LISTED);
        assert_eq!(first.failed.iter().map(|(p, _)| Path::new(p)).collect::<Vec<_>>(), [huge.as_path()]);
        let (again, _) = scan_dir(&dir, &first.tracks);
        assert_eq!((again.tracks.len(), again.failed), (first.tracks.len(), first.failed));
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn an_images_own_words_are_clipped_in_its_tracks() {
        let dir = temp("words");
        std::fs::write(dir.join("Image.wav"), wav(44_100)).unwrap();
        let (mut info, _) = crate::library::scan_file(&dir.join("Image.wav")).unwrap();
        info.artist = Some("ё".repeat(100_000));
        info.genre = Some("Jazz".into());
        let sheet = &cue::parse(b"FILE Image.wav WAVE\nTRACK 1 AUDIO\nINDEX 01 00:00:00\nTRACK 2 AUDIO\nINDEX 01 00:00:30\n")[0];
        let tracks = crate::library::image_tracks(sheet, &info);
        assert_eq!(tracks.iter().map(|t| (t.artist.as_ref().unwrap().chars().count(), t.genre.as_deref())).collect::<Vec<_>>(), [(500, Some("Jazz")); 2]);
        assert_eq!((tracks[0].sample_rate, tracks[0].size), (info.sample_rate, info.size));
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn a_queue_takes_what_plays_in_an_archive_in_path_order() {
        let dir = temp("queue");
        let w = wav(100);
        let inside = |p: &Path| expand(p).iter().map(|(t, _)| Path::new(t).strip_prefix(p).unwrap().to_string_lossy().replace('\\', "/")).collect::<Vec<_>>();
        // A folder stands where its name does among the files beside it, as it does on disk.
        let order = dir.join("Order.zip");
        std::fs::write(&order, zip_of(&[("02 Bonus.wav", &w, false), ("01 Disc/02.wav", &w, false), ("03 Disc/01.wav", &w, false), ("01 Disc/01.wav", &w, false)])).unwrap();
        assert_eq!(inside(&order), ["01 Disc/01.wav", "01 Disc/02.wav", "02 Bonus.wav", "03 Disc/01.wav"]);
        // A file packed in a way that isn't read doesn't hold up the ones that play...
        let mut bytes = zip_of(&[("01.wav", &w, false), ("02.wav", &w, false)]);
        let at = bytes.windows(4).position(|b| b == b"PK\x01\x02").unwrap();
        bytes[at + 10] = 14;
        let mixed = dir.join("Mixed.zip");
        std::fs::write(&mixed, &bytes).unwrap();
        assert_eq!(inside(&mixed), ["02.wav"]);
        // ...and is there when there is nothing else: playing it says why it can't be.
        let at = at + 1 + bytes[at + 1..].windows(4).position(|b| b == b"PK\x01\x02").unwrap();
        bytes[at + 8] |= 1;
        let none = dir.join("None.zip");
        std::fs::write(&none, &bytes).unwrap();
        assert_eq!(inside(&none), ["01.wav", "02.wav"]);
        // Among other music it isn't: that plays.
        let loose = dir.join("B.wav");
        std::fs::write(&loose, &w).unwrap();
        assert_eq!(cue::expand(vec![none.clone(), loose.clone()]).iter().map(|t| Path::new(&t.0)).collect::<Vec<_>>(), [loose.as_path()]);
        assert_eq!(cue::expand(vec![none.clone()]).len(), 2);
        // A playlist finds the files inside by their paths, in the library or not.
        let at = |name: &str| crate::playlist::Entry { location: Some(mixed.join(name).to_string_lossy().into_owned()), ..Default::default() };
        let found = crate::playlist::resolve(&[at("02.wav"), at("03.wav")], &crate::playlist::Index::new(&[]), None);
        assert_eq!(found, [Some(crate::playlist::Found::File(mixed.join("02.wav").to_string_lossy().into_owned())), None]);
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn archives_among_loose_files_leave_their_sheets_alone() {
        // (The sheet names a file below its folder, and an archive stands between the two.)
        let dir = temp("among");
        std::fs::create_dir_all(dir.join("CD")).unwrap();
        let w = wav(44_100 * 10);
        std::fs::write(dir.join("A.wav"), &w).unwrap();
        std::fs::write(dir.join("B.zip"), zip_of(&[("1.wav", &w, true)])).unwrap();
        std::fs::write(dir.join("CD").join("Image.wav"), &w).unwrap();
        std::fs::write(dir.join("Album.cue"), "FILE \"CD/Image.wav\" WAVE\n TRACK 01 AUDIO\n  TITLE \"One\"\n  INDEX 01 00:00:00\n TRACK 02 AUDIO\n  TITLE \"Two\"\n  INDEX 01 00:04:00\n").unwrap();
        let files = vec![dir.join("A.wav"), dir.join("B.zip"), dir.join("CD").join("Image.wav")];
        let alone = cue::expand(vec![files[0].clone(), files[2].clone()]);
        let mixed = cue::expand(files);
        assert_eq!(alone.len(), 3);
        assert_eq!(mixed.len(), 4);
        assert_eq!(mixed[0].0, alone[0].0);
        assert!(mixed[1].0.contains("B.zip"));
        assert_eq!(mixed[2..].iter().map(|t| &t.0).collect::<Vec<_>>(), alone[1..].iter().map(|t| &t.0).collect::<Vec<_>>());
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn a_rar_file_packed_as_it_is_not_read_is_known_by_its_header() {
        use rar_reader::Method::{Best, Normal, Store, Unknown};
        for (rar4, method, solid, version, read) in [
            (true, Normal, false, 29, true),
            (true, Store, true, 20, true),
            (true, Normal, true, 29, false),
            (true, Normal, false, 20, false),
            (false, Best, true, 50, true),
            (false, Best, false, 51, false),
            (false, Store, false, 51, true),
            (false, Unknown(7), false, 50, false),
        ] {
            assert_eq!(rar_refuses(rar4, method, solid, version).is_none(), read, "{rar4} {method:?} {solid} {version}");
        }
    }

    #[test]
    fn a_rar_is_a_folder_of_tracks() {
        let dir = temp("rar");
        let (one, long) = (wav(44_100), wav(44_100 * 32));
        std::fs::write(dir.join("Сборник.rar"), rar5_of(&[("Диск 1/01 Песня.wav", &one), ("Диск 1/Cover.png", &[7; 321]), ("Long.wav", &long), ("info.nfo", b"nfo")])).unwrap();
        let (r, covers) = scan_dir(&dir, &[]);
        assert!(r.failed.is_empty(), "{:?}", r.failed);
        assert_eq!(names(&dir, &r.tracks), ["Сборник.rar/Long.wav", "Сборник.rar/Диск 1/01 Песня.wav"]);
        let song = r.tracks.iter().find(|t| t.title == "01 Песня").unwrap();
        assert_eq!((song.duration, song.format.as_str(), song.has_cover), (1.0, "WAV", true));
        assert_eq!(covers, [(song.path.clone(), 321)]);
        plays_the_ramp(&song.path, 44_100);
        plays_the_ramp(&r.tracks.iter().find(|t| t.title == "Long").unwrap().path, 44_100 * 32);
        // Kept as it was while the archive is.
        let known: Vec<TrackInfo> = r.tracks.iter().map(|t| TrackInfo { title: format!("known {}", t.title), ..t.clone() }).collect();
        assert!(scan_dir(&dir, &known).0.tracks.iter().all(|t| t.title.starts_with("known ")));
        std::fs::remove_dir_all(&dir).unwrap();
    }

    /// Archives WinRAR made (libarchive's test files): what is read from them through a spool
    /// is what `rar_reader` unpacks.
    #[test]
    fn compressed_rar_entries_unpack_as_the_reader_does() {
        let data = Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/data/rar");
        for name in ["test_read_format_rar_compress_normal.rar", "test_read_format_rar5_compressed.rar", "test_read_format_rar5_solid.rar"] {
            let path = data.join(name);
            let list = listing(&path).unwrap();
            assert!(!list.entries.is_empty(), "{name}");
            let mut reader = rar_reader::Archive::open_path(&path, rar_limits()).unwrap();
            for (i, e) in list.entries.iter().enumerate() {
                let Data::Rar { index, .. } = e.data else { panic!("{name}: not listed as rar") };
                let want = reader.extract_to_vec(index).unwrap();
                assert_eq!(list.read(i, u64::MAX).unwrap(), want, "{name}: {}", e.name);
                // Read from its end first, then from its start: seeks a decoder makes.
                let mut s = list.source(i, false).unwrap();
                let mut tail = Vec::new();
                s.seek(SeekFrom::End(-(want.len().min(10) as i64))).unwrap();
                s.read_to_end(&mut tail).unwrap();
                assert_eq!(tail, want[want.len() - want.len().min(10)..], "{name}: {}", e.name);
                let mut head = vec![0; want.len().min(10)];
                s.rewind().unwrap();
                s.read_exact(&mut head).unwrap();
                assert_eq!(head, want[..head.len()], "{name}: {}", e.name);
            }
        }
    }

    /// A key no archive has, a spool of its own for each test.
    fn key(name: &str) -> SpoolKey {
        (PathBuf::from(format!("/spool-test/{name}")), (0, 0), 0)
    }

    #[test]
    fn a_spool_unpacks_as_far_as_it_is_read() {
        let data: Arc<Vec<u8>> = Arc::new((0..9_000_000u32).map(|i| (i * 31 % 251) as u8).collect());
        let written = Arc::new(AtomicU64::new(0));
        let unpack = |data: Arc<Vec<u8>>, written: Arc<AtomicU64>| {
            move |out: &mut dyn Write| {
                for chunk in data.chunks(10_000) {
                    out.write_all(chunk).map_err(|e| e.to_string())?;
                    written.fetch_add(chunk.len() as u64, Ordering::SeqCst);
                }
                Ok(())
            }
        };
        let mut r = spool(key("lazy"), data.len() as u64, false, unpack(data.clone(), written.clone())).unwrap();
        let mut head = [0u8; 1000];
        r.read_exact(&mut head).unwrap();
        assert_eq!(head, data[..1000]);
        std::thread::sleep(Duration::from_millis(100));
        assert!(written.load(Ordering::SeqCst) <= 1000 + AHEAD + 10_000, "only what was asked for and a little more");
        // A second reader of the same entry reads the same spool, at its own place.
        let mut second = spool(key("lazy"), data.len() as u64, false, |_| Err("a second unpacking".into())).unwrap();
        second.seek(SeekFrom::Start(500)).unwrap();
        second.read_exact(&mut head).unwrap();
        assert_eq!(head, data[500..1500]);
        // Past what is kept in memory, to the end, and back.
        let mut tail = Vec::new();
        r.seek(SeekFrom::End(-5000)).unwrap();
        r.read_to_end(&mut tail).unwrap();
        assert_eq!(tail, data[data.len() - 5000..]);
        r.seek(SeekFrom::Start(SPILL as u64 - 10)).unwrap();
        let mut across = [0u8; 20];
        r.read_exact(&mut across).unwrap();
        assert_eq!(across, data[SPILL - 10..SPILL + 10]);
        assert_eq!(written.load(Ordering::SeqCst), data.len() as u64);
    }

    #[test]
    fn a_spool_nobody_reads_stops_and_one_that_fails_says_so() {
        let stopped = Arc::new(AtomicBool::new(false));
        let theirs = stopped.clone();
        let mut r = spool(key("dropped"), 1 << 30, true, move |out| {
            let chunk = [1u8; 4096];
            loop {
                if out.write_all(&chunk).is_err() {
                    theirs.store(true, Ordering::SeqCst);
                    return Err("gone".into());
                }
            }
        })
        .unwrap();
        let mut b = [0u8; 10];
        r.read_exact(&mut b).unwrap();
        drop(r);
        for _ in 0..200 {
            if stopped.load(Ordering::SeqCst) {
                break;
            }
            std::thread::sleep(Duration::from_millis(10));
        }
        assert!(stopped.load(Ordering::SeqCst), "unpacking goes on with nobody to read it");
        // Stopped short: the next reader starts it again.
        let mut r = spool(key("dropped"), 4, true, |out| out.write_all(b"abcd").map_err(|e| e.to_string())).unwrap();
        let mut all = Vec::new();
        r.read_to_end(&mut all).unwrap();
        assert_eq!(all, b"abcd");

        // An error, a short entry and a panic in the unpacker all reach the reader.
        let mut r = spool(key("fails"), 100, true, |out| {
            out.write_all(b"half").map_err(|e| e.to_string())?;
            Err("damaged".into())
        })
        .unwrap();
        let mut all = Vec::new();
        assert_eq!(r.read_to_end(&mut all).unwrap_err().to_string(), "damaged");
        assert_eq!(all, b"half");
        let mut r = spool(key("short"), 100, true, |out| out.write_all(b"half").map_err(|e| e.to_string())).unwrap();
        assert!(r.read_to_end(&mut Vec::new()).is_err());
        let mut r = spool(key("panics"), 100, true, |_| panic!("a decoder's bug")).unwrap();
        assert!(r.read_to_end(&mut Vec::new()).is_err());
        // More than the archive said is not written past the entry's end.
        let mut r = spool(key("long"), 4, true, |out| out.write_all(b"abcdef").map_err(|e| e.to_string())).unwrap();
        let mut all = Vec::new();
        assert!(r.read_to_end(&mut all).is_err());
        assert_eq!(all, b"abcd");
        // What the unpacker finds wrong after the last byte (a rar's checksum) is an error
        // too, not the entry's end: to the reader that has read all of it, and to one coming
        // to its end later.
        let mut r = spool(key("bad sum"), 4, true, |out| out.write_all(b"abcd").map_err(|e| e.to_string()).and(Err("the checksum is wrong".into()))).unwrap();
        let mut all = Vec::new();
        assert_eq!(r.read_to_end(&mut all).unwrap_err().to_string(), "the checksum is wrong");
        assert_eq!(all, b"abcd");
        r.seek(SeekFrom::End(0)).unwrap();
        assert!(r.read(&mut [0u8; 8]).is_err());
        // A good one ends as a file does, however often its end is read.
        let mut r = spool(key("good"), 4, false, |out| out.write_all(b"abcd").map_err(|e| e.to_string())).unwrap();
        r.seek(SeekFrom::End(0)).unwrap();
        assert_eq!(r.read(&mut [0u8; 8]).unwrap(), 0);
        assert_eq!(r.read(&mut [0u8; 8]).unwrap(), 0);
    }
}
