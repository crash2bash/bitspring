//! Cyrillic tags read as Western text.
//!
//! ID3v1 names no encoding, and ID3v2's "Latin-1" was filled by Windows taggers with whatever
//! the system used: Windows-1251 in Russia, Ukraine, Belarus, Bulgaria. Read by the letter of
//! the standard, "Кино" comes out as "Êèíî". Latin-1 is byte for character, so the bytes are
//! still there to be read again.

use crate::TrackMeta;

/// Read a file's words again as Windows-1251 where that is what they are. For tags whose
/// encoding can't be trusted only (ID3): Vorbis comments, MP4 and APE tags are
/// UTF-8, and say what they mean.
///
/// ID3v2 names the encoding of each field, so one may be right among the misread: a field with
/// Western words and no Cyrillic ones ("Björk") stays.
pub(crate) fn fix(meta: &mut TrackMeta) {
    let mut fields = [&mut meta.title, &mut meta.artist, &mut meta.album, &mut meta.album_artist, &mut meta.genre];
    if misread(fields.iter().filter_map(|f| f.as_deref())) {
        for text in fields.iter_mut().filter_map(|f| f.as_mut()).filter(|t| one_byte(t)) {
            let w = Words::of([text.as_str()]);
            if w.western > 0 && w.cyrillic == 0 {
                continue;
            }
            *text = reread(text);
        }
    }
}

/// [`fix`] for one long text, the lyrics: read again as Windows-1251, or None where it is not that.
/// No Cyrillic song does without a word of three letters; Icelandic has many of two ("þú").
pub(crate) fn fixed(text: &str) -> Option<String> {
    (misread([text]) && Words::of([text]).longest >= 3).then(|| reread(text))
}

/// Whether `texts`, the words of one file, are Windows-1251 read as Latin-1. Told by all of
/// them together: a title may be one letter long.
///
/// A Cyrillic word is accented letters throughout ("Êèíî"); a Western one has a few among plain
/// ones ("créée"), and hardly ever more than two in a word of nothing else ("Öö").
pub(crate) fn misread<'a>(texts: impl IntoIterator<Item = &'a str>) -> bool {
    let w = Words::of(texts);
    w.longest >= 2 && w.letters >= 3 && w.cyrillic > w.western && w.odd * 2 < w.cyrillic
}

/// The words with letters past plain Latin, counted.
#[derive(Default)]
struct Words {
    /// Of such letters throughout.
    cyrillic: usize,
    /// With plain letters among them.
    western: usize,
    /// Things no text in Windows-1251 has.
    odd: usize,
    /// Letters of the `cyrillic` words, and of the longest of them.
    letters: usize,
    longest: usize,
}

impl Words {
    fn of<'a>(texts: impl IntoIterator<Item = &'a str>) -> Self {
        let mut n = Self::default();
        for text in texts.into_iter().filter(|t| one_byte(t)) {
            let chars: Vec<char> = text.chars().collect();
            // A sign where a letter should be: the bytes of some other encoding (Chinese).
            n.odd += chars.windows(3).filter(|w| is_letter(w[0]) && is_sign(w[1]) && is_letter(w[2])).count();
            for word in chars.split(|&c| !is_letter(c)) {
                let high = word.iter().filter(|&&c| c >= '\u{c0}').count();
                if high == 0 {
                    continue;
                }
                if word.iter().any(char::is_ascii) {
                    n.western += 1;
                    continue;
                }
                n.cyrillic += 1;
                n.letters += high;
                n.longest = n.longest.max(high);
                // A capital after a small letter: not a word in this encoding.
                n.odd += usize::from(word.windows(2).any(|w| !is_capital(w[0]) && is_capital(w[1])));
            }
        }
        n
    }
}

/// Text that was one byte a character: nothing in it is past Latin-1, but for the sign that
/// stands for a byte the reader had no character for.
fn one_byte(text: &str) -> bool {
    text.chars().all(|c| c <= '\u{ff}' || c == char::REPLACEMENT_CHARACTER)
}

/// A letter in Windows-1251 (the Russian, Ukrainian, Belarusian and Bulgarian ones), or a plain
/// Latin one.
fn is_letter(c: char) -> bool {
    c.is_ascii_alphabetic()
        || ('\u{c0}'..='\u{ff}').contains(&c)
        || matches!(c, '\u{a1}' | '\u{a2}' | '\u{a5}' | '\u{a8}' | '\u{aa}' | '\u{af}' | '\u{b2}' | '\u{b3}' | '\u{b4}' | '\u{b8}' | '\u{ba}' | '\u{bf}')
}

/// Of those that aren't plain Latin: whether it is a capital.
fn is_capital(c: char) -> bool {
    ('\u{c0}'..='\u{df}').contains(&c) || matches!(c, '\u{a1}' | '\u{a5}' | '\u{a8}' | '\u{aa}' | '\u{af}' | '\u{b2}')
}

/// A printed sign in Windows-1251's upper half (not a space, a soft hyphen or a middle dot).
fn is_sign(c: char) -> bool {
    ('\u{a1}'..='\u{bf}').contains(&c) && !is_letter(c) && !matches!(c, '\u{ad}' | '\u{b7}')
}

