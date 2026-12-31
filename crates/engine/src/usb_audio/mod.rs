//! Our own USB Audio Class driver: the pure layer, with no I/O.
//!
//! Many Android phones have no bit-perfect mixer, so Android resamples everything to 48 kHz.
//! The way around it is to drive the USB DAC ourselves: Android's `UsbManager` hands us the
//! device's file descriptor, and we speak USB Audio Class 1.0 / 2.0 to it over Linux usbfs
//! with isochronous transfers.
//!
//! This module is the part of that driver that never touches a device, so it builds and is
//! tested on every platform:
//!
//! - [`descriptors`]: what the DAC can play, from its raw descriptors (stream formats, the
//!   endpoints and their feedback, the UAC2 clock tree, volume controls).
//! - [`requests`]: class control requests (sample rate, clock selector, volume, mute) as
//!   plain data for an ioctl to send, and parsers for their answers.
//! - [`pacing`]: how many frames go into each isochronous packet, from the nominal rate or
//!   the DAC's feedback, so the long-run rate is exactly right.
//! - [`pack`]: choosing the stream format for a track, and the engine sample format that
//!   writes it on the wire.
//! - [`volume`]: the DAC's own volume (a feature unit's), which leaves the samples untouched:
//!   which control, and the percent scale over its range. Its handle on a DAC builds with
//!   [`stream`].
//!
//! On Linux and Android two more parts do the I/O (the tests build them everywhere, against a
//! fake device):
//!
//! - [`usbfs`]: the kernel's usbfs interface on the device's file descriptor (control
//!   transfers, claiming interfaces, isochronous URBs).
//! - [`stream`]: the DAC as a whole: taking it from the kernel's driver, its rates, setting it
//!   up for a track and the thread that streams to it.
//! - [`raised`]: the levels a DAC held at full volume goes back to, kept on disk so that they
//!   outlive a kill of the app.
//!
//! On Android, [`listing`] matches the DACs UsbManager lists with Android's own outputs, and
//! remembers what the driver learned of each DAC model; [`fixed`] has the DACs the listener wants
//! at full volume.
//!
//! Spec references: USB 2.0, USB Audio Class 1.0 (`audio10.pdf`, `frmts10.pdf`) and 2.0
//! (`Audio20 final.pdf`, `Frmts20 final.pdf`).

pub mod descriptors;
pub mod dsd;
pub mod pack;
pub mod pacing;
pub mod requests;
#[cfg(any(target_os = "android", target_os = "linux", test))]
pub mod stream;
pub mod volume;
#[cfg(any(target_os = "android", target_os = "linux", test))]
pub mod raised;
#[cfg(any(target_os = "android", target_os = "linux", test))]
pub mod usbfs;

#[cfg(test)]
mod fixtures;
#[cfg(any(target_os = "android", test))]
pub mod fixed;
#[cfg(any(target_os = "android", test))]
pub mod listing;

pub use descriptors::{
    Access, AltRates, AudioFunction, ClockKind, ClockNode, ClockSource, DataEndpoint, FeatureControls, FeatureUnit,
    FeedbackEndpoint, FormatKind, StreamAlt, SyncType, UacVersion, UsbAudioDevice, parse,
};
pub use pack::{Feedback, Want, choose_alt, choose_raw_alt};
pub use pacing::{FeedbackDecoder, Pacer, nominal_q16};
pub use requests::{ControlRequest, Data, FreqRange, VolumeRange};
#[cfg(any(target_os = "android", target_os = "linux", test))]
pub use stream::{Fill, OnError, Render, StreamInfo, StreamStats, Transport, UsbDac, UsbStream};
#[cfg(any(target_os = "android", target_os = "linux", test))]
pub use volume::Volume;
#[cfg(any(target_os = "android", target_os = "linux"))]
pub use usbfs::Usbfs;

use std::fmt;

/// Bus speed the device runs at. Not in the descriptors: usbfs reports it.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum UsbSpeed {
    /// USB 1.1: one isochronous service opportunity per 1 ms frame.
    Full,
    /// USB 2.0: one per 125 µs microframe.
    High,
}

impl UsbSpeed {
    /// (Micro)frames per second: what bInterval and feedback values count in.
    pub fn frames_per_second(self) -> u32 {
        match self {
            Self::Full => 1000,
            Self::High => 8000,
        }
    }
}

