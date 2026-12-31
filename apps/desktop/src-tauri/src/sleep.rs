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
    /// How long that is from this answer on, in milliseconds (0 once it is over), for a UI that
    /// can't read that clock: a web page, and Windows, where it starts with the program. None:
    /// when the track ends.
    pub left_ms: Option<u64>,
}

impl SleepDto {
    /// `timer` as it stands at `now` (the clock's time).
    pub fn at(timer: Sleep, now: Duration) -> Self {
        let Sleep::At(at) = timer else { return Self { ends_at: None, left_ms: None } };
        Self { ends_at: Some(at.as_millis() as u64), left_ms: Some(at.saturating_sub(now).as_millis() as u64) }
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
        let json = |s: Sleep, now: u64| serde_json::to_value(SleepDto::at(s, Duration::from_millis(now))).unwrap();
        let minute = Sleep::after(1, Duration::from_millis(5));
        assert_eq!(json(minute, 5), serde_json::json!({ "endsAt": 60_005, "leftMs": 60_000 }));
        assert_eq!(json(minute, 20_005), serde_json::json!({ "endsAt": 60_005, "leftMs": 40_000 }));
        assert_eq!(json(minute, 70_000), serde_json::json!({ "endsAt": 60_005, "leftMs": 0 }));
        assert_eq!(json(Sleep::AfterTrack, 5), serde_json::json!({ "endsAt": null, "leftMs": null }));
    }
}
