//! Errors a listener gets to see, as codes with parameters rather than sentences.
//!
//! The engine raises them inside `anyhow` errors (`bail!(UserError::DeviceBusy)`, or as a
//! `.context(..)`), so they travel through `?` like any other error. A UI recovers the code
//! with [`UserError::of`] and words it in the listener's language; `Display` gives an English
//! sentence for the CLI and logs. Anything without a code (a corrupt file, an OS error) comes
//! out as [`UserError::Other`] with the error's own text.

use serde::Serialize;
use std::fmt;

#[derive(Debug, Clone, PartialEq, Serialize)]
#[serde(tag = "code", rename_all = "camelCase", rename_all_fields = "camelCase")]
pub enum UserError {
    /// Another app holds the device in exclusive mode.
    DeviceBusy,
    /// iOS: another app has the audio session.
    AudioBusy,
    /// iOS: the audio session couldn't be set up (`detail`: the system's reason).
    AudioSetup { detail: String },
    /// The device went away mid-stream.
    DeviceUnplugged,
    /// The device stopped asking for audio.
    DeviceStalled,
    /// The chosen device isn't there any more.
    DeviceNotFound,
    /// No output device at all.
    NoDevice,
    /// The device reports no sample rate we can use.
    NoRates { device: String },
    /// The device refused the stream format.
    FormatRefused,
    /// The device doesn't run at `khz` in exclusive mode.
    RateRefused { khz: f64 },
    /// macOS: the device didn't switch to `khz` (it stayed at `current` kHz).
    RateStuck { khz: f64, current: f64 },
    /// Windows: exclusive mode is switched off for this device in Sound settings.
    ExclusiveDisabled,
    /// No resampler for this ratio (`from` → `to` Hz).
    Resample { from: u32, to: u32 },
    /// `device` can't take DoP for this DSD rate (it needs `khz`, 24 bits, exclusive mode).
    DopRefused { device: String, dsd: String, khz: f64 },
    /// Android: `device` didn't take native DSD at `dsd` when its clock was set to it.
    /// `remembered`: it ran another rate instead, so that rate plays as PCM from now on;
    /// otherwise (its clock not ready) it is tried again next time.
    NativeRefused { device: String, dsd: String, remembered: bool },
    /// iOS: the volume left maximum during DoP, so DoP is muted until it's back.
    DopVolume,
    /// Android: the stream on `device` didn't open (`detail`: AAudio's reason).
    OpenFailed { device: String, detail: String },
    /// Android: `device` opened at another format (`khz`) than asked for; a retry helps.
    OtherFormat { device: String, khz: f64 },
    /// Android: AAudio failed mid-stream.
    OutputFailed { detail: String },
    /// An equaliser file couldn't be read (`detail`: the OS's reason).
    ProfileUnreadable { detail: String },
    /// The AutoEQ file has no filter lines.
    ProfileEmpty,
    /// An equaliser file or pasted text is in no format we know.
    EqFormat,
    /// The equaliser file holds no filters, curve or preamp.
    EqEmpty,
    /// The equaliser preset isn't there (deleted elsewhere).
    EqNotFound,
    /// The impulse response file couldn't be read or decoded.
    IrUnreadable { detail: String },
    /// Impulse responses must be mono or stereo; this one has `channels`.
    IrChannels { channels: usize },
    /// The impulse response is longer than `seconds`.
    IrTooLong { seconds: f64 },
    /// The impulse response is silent.
    IrEmpty,
    /// iOS: copying an imported file `name` into the library failed.
    CopyFailed { name: String, detail: String },
    /// iOS: the app has no folder to keep music in.
    NoAppFolder,
    /// Android: the folder chosen in the system's picker has no path on the phone's storage
    /// or a memory card (a cloud drive, another app's files), so it can't be scanned.
    FolderNotOnDevice,
    /// Blind test: the two files differ in their channels, so they can't be switched between.
    AbxChannels,
    /// Blind test: a network player plays what was sent to it ahead; nothing can be switched.
    AbxNetwork,
    /// Blind test of the processing: none is switched on.
    AbxNothing,
    /// Blind test: only files can be compared (not a streaming track).
    AbxNotFile,
    /// Blind test of the filters: a long filter runs only from twice the track's rate
    /// (`from`, Hz) up, and `to` is lower.
    AbxFilterRate { from: u32, to: u32 },
    /// Blind test of the filters: no long upsampling filter is playing this track.
    AbxNoFilter,
    /// The playlist isn't there (deleted elsewhere).
    PlaylistNotFound,
    /// A playlist file or pasted text couldn't be read or understood.
    PlaylistUnreadable { detail: String },
    /// The playlist file holds no tracks.
    PlaylistNoTracks,
    /// Export: the file name ends in no format we write (.m3u8, .pls, .xspf, .csv).
    PlaylistFormat,
    /// A file couldn't be written (`detail`: the OS's reason).
    WriteFailed { detail: String },
    /// This build has no streaming services (App Store builds).
    StreamingOff,
    /// Not signed in to `service` (Qobuz, TIDAL).
    SignInNeeded { service: String },
    /// The sign-in to `service` has run out.
    SignInExpired { service: String },
    /// The sign-in window was closed before signing in.
    SignInCancelled,
    /// `service` gives only a 30-second preview of this track (the plan doesn't cover it).
    StreamPreview { service: String },
    /// `service` gives this track only encrypted, which the player doesn't decode.
    StreamEncrypted { service: String },
    /// `service` doesn't offer this track in the account's country or plan.
    StreamRestricted { service: String },
    /// `service` changed its player in a way this app doesn't follow yet.
    StreamChanged { service: String },
    /// `service` couldn't be reached (`detail`: the network's reason).
    ServiceUnreachable { service: String, detail: String },
    /// Checking for, downloading or installing an update failed (`detail`: why).
    UpdateFailed { detail: String },
    /// AutoEQ's catalog or one of its profiles couldn't be downloaded (`detail`: why).
    CatalogUnavailable { detail: String },
    /// Android: the app may not install apps yet (Settings → Install unknown apps).
    InstallNotAllowed,
    /// The network player `device` didn't answer.
    RendererUnreachable { device: String },
    /// The network player `device` refused a command (`detail`: its reason).
    RendererRefused { device: String, detail: String },
    /// The network player `device` was told to play but never fetched the stream.
    RendererSilent { device: String },
    /// The SMB server `server` wants a user name and password, or refused the ones given.
    NetworkLogin { server: String },
    /// The media server or share `server` didn't answer (`detail`: why).
    NetworkUnreachable { server: String, detail: String },
    /// A start overtaken by a newer one while its file opened: it didn't begin, and there is
    /// nothing to tell the listener (only a UI that numbers its starts is ever answered so).
    PlaySuperseded,
    /// Anything else, in the words of whatever failed.
    Other { message: String },
}