/// What can go wrong in this layer. The streaming code wraps these into a
/// [`crate::UserError`] where a listener should see them.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum UsbAudioError {
    /// The bytes don't start with a USB device descriptor.
    NotADevice,
    /// No USB Audio function at all.
    NotAudio,
    /// The only audio functions are USB Audio Class 3.0, which we don't drive.
    Uac3Unsupported,
    /// An AudioControl interface with a protocol that is no UAC version we know.
    UnknownProtocol(u8),
    /// Audio functions, but none has a playback stream.
    NoPlayback,
    /// An isochronous bInterval outside 1..=16.
    BadInterval(u8),
    /// `rate` needs up to `need` frames per packet; the endpoint takes `room`.
    PacketTooSmall { rate: u32, need: u32, room: u32 },
    /// Only streams with more than two channels; not supported yet.
    MultichannelOnly { channels: u8 },
    /// No stereo stream carries `rate` (with 24 bits or more, for DoP).
    NoAlt { rate: u32, dop: bool },
    /// No raw (native DSD) stream carries this DSD rate, in Hz, in the layout the DAC takes.
    NoNativeAlt { dsd: u32 },
    /// A control request's answer is shorter than its layout.
    ShortResponse { need: usize, got: usize },
    /// The device was unplugged (or reset) under us.
    DeviceGone,
    /// Another program holds this interface (another app driving the DAC itself).
    Busy { interface: u8 },
    /// The DAC lists no way to run at this rate (no clock or alt setting takes it).
    RateUnsupported { rate: u32 },
    /// The DAC was asked for `rate` and runs at `got` instead, or (`got` None) its clock never
    /// reported valid at it.
    RateNotAccepted { rate: u32, got: Option<u32> },
    /// Isochronous transfers stopped coming back, or kept failing, for a second.
    Stalled,
    /// A stream is already playing on this device.
    AlreadyStreaming,
    /// The stream was killed under us while the device stayed there: the host controller
    /// flushed its transfers (the phone went to sleep, or the port was reset). The DAC has to
    /// be opened again before it plays: the kernel may have bound its own driver again and the
    /// DAC may have lost its rate.
    Interrupted,
    /// Every stereo PCM alt setting is asynchronous without a feedback endpoint (implicit
    /// feedback), which this driver doesn't run yet.
    ImplicitFeedback,
    /// An operation on the device failed with this (Linux) errno.
    Io { op: &'static str, errno: i32 },
}

impl fmt::Display for UsbAudioError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        use UsbAudioError::*;
        match self {
            NotADevice => write!(f, "not a USB device descriptor"),
            NotAudio => write!(f, "not a USB audio device"),
            Uac3Unsupported => write!(f, "USB Audio Class 3.0 devices aren't supported"),
            UnknownProtocol(p) => write!(f, "unknown USB audio protocol {p:#04x}"),
            NoPlayback => write!(f, "the USB audio device has no playback stream"),
            BadInterval(i) => write!(f, "isochronous endpoint interval {i} is out of range"),
            PacketTooSmall { rate, need, room } => {
                write!(f, "{rate} Hz needs {need} frames per packet; the endpoint takes {room}")
            }
            MultichannelOnly { channels } => write!(f, "the device only plays {channels}-channel streams"),
            NoAlt { rate, dop: false } => write!(f, "no stereo stream at {rate} Hz"),
            NoAlt { rate, dop: true } => write!(f, "no stereo stream of 24 bits or more at {rate} Hz for DoP"),
            NoNativeAlt { dsd } => write!(f, "no native DSD stream at {}", dsd::DsdRate::from_hz(*dsd).map_or(format!("{dsd} Hz"), |r| r.to_string())),
            ShortResponse { need, got } => write!(f, "control answer of {got} bytes, expected {need}"),
            DeviceGone => write!(f, "the USB device was disconnected"),
            Busy { interface } => write!(f, "another app is using the USB device (interface {interface})"),
            RateUnsupported { rate } => write!(f, "the DAC can't run at {rate} Hz"),
            RateNotAccepted { rate, got: Some(got) } => write!(f, "the DAC was set to {rate} Hz but runs at {got} Hz"),
            RateNotAccepted { rate, got: None } => write!(f, "the DAC's clock didn't lock at {rate} Hz"),
            Stalled => write!(f, "the USB DAC stopped taking audio"),
            AlreadyStreaming => write!(f, "the USB DAC is already playing"),
            Interrupted => write!(f, "the USB connection to the DAC was interrupted"),
            ImplicitFeedback => write!(f, "the DAC needs implicit feedback, which this driver doesn't do yet"),
            Io { op, errno } => write!(f, "{op}: {}", errno_text(*errno)),
        }
    }
}

impl std::error::Error for UsbAudioError {}

/// Words for the Linux errno values usbfs gives (the numbers are the same on every Android
/// ABI; see `usbfs::errno`). Not `std::io::Error`, which would read them as the host's.
fn errno_text(errno: i32) -> String {
    let words = match errno {
        1 => "not permitted",
        2 => "no such entity",
        5 => "I/O error",
        12 => "out of memory",
        13 => "permission denied",
        16 => "busy",
        18 => "transfer late",
        19 | 108 => "device gone",
        22 => "invalid argument",
        25 => "not supported by this kernel",
        32 => "stalled",
        61 => "no data",
        71 => "protocol error",
        75 => "overflow",
        110 => "timed out",
        _ => return format!("errno {errno}"),
    };
    format!("{words} (errno {errno})")
}
