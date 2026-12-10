//! A file on a media server, read over plain HTTP as the decoder asks for it: from the start,
//! and from anywhere else with a Range request when the server takes them (every DLNA server
//! does). A connection that drops mid-track is picked up again where it left off.

use std::io::{self, BufReader, Read, Seek, SeekFrom, Write};
use std::net::TcpStream;
use std::time::Duration;

use anyhow::{Context, Result, anyhow, bail};
use symphonia::core::io::MediaSource;

use super::http::{Url, read_head, read_line};

const CONNECT_TIMEOUT: Duration = Duration::from_secs(5);
/// A server that sends nothing for this long has gone (a NAS spinning its disks up takes a
/// few seconds, not this).
const READ_TIMEOUT: Duration = Duration::from_secs(20);
/// Skipping ahead by less than this reads through instead of asking again.
const SKIP_READ: u64 = 256 << 10;
/// Attempts to carry on after a dropped connection, per read.
const RETRIES: usize = 3;
const MAX_REDIRECTS: usize = 3;

/// The body of one GET, plain or chunked.
struct Body {
    r: BufReader<TcpStream>,
    /// Chunked transfer: bytes left in the current chunk (None: between chunks / not started).
    chunked: Option<Option<u64>>,
    done: bool,
}

impl Body {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        if self.done || buf.is_empty() {
            return Ok(0);
        }
        let Some(state) = &mut self.chunked else {
            let n = self.r.read(buf)?;
            self.done = n == 0;
            return Ok(n);
        };
        if state.is_none_or(|left| left == 0) {
            let mut line = String::new();
            if state.is_some() {
                // The CRLF after the chunk just finished.
                read_line(&mut self.r, &mut line).map_err(io::Error::other)?;
            }
            read_line(&mut self.r, &mut line).map_err(io::Error::other)?;
            let size = u64::from_str_radix(line.trim().split(';').next().unwrap_or(""), 16).map_err(|_| io::Error::other("bad chunk size"))?;
            if size == 0 {
                self.done = true;
                return Ok(0);
            }
            *state = Some(size);
        }
        let left = state.unwrap();
        let want = buf.len().min(usize::try_from(left).unwrap_or(usize::MAX));
        let n = self.r.read(&mut buf[..want])?;
        if n == 0 {
            return Err(io::ErrorKind::UnexpectedEof.into());
        }
        *state = Some(left - n as u64);
        Ok(n)
    }
}

/// A server's answer that is neither the file nor a way to it (404, 500…).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct HttpStatus(pub u16);

impl std::fmt::Display for HttpStatus {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "the server answered HTTP {}", self.0)
    }
}

impl std::error::Error for HttpStatus {}

/// The HTTP status behind an error of [`HttpSource::open`], if it was the server's answer.
pub fn http_status(e: &anyhow::Error) -> Option<u16> {
    e.chain().find_map(|c| c.downcast_ref::<HttpStatus>()).map(|s| s.0)
}

/// A file on a server, as the decoder reads it.
pub struct HttpSource {
    url: String,
    body: Option<Body>,
    pos: u64,
    len: Option<u64>,
    ranges: bool,
    mime: Option<String>,
    modified: Option<String>,
}

impl HttpSource {
    /// Connect and read the answer's headers (the body follows as the decoder reads).
    pub fn open(url: &str) -> Result<Self> {
        let mut s = Self { url: url.to_string(), body: None, pos: 0, len: None, ranges: false, mime: None, modified: None };
        s.connect(0).with_context(|| format!("can't open {url}"))?;
        Ok(s)
    }

    /// The type the server says the file is.
    pub fn mime(&self) -> Option<&str> {
        self.mime.as_deref()
    }

    /// When the server says the file last changed (its Last-Modified, as it wrote it).
    pub fn modified(&self) -> Option<&str> {
        self.modified.as_deref()
    }

