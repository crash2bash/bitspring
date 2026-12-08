//! The DSD rates native DSD can carry: DSD64 to DSD1024, in the 44.1 kHz and 48 kHz families.

use std::fmt;

/// A 1-bit sample rate per channel, one of [`DsdRate::ALL`].
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub struct DsdRate(u32);

impl DsdRate {
    pub const DSD64: Self = Self(2_822_400);
    pub const DSD128: Self = Self(5_644_800);
    pub const DSD256: Self = Self(11_289_600);
    pub const DSD512: Self = Self(22_579_200);
    pub const DSD1024: Self = Self(45_158_400);
    pub const DSD64_48K: Self = Self(3_072_000);
    pub const DSD128_48K: Self = Self(6_144_000);
    pub const DSD256_48K: Self = Self(12_288_000);
    pub const DSD512_48K: Self = Self(24_576_000);
    pub const DSD1024_48K: Self = Self(49_152_000);

    /// Every rate, lowest first within each family, the 44.1 kHz family first.
    pub const ALL: [Self; 10] = [
        Self::DSD64,
        Self::DSD128,
        Self::DSD256,
        Self::DSD512,
        Self::DSD1024,
        Self::DSD64_48K,
        Self::DSD128_48K,
        Self::DSD256_48K,
        Self::DSD512_48K,
        Self::DSD1024_48K,
    ];

    /// The rate for `hz`, if it is one of [`DsdRate::ALL`].
    pub fn from_hz(hz: u32) -> Option<Self> {
        Self::ALL.into_iter().find(|r| r.0 == hz)
    }

    pub fn hz(self) -> u32 {
        self.0
    }

    /// 64, 128, … 1024.
    pub fn multiple(self) -> u32 {
        self.0 / self.base()
    }

    /// 44 100 or 48 000.
    pub fn base(self) -> u32 {
        if self.0.is_multiple_of(44_100) { 44_100 } else { 48_000 }
    }

    /// The engine's frames for this rate: 16 DSD bits per channel each (what DoP carries per
    /// frame, and how a DSD track counts its frames).
    pub fn payload_frames_per_sec(self) -> u32 {
        self.0 / 16
    }
}

impl fmt::Display for DsdRate {
    /// "DSD512", or "DSD512 (48k)" for the 48 kHz family.
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        if self.base() == 44_100 { write!(f, "DSD{}", self.multiple()) } else { write!(f, "DSD{} (48k)", self.multiple()) }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_ten_rates() {
        let multiples: Vec<u32> = DsdRate::ALL.iter().map(|r| r.multiple()).collect();
        assert_eq!(multiples, [64, 128, 256, 512, 1024, 64, 128, 256, 512, 1024]);
        assert!(DsdRate::ALL[..5].iter().all(|r| r.base() == 44_100));
        assert!(DsdRate::ALL[5..].iter().all(|r| r.base() == 48_000));
        assert_eq!(DsdRate::from_hz(22_579_200), Some(DsdRate::DSD512));
        assert_eq!(DsdRate::from_hz(22_579_201), None);
        assert_eq!(DsdRate::DSD64.payload_frames_per_sec(), 176_400);
        assert_eq!(DsdRate::DSD1024_48K.to_string(), "DSD1024 (48k)");
        assert_eq!(DsdRate::DSD256.to_string(), "DSD256");
        // The engine's own top rate is ours too.
        assert_eq!(DsdRate::DSD1024.hz(), crate::dsd::MAX_DSD_RATE);
    }
}
