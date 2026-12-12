//! "Native rate" on Android's own outputs (speaker, wired headphones, line out, dock): play a
//! track at its own rate through a plain AAudio stream instead of resampling it ourselves to
//! the mixer's rate.
//!
//! Hi-fi phones and players (iBasso, FiiO, HiBy, Cayin, Shanling, LG's Quad DAC) pass such a
//! stream to the DAC at its own rate: their firmware routes a stream opened with no special
//! flags (AAudio shared, no performance mode) to a direct output at the stream's rate and bit
//! width. 16-bit streams often went to the mixer there while 24-bit ones went direct, so 16-bit
//! sources are padded to 24 bits. On an ordinary phone Android's mixer resamples the stream,
//! which is no better than resampling it ourselves, so we only keep the stream where we know
//! (or, by the user's choice, trust) that it isn't.
//!
//! What a stream's own rate getter says proves nothing (it returns the rate asked for even
//! when Android resamples). From Android 14 AAudio reports the output's real configuration
//! (`AAudioStream_getHardwareSampleRate` and friends): that is the proof.
//!
//! This module is the pure part: the modes, which outputs qualify, the decision after a
//! stream opened, and what is remembered between tracks. The stream itself is in
//! `android_out`. Plain logic, so it builds and is tested on every platform.

use std::collections::HashMap;

use crate::output::{OutFormat, Transport};

/// What the user chose (the output sheet's Off / Auto / Always).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum Mode {
    /// As before: the mixer's rate, float, our resampler.
    Off,
    /// The native stream only where Android can confirm the output runs at the track's rate
    /// (Android 14 and later), and kept only when it does.
    #[default]
    Auto,
    /// Also where Android can't say (older Android): the stream is kept unconfirmed. Where
    /// Android does report another rate, still fall back: proof of resampling beats trust.
    Always,
}

impl Mode {
    /// The command's word for it; anything else is `Auto`.
    pub fn parse(s: &str) -> Mode {
        match s.trim() {
            "off" => Mode::Off,
            "always" => Mode::Always,
            _ => Mode::Auto,
        }
    }

    pub fn name(self) -> &'static str {
        match self {
            Mode::Off => "off",
            Mode::Auto => "auto",
            Mode::Always => "always",
        }
    }

    pub fn to_u8(self) -> u8 {
        match self {
            Mode::Off => 0,
            Mode::Auto => 1,
            Mode::Always => 2,
        }
    }

    pub fn from_u8(v: u8) -> Mode {
        match v {
            0 => Mode::Off,
            2 => Mode::Always,
            _ => Mode::Auto,
        }
    }
}

/// A playback at the track's own rate through Android's output: the signal path shows it.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct NativeRate {
    /// Android reported the output runs at the track's rate (Android 14+). False: kept on
    /// trust (mode Always, where Android can't say).
    pub confirmed: bool,
}

/// The lowest and highest track rates tried (AAudio's own limits are about these).
pub const MIN_RATE: u32 = 8_000;
pub const MAX_RATE: u32 = 384_000;

/// The first Android version (SDK level) whose AAudio reports the output's real rate.
pub const HARDWARE_SDK: i32 = 34;

// AAudio's format codes (aaudio_format_t).
pub const AAUDIO_FORMAT_INVALID: i32 = -1;
pub const AAUDIO_FORMAT_PCM_I16: i32 = 1;
pub const AAUDIO_FORMAT_PCM_FLOAT: i32 = 2;
pub const AAUDIO_FORMAT_PCM_I24_PACKED: i32 = 3;
pub const AAUDIO_FORMAT_PCM_I32: i32 = 4;

/// The sample formats a native stream is opened in: 24-bit integer first (where the vendor
/// routes go direct), float at the track's rate when that won't open.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Format {
    I24Packed,
    Float,
}

