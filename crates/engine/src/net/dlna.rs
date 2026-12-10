//! UPnP/DLNA media servers as a source of music: finding them on the network (SSDP), walking
//! their folders (ContentDirectory Browse) and the tracks in them, each with the URL it plays
//! from. Minimserver, MinimServer, Asset UPnP, Twonky, Serviio, Jellyfin, Plex, Kodi, a NAS's
//! own media server, Windows Media Player's sharing, …
//!
//! The tracks themselves are read with [`super::source::HttpSource`].

use std::collections::HashMap;
use std::net::IpAddr;
use std::sync::Mutex;
use std::time::{Duration, Instant};

use anyhow::{Result, anyhow, bail};

use super::http::{self, Url};
use super::upnp::{is_local, parse_time, search_for, soap, value};

const CD: &str = "urn:schemas-upnp-org:service:ContentDirectory:1";
const TIMEOUT: Duration = Duration::from_secs(8);
/// Entries asked for at a time.
const PAGE: u32 = 200;
/// A folder bigger than this is shown cut short (a "All tracks" folder of a big library).
pub const MAX_ENTRIES: usize = 5000;
/// Unseen in searches for this long: no longer listed.
const GONE: Duration = Duration::from_secs(10 * 60);

/// A media server: a NAS, a computer sharing its music, …
#[derive(Debug, Clone, PartialEq)]
pub struct MediaServer {
    /// "dlna:" + the device's UDN: stable across restarts and address changes.
    pub uid: String,
    pub name: String,
    pub manufacturer: String,
    pub model: String,
    pub ip: IpAddr,
    /// Where its description is (to find it again without a search).
    pub location: String,
    content_directory: String,
}

/// One entry of a folder.
#[derive(Debug, Clone, PartialEq)]
pub enum Entry {
    Folder(Folder),
    Track(Item),
}

#[derive(Debug, Clone, PartialEq)]
pub struct Folder {
    pub id: String,
    pub title: String,
    /// Entries inside, if the server says.
    pub children: Option<u32>,
    pub art: Option<String>,
}

/// A track on the server.
#[derive(Debug, Clone, PartialEq, Default)]
pub struct Item {
    pub id: String,
    pub title: String,
    pub artist: Option<String>,
    pub album: Option<String>,
    pub album_artist: Option<String>,
    pub genre: Option<String>,
    pub year: Option<u32>,
    pub track_number: Option<u32>,
    pub disc_number: Option<u32>,
    pub duration: Option<f64>,
    /// Where it plays from (http://).
    pub url: String,
    pub mime: Option<String>,
    pub size: Option<u64>,
    pub sample_rate: Option<u32>,
    pub bits: Option<u32>,
    pub channels: Option<u32>,
    pub art: Option<String>,
}

/// A page of a folder.
#[derive(Debug, Clone, PartialEq)]
pub struct Page {
    pub entries: Vec<Entry>,
    /// Entries in the folder in all, if the server says.
    pub total: Option<u32>,
    /// How many this page took from the folder (some may not have been understood).
    pub returned: u32,
}

impl MediaServer {
    /// Part of a folder ("0" is the top of every server).
    pub fn browse_page(&self, id: &str, start: u32, count: u32) -> Result<Page> {
        let (start, count) = (start.to_string(), count.to_string());
        let body = soap(
            &self.content_directory,
            CD,
            "Browse",
            &[("ObjectID", id), ("BrowseFlag", "BrowseDirectChildren"), ("Filter", "*"), ("StartingIndex", &start), ("RequestedCount", &count), ("SortCriteria", "")],
            TIMEOUT,
        )?;
        let didl = value(&body, "Result").ok_or_else(|| anyhow!("the server's answer has no Result"))?;
        let total = value(&body, "TotalMatches").and_then(|t| t.trim().parse().ok()).filter(|t| *t > 0);
        let returned = value(&body, "NumberReturned").and_then(|t| t.trim().parse().ok());
        let base = Url::parse(&self.location)?;
        let entries = parse_didl(&didl, &base)?;
        Ok(Page { returned: returned.unwrap_or(entries.len() as u32), entries, total })
    }

