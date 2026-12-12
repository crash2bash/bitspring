//! SMB shares as a source of music: Windows file sharing, a NAS, a Mac's File Sharing, Samba.
//! The shares of a server, the folders and files in them, and a file read as the decoder asks
//! for it — with no mount, so it works the same on a phone as on a computer.
//!
//! A track's address is an `smb://` URI: `smb://host/share/folder/file.flac` (each part
//! percent-encoded). The user name and password are not in it; the caller keeps them by host
//! and hands them over as an [`Account`].

use std::collections::HashMap;
use std::io::{self, Read, Seek, SeekFrom};
use std::str::FromStr;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use anyhow::{Result, anyhow, bail};
use hifi_engine::MediaSource;
mod srvsvc;

use smb::{Client, ClientConfig, ConnectionConfig, FileAccessMask, FileCreateArgs, FileDirectoryInformation, ReadAt, UncPath};

/// Who we are to a server. An empty user name is a guest.
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub struct Account {
    pub host: String,
    pub user: String,
    pub password: String,
}

impl Account {
    pub fn guest(host: &str) -> Self {
        Self { host: host.to_string(), user: String::new(), password: String::new() }
    }
    fn is_guest(&self) -> bool {
        self.user.is_empty() || self.user.eq_ignore_ascii_case("guest")
    }
}

/// Why a server said no.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Refusal {
    /// The user name or password (or guest access) was refused.
    Login,
    /// No such share or file.
    NotFound,
}

impl std::fmt::Display for Refusal {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(match self {
            Self::Login => "the server refused the user name or password",
            Self::NotFound => "not on the server",
        })
    }
}

impl std::error::Error for Refusal {}

/// What an SMB error amounts to for the listener (`None`: something else went wrong).
pub fn refusal(e: &anyhow::Error) -> Option<Refusal> {
    if let Some(r) = e.chain().find_map(|c| c.downcast_ref::<Refusal>()) {
        return Some(*r);
    }
    e.chain().find_map(|c| c.downcast_ref::<smb::Error>()).and_then(|e| match e {
        smb::Error::SspiError(_) => Some(Refusal::Login),
        // A server that lets a session through before the sign-in is over (Samba, for a guest it
        // will not take) leaves smb-rs here: for the listener it is a refused sign-in.
        smb::Error::InvalidState(m) if m.contains("SSPI") => Some(Refusal::Login),
        smb::Error::ReceivedErrorMessage(status, _) | smb::Error::UnexpectedMessageStatus(status) => match *status {
            // LOGON_FAILURE, ACCESS_DENIED, ACCOUNT_RESTRICTED, ACCOUNT_DISABLED, PASSWORD_EXPIRED,
            // WRONG_PASSWORD, NO_SUCH_USER, ACCOUNT_LOCKED_OUT.
            0xC000_006D | 0xC000_0022 | 0xC000_006E | 0xC000_0072 | 0xC000_0071 | 0xC000_006A | 0xC000_0064 | 0xC000_0234 => Some(Refusal::Login),
            // BAD_NETWORK_NAME, OBJECT_NAME_NOT_FOUND, OBJECT_PATH_NOT_FOUND.
            0xC000_00CC | 0xC000_0034 | 0xC000_003A => Some(Refusal::NotFound),
            _ => None,
        },
        _ => None,
    })
}

/// An entry of a folder on a share.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DirEntry {
    pub name: String,
    pub folder: bool,
    pub size: u64,
}

/// One client per account, kept between calls: a session costs a few round trips to set up.
#[derive(Default)]
pub struct Shares {
    clients: Mutex<HashMap<Account, Arc<Client>>>,
}

fn config() -> ClientConfig {
    ClientConfig {
        dfs: false,
        connection: ConnectionConfig {
            timeout: Some(Duration::from_secs(8)),
            // A guest share on a home NAS doesn't sign.
            allow_unsigned_guest_access: true,
            // An SMB2 negotiate right away, not an SMB1 one first: a server that speaks SMB 2.0.2
            // at most (an old QNAP) answers SMB1 with 2.0.2, not the wildcard smb-rs expects, and
            // the connection fails. Every server that speaks SMB2 takes an SMB2 negotiate.
            smb2_only_negotiate: true,
            ..Default::default()
        },
        ..Default::default()
    }
}

impl Shares {
    fn client(&self, acc: &Account) -> Arc<Client> {
        self.clients.lock().unwrap().entry(acc.clone()).or_insert_with(|| Arc::new(Client::new(config()))).clone()
    }

