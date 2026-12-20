//! Music inside an archive, through the native shell's door: the library lists the tracks of a
//! zip in a folder it scans, under the archive as their folder, and the album's cover (a picture
//! beside the tracks, inside the archive) is cached as any other, whole and small.
//!
//! A process of its own (the core starts once in one, see `door.rs`): scans list archives here
//! whatever the platform this runs on, which is a switch of the whole process.

use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

use bitspring_native::native::{self, Config};
use serde_json::{Value, json};

/// Half a second of a 440 Hz tone, 44.1 kHz, 16 bits, stereo.
fn wav() -> Vec<u8> {
    let (rate, channels, frames) = (44_100u32, 2u16, 22_050u32);
    let data_len = frames * u32::from(channels) * 2;
    let mut out = Vec::new();
    out.extend_from_slice(b"RIFF");
    out.extend_from_slice(&(36 + data_len).to_le_bytes());
    out.extend_from_slice(b"WAVEfmt ");
    out.extend_from_slice(&16u32.to_le_bytes());
    out.extend_from_slice(&1u16.to_le_bytes()); // PCM
    out.extend_from_slice(&channels.to_le_bytes());
    out.extend_from_slice(&rate.to_le_bytes());
    out.extend_from_slice(&(rate * u32::from(channels) * 2).to_le_bytes());
    out.extend_from_slice(&(channels * 2).to_le_bytes());
    out.extend_from_slice(&16u16.to_le_bytes());
    out.extend_from_slice(b"data");
    out.extend_from_slice(&data_len.to_le_bytes());
    for i in 0..frames {
        let v = ((i as f64 * 440.0 * std::f64::consts::TAU / f64::from(rate)).sin() * 8000.0) as i16;
        for _ in 0..channels {
            out.extend_from_slice(&v.to_le_bytes());
        }
    }
    out
}

/// A cover bigger than the grid's copy (512 px), so `cover_path` with `small` makes one.
fn cover() -> Vec<u8> {
    let img = image::RgbImage::from_fn(600, 600, |x, y| image::Rgb([(x % 256) as u8, (y % 256) as u8, 90]));
    let mut out = std::io::Cursor::new(Vec::new());
    img.write_to(&mut out, image::ImageFormat::Jpeg).unwrap();
    out.into_inner()
}

fn crc32(bytes: &[u8]) -> u32 {
    !bytes.iter().fold(!0u32, |crc, &b| (0..8).fold(crc ^ u32::from(b), |c, _| (c >> 1) ^ (0xEDB8_8320 & (c & 1).wrapping_neg())))
}

/// A zip of `files`, stored as they are, their names in UTF-8.
fn write_zip(path: &Path, files: &[(&str, &[u8])]) {
    let (mut out, mut directory) = (Vec::new(), Vec::new());
    for (name, bytes) in files {
        let at = out.len() as u32;
        // version, flags (UTF-8 names), method (stored), time, date, crc, sizes, name and extra lengths
        let mut head = Vec::new();
        head.extend_from_slice(&20u16.to_le_bytes());
        head.extend_from_slice(&0x0800u16.to_le_bytes());
        head.extend_from_slice(&[0; 6]);
        head.extend_from_slice(&crc32(bytes).to_le_bytes());
        head.extend_from_slice(&(bytes.len() as u32).to_le_bytes());
        head.extend_from_slice(&(bytes.len() as u32).to_le_bytes());
        head.extend_from_slice(&(name.len() as u16).to_le_bytes());
        head.extend_from_slice(&0u16.to_le_bytes());
        out.extend_from_slice(b"PK\x03\x04");
        out.extend_from_slice(&head);
        out.extend_from_slice(name.as_bytes());
        out.extend_from_slice(bytes);
        directory.extend_from_slice(b"PK\x01\x02");
        directory.extend_from_slice(&20u16.to_le_bytes()); // made by
        directory.extend_from_slice(&head);
        directory.extend_from_slice(&[0; 10]); // comment length, disk, attributes
        directory.extend_from_slice(&at.to_le_bytes());
        directory.extend_from_slice(name.as_bytes());
    }
    let at = out.len() as u32;
    out.extend_from_slice(&directory);
    out.extend_from_slice(b"PK\x05\x06\0\0\0\0");
    out.extend_from_slice(&(files.len() as u16).to_le_bytes());
    out.extend_from_slice(&(files.len() as u16).to_le_bytes());
    out.extend_from_slice(&(directory.len() as u32).to_le_bytes());
    out.extend_from_slice(&at.to_le_bytes());
    out.extend_from_slice(&0u16.to_le_bytes());
    std::fs::write(path, out).unwrap();
}