    /// (Re)connect, reading from `from` on.
    fn connect(&mut self, from: u64) -> Result<()> {
        self.body = None;
        // At or past the end: nothing to ask for (some servers answer such a range with 400,
        // not 416), and a read there is the end, as with a file.
        if from > 0 && self.len.is_some_and(|l| from >= l) {
            self.pos = from;
            return Ok(());
        }
        let mut url = self.url.clone();
        // A server may refuse any range for some files (MiniDLNA its album art, with 406): from
        // the start, such a file is asked for again whole, and can't seek. (Not one already
        // read in parts: there a refusal is the error it is.)
        let mut ranged = true;
        let mut redirects = 0;
        loop {
            let u = Url::parse(&url)?;
            if u.path.bytes().chain(u.host.bytes()).any(|b| b.is_ascii_control() || b == b' ') {
                bail!("bad URL from a network device: {url:?}");
            }
            let conn = TcpStream::connect_timeout(&u.addr()?, CONNECT_TIMEOUT).with_context(|| format!("can't reach {}", u.host))?;
            conn.set_read_timeout(Some(READ_TIMEOUT))?;
            conn.set_write_timeout(Some(READ_TIMEOUT))?;
            let _ = conn.set_nodelay(true);
            let host = if u.host.contains(':') { format!("[{}]", u.host) } else { u.host.clone() };
            // Range even from 0: the answer (206 or not) says whether the server can seek.
            let range = if ranged { format!("Range: bytes={from}-\r\n") } else { String::new() };
            let req = format!(
                "GET {} HTTP/1.1\r\nHost: {host}:{}\r\nUser-Agent: BitSpring DLNA/1.0\r\nAccept: */*\r\n{range}Connection: close\r\ngetcontentFeatures.dlna.org: 1\r\n\r\n",
                u.path, u.port
            );
            (&conn).write_all(req.as_bytes())?;
            let mut r = BufReader::new(conn);
            let (_, status, headers) = read_head(&mut r)?;
            let status: u16 = status.parse().context("bad HTTP status")?;
            if matches!(status, 301 | 302 | 303 | 307 | 308) {
                let to = headers.get("location").ok_or_else(|| anyhow!("redirect without a location"))?;
                let next = u.join(to);
                // Only to the same server or another device of this network.
                if !super::dlna::allowed(&next, &u) {
                    bail!("refused a redirect off the local network: {next}");
                }
                redirects += 1;
                if redirects > MAX_REDIRECTS {
                    bail!("too many redirects");
                }
                url = next;
                continue;
            }
            if ranged && from == 0 && !self.ranges && matches!(status, 400 | 406 | 416) {
                ranged = false;
                continue;
            }
            let length = headers.get("content-length").and_then(|n| n.parse::<u64>().ok());
            match status {
                206 => {
                    // "bytes 100-199/1234" (or ".../*").
                    let range = headers.get("content-range");
                    // Where the part starts: read from anywhere else, every byte would be off.
                    let start = range.and_then(|c| c.trim().strip_prefix("bytes")).and_then(|r| r.trim().split('-').next()).and_then(|a| a.trim().parse::<u64>().ok());
                    if start != Some(from) {
                        bail!("the server sent another part of the file than asked ({}, from {from})", range.map_or("no Content-Range", |c| c.as_str()));
                    }
                    let total = range.and_then(|c| c.rsplit('/').next()).and_then(|t| t.trim().parse::<u64>().ok());
                    self.ranges = true;
                    self.len = total.or(self.len).or(length.map(|l| l + from));
                    self.pos = from;
                }
                200 => {
                    self.ranges = ranged && headers.get("accept-ranges").is_some_and(|a| a.eq_ignore_ascii_case("bytes"));
                    self.len = length.or(self.len);
                    self.pos = 0;
                }
                s => return Err(HttpStatus(s).into()),
            }
            if self.mime.is_none() {
                self.mime = headers.get("content-type").map(|m| m.split(';').next().unwrap_or("").trim().to_ascii_lowercase());
            }
            if self.modified.is_none() {
                self.modified = headers.get("last-modified").map(|m| m.trim().to_string());
            }
            let chunked = headers.get("transfer-encoding").is_some_and(|t| t.eq_ignore_ascii_case("chunked"));
            self.body = Some(Body { r, chunked: chunked.then_some(None), done: false });
            // A server that ignored the range: read up to where we wanted to be.
            if self.pos < from {
                self.discard(from - self.pos)?;
            }
            return Ok(());
        }
    }

