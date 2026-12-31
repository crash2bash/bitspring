//! Every output the app can play on — the system's audio devices and network players — and
//! one player type for both, so the app drives them the same way.

use std::sync::Arc;

use anyhow::Result;

use crate::decode::Track;
use crate::dsp::eq::EqPreset;
use crate::net::player::{self as net_player, NetPlayer};
use crate::net::{self, Target};
use crate::output::{self, DeviceInfo, PlayOptions, SignalPath, Transport};
use crate::rate::RateRange;
use crate::UserError;

/// Network players are found on desktops (and Android); iOS needs Apple's multicast
/// entitlement for the search, so it stays with local outputs for now.
pub const NETWORK: bool = cfg!(not(target_os = "ios"));

#[derive(Debug, Clone)]
pub enum Output {
    Device(DeviceInfo),
    Network(Target),
}

impl Output {
    pub fn uid(&self) -> &str {
        match self {
            Self::Device(d) => &d.uid,
            Self::Network(t) => t.uid(),
        }
    }

    pub fn name(&self) -> &str {
        match self {
            Self::Device(d) => &d.name,
            Self::Network(t) => t.name(),
        }
    }

    pub fn transport(&self) -> Transport {
        match self {
            Self::Device(d) => d.transport,
            Self::Network(_) => Transport::Network,
        }
    }

    pub fn rates(&self) -> Vec<RateRange> {
        match self {
            Self::Device(d) => d.rates.clone(),
            Self::Network(t) => net_player::rates(t),
        }
    }

    pub fn output_channels(&self) -> u32 {
        match self {
            Self::Device(d) => d.output_channels,
            Self::Network(_) => 2,
        }
    }

    pub fn nominal_rate(&self) -> f64 {
        match self {
            Self::Device(d) => d.nominal_rate,
            Self::Network(_) => 0.0,
        }
    }

    pub fn is_default(&self) -> bool {
        matches!(self, Self::Device(d) if d.is_default)
    }

    /// The output can carry DSD at `dsd_rate` as DoP (network players can't).
    pub fn supports_dop(&self, dsd_rate: u32) -> bool {
        match self {
            Self::Device(d) => d.device.supports_dop(dsd_rate),
            Self::Network(_) => false,
        }
    }

    pub fn is_network(&self) -> bool {
        matches!(self, Self::Network(_))
    }

    /// The output can carry DSD at `dsd_rate` natively: a USB DAC on our own driver, whose raw
    /// stream carries it (Android only).
    pub fn carries_native(&self, dsd_rate: u32) -> bool {
        #[cfg(target_os = "android")]
        if let Self::Device(d) = self {
            return d.device.carries_native(dsd_rate);
        }
        let _ = dsd_rate;
        false
    }

    /// What native DSD the output offers: how sure we are of it, and the DSD rates it carries,
    /// as of when the output was listed. None where it offers none (everything but a USB DAC on
    /// our own driver, on Android).
    pub fn native_dsd(&self) -> Option<(NativeTrust, Vec<u32>)> {
        #[cfg(target_os = "android")]
        if let Self::Device(d) = self {
            return d.native_dsd();
        }
        None
    }

    /// The DAC report of a USB DAC our driver opened (Android only), as text: what it is, how
    /// our driver plays it, and its descriptors. `app`: the app's version; `mode`: the DSD mode
    /// chosen for it.
    pub fn dac_report(&self, app: &str, mode: Option<&str>) -> Option<String> {
        #[cfg(target_os = "android")]
        if let Self::Device(d) = self {
            return crate::android_out::dac_report(&d.uid, app, mode);
        }
        let _ = (app, mode);
        None
    }

    /// While the listening check `token` runs (`Some(percent)`): a stream on this DAC starts
    /// with its own volume no higher than that, and isn't set higher. None ends it. False where
    /// there's no DAC on our driver.
    pub fn set_listening_cap(&self, cap: Option<u32>, token: u64) -> bool {
        #[cfg(target_os = "android")]
        if let Self::Device(d) = self {
            return crate::android_out::set_listening_cap(&d.uid, cap, token);
        }
        let _ = (cap, token);
        false
    }

    /// The listening check `token` on output `uid` ended: its cap lifted (not another check's),
    /// with no lookup of the device (it may be gone). False off Android.
    pub fn lift_listening_cap(uid: &str, token: u64) -> bool {
        #[cfg(target_os = "android")]
        return crate::android_out::set_listening_cap(uid, None, token);
        #[cfg(not(target_os = "android"))]
        {
            let _ = (uid, token);
            false
        }
    }