impl Format {
    pub fn aaudio(self) -> i32 {
        match self {
            Format::I24Packed => AAUDIO_FORMAT_PCM_I24_PACKED,
            Format::Float => AAUDIO_FORMAT_PCM_FLOAT,
        }
    }

    /// Our writer for it: 16- and 24-bit sources land in 24 bits exactly (see
    /// [`OutFormat::write`]).
    #[cfg_attr(not(target_os = "android"), allow(dead_code))]
    pub(crate) fn out_format(self) -> OutFormat {
        match self {
            Format::I24Packed => OutFormat::I24Packed,
            Format::Float => OutFormat::F32,
        }
    }
}

/// An AAudio format code as the log says it.
pub fn format_name(code: i32) -> String {
    match code {
        AAUDIO_FORMAT_PCM_I16 => "I16".into(),
        AAUDIO_FORMAT_PCM_FLOAT => "FLOAT".into(),
        AAUDIO_FORMAT_PCM_I24_PACKED => "I24_PACKED".into(),
        AAUDIO_FORMAT_PCM_I32 => "I32".into(),
        AAUDIO_FORMAT_INVALID => "INVALID".into(),
        0 => "UNSPECIFIED".into(),
        n => format!("format {n}"),
    }
}

/// The Android version of an SDK level, as people know it.
pub fn android_version(sdk: i32) -> String {
    match sdk {
        28 => "Android 9".into(),
        29 => "Android 10".into(),
        30 => "Android 11".into(),
        31 => "Android 12".into(),
        32 => "Android 12L".into(),
        n if n >= 33 => format!("Android {}", n - 20),
        n => format!("SDK {n}"),
    }
}

/// The output's real configuration as Android reported it at open (Android 14+), the
/// configuration of the output thread the stream was attached to.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Hardware {
    pub rate: u32,
    /// AAudio format code; INVALID when Android doesn't name it.
    pub format: i32,
    pub channels: u32,
}

impl Hardware {
    /// From the three getters' raw answers: None when the rate isn't a rate (0 or an error).
    pub fn from_raw(rate: i32, format: i32, channels: i32) -> Option<Hardware> {
        (rate > 0).then(|| Hardware { rate: rate as u32, format, channels: channels.max(0) as u32 })
    }

    pub fn describe(&self) -> String {
        format!("{} Hz {} {} ch", self.rate, format_name(self.format), self.channels)
    }
}

/// What the log says of the output's real configuration.
pub fn hardware_text(hardware: Option<Hardware>, sdk: i32) -> String {
    match hardware {
        Some(h) => h.describe(),
        None if sdk < HARDWARE_SDK => format!("not reported ({} doesn't report it)", android_version(sdk)),
        None => "not reported".into(),
    }
}

/// Whether this output and track can have a native stream at all. Err: why not.
///
/// Only Android's own outputs: built-in (speaker, wired headphones and headsets) and the
/// others (line out, dock). Not USB (our driver, or Android's bit-perfect mixer, does that
/// better), not Bluetooth or HDMI (re-encoded or the sink's own rate). Not a device with a
/// bit-perfect mixer (that path is better), not DoP (DSD bits need the bit-perfect path), not
/// while upsampling is on (the user asked for another rate than the track's).
pub fn eligible(transport: Transport, bit_perfect_device: bool, dop: bool, upsampling: bool, rate: u32) -> Result<(), String> {
    match transport {
        Transport::BuiltIn | Transport::Other(_) => {}
        t => return Err(format!("not for a {t:?} output")),
    }
    if bit_perfect_device {
        return Err("the output has Android's bit-perfect mixer".into());
    }
    if dop {
        return Err("DoP needs the bit-perfect path".into());
    }
    if upsampling {
        return Err("upsampling is on".into());
    }
    if !(MIN_RATE..=MAX_RATE).contains(&rate) {
        return Err(format!("{rate} Hz is outside {MIN_RATE}..{MAX_RATE} Hz"));
    }
    Ok(())
}