impl UserError {
    /// The code inside `e`, if one was raised anywhere along its chain; else its text.
    pub fn of(e: &anyhow::Error) -> UserError {
        e.downcast_ref::<UserError>().cloned().unwrap_or_else(|| UserError::Other { message: format!("{e:#}") })
    }

    /// An error without a code.
    pub fn other(e: impl fmt::Display) -> UserError {
        UserError::Other { message: e.to_string() }
    }
}

impl From<anyhow::Error> for UserError {
    fn from(e: anyhow::Error) -> Self {
        UserError::of(&e)
    }
}

impl fmt::Display for UserError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        use UserError::*;
        match self {
            DeviceBusy => write!(f, "the device is held by another app in exclusive mode"),
            AudioBusy => write!(f, "another app is using the audio"),
            AudioSetup { detail } => write!(f, "couldn't set up audio: {detail}"),
            DeviceUnplugged => write!(f, "the device was disconnected"),
            DeviceStalled => write!(f, "the device stopped responding"),
            DeviceNotFound => write!(f, "device not found — was it unplugged?"),
            NoDevice => write!(f, "no output device"),
            NoRates { device } => write!(f, "{device} reports no usable sample rates"),
            FormatRefused => write!(f, "the device doesn't accept this format"),
            RateRefused { khz } => write!(f, "the device doesn't accept {khz} kHz in exclusive mode"),
            RateStuck { khz, current } => write!(f, "the device didn't switch to {khz} kHz (still {current} kHz)"),
            ExclusiveDisabled => write!(
                f,
                "exclusive mode is not allowed: Sound settings → device → Advanced → \"Allow applications to take exclusive control of this device\""
            ),
            Resample { from, to } => write!(f, "can't resample {from} Hz to {to} Hz"),
            DopRefused { device, dsd, khz } => {
                write!(f, "{device} can't take DoP for {dsd} (needs {khz} kHz, 24 bits, exclusive mode)")
            }
            NativeRefused { device, dsd, remembered: true } => write!(f, "{device} turned down {dsd} as native DSD; it plays as PCM from now on"),
            NativeRefused { device, dsd, remembered: false } => write!(f, "{device} couldn't run {dsd} as native DSD just now"),
            DopVolume => write!(f, "iPhone volume is below maximum — DoP is muted; set the volume on the DAC"),
            OpenFailed { device, detail } => write!(f, "couldn't open {device}: {detail}"),
            OtherFormat { device, khz } => write!(f, "{device} opened in another format ({khz} kHz) — try again"),
            OutputFailed { detail } => write!(f, "output error: {detail}"),
            ProfileUnreadable { detail } => write!(f, "couldn't read the profile: {detail}"),
            UpdateFailed { detail } => write!(f, "the update failed: {detail}"),
            CatalogUnavailable { detail } => write!(f, "couldn't download from AutoEQ: {detail}"),
            InstallNotAllowed => write!(f, "allow BitSpring to install apps, then try again"),
            EqFormat => write!(f, "not an equaliser preset in any format we read (Equalizer APO, AutoEQ, GraphicEQ, EasyEffects, CSV)"),
            EqEmpty => write!(f, "the preset has no filters"),
            EqNotFound => write!(f, "the preset isn't there any more"),
            IrUnreadable { detail } => write!(f, "couldn't read the impulse response: {detail}"),
            IrChannels { channels } => write!(f, "impulse responses must be mono or stereo (this one has {channels} channels)"),
            IrTooLong { seconds } => write!(f, "the impulse response is longer than {seconds} s"),
            IrEmpty => write!(f, "the impulse response is silent"),
            ProfileEmpty => write!(
                f,
                "no filters found — expected AutoEQ ParametricEQ.txt lines like `Filter 1: ON PK Fc 100 Hz Gain 3 dB Q 1.0`"
            ),
            CopyFailed { name, detail } => write!(f, "couldn't copy {name}: {detail}"),
            NoAppFolder => write!(f, "the app has no music folder"),
            FolderNotOnDevice => write!(f, "this folder isn't on the device's storage or a memory card"),
            PlaylistNotFound => write!(f, "playlist not found"),
            PlaylistUnreadable { detail } => write!(f, "couldn't read the playlist: {detail}"),
            AbxChannels => write!(f, "the two files have different channels and can't be compared blind"),
            AbxNetwork => write!(f, "a blind test needs a device connected to this computer, not a network player"),
            AbxNothing => write!(f, "no processing is switched on, so there is nothing to compare"),
            AbxNotFile => write!(f, "only files can be compared in a blind test"),
            AbxFilterRate { from, to } => write!(f, "a long filter runs only from twice the track's rate: {to} Hz is less than twice {from} Hz"),
            AbxNoFilter => write!(f, "no long upsampling filter is playing this track, so there is nothing to compare it with"),
            PlaylistNoTracks => write!(f, "the playlist has no tracks"),
            PlaylistFormat => write!(f, "unknown playlist format: use .m3u8, .pls, .xspf or .csv"),
            WriteFailed { detail } => write!(f, "couldn't write the file: {detail}"),
            StreamingOff => write!(f, "this version of the app has no streaming services"),
            SignInNeeded { service } => write!(f, "sign in to {service}"),
            SignInExpired { service } => write!(f, "the {service} sign-in has expired; sign in again"),
            SignInCancelled => write!(f, "sign-in cancelled"),
            StreamPreview { service } => write!(f, "{service} gives only a 30-second preview of this track: your plan doesn't cover it"),
            StreamEncrypted { service } => write!(f, "{service} gives this track only encrypted, which the player doesn't play"),
            StreamRestricted { service } => write!(f, "{service} doesn't offer this track in your country or plan"),
            StreamChanged { service } => write!(f, "{service} changed its player; this app needs an update"),
            ServiceUnreachable { service, detail } => write!(f, "couldn't reach {service}: {detail}"),
            RendererUnreachable { device } => write!(f, "{device} doesn't answer: is it on and on this network?"),
            RendererRefused { device, detail } => write!(f, "{device} refused to play: {detail}"),
            RendererSilent { device } => write!(f, "{device} didn't start playing: it may not be able to play streams from this device"),
            NetworkLogin { server } => write!(f, "{server} wants a user name and password"),
            NetworkUnreachable { server, detail } => write!(f, "couldn't reach {server}: {detail}"),
            PlaySuperseded => write!(f, "a newer start took its place"),
            Other { message } => f.write_str(message),
        }
    }
}