    /// A whole folder (up to [`MAX_ENTRIES`]), in the server's order.
    pub fn browse(&self, id: &str) -> Result<Vec<Entry>> {
        let mut all = Vec::new();
        let mut start = 0u32;
        // Pages as long as the server gives (many give 50 whatever is asked for), until it
        // gives none or says that was all (TotalMatches 0: it doesn't know). Bounded by what
        // it has handed over, so one sending only entries we skip (pictures) still stops, and
        // by pages: a full folder at 50 a page takes 100, one handing out 1 a page gets 200.
        let mut pages = 0;
        while all.len() < MAX_ENTRIES && (start as usize) < MAX_ENTRIES * 4 && pages < MAX_ENTRIES / 25 {
            pages += 1;
            let page = self.browse_page(id, start, PAGE)?;
            if page.returned == 0 {
                break;
            }
            all.extend(page.entries);
            start = start.saturating_add(page.returned);
            if page.total.is_some_and(|t| t > 0 && start >= t) {
                break;
            }
        }
        all.truncate(MAX_ENTRIES);
        Ok(all)
    }
}

// ---------------------------------------------------------------------------------------------
// DIDL-Lite
// ---------------------------------------------------------------------------------------------

/// The folders and audio tracks of a DIDL-Lite document (pictures, videos and the rest are
/// left out). Relative URLs are resolved against `base`.
pub fn parse_didl(xml: &str, base: &Url) -> Result<Vec<Entry>> {
    let doc = roxmltree::Document::parse_with_options(xml, roxmltree::ParsingOptions { allow_dtd: false, ..Default::default() })?;
    let text = |n: roxmltree::Node, name: &str| {
        n.children().find(|c| c.tag_name().name() == name).and_then(|c| c.text()).map(|t| t.trim().to_string()).filter(|t| !t.is_empty())
    };
    // Only addresses on the server itself, or elsewhere on this network: a DIDL document can't
    // send us anywhere else (nor to an smb:// or file:// address).
    let abs = |u: String| Some(if u.contains("://") { u } else { base.join(&u) }).filter(|u| allowed(u, base));
    let mut out = Vec::new();
    for n in doc.root_element().children().filter(|n| n.is_element()) {
        let id = n.attribute("id").unwrap_or("").to_string();
        let title = text(n, "title").unwrap_or_default();
        let class = text(n, "class").unwrap_or_default();
        let art = text(n, "albumArtURI").and_then(abs);
        match n.tag_name().name() {
            "container" => out.push(Entry::Folder(Folder { id, title, children: n.attribute("childCount").and_then(|c| c.parse().ok()), art })),
            "item" if class.starts_with("object.item.audioItem") || class.is_empty() => {
                let Some((res, url)) = pick_res(n, |t| abs(t.trim().to_string())) else { continue };
                let mime = res.attribute("protocolInfo").and_then(|p| p.split(':').nth(2)).map(|m| m.to_ascii_lowercase());
                // Several artists come as several elements: the album artist has role
                // AlbumArtist, the performer none (or Performer).
                let artists: Vec<(Option<&str>, String)> = n
                    .children()
                    .filter(|c| matches!(c.tag_name().name(), "artist" | "creator"))
                    .filter_map(|c| Some((c.attribute("role"), c.text()?.trim().to_string())))
                    .filter(|(_, t)| !t.is_empty())
                    .collect();
                let album_artist = artists.iter().find(|(r, _)| r.is_some_and(|r| r.eq_ignore_ascii_case("AlbumArtist"))).map(|(_, a)| a.clone());
                let artist = artists
                    .iter()
                    .find(|(r, _)| r.is_none_or(|r| r.eq_ignore_ascii_case("Performer")))
                    .or(artists.first())
                    .map(|(_, a)| a.clone());
                let num = |a: &str| res.attribute(a).and_then(|v| v.trim().parse::<u64>().ok());
                out.push(Entry::Track(Item {
                    id,
                    title,
                    artist,
                    album: text(n, "album"),
                    album_artist,
                    genre: text(n, "genre"),
                    year: text(n, "date").and_then(|d| d.get(..4).and_then(|y| y.parse().ok())),
                    track_number: text(n, "originalTrackNumber").and_then(|t| t.parse().ok()),
                    disc_number: text(n, "originalDiscNumber").and_then(|t| t.parse().ok()),
                    duration: res.attribute("duration").and_then(parse_time),
                    url,
                    mime,
                    size: num("size"),
                    sample_rate: num("sampleFrequency").map(|v| v as u32),
                    bits: num("bitsPerSample").map(|v| v as u32),
                    channels: num("nrAudioChannels").map(|v| v as u32),
                    art,
                }));
            }
            _ => {}
        }
    }
    Ok(out)
}