/// The text its bytes make in Windows-1251. The ID3v2 reader gives U+FFFD for 0x80–0x9F, where
/// the dashes, quotes and the apostrophe are: the two that can be told by their place are put
/// back.
fn reread(text: &str) -> String {
    let chars: Vec<char> = text.chars().collect();
    let mut out = String::with_capacity(text.len());
    for (i, &c) in chars.iter().enumerate() {
        let near = |at: Option<usize>, is: fn(char) -> bool| at.and_then(|j| chars.get(j)).is_some_and(|&c| is(c));
        let both = |is: fn(char) -> bool| near(i.checked_sub(1), is) && near(Some(i + 1), is);
        match u8::try_from(c) {
            Ok(b) => out.push_str(&encoding_rs::WINDOWS_1251.decode_without_bom_handling(&[b]).0),
            Err(_) if both(char::is_whitespace) => out.push('–'),
            Err(_) if both(is_letter) => out.push('’'),
            Err(_) => out.push(c),
        }
    }
    out
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;

    fn cp1251(s: &str) -> Vec<u8> {
        encoding_rs::WINDOWS_1251.encode(s).0.into_owned()
    }

    /// `s` in Windows-1251, read as Latin-1.
    pub(crate) fn garbled(s: &str) -> String {
        cp1251(s).iter().map(|&b| b as char).collect()
    }

    /// An MP3 (a second of silence) with an ID3v2.3 tag of "Latin-1" frames.
    pub(crate) fn mp3(frames: &[(&str, &[u8])]) -> Vec<u8> {
        let mut body = Vec::new();
        for (id, text) in frames {
            body.extend_from_slice(id.as_bytes());
            body.extend_from_slice(&(text.len() as u32 + 1).to_be_bytes());
            body.extend_from_slice(&[0, 0, 0]); // flags, then the encoding: Latin-1
            body.extend_from_slice(text);
        }
        let n = body.len() as u32;
        let mut out = b"ID3\x03\x00\x00".to_vec();
        out.extend([n >> 21, n >> 14, n >> 7, n].map(|b| (b & 0x7f) as u8));
        out.extend(body);
        out.extend(silence());
        out
    }

    /// MPEG-1 Layer III, 128 kbit/s, 44.1 kHz, stereo: empty frames.
    fn silence() -> Vec<u8> {
        let mut frame = vec![0xff, 0xfb, 0x90, 0x00];
        frame.resize(417, 0);
        frame.repeat(38)
    }

    fn scanned(name: &str, bytes: &[u8]) -> crate::library::TrackInfo {
        let p = std::env::temp_dir().join(format!("bitspring-cyrillic-{}-{name}.mp3", std::process::id()));
        std::fs::write(&p, bytes).unwrap();
        let t = crate::library::scan_file(&p).unwrap().0;
        std::fs::remove_file(&p).unwrap();
        t
    }

    #[test]
    fn an_mp3_tagged_in_windows_1251_reads_in_cyrillic() {
        let t = scanned("v2", &mp3(&[("TIT2", &cp1251("Группа крови")), ("TPE1", &cp1251("Кино")), ("TALB", &cp1251("Ёлка – «Їжак»")), ("TCON", &cp1251("Рок"))]));
        assert_eq!(t.title, "Группа крови");
        assert_eq!(t.artist.as_deref(), Some("Кино"));
        assert_eq!(t.album.as_deref(), Some("Ёлка – «Їжак»"));
        assert_eq!(t.genre.as_deref(), Some("Рок"));
    }

    #[test]
    fn so_does_one_with_an_id3v1_tag_only() {
        let mut bytes = silence();
        let mut tag = vec![0u8; 128];
        tag[..3].copy_from_slice(b"TAG");
        for (at, s) in [(3, "Звезда по имени Солнце"), (33, "Кино"), (63, "Звезда – 1989")] {
            let s = cp1251(s);
            tag[at..at + s.len()].copy_from_slice(&s);
        }
        tag[127] = 17;
        bytes.extend(tag);
        let t = scanned("v1", &bytes);
        assert_eq!(t.title, "Звезда по имени Солнце");
        assert_eq!(t.artist.as_deref(), Some("Кино"));
        assert_eq!(t.album.as_deref(), Some("Звезда – 1989"));
    }

    #[test]
    fn a_western_mp3_stays_as_it_is() {
        let latin = |s: &str| s.chars().map(|c| c as u8).collect::<Vec<u8>>();
        let t = scanned("west", &mp3(&[("TIT2", &latin("Année créée à Orléans")), ("TPE1", &latin("Björk")), ("TALB", &latin("Öö"))]));
        assert_eq!((t.title.as_str(), t.artist.as_deref(), t.album.as_deref()), ("Année créée à Orléans", Some("Björk"), Some("Öö")));
    }

    #[test]
    fn a_field_with_its_encoding_right_stays_among_misread_ones() {
        let mut m = TrackMeta { title: Some(garbled("Группа крови")), artist: Some("Björk".into()), album: Some("Кино".into()), genre: Some("Rock".into()), ..Default::default() };
        fix(&mut m);
        assert_eq!([m.title, m.artist, m.album, m.genre].map(Option::unwrap), ["Группа крови", "Björk", "Кино", "Rock"]);
    }

    #[test]
    fn short_and_mixed_names_are_told_by_the_whole_file() {
        for words in [&["Я", "Би-2"][..], &["DJ Грув", "Счастье есть"], &["01", "ДДТ", "Rock"], &["Їжак", "Океан Ельзи"], &["М’ята", "Скрябін"]] {
            let read: Vec<String> = words.iter().map(|w| garbled(w)).collect();
            assert!(misread(read.iter().map(String::as_str)), "{words:?}");
        }
    }

    #[test]
    fn other_words_are_left_alone() {
        for words in [
            &["Öö", "Jäääär"][..],
            &["¿Dónde está?", "Él"],
            &["Ænima", "TOOL"],
            &["DÉJÀ VU", "ÀÉ"],
            &["Группа крови", "Кино"],
            &["Sigur Rós", "Ágætis byrjun"],
            &["Straße", "Größe", "Über"],
            &["ÖÜ½ÜÂ×", "Ì«¿ÕÈË"], // GBK: not ours to read
            &["", "Queen"],
        ] {
            assert!(!misread(words.iter().copied()), "{words:?}");
        }
    }
}