    /// Forget the connection of `acc` (it failed: the next call makes a new one).
    pub fn drop_client(&self, acc: &Account) {
        if let Some(c) = self.clients.lock().unwrap().remove(acc) {
            close(c);
        }
    }

    /// Forget every connection to `host` but `keep`'s: the accounts it had before (another
    /// password, another user) are no longer who we are to it.
    pub fn drop_host(&self, host: &str, keep: Option<&Account>) {
        let mut clients = self.clients.lock().unwrap();
        let old: Vec<Account> = clients.keys().filter(|a| a.host.eq_ignore_ascii_case(host) && Some(*a) != keep).cloned().collect();
        for a in old {
            if let Some(c) = clients.remove(&a) {
                close(c);
            }
        }
    }

    /// Run `f` on the client of `acc`; once more on a fresh client if the connection failed.
    fn with<T>(&self, acc: &Account, f: impl Fn(&Client) -> Result<T>) -> Result<T> {
        match f(&self.client(acc)) {
            Ok(v) => Ok(v),
            Err(e) if refusal(&e).is_some() => Err(e),
            Err(e) => {
                log::info!("smb: {e:#}; reconnecting to {}", acc.host);
                self.drop_client(acc);
                f(&self.client(acc))
            }
        }
    }

    fn connect_share(c: &Client, acc: &Account, share: &str) -> Result<UncPath> {
        let path = unc(&acc.host, share, "")?;
        c.share_connect(&path, user_of(acc), acc.password.clone()).map_err(anyhow::Error::from)?;
        Ok(path)
    }

    /// The shares of the server that hold files (no printers, no hidden `$` shares).
    pub fn shares(&self, acc: &Account) -> Result<Vec<String>> {
        self.with(acc, |c| {
            c.ipc_connect(&acc.host, user_of(acc), acc.password.clone()).map_err(anyhow::Error::from)?;
            // Classic NDR first: every server speaks it. smb-rs's own call (NDR64 only) stays as
            // the fallback, Samba refuses it.
            let mut names: Vec<String> = match srvsvc::list(c, &acc.host) {
                Ok(list) => list.into_iter().filter(|s| s.is_disk()).map(|s| s.name).collect(),
                // (Both failing: the first error goes on, with its SMB status for `refusal`.)
                Err(ndr) => c
                    .list_shares(&acc.host)
                    .map_err(|e| ndr.context(format!("listing the shares (NDR64: {e})")))?
                    .iter()
                    .filter(|s| s.share_type.kind() == smb_rpc::interface::ShareKind::Disk)
                    .filter_map(|s| s.netname.as_ref().map(|n| n.to_string()))
                    .collect(),
            };
            names = names
                .into_iter()
                .map(|n| n.trim_end_matches('\0').to_string())
                .filter(|n| !n.is_empty() && !n.ends_with('$'))
                .collect();
            names.sort_by_key(|n| n.to_lowercase());
            names.dedup();
            Ok(names)
        })
    }

    /// Whether `acc` may open `share` at all (a quick check of a user name and password).
    pub fn check(&self, acc: &Account, share: &str) -> Result<()> {
        self.with(acc, |c| Self::connect_share(c, acc, share).map(drop))
    }

    /// The folders and files in `dir` ("" for the top) of `share`, folders first, by name.
    pub fn list(&self, acc: &Account, share: &str, dir: &str) -> Result<Vec<DirEntry>> {
        self.with(acc, |c| {
            Self::connect_share(c, acc, share)?;
            let path = unc(&acc.host, share, dir)?;
            let d = c.create_file(&path, &FileCreateArgs::make_list_dir()).map_err(anyhow::Error::from)?;
            let d = Arc::new(d.unwrap_dir());
            let mut out = Vec::new();
            for info in d.query::<FileDirectoryInformation>("*").map_err(anyhow::Error::from)? {
                let info = info.map_err(anyhow::Error::from)?;
                let name = info.file_name.to_string();
                if name == "." || name == ".." || name.starts_with('.') || info.file_attributes.hidden() || info.file_attributes.system() {
                    continue;
                }
                out.push(DirEntry { name, folder: info.file_attributes.directory(), size: info.end_of_file });
            }
            let _ = d.close();
            out.sort_by(|a, b| b.folder.cmp(&a.folder).then_with(|| natural_cmp(&a.name, &b.name)));
            Ok(out)
        })
    }

    /// A file, for the decoder.
    pub fn open(self: &Arc<Self>, acc: &Account, share: &str, path: &str) -> Result<SmbSource> {
        let file = self.with(acc, |c| open_file(c, acc, share, path))?;
        let len = file.end_of_file();
        let modified = format!("{:?}", file.0.modified());
        Ok(SmbSource {
            shares: self.clone(),
            acc: acc.clone(),
            share: share.to_string(),
            path: path.to_string(),
            file: Some(file),
            len,
            modified,
            pos: 0,
            buf: Vec::new(),
            buf_at: 0,
        })
    }