    /// The listener's answer to the one-time listening check of native DSD (Android only).
    /// False where the output has no native stream to answer for.
    pub fn set_native_heard(&self, answer: NativeAnswer) -> bool {
        #[cfg(target_os = "android")]
        if let Self::Device(d) = self {
            return crate::android_out::set_native_heard(&d.uid, answer);
        }
        let _ = answer;
        false
    }
}

pub use crate::usb_audio::dsd::{Answer as NativeAnswer, Trust as NativeTrust};

/// The system's devices, then the network players found so far.
pub fn outputs() -> Result<Vec<Output>> {
    let mut v: Vec<Output> = output::output_devices()?.into_iter().map(Output::Device).collect();
    if NETWORK {
        v.extend(net::targets().into_iter().map(Output::Network));
    }
    Ok(v)
}

/// One output by uid. A network player not seen yet gets a few seconds to answer.
pub fn find(uid: &str) -> Result<Option<Output>> {
    if net::is_network_uid(uid) {
        return Ok(if NETWORK { net::find(uid).map(Output::Network) } else { None });
    }
    Ok(output::output_devices()?.into_iter().find(|d| d.uid == uid).map(Output::Device))
}

/// The volume of an output, as the app shows it.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct OutputVolume {
    /// 0…100.
    pub percent: u32,
    pub kind: VolumeKind,
}

/// Whose volume an output's is.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum VolumeKind {
    /// The device's own: the samples reach it untouched at any level.
    Device,
    /// The player's, for a DAC with none of its own: below 100 % the samples are scaled.
    Software,
    /// None that can be changed: DSD going out as DoP to such a DAC, at full level (the bits
    /// can't be scaled); or (Mac) the device's own, which the listener wants at full level
    /// (see [`set_fixed_volume_outputs`]).
    Fixed,
}

/// The volume of output `uid`: on Android, while our USB driver plays on a USB DAC, the DAC's
/// own volume (its feature unit's: the samples stay untouched) where it has one, else the
/// player's software volume, which scales the samples below 100 % (see
/// `android_out::output_volume`). On a Mac, the device's own volume where it has one we may set
/// (a DAC that leaves its volume to the computer, as the system's slider sets it: the samples
/// stay untouched), playing or not. None for every other output, and on other systems. A
/// network player's volume is its own (see `net::Target::volume`).
pub fn output_volume(uid: &str) -> Option<OutputVolume> {
    #[cfg(target_os = "android")]
    return crate::android_out::output_volume(uid);
    #[cfg(target_os = "macos")]
    return crate::coreaudio::Device::by_uid(uid).and_then(|d| {
        Some(OutputVolume {
            percent: (d.volume()? * 100.0).round() as u32,
            kind: if crate::fixed_volume::is_fixed(d) { VolumeKind::Fixed } else { VolumeKind::Device },
        })
    });
    #[cfg(not(any(target_os = "android", target_os = "macos")))]
    {
        let _ = uid;
        None
    }
}

/// The app is about to end, its player already dropped, or another app is to be heard: let go at
/// once of whatever an output keeps for a few seconds after a playback for the next one. On
/// Android that is the USB DAC our own driver holds (see `android_out::give_back_now`); nothing
/// elsewhere.
pub fn release_outputs_now() {
    #[cfg(target_os = "android")]
    crate::android_out::give_back_now();
}

/// The outputs (uids) whose own volume the listener wants at full level, for a DAC with a
/// volume control of its own: all of them, those not named are left where they are. While
/// music sounds on one, its volume is at 100 % and goes back there when something else moves
/// it. In a pause and between playbacks it isn't touched. [`set_output_volume`] leaves it alone. Mac only so far: nothing
/// on other systems.
pub fn set_fixed_volume_outputs(uids: Vec<String>) {
    #[cfg(target_os = "macos")]
    crate::fixed_volume::set_fixed(uids.into_iter().collect());
    #[cfg(not(target_os = "macos"))]
    let _ = uids;
}

/// Set the volume of output `uid` (see [`output_volume`]). False when it has none to set.
pub fn set_output_volume(uid: &str, percent: u32) -> bool {
    #[cfg(target_os = "android")]
    return crate::android_out::set_output_volume(uid, percent);
    #[cfg(target_os = "macos")]
    return crate::coreaudio::Device::by_uid(uid)
        .is_some_and(|d| !crate::fixed_volume::is_fixed(d) && d.set_volume(percent.min(100) as f32 / 100.0));
    #[cfg(not(any(target_os = "android", target_os = "macos")))]
    {
        let _ = (uid, percent);
        false
    }
}