/// Whether to try the stream in `mode`. `can_confirm`: Android can report the output's real
/// rate (SDK 34+ and the getters found). Err: why not.
pub fn should_try(mode: Mode, sdk: i32, can_confirm: bool) -> Result<(), String> {
    match mode {
        Mode::Off => Err("mode off".into()),
        Mode::Auto if !can_confirm => Err(if sdk < HARDWARE_SDK {
            format!("{} doesn't report the hardware rate (mode auto)", android_version(sdk))
        } else {
            "this Android doesn't report the hardware rate (mode auto)".into()
        }),
        _ => Ok(()),
    }
}

/// What was asked of the stream.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Asked {
    pub mode: Mode,
    pub sdk: i32,
    pub rate: u32,
    pub format: Format,
}

/// What the stream came back as: its rate and AAudio format code.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Got {
    pub rate: u32,
    pub format: i32,
}

/// What to do with a stream just opened.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Decision {
    /// Play on it.
    Keep { confirmed: bool },
    /// The 24-bit stream didn't open as asked: try float at the track's rate. Why.
    TryFloat(String),
    /// Android runs the output at another rate than the track's: the stream came back at it,
    /// or Android reported it. Play through the mixer path as before, and don't try this
    /// output at this rate again (see [`Cache`]). Why.
    NotNative(String),
    /// Play through the mixer path as before, for this track only: nothing was measured (the
    /// stream didn't open, which can be a passing shortage, or came back in another format,
    /// or Android didn't report the rate). Why.
    Fallback(String),
}

/// The decision after opening: `got` is the stream as it opened (Err: why it didn't),
/// `hardware` what Android reported of the output (None: not reported).
pub fn decide(asked: &Asked, got: Result<Got, String>, hardware: Option<Hardware>) -> Decision {
    let not_as_asked = |why: String| {
        if asked.format == Format::Float { Decision::Fallback(why) } else { Decision::TryFloat(why) }
    };
    let got = match got {
        Ok(g) => g,
        Err(e) => return not_as_asked(format!("the stream didn't open: {e}")),
    };
    if got.rate != asked.rate {
        // (A float stream would come back at that rate as well.)
        return Decision::NotNative(format!("the stream opened at {} Hz, not {} Hz", got.rate, asked.rate));
    }
    if got.format != asked.format.aaudio() {
        return not_as_asked(format!("the stream opened in {}, not {}", format_name(got.format), format_name(asked.format.aaudio())));
    }
    match hardware {
        Some(hw) if hw.rate == asked.rate => Decision::Keep { confirmed: true },
        Some(hw) => Decision::NotNative(format!("Android runs the output at {} Hz", hw.rate)),
        None if asked.mode == Mode::Always => Decision::Keep { confirmed: false },
        None => Decision::Fallback("Android didn't report the hardware rate (mode auto)".into()),
    }
}

/// What a try found about one output at one rate, kept for the process's life so each track
/// doesn't open a stream that is going to be dropped again.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Learned {
    /// Android ran it at another rate: not native at this rate.
    NotNative,
    /// The 24-bit stream opened in another format at this rate (Android refused the format):
    /// start with float.
    FloatOnly,
}

/// Findings per (Android device id, rate). A device plugged in again gets a new id, and a
/// new chance.
#[derive(Debug, Default)]
pub struct Cache {
    found: HashMap<(i32, u32), Learned>,
}

impl Cache {
    /// The format to open first for `device` at `rate`; None: found not native before.
    pub fn first_format(&self, device: i32, rate: u32) -> Option<Format> {
        match self.found.get(&(device, rate)) {
            Some(Learned::NotNative) => None,
            Some(Learned::FloatOnly) => Some(Format::Float),
            None => Some(Format::I24Packed),
        }
    }