    /// A small file whole (a cover picture), up to `limit` bytes.
    pub fn read_all(self: &Arc<Self>, acc: &Account, share: &str, path: &str, limit: u64) -> Result<Vec<u8>> {
        let mut src = self.open(acc, share, path)?;
        if src.len > limit {
            bail!("too large");
        }
        let mut out = Vec::with_capacity(src.len as usize);
        src.read_to_end(&mut out)?;
        Ok(out)
    }
}

/// Close a connection off the caller's thread (a server gone quiet takes its time to say so).
fn close(c: Arc<Client>) {
    std::thread::spawn(move || {
        let _ = c.close();
    });
}

fn user_of(acc: &Account) -> &str {
    // "/GUEST": an empty domain and the guest account. Samba takes no other spelling of a guest
    // (a bare "Guest" or an empty name ends the sign-in early); Windows and macOS take it too.
    if acc.is_guest() { "/GUEST" } else { &acc.user }
}

fn open_file(c: &Client, acc: &Account, share: &str, path: &str) -> Result<OpenFile> {
    Shares::connect_share(c, acc, share)?;
    let unc = unc(&acc.host, share, path)?;
    let res = c
        .create_file(&unc, &FileCreateArgs::make_open_existing(FileAccessMask::new().with_generic_read(true)))
        .map_err(anyhow::Error::from)?;
    let file = res.as_file().is_some().then(|| res.unwrap_file()).ok_or_else(|| anyhow!("{path} is a folder"))?;
    Ok(OpenFile(file))
}

fn unc(host: &str, share: &str, path: &str) -> Result<UncPath> {
    if host.is_empty() || host.contains(['\\', '/']) {
        bail!("bad server name {host:?}");
    }
    let mut p = UncPath::from_str(&format!(r"\\{host}")).map_err(|e| anyhow!("bad server name {host:?}: {e}"))?;
    if !share.is_empty() {
        p = p.with_share(share).map_err(|e| anyhow!("bad share name {share:?}: {e}"))?;
    }
    let path = path.trim_matches('/').replace('/', "\\");
    Ok(if path.is_empty() { p } else { p.with_path(&path) })
}

/// A file handle, closed when dropped.
struct OpenFile(smb::File);

impl OpenFile {
    fn end_of_file(&self) -> u64 {
        smb::GetLen::get_len(&self.0).unwrap_or(0)
    }
}

impl Drop for OpenFile {
    fn drop(&mut self) {
        let _ = self.0.close();
    }
}

/// Bytes asked for in one request: what every server takes (SMB 2.0.2 allows no more).
const REQUEST: usize = 64 << 10;
/// Read ahead in one go (a few requests back to back).
const READ_AHEAD: usize = 1 << 20;

/// A file on a share, as the decoder reads it: read ahead in large pieces, any part on demand.
pub struct SmbSource {
    shares: Arc<Shares>,
    acc: Account,
    share: String,
    path: String,
    file: Option<OpenFile>,
    len: u64,
    /// When the file last changed, as the server said on opening it.
    modified: String,
    pos: u64,
    buf: Vec<u8>,
    buf_at: u64,
}

impl SmbSource {
    pub fn len(&self) -> u64 {
        self.len
    }

    pub fn is_empty(&self) -> bool {
        self.len == 0
    }

    /// When the file last changed (as the server keeps it): with its length, which file it is.
    pub fn modified(&self) -> &str {
        &self.modified
    }

    /// Fill the buffer from `at` on, reopening the file once if the connection broke.
    fn fill(&mut self, at: u64) -> io::Result<()> {
        let want = READ_AHEAD.min(usize::try_from(self.len.saturating_sub(at)).unwrap_or(READ_AHEAD));
        let mut tries = 0;
        loop {
            match self.read_into(at, want) {
                Ok(()) => return Ok(()),
                Err(e) if tries < 2 => {
                    tries += 1;
                    log::warn!("smb: reading {}: {e}; opening it again", self.path);
                    self.file = None;
                    self.shares.drop_client(&self.acc);
                    std::thread::sleep(Duration::from_millis(400 * tries));
                    let f = self.shares.with(&self.acc, |c| open_file(c, &self.acc, &self.share, &self.path)).map_err(io::Error::other)?;
                    self.file = Some(f);
                }
                Err(e) => return Err(e),
            }
        }
    }