impl std::error::Error for UserError {}

#[cfg(test)]
mod tests {
    use super::*;
    use anyhow::{Context, anyhow};

    #[test]
    fn code_survives_context_and_question_mark() {
        let inner: anyhow::Result<()> = Err(UserError::DeviceBusy.into());
        let wrapped = inner.context("starting output").unwrap_err();
        assert_eq!(UserError::of(&wrapped), UserError::DeviceBusy);

        let as_context: anyhow::Result<()> = Err(anyhow!("WASAPI: 0x88890004"));
        let e = as_context.context(UserError::DeviceUnplugged).unwrap_err();
        assert_eq!(UserError::of(&e), UserError::DeviceUnplugged);

        // One code around another (a sound card gone in mid-stream isn't "not found"): the outer.
        let gone: anyhow::Result<()> = Err(UserError::DeviceNotFound.into());
        let e = gone.context(UserError::DeviceUnplugged).unwrap_err();
        assert_eq!(UserError::of(&e), UserError::DeviceUnplugged);
    }

    #[test]
    fn plain_errors_keep_their_text() {
        let e = anyhow!("disk full").context("open x.flac");
        assert_eq!(UserError::of(&e), UserError::Other { message: "open x.flac: disk full".into() });
    }

    #[test]
    fn serializes_as_tagged_code() {
        let v = serde_json::to_string(&UserError::Resample { from: 44100, to: 12345 }).unwrap();
        assert_eq!(v, r#"{"code":"resample","from":44100,"to":12345}"#);
        let v = serde_json::to_string(&UserError::DeviceBusy).unwrap();
        assert_eq!(v, r#"{"code":"deviceBusy"}"#);
        let v = serde_json::to_string(&UserError::RateStuck { khz: 96.0, current: 44.1 }).unwrap();
        assert_eq!(v, r#"{"code":"rateStuck","khz":96.0,"current":44.1}"#);
    }
}