/// An http:// address on the server `base` is on, or on another device of this network.
pub(crate) fn allowed(url: &str, base: &Url) -> bool {
    let Ok(u) = Url::parse(url) else { return false };
    url.trim_start().starts_with("http://") && (u.host.eq_ignore_ascii_case(&base.host) || u.host.parse::<IpAddr>().is_ok_and(is_local))
}

/// The resource to play of an item: the file as it is, not one of the copies a server converts
/// on the fly (DLNA.ORG_CI=1) to MP3 or L16 for players that can't take the original.
/// Only resources `url` takes (an address we may fetch) are considered.
fn pick_res<'a>(item: roxmltree::Node<'a, 'a>, url: impl Fn(&str) -> Option<String>) -> Option<(roxmltree::Node<'a, 'a>, String)> {
    // (Never raw PCM, audio/L16 and the like: samples with no header to say what they are.)
    let raw = |r: &roxmltree::Node| r.attribute("protocolInfo").and_then(|p| p.split(':').nth(2)).is_some_and(|m| m.to_ascii_lowercase().starts_with("audio/l"));
    let res: Vec<_> = item.children().filter(|c| c.tag_name().name() == "res" && !raw(c)).filter_map(|r| Some((r, url(r.text()?)?))).collect();
    let info = |r: &&(roxmltree::Node, String)| r.0.attribute("protocolInfo").unwrap_or("").to_ascii_lowercase();
    let http = |r: &&(roxmltree::Node, String)| info(r).starts_with("http-get:");
    let audio = |r: &&(roxmltree::Node, String)| info(r).split(':').nth(2).is_some_and(|m| m.starts_with("audio/") || m == "application/ogg" || m == "application/octet-stream");
    let original = |r: &&(roxmltree::Node, String)| !info(r).contains("dlna.org_ci=1");
    res.iter()
        .filter(http)
        .filter(audio)
        .find(original)
        .or_else(|| res.iter().filter(http).find(audio))
        .or_else(|| res.iter().find(http))
        .cloned()
}

// ---------------------------------------------------------------------------------------------
// Discovery
// ---------------------------------------------------------------------------------------------

/// Read a device description; Err unless it is a media server on the local network.
pub fn describe_at(location: &str) -> Result<MediaServer> {
    let loc = Url::parse(location)?;
    let ip: IpAddr = loc.host.parse().map_err(|_| anyhow!("server address {} isn't an IP", loc.host))?;
    if !is_local(ip) {
        bail!("{ip} isn't on the local network");
    }
    let r = http::request(location, &[], None, TIMEOUT)?;
    if r.status != 200 {
        bail!("description: HTTP {}", r.status);
    }
    parse_description(&r.body, location, ip)
}

fn parse_description(xml: &str, location: &str, ip: IpAddr) -> Result<MediaServer> {
    let loc = Url::parse(location)?;
    let doc = roxmltree::Document::parse(xml)?;
    let base_url = doc.descendants().find(|n| n.tag_name().name() == "URLBase").and_then(|n| n.text()).map(str::trim).unwrap_or(location);
    let base = Url::parse(base_url).ok().filter(|b| b.host == loc.host).unwrap_or(loc);
    let child_text = |n: roxmltree::Node, name: &str| n.children().find(|c| c.tag_name().name() == name).and_then(|c| c.text()).map(|t| t.trim().to_string());
    let devices: Vec<_> = doc.descendants().filter(|n| n.tag_name().name() == "device").collect();
    for d in &devices {
        let Some(control) = d
            .children()
            .filter(|c| c.tag_name().name() == "serviceList")
            .flat_map(|l| l.children().filter(|s| s.tag_name().name() == "service"))
            .find(|s| child_text(*s, "serviceType").is_some_and(|t| t.contains(":service:ContentDirectory:")))
            .and_then(|s| child_text(s, "controlURL"))
        else {
            continue;
        };
        let content_directory = base.join(&control);
        if !Url::parse(&content_directory).is_ok_and(|u| u.host == base.host) {
            continue;
        }
        let udn = child_text(*d, "UDN").unwrap_or_else(|| location.to_string());
        let model = child_text(*d, "modelName").unwrap_or_default();
        return Ok(MediaServer {
            uid: format!("dlna:{}", udn.trim_start_matches("uuid:")),
            name: child_text(*d, "friendlyName").filter(|n| !n.is_empty()).unwrap_or_else(|| model.clone()),
            manufacturer: child_text(*d, "manufacturer").unwrap_or_default(),
            model,
            ip,
            location: location.to_string(),
            content_directory,
        });
    }
    bail!("not a media server")
}