/// Start looking for network players in the background. (Not at launch: the first search
/// makes macOS ask for local network access, which should come when the user looks for
/// network players.)
pub fn start_discovery() {
    if NETWORK {
        net::start_discovery();
    }
}

/// Look for network players again now.
pub fn refresh() {
    if NETWORK {
        net::refresh();
    }
}

enum Kind {
    Device(output::Player),
    Net(NetPlayer),
}

/// A track playing on an output.
pub struct Player {
    kind: Kind,
    /// What happens to the signal on its way (updated by the app as tracks follow on).
    pub path: SignalPath,
}

macro_rules! each {
    ($self:ident, $p:ident => $e:expr) => {
        match &$self.kind {
            Kind::Device($p) => $e,
            Kind::Net($p) => $e,
        }
    };
}

impl Player {
    pub fn start(out: &Output, track: Arc<Track>, opts: &PlayOptions) -> Result<Self> {
        Ok(match out {
            Output::Device(d) => {
                #[allow(clippy::clone_on_copy)] // Copy on macOS only
                let p = output::Player::start(d.device.clone(), track, opts)?;
                let path = p.path.clone();
                Self { kind: Kind::Device(p), path }
            }
            Output::Network(t) => {
                let p = NetPlayer::start(t.clone(), track, opts)?;
                let path = p.path.clone();
                Self { kind: Kind::Net(p), path }
            }
        })
    }

    pub fn is_network(&self) -> bool {
        matches!(self.kind, Kind::Net(_))
    }

    pub fn heard(&self) -> Arc<Track> {
        each!(self, p => p.heard())
    }
    pub fn upcoming(&self) -> Option<Arc<Track>> {
        each!(self, p => p.upcoming())
    }
    pub fn switches(&self) -> u64 {
        each!(self, p => p.switches())
    }
    pub fn queue_next(&self, track: Arc<Track>) -> bool {
        each!(self, p => p.queue_next(track))
    }
    /// Line up `track` to cross into it over `secs` (see
    /// [`output::Playback::queue_next_crossfading`]). A network player joins it on gapless
    /// instead: it gets each track as a stream of its own.
    pub fn queue_next_crossfading(&self, track: Arc<Track>, secs: f64) -> bool {
        match &self.kind {
            Kind::Device(p) => p.queue_next_crossfading(track, secs),
            Kind::Net(p) => p.queue_next(track),
        }
    }
    /// A crossfade is under way (the end of the track before still sounds).
    pub fn crossfading(&self) -> bool {
        match &self.kind {
            Kind::Device(p) => p.crossfading(),
            Kind::Net(_) => false,
        }
    }
    /// How far the player's software volume turns the samples down, in dB, while it is below
    /// full level: nothing is bit-perfect then (see `output::Playback::volume_db`). None at
    /// full level and wherever there is no software volume (so far it only exists on Android,
    /// for a USB DAC with no volume of its own).
    pub fn volume_db(&self) -> Option<f64> {
        match &self.kind {
            Kind::Device(p) => p.volume_db(),
            Kind::Net(_) => None,
        }
    }
    /// Carry on with `track` in place of the one being heard, at the same position (see
    /// [`output::Playback::swap`]). Never on a network player: what it plays was sent ahead.
    pub fn swap(&self, track: Arc<Track>) -> bool {
        match &self.kind {
            Kind::Device(p) => p.swap(track),
            Kind::Net(_) => false,
        }
    }
    pub fn clear_next(&self) {
        each!(self, p => p.clear_next())
    }
    pub fn position_secs(&self) -> f64 {
        each!(self, p => p.position_secs())
    }
    pub fn duration_secs(&self) -> f64 {
        each!(self, p => p.duration_secs())
    }
    pub fn is_finished(&self) -> bool {
        each!(self, p => p.is_finished())
    }
    pub fn is_paused(&self) -> bool {
        each!(self, p => p.is_paused())
    }
    pub fn set_paused(&self, paused: bool) {
        each!(self, p => p.set_paused(paused))
    }
    pub fn seek(&self, secs: f64) -> bool {
        each!(self, p => p.seek(secs))
    }
    /// Fades at pause, seek and stop on or off, for what plays now (a network player has
    /// none: it does its own muting).
    pub fn set_fades(&self, on: bool) {
        if let Kind::Device(p) = &self.kind {
            p.set_fades(on);
        }
    }