    fn read_into(&mut self, at: u64, want: usize) -> io::Result<()> {
        let file = self.file.as_ref().ok_or_else(|| io::Error::other("the file is closed"))?;
        self.buf.resize(want, 0);
        let mut got = 0;
        while got < want {
            let end = (got + REQUEST).min(want);
            let n = file.0.read_at(&mut self.buf[got..end], at + got as u64).map_err(io::Error::other)?;
            if n == 0 {
                break;
            }
            got += n;
        }
        self.buf.truncate(got);
        self.buf_at = at;
        Ok(())
    }
}

impl Read for SmbSource {
    fn read(&mut self, out: &mut [u8]) -> io::Result<usize> {
        if self.pos >= self.len || out.is_empty() {
            return Ok(0);
        }
        let in_buf = self.pos >= self.buf_at && self.pos < self.buf_at + self.buf.len() as u64;
        if !in_buf {
            self.fill(self.pos)?;
            if self.buf.is_empty() {
                return Ok(0);
            }
        }
        let from = (self.pos - self.buf_at) as usize;
        let n = out.len().min(self.buf.len() - from);
        out[..n].copy_from_slice(&self.buf[from..from + n]);
        self.pos += n as u64;
        Ok(n)
    }
}

impl Seek for SmbSource {
    fn seek(&mut self, to: SeekFrom) -> io::Result<u64> {
        let target = match to {
            SeekFrom::Start(n) => Some(n),
            SeekFrom::Current(d) => self.pos.checked_add_signed(d),
            SeekFrom::End(d) => self.len.checked_add_signed(d),
        }
        .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidInput, "can't seek there"))?;
        self.pos = target;
        Ok(target)
    }
}

impl MediaSource for SmbSource {
    fn is_seekable(&self) -> bool {
        true
    }
    fn byte_len(&self) -> Option<u64> {
        Some(self.len)
    }
}

// ---------------------------------------------------------------------------------------------
// smb:// URIs
// ---------------------------------------------------------------------------------------------

/// A file on a share, by its parts.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SmbUri {
    pub host: String,
    pub share: String,
    /// Inside the share, '/'-separated, without a leading '/' ("" for the share itself).
    pub path: String,
}

impl SmbUri {
    pub fn parse(uri: &str) -> Result<Self> {
        let rest = uri.strip_prefix("smb://").ok_or_else(|| anyhow!("not an smb:// address: {uri}"))?;
        let mut parts = rest.split('/');
        let host = decode(parts.next().unwrap_or(""))?;
        // user@host: the user name is not used from here (accounts are kept by host).
        let host = host.rsplit_once('@').map_or(host.clone(), |(_, h)| h.to_string());
        let share = decode(parts.next().unwrap_or(""))?;
        let path: Vec<String> = parts.filter(|p| !p.is_empty()).map(decode).collect::<Result<_>>()?;
        if host.is_empty() || share.is_empty() || share == "." || share == ".." || path.iter().any(|p| p == ".." || p == ".") {
            bail!("bad smb:// address: {uri}");
        }
        Ok(Self { host, share, path: path.join("/") })
    }

    pub fn to_uri(&self) -> String {
        let mut s = format!("smb://{}/{}", encode(&self.host), encode(&self.share));
        for p in self.path.split('/').filter(|p| !p.is_empty()) {
            s.push('/');
            s.push_str(&encode(p));
        }
        s
    }

    /// The file's name (the share's, for the share itself).
    pub fn name(&self) -> &str {
        self.path.rsplit('/').next().filter(|n| !n.is_empty()).unwrap_or(&self.share)
    }
}

pub fn is_smb_uri(s: &str) -> bool {
    s.starts_with("smb://")
}

fn encode(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for b in s.bytes() {
        if b.is_ascii_alphanumeric() || b"-._~!$&'()*+,;=@".contains(&b) {
            out.push(b as char);
        } else {
            out += &format!("%{b:02X}");
        }
    }
    out
}

fn decode(s: &str) -> Result<String> {
    let b = s.as_bytes();
    let mut out = Vec::with_capacity(b.len());
    let mut i = 0;
    while i < b.len() {
        if b[i] == b'%' {
            let hex = s.get(i + 1..i + 3).ok_or_else(|| anyhow!("bad escape in {s:?}"))?;
            out.push(u8::from_str_radix(hex, 16).map_err(|_| anyhow!("bad escape in {s:?}"))?);
            i += 3;
        } else {
            out.push(b[i]);
            i += 1;
        }
    }
    String::from_utf8(out).map_err(|_| anyhow!("bad text in {s:?}"))
}

