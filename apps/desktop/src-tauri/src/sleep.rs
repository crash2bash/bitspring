//! The sleep timer: the music pauses by itself after a while, or when the track that plays
//! ends. Kept with the queue, whose thread sees to it (`sleep_if_due`, `advance`), so it holds
//! with the screen off and the UI asleep. Not saved: it goes with the app.

use std::time::Duration;

use serde::Serialize;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Sleep {
    /// The music pauses once the clock (`hifi_engine::boot_clock`) reads this.
    At(Duration),
    /// The music pauses when the track that plays ends, whichever plays by then: nothing
    /// follows it by itself (`Queue::following`).
    AfterTrack,
}

impl Sleep {
    /// `minutes` from `now` (the clock's time).
    pub fn after(minutes: u32, now: Duration) -> Self {
        Self::At(now + Duration::from_secs(u64::from(minutes) * 60))
    }

    /// Its time is up. (Never for the end of a track: that is the player's to say.)
    pub fn due(&self, now: Duration) -> bool {
        matches!(self, Self::At(at) if now >= *at)
    }
}

/// The timer as the UI shows it.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SleepDto {
    /// When the music pauses, in milliseconds on `hifi_engine::boot_clock` (on Android that is
    /// `SystemClock.elapsedRealtime()`: the countdown shown agrees with the timer whatever is
    /// done to the time of day); None: when the track ends.
    pub ends_at: Option<u64>,
}

impl From<Sleep> for SleepDto {
    fn from(s: Sleep) -> Self {
        Self {
            ends_at: match s {
                Sleep::At(at) => Some(at.as_millis() as u64),
                Sleep::AfterTrack => None,
            },
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn it_is_due_when_its_minutes_are_over() {
        let now = Duration::from_secs(1000);
        let s = Sleep::after(15, now);
        assert!(!s.due(now));
        assert!(!s.due(now + Duration::from_secs(15 * 60 - 1)));
        assert!(s.due(now + Duration::from_secs(15 * 60)));
        // The phone slept past it: due all the same.
        assert!(s.due(now + Duration::from_secs(8 * 3600)));
    }

    #[test]
    fn the_end_of_a_track_has_no_time() {
        assert!(!Sleep::AfterTrack.due(Duration::from_secs(u64::MAX)));
    }

    #[test]
    fn the_ui_gets_its_end_on_the_clock_or_none() {
        let json = |s: Sleep| serde_json::to_value(SleepDto::from(s)).unwrap();
        assert_eq!(json(Sleep::after(1, Duration::from_millis(5))), serde_json::json!({ "endsAt": 60_005 }));
        assert_eq!(json(Sleep::AfterTrack), serde_json::json!({ "endsAt": null }));
    }
}