    /// Before dropping a player that sounds: let it fade out (see [`output::Playback::fade_out`]).
    /// A network player stops by itself when told to.
    pub fn fade_out(&self) {
        if let Kind::Device(p) = &self.kind {
            p.fade_out();
        }
    }
    pub fn output_peak(&self) -> Option<f32> {
        each!(self, p => p.output_peak())
    }
    pub fn take_meter(&self) -> [f32; 2] {
        each!(self, p => p.take_meter())
    }
    pub fn underruns(&self) -> u64 {
        each!(self, p => p.underruns())
    }
    /// The processing's share of a core (see [`output::Playback::load`]).
    pub fn load(&self) -> Option<f32> {
        each!(self, p => p.load())
    }
    /// How full the processing's buffer is (see [`output::Playback::buffer_fill`]).
    pub fn buffer_fill(&self) -> Option<f32> {
        each!(self, p => p.buffer_fill())
    }
    pub fn is_buffering(&self) -> bool {
        each!(self, p => p.is_buffering())
    }
    pub fn buffered_secs(&self) -> f64 {
        each!(self, p => p.buffered_secs())
    }
    pub fn source_error(&self) -> Option<String> {
        each!(self, p => p.source_error())
    }
    pub fn output_error(&self) -> Option<UserError> {
        each!(self, p => p.output_error())
    }
    /// A long pause: give the output back to the system, keeping the playback (track,
    /// position, paused) so Play can start it anew where it stands. A paused output runs on, on
    /// silence: it holds a DAC away from every other app (Mac, Windows, Linux, Android's own USB
    /// driver), and keeps the computer, or the app on an iPhone, from going to sleep (see each
    /// output's own `release_output`). False where nothing was given back: a network player,
    /// Android's other outputs, one released already.
    pub fn release_output(&mut self) -> bool {
        match &mut self.kind {
            Kind::Device(p) => p.release_output(),
            Kind::Net(_) => false,
        }
    }
    /// Another app is to be heard on this output now: as [`Player::release_output`], and also an
    /// output Android's bit-perfect mixer keeps for this app alone.
    pub fn yield_output(&mut self) -> bool {
        match &mut self.kind {
            #[cfg(target_os = "android")]
            Kind::Device(p) => p.yield_output(),
            #[cfg(target_os = "ios")]
            Kind::Device(p) => p.release_output(),
            _ => false,
        }
    }
    /// iPhone: another app is to be heard, and this player keeps its output (see
    /// `ios_out::Player::stop_output`).
    #[cfg(target_os = "ios")]
    pub fn stop_output(&mut self) {
        if let Kind::Device(p) = &mut self.kind {
            p.stop_output();
        }
    }
    /// iPhone: before it plays on, its output again after [`Player::stop_output`].
    #[cfg(target_os = "ios")]
    pub fn start_output(&mut self) -> Result<()> {
        match &mut self.kind {
            Kind::Device(p) => p.start_output(),
            Kind::Net(_) => Ok(()),
        }
    }
    /// iPhone: the music is to go on on another route (see `ios_out::Player::output_moved`).
    #[cfg(target_os = "ios")]
    pub fn output_moved(&self) -> Option<String> {
        match &self.kind {
            Kind::Device(p) => p.output_moved(),
            _ => None,
        }
    }
    /// iPhone: the output counts as gone (see `ios_out::Player::output_lost`).
    #[cfg(target_os = "ios")]
    pub fn output_lost(&self) {
        if let Kind::Device(p) = &self.kind {
            p.output_lost();
        }
    }
    /// iPhone: after a call, whether its music may go on by itself on the route there is (see
    /// `ios_out::Player::route_is_back`).
    #[cfg(target_os = "ios")]
    pub fn route_is_back(&self, soon: bool) -> Option<String> {
        match &self.kind {
            Kind::Device(p) => p.route_is_back(soon),
            _ => None,
        }
    }
    /// Android: this player only holds the track's place, paused; Play starts the track anew.
    pub fn let_go(&mut self) {
        #[cfg(target_os = "android")]
        if let Kind::Device(p) = &mut self.kind {
            p.let_go();
        }
    }
    /// The output was given back during a pause ([`Player::release_output`]): this player plays
    /// no more, and Play starts the track anew.
    pub fn output_released(&self) -> bool {
        match &self.kind {
            Kind::Device(p) => p.output_released(),
            Kind::Net(_) => false,
        }
    }
    /// What is left of a crossfade under way, for a playback that goes on from where this one
    /// stands with its output given back (see [`output::Playback::crossfade_rest`]).
    pub fn crossfade_rest(&self) -> Option<output::CrossfadeRest> {
        match &self.kind {
            Kind::Device(p) => p.crossfade_rest(),
            Kind::Net(_) => None,
        }
    }
    pub fn update_eq(&self, eq: &EqPreset, bypass: bool) -> bool {
        each!(self, p => p.update_eq(eq, bypass))
    }
}