/// Names in the order people expect: "Track 2" before "Track 10", case aside.
pub fn natural_cmp(a: &str, b: &str) -> std::cmp::Ordering {
    let (mut a, mut b) = (a.chars().peekable(), b.chars().peekable());
    loop {
        match (a.peek(), b.peek()) {
            (None, None) => return std::cmp::Ordering::Equal,
            (None, Some(_)) => return std::cmp::Ordering::Less,
            (Some(_), None) => return std::cmp::Ordering::Greater,
            (Some(x), Some(y)) if x.is_ascii_digit() && y.is_ascii_digit() => {
                let mut na = String::new();
                while let Some(c) = a.peek().filter(|c| c.is_ascii_digit()) {
                    na.push(*c);
                    a.next();
                }
                let mut nb = String::new();
                while let Some(c) = b.peek().filter(|c| c.is_ascii_digit()) {
                    nb.push(*c);
                    b.next();
                }
                let (ta, tb) = (na.trim_start_matches('0'), nb.trim_start_matches('0'));
                let o = ta.len().cmp(&tb.len()).then_with(|| ta.cmp(tb));
                if o != std::cmp::Ordering::Equal {
                    return o;
                }
            }
            (Some(x), Some(y)) => {
                let o = x.to_lowercase().cmp(y.to_lowercase());
                if o != std::cmp::Ordering::Equal {
                    return o;
                }
                a.next();
                b.next();
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn uris_round_trip_with_any_name() {
        let u = SmbUri { host: "nas.local".into(), share: "Music Files".into(), path: "Björk/Début (1993)/01 #1 100%.flac".into() };
        let s = u.to_uri();
        assert_eq!(s, "smb://nas.local/Music%20Files/Bj%C3%B6rk/D%C3%A9but%20(1993)/01%20%231%20100%25.flac");
        assert_eq!(SmbUri::parse(&s).unwrap(), u);
        assert_eq!(u.name(), "01 #1 100%.flac");
        assert_eq!(SmbUri::parse("smb://me@10.0.0.5/music/a.flac").unwrap().host, "10.0.0.5");
    }

    #[test]
    fn bad_uris_are_refused() {
        for bad in ["http://x/y", "smb://", "smb://host", "smb://host/", "smb://host/share/../etc/passwd", "smb://host/share/%zz"] {
            assert!(SmbUri::parse(bad).is_err(), "{bad}");
        }
    }

    #[test]
    fn unc_paths_use_backslashes() {
        let p = unc("nas", "music", "a/b/c.flac").unwrap();
        assert_eq!(p.server(), "nas");
        assert_eq!(p.share(), Some("music"));
        assert_eq!(p.path(), Some(r"a\b\c.flac"));
        assert!(unc("a/b", "music", "").is_err());
    }

    #[test]
    fn names_sort_naturally() {
        let mut v = vec!["Track 10.flac", "track 2.flac", "Track 1.flac", "cover.jpg", "Track 02b.flac"];
        v.sort_by(|a, b| natural_cmp(a, b));
        assert_eq!(v, ["cover.jpg", "Track 1.flac", "track 2.flac", "Track 02b.flac", "Track 10.flac"]);
    }

    /// A server that speaks SMB 2.0.2 at most (an old NAS, such as a QNAP TS-220): run Samba with
    /// `server max protocol = SMB2_02`, a guest share `music` and `smb ports = 4455`, then
    /// `SMB202_HOST=127.0.0.1 cargo test -p hifi-shares -- --ignored smb202`.
    #[test]
    #[ignore]
    fn smb202() {
        let host = std::env::var("SMB202_HOST").unwrap();
        let mut cfg = config();
        cfg.connection.port = Some(4455);
        let acc = Account::guest(&host);
        // The client itself first: `Shares::with` would retry on a client of its own, on port 445.
        let client = Arc::new(Client::new(cfg));
        Shares::connect_share(&client, &acc, "music").unwrap();
        let shares = Arc::new(Shares::default());
        shares.clients.lock().unwrap().insert(acc.clone(), client.clone());
        // Still that client after each call: a retry would have gone to port 445, to another server.
        let same = || assert!(Arc::ptr_eq(&shares.client(&acc), &client), "reconnected past port 4455");
        let list = shares.list(&acc, "music", "").unwrap();
        same();
        assert!(list.iter().any(|e| e.name == "a.txt"), "{:?}", list.iter().map(|e| &e.name).collect::<Vec<_>>());
        assert_eq!(shares.read_all(&acc, "music", "a.txt", 100).unwrap(), b"hello");
        same();
    }
}