struct Known {
    server: MediaServer,
    seen: Instant,
}

static KNOWN: Mutex<Option<HashMap<String, Known>>> = Mutex::new(None);

/// Look for media servers for `wait` (2–3 s finds them all) and list every one seen lately,
/// by name.
pub fn discover(wait: Duration) -> Vec<MediaServer> {
    if let Ok(locations) = search_for(&["urn:schemas-upnp-org:device:MediaServer:1", "urn:schemas-upnp-org:service:ContentDirectory:1"], wait) {
        // A home network has a few; a crowded one is read 16 at a time, at most 64 of them.
        let locations: Vec<String> = locations.into_iter().take(64).collect();
        let now = Instant::now();
        for batch in locations.chunks(16) {
            let handles: Vec<_> = batch.iter().cloned().map(|loc| std::thread::spawn(move || describe_at(&loc).ok())).collect();
            let found: Vec<MediaServer> = handles.into_iter().filter_map(|h| h.join().ok().flatten()).collect();
            // (Locked only to put them in: listing the servers doesn't wait for slow ones.)
            let mut k = KNOWN.lock().unwrap();
            let known = k.get_or_insert_with(HashMap::new);
            for server in found {
                known.insert(server.uid.clone(), Known { server, seen: now });
            }
        }
    }
    known()
}

/// The servers seen lately, by name (no search).
pub fn known() -> Vec<MediaServer> {
    let mut k = KNOWN.lock().unwrap();
    let known = k.get_or_insert_with(HashMap::new);
    known.retain(|_, e| e.seen.elapsed() < GONE);
    let mut list: Vec<MediaServer> = known.values().map(|e| e.server.clone()).collect();
    list.sort_by(|a, b| a.name.to_lowercase().cmp(&b.name.to_lowercase()).then(a.uid.cmp(&b.uid)));
    list
}

