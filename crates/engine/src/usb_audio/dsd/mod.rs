//! Native DSD over USB: the pure part, with no I/O.
//!
//! UAC 2.0 has no DSD format. DACs that take DSD as it is (not wrapped in DoP) offer a Type I
//! alt setting marked RAW_DATA, run its clock at the DSD rate divided by the bits of a
//! subslot, and expect the 1-bit stream packed into each subslot in a layout the descriptors
//! don't state. This module answers the questions that need no device:
//!
//! - [`rates`]: DSD64 to DSD1024, in the 44.1 kHz and 48 kHz families.
//! - [`layout`]: the wire layouts, and putting the engine's DSD payloads straight into them
//!   ([`NativePacker`]), idle where there is no music.
//! - [`quirks`]: what we know of particular DACs, each row with its source.
//! - [`profile`]: what native DSD a DAC gets ([`resolve`]): layout, alt, vendor mode switch,
//!   timing, and how sure we are ([`Trust`]).
//! - [`report`]: the DAC report a listener can copy and send us.
//!
//! The stream side (setting the raw alt's clock, the vendor request, idle lead-in and
//! lead-out) is in [`super::stream`]; choosing the alt for a rate in [`super::pack`].
//!
//! Hooks for later, already in the types: more than two channels ([`NativePacker`] takes the
//! count, [`MAX_CHANNELS`]), and UAC 3.0 (a raw alt is described by its shape, not by the
//! class version that described it).

pub mod layout;
pub mod profile;
pub mod quirks;
pub mod rates;
pub mod report;

pub use layout::{BitOrder, ByteOrder, DsdLayout, IDLE, MAX_CHANNELS, NativePacker, Word};
pub use profile::{AltRule, Answer, Basis, DsdProfile, Heard, LayoutOverride, ModeSwitch, NativeSpec, Resolution, SwitchIndex, Trust, Why, resolve};
pub use rates::DsdRate;
pub use report::{DacReport, RawRates};