    fn discard(&mut self, mut n: u64) -> io::Result<()> {
        let mut buf = [0u8; 16 << 10];
        while n > 0 {
            let want = buf.len().min(usize::try_from(n).unwrap_or(usize::MAX));
            let got = self.read_once(&mut buf[..want])?;
            if got == 0 {
                break;
            }
            n -= got as u64;
        }
        Ok(())
    }

    fn read_once(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        let Some(body) = self.body.as_mut() else { return Ok(0) };
        let n = body.read(buf)?;
        self.pos += n as u64;
        Ok(n)
    }
}

impl Read for HttpSource {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        let mut tries = 0;
        loop {
            match self.read_once(buf) {
                // The end, or the connection closed early: pick up again if there should be more.
                Ok(0) if self.ranges && self.len.is_some_and(|l| self.pos < l) && tries < RETRIES => {}
                Ok(n) => return Ok(n),
                Err(e) if self.ranges && tries < RETRIES && e.kind() != io::ErrorKind::Interrupted => {
                    log::warn!("network source: {e}; reconnecting at byte {}", self.pos);
                }
                Err(e) => return Err(e),
            }
            tries += 1;
            std::thread::sleep(Duration::from_millis(300 * tries as u64));
            let at = self.pos;
            self.connect(at).map_err(io::Error::other)?;
        }
    }
}

impl Seek for HttpSource {
    fn seek(&mut self, to: SeekFrom) -> io::Result<u64> {
        let target = match to {
            SeekFrom::Start(n) => Some(n),
            SeekFrom::Current(d) => self.pos.checked_add_signed(d),
            SeekFrom::End(d) => self.len.and_then(|l| l.checked_add_signed(d)),
        }
        .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidInput, "can't seek there"))?;
        if target == self.pos {
            return Ok(target);
        }
        if target > self.pos && target - self.pos <= SKIP_READ && self.body.is_some() {
            self.discard(target - self.pos)?;
            if self.pos == target {
                return Ok(target);
            }
        }
        if !self.ranges {
            return Err(io::Error::new(io::ErrorKind::Unsupported, "the server can't seek"));
        }
        self.connect(target).map_err(io::Error::other)?;
        Ok(self.pos)
    }
}