/// A server by its uid: one seen lately, else at `location` (where it was last time), else
/// after a fresh search.
pub fn find(uid: &str, location: Option<&str>) -> Result<MediaServer> {
    if let Some(e) = KNOWN.lock().unwrap().get_or_insert_with(HashMap::new).get(uid) {
        return Ok(e.server.clone());
    }
    let remember = |s: MediaServer| {
        KNOWN.lock().unwrap().get_or_insert_with(HashMap::new).insert(s.uid.clone(), Known { server: s.clone(), seen: Instant::now() });
        s
    };
    if let Some(s) = location.and_then(|l| describe_at(l).ok()).filter(|s| s.uid == uid) {
        return Ok(remember(s));
    }
    discover(Duration::from_secs(3)).into_iter().find(|s| s.uid == uid).ok_or_else(|| anyhow!("the media server isn't answering"))
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use std::io::{BufReader, Write};
    use std::net::{Ipv4Addr, TcpListener};

    const DESCRIPTION: &str = r#"<?xml version="1.0"?>
<root xmlns="urn:schemas-upnp-org:device-1-0"><device>
<deviceType>urn:schemas-upnp-org:device:MediaServer:1</deviceType>
<friendlyName>Shelf NAS</friendlyName><manufacturer>Acme</manufacturer><modelName>Box 2</modelName>
<UDN>uuid:1234-abcd</UDN>
<serviceList>
<service><serviceType>urn:schemas-upnp-org:service:ConnectionManager:1</serviceType><controlURL>/cm</controlURL></service>
<service><serviceType>urn:schemas-upnp-org:service:ContentDirectory:1</serviceType><controlURL>/cd/control</controlURL></service>
</serviceList></device></root>"#;

    pub const DIDL: &str = r#"<DIDL-Lite xmlns="urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:upnp="urn:schemas-upnp-org:metadata-1-0/upnp/">
<container id="1$4" parentID="1" childCount="12" restricted="1"><dc:title>Kind of Blue</dc:title><upnp:class>object.container.album.musicAlbum</upnp:class><upnp:albumArtURI>/art/4.jpg</upnp:albumArtURI></container>
<item id="1$7" parentID="1" restricted="1"><dc:title>So What</dc:title>
<upnp:artist role="AlbumArtist">Miles Davis</upnp:artist><upnp:artist>Miles Davis Sextet</upnp:artist><dc:creator>Miles Davis</dc:creator>
<upnp:album>Kind of Blue</upnp:album><upnp:genre>Jazz</upnp:genre><dc:date>1959-08-17</dc:date><upnp:originalTrackNumber>1</upnp:originalTrackNumber>
<upnp:class>object.item.audioItem.musicTrack</upnp:class>
<res protocolInfo="http-get:*:audio/mpeg:DLNA.ORG_PN=MP3;DLNA.ORG_CI=1" duration="0:09:22.000">http://10.0.0.2:9000/t/7.mp3</res>
<res protocolInfo="http-get:*:audio/x-flac:*" duration="0:09:22.500" size="61234567" sampleFrequency="96000" bitsPerSample="24" nrAudioChannels="2">/t/7.flac</res>
</item>
<item id="1$8" parentID="1" restricted="1"><dc:title>A picture</dc:title><upnp:class>object.item.imageItem.photo</upnp:class><res protocolInfo="http-get:*:image/jpeg:*">http://10.0.0.2:9000/p.jpg</res></item>
</DIDL-Lite>"#;

    #[test]
    fn reads_folders_and_tracks_and_picks_the_original_file() {
        let base = Url::parse("http://10.0.0.2:9000/desc.xml").unwrap();
        let e = parse_didl(DIDL, &base).unwrap();
        assert_eq!(e.len(), 2, "the picture is left out");
        assert_eq!(e[0], Entry::Folder(Folder { id: "1$4".into(), title: "Kind of Blue".into(), children: Some(12), art: Some("http://10.0.0.2:9000/art/4.jpg".into()) }));
        let Entry::Track(t) = &e[1] else { panic!() };
        assert_eq!(t.url, "http://10.0.0.2:9000/t/7.flac");
        assert_eq!(t.mime.as_deref(), Some("audio/x-flac"));
        assert_eq!(t.artist.as_deref(), Some("Miles Davis Sextet"));
        assert_eq!(t.album_artist.as_deref(), Some("Miles Davis"));
        assert_eq!((t.year, t.track_number, t.sample_rate, t.bits, t.channels), (Some(1959), Some(1), Some(96000), Some(24), Some(2)));
        assert_eq!(t.size, Some(61234567));
        assert!((t.duration.unwrap() - 562.5).abs() < 1e-9);
    }

    #[test]
    fn addresses_off_the_network_are_left_out() {
        let base = Url::parse("http://10.0.0.2:9000/desc.xml").unwrap();
        let didl = DIDL.replace("/t/7.flac", "http://203.0.113.9/t/7.flac").replace("/art/4.jpg", "smb://10.0.0.2/x/a.jpg");
        let e = parse_didl(&didl, &base).unwrap();
        let Entry::Folder(f) = &e[0] else { panic!() };
        assert_eq!(f.art, None);
        // The public original is refused, so the server's own MP3 copy is what plays.
        let Entry::Track(t) = &e[1] else { panic!() };
        assert_eq!(t.url, "http://10.0.0.2:9000/t/7.mp3");
        assert!(allowed("http://nas.local:8200/a.flac", &Url::parse("http://nas.local:8200/d.xml").unwrap()));
        assert!(allowed("http://192.168.1.4/a.flac", &base));
        assert!(!allowed("http://example.com/a.flac", &base));
        assert!(!allowed("https://10.0.0.2/a.flac", &base));
    }

    #[test]
    fn finds_the_content_directory_in_a_description() {
        let s = parse_description(DESCRIPTION, "http://10.0.0.2:9000/desc.xml", "10.0.0.2".parse().unwrap()).unwrap();
        assert_eq!(s.uid, "dlna:1234-abcd");
        assert_eq!(s.name, "Shelf NAS");
        assert_eq!(s.content_directory, "http://10.0.0.2:9000/cd/control");
        assert!(parse_description(&DESCRIPTION.replace("ContentDirectory", "AVTransport"), "http://10.0.0.2:9000/d", "10.0.0.2".parse().unwrap()).is_err());
    }

    /// A media server on loopback with one folder of `n` tracks, answering pages of at most
    /// 50 whatever is asked for (as some do); `total`: whether it says how many there are
    /// (TotalMatches 0 when not).
    fn fake_server(n: usize, total: bool) -> MediaServer {
        let total = if total { n } else { 0 };
        let l = TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).unwrap();
        let port = l.local_addr().unwrap().port();
        std::thread::spawn(move || {
            for conn in l.incoming() {
                let Ok(mut c) = conn else { break };
                let Ok(req) = http::read_request(&c, 1 << 16) else { continue };
                let body = String::from_utf8_lossy(&req.body).into_owned();
                let start: usize = value(&body, "StartingIndex").and_then(|s| s.parse().ok()).unwrap_or(0);
                let count: usize = value(&body, "RequestedCount").and_then(|s| s.parse().ok()).unwrap_or(0).min(50);
                let items: String = (start..(start + count).min(n))
                    .map(|i| format!("<item id=\"t{i}\"><dc:title>Track {i}</dc:title><upnp:class>object.item.audioItem.musicTrack</upnp:class><res protocolInfo=\"http-get:*:audio/flac:*\">/t/{i}.flac</res></item>"))
                    .collect();
                let didl = format!("<DIDL-Lite xmlns=\"urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/\" xmlns:dc=\"http://purl.org/dc/elements/1.1/\" xmlns:upnp=\"urn:schemas-upnp-org:metadata-1-0/upnp/\">{items}</DIDL-Lite>");
                let returned = (start + count).min(n).saturating_sub(start);
                let answer = format!(
                    "<?xml version=\"1.0\"?><s:Envelope xmlns:s=\"http://schemas.xmlsoap.org/soap/envelope/\"><s:Body><u:BrowseResponse xmlns:u=\"{CD}\"><Result>{}</Result><NumberReturned>{returned}</NumberReturned><TotalMatches>{total}</TotalMatches><UpdateID>1</UpdateID></u:BrowseResponse></s:Body></s:Envelope>",
                    super::super::upnp::escape(&didl)
                );
                let _ = write!(c, "HTTP/1.1 200 OK\r\nContent-Type: text/xml\r\nContent-Length: {}\r\n\r\n{answer}", answer.len());
                drop(BufReader::new(c));
            }
        });
        MediaServer {
            uid: "dlna:test".into(),
            name: "Test".into(),
            manufacturer: String::new(),
            model: String::new(),
            ip: Ipv4Addr::LOCALHOST.into(),
            location: format!("http://127.0.0.1:{port}/desc.xml"),
            content_directory: format!("http://127.0.0.1:{port}/cd"),
        }
    }

    #[test]
    fn a_folder_is_read_page_by_page_to_the_end() {
        let s = fake_server(437, true);
        let all = s.browse("0").unwrap();
        assert_eq!(all.len(), 437);
        let Entry::Track(last) = &all[436] else { panic!() };
        assert_eq!(last.title, "Track 436");
        assert!(last.url.ends_with("/t/436.flac") && last.url.starts_with("http://127.0.0.1:"));
        // Pages of 50 to the end, with or without a count; a big folder cut at MAX_ENTRIES.
        assert_eq!(fake_server(3000, false).browse("0").unwrap().len(), 3000);
        assert_eq!(fake_server(4000, true).browse("0").unwrap().len(), 4000);
        assert_eq!(fake_server(MAX_ENTRIES + 700, true).browse("0").unwrap().len(), MAX_ENTRIES);
    }

    #[test]
    fn raw_pcm_resources_are_left_out() {
        let base = Url::parse("http://10.0.0.2:9000/cd").unwrap();
        let item = |res: &str| format!("<DIDL-Lite xmlns=\"urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/\" xmlns:dc=\"http://purl.org/dc/elements/1.1/\" xmlns:upnp=\"urn:schemas-upnp-org:metadata-1-0/upnp/\"><item id=\"1\"><dc:title>T</dc:title><upnp:class>object.item.audioItem.musicTrack</upnp:class>{res}</item></DIDL-Lite>");
        let l16 = r#"<res protocolInfo="http-get:*:audio/L16;rate=44100;channels=2:DLNA.ORG_PN=LPCM">/t/1.pcm</res>"#;
        assert!(parse_didl(&item(l16), &base).unwrap().is_empty());
        let both = format!(r#"{l16}<res protocolInfo="http-get:*:audio/x-flac:DLNA.ORG_CI=1">/t/1.flac</res>"#);
        let [Entry::Track(t)] = &parse_didl(&item(&both), &base).unwrap()[..] else { panic!() };
        assert!(t.url.ends_with("/t/1.flac"));
    }
}