fn ok(command: &str, args: Value) -> Value {
    match native::invoke(command, &args.to_string()) {
        Ok(answer) => serde_json::from_str(&answer).expect("an answer is JSON"),
        Err(error) => panic!("{command} failed: {error}"),
    }
}

#[test]
fn an_archive_in_a_folder_is_an_album_with_its_cover() {
    let root = tempfile::tempdir().unwrap().keep();
    let dir = |name: &str| {
        let d = root.join(name);
        std::fs::create_dir_all(&d).unwrap();
        d
    };
    let music = dir("music");
    let (tone, picture) = (wav(), cover());
    let archive = music.join("Артист - Альбом.zip");
    write_zip(&archive, &[("CD 1/01 - Тон.wav", &tone), ("CD 1/02 - Tone.wav", &tone), ("CD 1/cover.jpg", &picture)]);
    let cache = dir("cache");
    let config = Config {
        data_dir: dir("data"),
        cache_dir: cache.clone(),
        local_data_dir: dir("local"),
        document_dir: Some(dir("documents")),
        download_dir: Some(dir("downloads")),
        version: "9.8.7".into(),
    };
    native::start(config, Box::new(|_, _| {})).expect("the core starts");

    ok("library_add_folder", json!({ "path": music.to_string_lossy() }));
    let deadline = Instant::now() + Duration::from_secs(60);
    loop {
        let s = ok("library_status", json!({}));
        if s["scanning"].is_null() && s["tracks"] == 2 {
            break;
        }
        assert!(Instant::now() < deadline, "the scan didn't finish: {s}");
        std::thread::sleep(Duration::from_millis(100));
    }

    // the tracks are under the archive, as under a folder of that name
    let tracks = ok("library_tracks", json!({}));
    let tracks = tracks.as_array().unwrap();
    let inside = archive.join("CD 1").join("01 - Тон.wav").to_string_lossy().into_owned();
    let track = tracks.iter().find(|t| t["path"] == inside.as_str()).unwrap_or_else(|| panic!("no {inside} in {tracks:?}"));
    assert_eq!(track["title"], "01 - Тон");
    assert_eq!(track["sampleRate"], 44_100);
    assert_eq!(track["format"], "WAV");
    assert_eq!(track["tagsEditable"], false, "nothing is written into an archive");

    // dropped on the queue, the folder and the archive itself give the music inside, in order
    for dropped in [&music, &archive] {
        let queued = ok("expand_paths", json!({ "paths": [dropped.to_string_lossy()] }));
        let paths: Vec<&str> = queued.as_array().unwrap().iter().map(|e| e["path"].as_str().unwrap()).collect();
        assert_eq!(paths.len(), 2, "{queued}");
        assert_eq!(paths[0], inside.as_str());
    }

    // one album, named after the archive (the tracks have no tags), with the picture beside them
    let albums = ok("library_albums", json!({}));
    let albums = albums.as_array().unwrap();
    assert_eq!(albums.len(), 1, "{albums:?}");
    let album = &albums[0];
    assert_eq!(album["id"], track["albumId"]);
    assert_eq!(album["trackCount"], 2);
    assert_eq!(album["hasCover"], true);

    // the cover is kept as a file both ways, and the whole one isn't made again while the
    // archive hasn't changed
    let id = album["id"].as_str().unwrap();
    let whole = |small: bool| PathBuf::from(ok("cover_path", json!({ "id": id, "small": small })).as_str().expect("a cover"));
    let (full, small) = (whole(false), whole(true));
    assert!(full.starts_with(&cache) && small.starts_with(&cache), "{} {}", full.display(), small.display());
    assert_eq!(std::fs::read(&full).unwrap(), picture);
    assert!(small.is_file() && small != full, "a 600 px cover gets a small copy");
    assert!(image::load_from_memory(&std::fs::read(&small).unwrap()).unwrap().width() <= 512);
    let made = std::fs::metadata(&full).unwrap().modified().unwrap();
    std::thread::sleep(Duration::from_millis(20));
    assert_eq!(whole(false), full);
    assert!(std::fs::metadata(&full).unwrap().modified().unwrap() >= made);
}