    /// Note how a try in `asked` ended; `opened`: the stream opened at all. Only what Android
    /// measured is remembered: another rate (not native), or a 24-bit stream that opened in
    /// another format (float only). A stream that didn't open gets another try with the next
    /// track, and a float try (float only, remembered) that didn't open drops what was
    /// remembered, so the next track starts with 24 bits again.
    pub fn learn(&mut self, device: i32, rate: u32, asked: Format, opened: bool, decision: &Decision) {
        match decision {
            Decision::NotNative(_) => {
                self.found.insert((device, rate), Learned::NotNative);
            }
            Decision::TryFloat(_) if opened => {
                self.found.insert((device, rate), Learned::FloatOnly);
            }
            Decision::Fallback(_) if !opened && asked == Format::Float => {
                if self.found.get(&(device, rate)) == Some(&Learned::FloatOnly) {
                    self.found.remove(&(device, rate));
                }
            }
            Decision::Keep { .. } | Decision::TryFloat(_) | Decision::Fallback(_) => {}
        }
    }

    pub fn clear(&mut self) {
        self.found.clear();
    }
}

/// The device's sample format as the signal path shows it, (bits, float): the output's own
/// when Android reported one we know, else what we write.
pub fn physical_bits(hardware: Option<Hardware>, written: Format) -> (u32, bool) {
    match hardware.map(|h| h.format) {
        Some(AAUDIO_FORMAT_PCM_I16) => (16, false),
        Some(AAUDIO_FORMAT_PCM_I24_PACKED) => (24, false),
        Some(AAUDIO_FORMAT_PCM_I32) => (32, false),
        Some(AAUDIO_FORMAT_PCM_FLOAT) => (32, true),
        _ => match written {
            Format::I24Packed => (24, false),
            Format::Float => (32, true),
        },
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn asked(mode: Mode, sdk: i32, format: Format) -> Asked {
        Asked { mode, sdk, rate: 44_100, format }
    }
    fn got(rate: u32, format: Format) -> Result<Got, String> {
        Ok(Got { rate, format: format.aaudio() })
    }
    fn hw(rate: u32) -> Option<Hardware> {
        Some(Hardware { rate, format: AAUDIO_FORMAT_PCM_I24_PACKED, channels: 2 })
    }

    #[test]
    fn modes_parse_and_unknown_is_auto() {
        assert_eq!(Mode::parse("off"), Mode::Off);
        assert_eq!(Mode::parse("auto"), Mode::Auto);
        assert_eq!(Mode::parse("always"), Mode::Always);
        assert_eq!(Mode::parse("sometimes"), Mode::Auto);
        assert_eq!(Mode::parse(""), Mode::Auto);
        assert_eq!(Mode::default(), Mode::Auto);
        for m in [Mode::Off, Mode::Auto, Mode::Always] {
            assert_eq!(Mode::from_u8(m.to_u8()), m);
            assert_eq!(Mode::parse(m.name()), m);
        }
    }

    #[test]
    fn mode_off_never_tries() {
        assert!(should_try(Mode::Off, 36, true).is_err());
        assert!(should_try(Mode::Off, 30, false).is_err());
    }

    #[test]
    fn auto_tries_only_where_android_can_confirm() {
        assert!(should_try(Mode::Auto, 34, true).is_ok());
        let why = should_try(Mode::Auto, 33, false).unwrap_err();
        assert!(why.contains("Android 13"), "{why}");
        // SDK 34 but the getters weren't found.
        assert!(should_try(Mode::Auto, 34, false).is_err());
    }

    #[test]
    fn always_tries_without_the_hardware_getters() {
        assert!(should_try(Mode::Always, 30, false).is_ok());
        assert!(should_try(Mode::Always, 36, true).is_ok());
    }

    #[test]
    fn auto_with_the_hardware_at_the_track_rate_is_confirmed() {
        let d = decide(&asked(Mode::Auto, 36, Format::I24Packed), got(44_100, Format::I24Packed), hw(44_100));
        assert_eq!(d, Decision::Keep { confirmed: true });
    }

    #[test]
    fn auto_with_the_hardware_at_another_rate_falls_back() {
        let d = decide(&asked(Mode::Auto, 36, Format::I24Packed), got(44_100, Format::I24Packed), hw(48_000));
        let Decision::NotNative(why) = d else { panic!("{d:?}") };
        assert!(why.contains("48000 Hz"), "{why}");
    }

    #[test]
    fn auto_without_the_hardware_falls_back() {
        // (Not tried at all where Android can't report it: should_try. Reported as nothing
        // anyway, e.g. a rate of 0: still no proof.)
        let d = decide(&asked(Mode::Auto, 36, Format::I24Packed), got(44_100, Format::I24Packed), None);
        assert!(matches!(d, Decision::Fallback(_)), "{d:?}");
        assert_eq!(Hardware::from_raw(0, AAUDIO_FORMAT_PCM_I16, 2), None);
    }

    #[test]
    fn always_without_the_hardware_is_kept_unconfirmed() {
        let d = decide(&asked(Mode::Always, 33, Format::I24Packed), got(44_100, Format::I24Packed), None);
        assert_eq!(d, Decision::Keep { confirmed: false });
    }

    #[test]
    fn always_with_the_hardware_at_another_rate_still_falls_back() {
        let d = decide(&asked(Mode::Always, 36, Format::I24Packed), got(44_100, Format::I24Packed), hw(48_000));
        assert!(matches!(d, Decision::NotNative(_)), "{d:?}");
        let d = decide(&asked(Mode::Always, 36, Format::I24Packed), got(44_100, Format::I24Packed), hw(44_100));
        assert_eq!(d, Decision::Keep { confirmed: true });
    }

    #[test]
    fn a_24_bit_stream_that_opens_otherwise_tries_float() {
        let a = asked(Mode::Auto, 36, Format::I24Packed);
        // Didn't open.
        assert!(matches!(decide(&a, Err("AAUDIO_ERROR_INVALID_FORMAT".into()), None), Decision::TryFloat(_)));
        // Opened in another format (older Android hands back float or 16-bit).
        assert!(matches!(decide(&a, got(44_100, Format::Float), hw(44_100)), Decision::TryFloat(_)));
        let i16 = Ok(Got { rate: 44_100, format: AAUDIO_FORMAT_PCM_I16 });
        assert!(matches!(decide(&a, i16, hw(44_100)), Decision::TryFloat(_)));
    }

    #[test]
    fn float_that_opens_otherwise_falls_back() {
        let a = asked(Mode::Auto, 36, Format::Float);
        assert!(matches!(decide(&a, Err("no".into()), None), Decision::Fallback(_)));
        assert!(matches!(decide(&a, got(44_100, Format::I24Packed), hw(44_100)), Decision::Fallback(_)));
        assert_eq!(decide(&a, got(44_100, Format::Float), hw(44_100)), Decision::Keep { confirmed: true });
    }

    #[test]
    fn another_rate_than_asked_falls_back_at_once() {
        let d = decide(&asked(Mode::Always, 36, Format::I24Packed), got(48_000, Format::I24Packed), hw(48_000));
        let Decision::NotNative(why) = d else { panic!("{d:?}") };
        assert!(why.contains("48000 Hz"), "{why}");
    }

    #[test]
    fn the_cache_remembers_fallbacks_and_float_only_outputs() {
        let mut c = Cache::default();
        assert_eq!(c.first_format(5, 44_100), Some(Format::I24Packed));

        // 24-bit opened in another format, float kept: next time float first.
        c.learn(5, 44_100, Format::I24Packed, true, &Decision::TryFloat("in FLOAT".into()));
        assert_eq!(c.first_format(5, 44_100), Some(Format::Float));
        c.learn(5, 44_100, Format::Float, true, &Decision::Keep { confirmed: true });
        assert_eq!(c.first_format(5, 44_100), Some(Format::Float));

        // Another rate measured: not tried again for that output and rate, others untouched.
        c.learn(5, 48_000, Format::I24Packed, true, &Decision::NotNative("Android runs the output at 96000 Hz".into()));
        assert_eq!(c.first_format(5, 48_000), None);
        assert_eq!(c.first_format(6, 48_000), Some(Format::I24Packed));
        assert_eq!(c.first_format(5, 96_000), Some(Format::I24Packed));

        // Kept in 24 bits: nothing to remember.
        c.learn(7, 44_100, Format::I24Packed, true, &Decision::Keep { confirmed: false });
        assert_eq!(c.first_format(7, 44_100), Some(Format::I24Packed));

        c.clear();
        assert_eq!(c.first_format(5, 48_000), Some(Format::I24Packed));
        assert_eq!(c.first_format(5, 44_100), Some(Format::I24Packed));
    }

    #[test]
    fn the_cache_forgets_streams_that_didnt_open() {
        let mut c = Cache::default();
        // Neither 24-bit nor float opened (maybe a passing shortage): the next track tries again.
        let a = asked(Mode::Auto, 36, Format::I24Packed);
        let d = decide(&a, Err("AAUDIO_ERROR_NO_SERVICE".into()), None);
        c.learn(5, 44_100, Format::I24Packed, false, &d);
        let f = asked(Mode::Auto, 36, Format::Float);
        let d = decide(&f, Err("AAUDIO_ERROR_NO_SERVICE".into()), None);
        assert!(matches!(d, Decision::Fallback(_)), "{d:?}");
        c.learn(5, 44_100, Format::Float, false, &d);
        assert_eq!(c.first_format(5, 44_100), Some(Format::I24Packed));
        // Nothing measured otherwise either: float in another format, no rate reported.
        c.learn(5, 44_100, Format::Float, true, &decide(&f, got(44_100, Format::I24Packed), hw(44_100)));
        c.learn(5, 44_100, Format::I24Packed, true, &decide(&a, got(44_100, Format::I24Packed), None));
        assert_eq!(c.first_format(5, 44_100), Some(Format::I24Packed));
        // The stream came back at another rate: measured, remembered.
        c.learn(5, 44_100, Format::I24Packed, true, &decide(&a, got(48_000, Format::I24Packed), None));
        assert_eq!(c.first_format(5, 44_100), None);
    }

    #[test]
    fn float_only_is_learned_from_a_refused_format_not_a_failed_open() {
        let mut c = Cache::default();
        let a = asked(Mode::Auto, 36, Format::I24Packed);
        let f = asked(Mode::Auto, 36, Format::Float);
        // 24-bit didn't open (maybe a passing shortage), float kept: 24-bit first again.
        let d = decide(&a, Err("AAUDIO_ERROR_NO_FREE_HANDLES".into()), None);
        assert!(matches!(d, Decision::TryFloat(_)), "{d:?}");
        c.learn(5, 44_100, Format::I24Packed, false, &d);
        c.learn(5, 44_100, Format::Float, true, &decide(&f, got(44_100, Format::Float), hw(44_100)));
        assert_eq!(c.first_format(5, 44_100), Some(Format::I24Packed));
        // 24-bit opened but in float: Android refused the format, float first from now on.
        let d = decide(&a, got(44_100, Format::Float), hw(44_100));
        assert!(matches!(d, Decision::TryFloat(_)), "{d:?}");
        c.learn(5, 44_100, Format::I24Packed, true, &d);
        assert_eq!(c.first_format(5, 44_100), Some(Format::Float));
        // Float, the remembered first try, kept or in another format: still float first.
        c.learn(5, 44_100, Format::Float, true, &decide(&f, got(44_100, Format::Float), hw(44_100)));
        c.learn(5, 44_100, Format::Float, true, &decide(&f, got(44_100, Format::I24Packed), hw(44_100)));
        assert_eq!(c.first_format(5, 44_100), Some(Format::Float));
        // Float didn't open: forget it, the next track tries 24 bits again.
        c.learn(5, 44_100, Format::Float, false, &decide(&f, Err("AAUDIO_ERROR_NO_SERVICE".into()), None));
        assert_eq!(c.first_format(5, 44_100), Some(Format::I24Packed));
        // A float that didn't open never drops a measured other rate.
        c.learn(5, 48_000, Format::I24Packed, true, &decide(&a, got(48_000, Format::I24Packed), None));
        c.learn(5, 48_000, Format::Float, false, &decide(&f, Err("no".into()), None));
        assert_eq!(c.first_format(5, 48_000), None);
    }

    #[test]
    fn only_androids_own_outputs_qualify() {
        assert!(eligible(Transport::BuiltIn, false, false, false, 44_100).is_ok());
        assert!(eligible(Transport::Other(5), false, false, false, 96_000).is_ok());
        for t in [Transport::Usb, Transport::Bluetooth, Transport::Hdmi, Transport::Network] {
            assert!(eligible(t, false, false, false, 44_100).is_err(), "{t:?}");
        }
        // A device with a bit-perfect mixer, DoP, rates out of range.
        assert!(eligible(Transport::BuiltIn, true, false, false, 44_100).is_err());
        assert!(eligible(Transport::BuiltIn, false, true, false, 176_400).is_err());
        assert!(eligible(Transport::BuiltIn, false, false, false, 7_999).is_err());
        assert!(eligible(Transport::BuiltIn, false, false, false, 705_600).is_err());
        assert!(eligible(Transport::BuiltIn, false, false, false, MIN_RATE).is_ok());
        assert!(eligible(Transport::BuiltIn, false, false, false, MAX_RATE).is_ok());
    }

    #[test]
    fn upsampling_keeps_the_mixer_path() {
        let why = eligible(Transport::BuiltIn, false, false, true, 44_100).unwrap_err();
        assert_eq!(why, "upsampling is on");
        assert!(eligible(Transport::Other(5), false, false, true, 96_000).is_err());
    }

    #[test]
    fn the_physical_format_is_the_outputs_when_known() {
        let h = |format| Some(Hardware { rate: 44_100, format, channels: 2 });
        assert_eq!(physical_bits(h(AAUDIO_FORMAT_PCM_I16), Format::I24Packed), (16, false));
        assert_eq!(physical_bits(h(AAUDIO_FORMAT_PCM_I24_PACKED), Format::Float), (24, false));
        assert_eq!(physical_bits(h(AAUDIO_FORMAT_PCM_I32), Format::I24Packed), (32, false));
        assert_eq!(physical_bits(h(AAUDIO_FORMAT_PCM_FLOAT), Format::I24Packed), (32, true));
        assert_eq!(physical_bits(h(AAUDIO_FORMAT_INVALID), Format::I24Packed), (24, false));
        assert_eq!(physical_bits(None, Format::Float), (32, true));
    }

    #[test]
    fn names_for_the_log() {
        assert_eq!(format_name(AAUDIO_FORMAT_PCM_I24_PACKED), "I24_PACKED");
        assert_eq!(format_name(9), "format 9");
        assert_eq!(android_version(33), "Android 13");
        assert_eq!(android_version(36), "Android 16");
        assert_eq!(android_version(32), "Android 12L");
        let hw = Hardware { rate: 48_000, format: AAUDIO_FORMAT_PCM_I24_PACKED, channels: 2 };
        assert_eq!(hw.describe(), "48000 Hz I24_PACKED 2 ch");
        assert_eq!(hardware_text(Some(hw), 36), "48000 Hz I24_PACKED 2 ch");
        assert_eq!(hardware_text(None, 33), "not reported (Android 13 doesn't report it)");
        assert_eq!(hardware_text(None, 35), "not reported");
    }
}