impl MediaSource for HttpSource {
    fn is_seekable(&self) -> bool {
        self.ranges && self.len.is_some()
    }
    fn byte_len(&self) -> Option<u64> {
        self.len
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::net::TcpListener;
    use std::sync::Arc;

    /// A server of `data` that takes ranges (or not), and may hang up after `cut` bytes once.
    fn serve(data: Arc<Vec<u8>>, ranges: bool, cut: Option<usize>) -> String {
        serve_with(data, ranges, cut, false)
    }

    /// As [`serve`]; `refuse`: a request with any range is answered 406, as MiniDLNA answers
    /// one for its album art.
    fn serve_with(data: Arc<Vec<u8>>, ranges: bool, cut: Option<usize>, refuse: bool) -> String {
        let l = TcpListener::bind("127.0.0.1:0").unwrap();
        let port = l.local_addr().unwrap().port();
        std::thread::spawn(move || {
            let mut cut = cut;
            for conn in l.incoming() {
                let Ok(mut c) = conn else { break };
                let mut r = BufReader::new(c.try_clone().unwrap());
                let Ok((_, _, headers)) = read_head(&mut r) else { continue };
                if refuse && headers.contains_key("range") {
                    let _ = c.write_all(b"HTTP/1.1 406 Not Acceptable\r\nContent-Length: 0\r\n\r\n");
                    continue;
                }
                let from = headers
                    .get("range")
                    .and_then(|v| v.strip_prefix("bytes="))
                    .and_then(|v| v.trim_end_matches('-').parse::<usize>().ok())
                    .filter(|_| ranges)
                    .unwrap_or(0);
                let body = &data[from.min(data.len())..];
                let head = if ranges && headers.contains_key("range") {
                    format!("HTTP/1.1 206 Partial Content\r\nContent-Length: {}\r\nContent-Range: bytes {from}-{}/{}\r\nContent-Type: audio/flac\r\n\r\n", body.len(), data.len() - 1, data.len())
                } else {
                    let says = if refuse { "Accept-Ranges: bytes\r\n" } else { "" };
                    format!("HTTP/1.1 200 OK\r\nContent-Length: {}\r\nContent-Type: audio/flac\r\n{says}\r\n", body.len())
                };
                let _ = c.write_all(head.as_bytes());
                let send = match cut.take() {
                    Some(n) => &body[..n.min(body.len())],
                    None => body,
                };
                let _ = c.write_all(send);
            }
        });
        format!("http://127.0.0.1:{port}/a.flac")
    }

    /// A server that answers each connection with the next of `answers`, whatever it asked.
    fn script(answers: Vec<&'static str>) -> String {
        let l = TcpListener::bind("127.0.0.1:0").unwrap();
        let port = l.local_addr().unwrap().port();
        std::thread::spawn(move || {
            for (conn, answer) in l.incoming().zip(answers) {
                let Ok(mut c) = conn else { break };
                let mut r = BufReader::new(c.try_clone().unwrap());
                let _ = read_head(&mut r);
                let _ = c.write_all(answer.as_bytes());
            }
        });
        format!("http://127.0.0.1:{port}/a.flac")
    }

    fn data() -> Arc<Vec<u8>> {
        Arc::new((0..2_000_000u32).map(|i| (i * 7 % 251) as u8).collect())
    }

    #[test]
    fn reads_seeks_and_reports_the_length() {
        let d = data();
        let mut s = HttpSource::open(&serve(d.clone(), true, None)).unwrap();
        assert!(s.is_seekable());
        assert_eq!(s.byte_len(), Some(d.len() as u64));
        assert_eq!(s.mime(), Some("audio/flac"));
        let mut buf = vec![0u8; 1000];
        s.read_exact(&mut buf).unwrap();
        assert_eq!(&buf[..], &d[..1000]);
        // Far ahead (a new request), a little ahead (read through), back, from the end.
        for at in [1_500_000u64, 1_500_000 + 5000, 10, d.len() as u64 - 100] {
            s.seek(SeekFrom::Start(at)).unwrap();
            let mut b = vec![0u8; 100];
            s.read_exact(&mut b).unwrap();
            assert_eq!(&b[..], &d[at as usize..at as usize + 100], "at {at}");
        }
        assert_eq!(s.read(&mut buf).unwrap(), 0);
        // At and past the end: the end, without asking the server.
        for at in [d.len() as u64, d.len() as u64 + 10] {
            assert_eq!(s.seek(SeekFrom::Start(at)).unwrap(), at);
            assert_eq!(s.read(&mut buf).unwrap(), 0);
        }
        s.seek(SeekFrom::Start(5)).unwrap();
        s.read_exact(&mut buf[..5]).unwrap();
        assert_eq!(&buf[..5], &d[5..10]);
    }

    #[test]
    fn carries_on_after_the_connection_drops() {
        let d = data();
        let mut s = HttpSource::open(&serve(d.clone(), true, Some(300_000))).unwrap();
        let mut all = Vec::new();
        s.read_to_end(&mut all).unwrap();
        assert_eq!(all.len(), d.len());
        assert!(all == *d);
    }

    #[test]
    fn a_server_without_ranges_reads_front_to_back() {
        let d = data();
        let mut s = HttpSource::open(&serve(d.clone(), false, None)).unwrap();
        assert!(!s.is_seekable());
        s.seek(SeekFrom::Start(1000)).unwrap(); // a short skip reads through
        let mut b = vec![0u8; 10];
        s.read_exact(&mut b).unwrap();
        assert_eq!(&b[..], &d[1000..1010]);
        assert!(s.seek(SeekFrom::Start(0)).is_err());
    }

    #[test]
    fn a_file_the_server_wont_give_in_ranges_is_asked_for_whole() {
        let d = data();
        let mut s = HttpSource::open(&serve_with(d.clone(), true, None, true)).unwrap();
        assert!(!s.is_seekable(), "it said Accept-Ranges, but refused one");
        assert_eq!(s.byte_len(), Some(d.len() as u64));
        let mut all = Vec::new();
        s.read_to_end(&mut all).unwrap();
        assert!(all == *d);
    }

    #[test]
    fn a_refusal_on_a_file_read_in_parts_is_an_error_not_a_whole_file() {
        let part = "HTTP/1.1 206 Partial Content\r\nContent-Length: 10\r\nContent-Range: bytes 0-9/10\r\n\r\n0123456789";
        let refused = "HTTP/1.1 406 Not Acceptable\r\nContent-Length: 0\r\n\r\n";
        let whole = "HTTP/1.1 200 OK\r\nContent-Length: 10\r\n\r\n0123456789";
        let mut s = HttpSource::open(&script(vec![part, refused, whole])).unwrap();
        assert!(s.is_seekable());
        let mut b = [0u8; 5];
        s.read_exact(&mut b).unwrap();
        assert!(s.seek(SeekFrom::Start(0)).is_err(), "back to the start: asked for again, refused");
        assert!(s.is_seekable(), "still a file that seeks");
    }

    #[test]
    fn a_part_from_elsewhere_than_asked_is_an_error() {
        // Asked from 0, it says from 100: its bytes would all be read as the wrong ones.
        let url = script(vec!["HTTP/1.1 206 Partial Content\r\nContent-Range: bytes 100-103/200\r\nContent-Length: 4\r\n\r\nabcd"]);
        assert!(HttpSource::open(&url).is_err());
        let url = script(vec!["HTTP/1.1 206 Partial Content\r\nContent-Range: bytes 0-3/*\r\nContent-Length: 4\r\n\r\nabcd"]);
        let mut s = HttpSource::open(&url).unwrap();
        let mut b = [0u8; 4];
        s.read_exact(&mut b).unwrap();
        assert_eq!(&b, b"abcd");
    }

    #[test]
    fn three_redirects_are_followed_and_a_fourth_isnt() {
        let moved = "HTTP/1.1 302 Found\r\nLocation: /b.flac\r\nContent-Length: 0\r\n\r\n";
        let ok = "HTTP/1.1 200 OK\r\nContent-Length: 3\r\n\r\nabc";
        let mut s = HttpSource::open(&script(vec![moved, moved, moved, ok])).unwrap();
        let mut all = Vec::new();
        s.read_to_end(&mut all).unwrap();
        assert_eq!(all, b"abc");
        let e = HttpSource::open(&script(vec![moved, moved, moved, moved, ok])).err().unwrap();
        assert!(format!("{e:#}").contains("too many redirects"), "{e:#}");
        // A refusal of the range doesn't count as one.
        let refused = "HTTP/1.1 406 Not Acceptable\r\nContent-Length: 0\r\n\r\n";
        assert!(HttpSource::open(&script(vec![moved, moved, moved, refused, ok])).is_ok());
    }
}
