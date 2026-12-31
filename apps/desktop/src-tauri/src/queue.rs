//! The play queue and its order of play: what follows the current track by itself, and where
//! the next / previous buttons lead.
//!
//! Shuffle isn't worked out here: the UI reorders the queue it mirrors to us, so the order
//! shown is the order played, and the next track is known ahead (gapless needs it).

use serde::{Deserialize, Serialize};

use crate::sleep::Sleep;

/// What happens at the end of a track.
#[derive(Deserialize, Serialize, Clone, Copy, Debug, Default, PartialEq, Eq)]
#[serde(rename_all = "lowercase")]
pub enum Repeat {
    /// The queue plays through once and stops.
    #[default]
    Off,
    /// After the last track, the first again.
    All,
    /// The same track, over and over.
    One,
}

/// The names Linux' system players know the modes by (MPRIS' LoopStatus: linux_media.rs).
#[cfg(any(target_os = "linux", test))]
impl Repeat {
    const LOOP_STATUS: [(Self, &str); 3] = [(Self::Off, "None"), (Self::All, "Playlist"), (Self::One, "Track")];

    pub fn loop_status(self) -> &'static str {
        Self::LOOP_STATUS.iter().find(|(mode, _)| *mode == self).map_or("None", |(_, name)| name)
    }

    /// None: no such status.
    pub fn from_loop_status(status: &str) -> Option<Self> {
        Self::LOOP_STATUS.iter().find(|(_, name)| *name == status).map(|(mode, _)| *mode)
    }
}

/// The play queue, mirrored from the UI so the next track starts from Rust — on time, and
/// also while the UI sleeps (a locked iPhone suspends the web view, not the audio).
#[derive(Default)]
pub struct Queue {
    pub paths: Vec<String>,
    pub index: Option<usize>,
    pub repeat: Repeat,
    /// The UI shuffled `paths`: tracks of different albums follow each other.
    pub shuffle: bool,
    /// The sleep timer, while one is set.
    pub sleep: Option<Sleep>,
}

impl Queue {
    /// The entry that plays by itself when the current track ends (None: the queue stops, or
    /// the sleep timer ends the music with this track).
    pub fn following(&self) -> Option<usize> {
        if self.sleep == Some(Sleep::AfterTrack) { None } else { self.after() }
    }

    /// The entry after the current track in the order of play, the sleep timer aside.
    pub fn after(&self) -> Option<usize> {
        let (i, len) = (self.index?, self.paths.len());
        let next = match self.repeat {
            Repeat::One => i,
            Repeat::All if len > 0 => (i + 1) % len,
            Repeat::All | Repeat::Off => i + 1,
        };
        (next < len).then_some(next)
    }

    /// Where "next" (+1) or "previous" (−1) leads from the current track (None: nowhere).
    /// Repeating the queue joins its ends; repeating one track doesn't hold a button back.
    pub fn step(&self, delta: i64) -> Option<usize> {
        let (i, len) = (self.index?, self.paths.len());
        if len == 0 {
            return None;
        }
        let to = i as i64 + delta;
        if self.repeat == Repeat::All {
            return Some(to.rem_euclid(len as i64) as usize);
        }
        usize::try_from(to).ok().filter(|&to| to < len)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn queue(len: usize, index: Option<usize>, repeat: Repeat) -> Queue {
        Queue { paths: (0..len).map(|i| format!("{i}.flac")).collect(), index, repeat, shuffle: false, sleep: None }
    }

    #[test]
    fn without_repeat_the_queue_plays_through_and_stops() {
        assert_eq!(queue(3, Some(0), Repeat::Off).following(), Some(1));
        assert_eq!(queue(3, Some(2), Repeat::Off).following(), None);
        assert_eq!(queue(3, None, Repeat::Off).following(), None);
        assert_eq!(queue(0, None, Repeat::Off).following(), None);
    }

    #[test]
    fn repeating_the_queue_goes_from_the_last_track_to_the_first() {
        assert_eq!(queue(3, Some(1), Repeat::All).following(), Some(2));
        assert_eq!(queue(3, Some(2), Repeat::All).following(), Some(0));
        // A queue of one track repeats that track.
        assert_eq!(queue(1, Some(0), Repeat::All).following(), Some(0));
        assert_eq!(queue(3, None, Repeat::All).following(), None);
    }

    #[test]
    fn repeating_one_track_follows_it_with_itself() {
        assert_eq!(queue(3, Some(1), Repeat::One).following(), Some(1));
        assert_eq!(queue(3, Some(2), Repeat::One).following(), Some(2));
    }

    /// With the sleep timer at the end of the track nothing follows it by itself, but the queue
    /// knows where it goes on; the buttons lead where they did.
    #[test]
    fn the_sleep_timer_ends_the_music_with_the_track() {
        for repeat in [Repeat::Off, Repeat::All, Repeat::One] {
            let mut q = queue(3, Some(1), repeat);
            let after = q.following();
            q.sleep = Some(Sleep::AfterTrack);
            assert_eq!(q.following(), None);
            assert_eq!(q.after(), after);
            assert_eq!(q.step(1), Some(2));
            // One by the clock lets the tracks follow each other until then.
            q.sleep = Some(Sleep::after(15, std::time::Duration::ZERO));
            assert_eq!(q.following(), after);
        }
    }

    #[test]
    fn the_system_player_names_the_repeat_modes_its_own_way() {
        for (mode, name) in [(Repeat::Off, "None"), (Repeat::One, "Track"), (Repeat::All, "Playlist")] {
            assert_eq!(mode.loop_status(), name);
            assert_eq!(Repeat::from_loop_status(name), Some(mode));
        }
        assert_eq!(Repeat::from_loop_status("playlist"), None);
        assert_eq!(Repeat::from_loop_status(""), None);
    }

    /// The queue shrank under the playing track (the UI removed entries): nothing follows an
    /// index that is no longer there.
    #[test]
    fn an_index_past_the_end_is_followed_by_nothing() {
        assert_eq!(queue(2, Some(5), Repeat::One).following(), None);
        assert_eq!(queue(2, Some(5), Repeat::Off).following(), None);
        assert_eq!(queue(0, Some(0), Repeat::All).following(), None);
    }

    #[test]
    fn the_buttons_stop_at_the_ends_unless_the_queue_repeats() {
        for repeat in [Repeat::Off, Repeat::One] {
            assert_eq!(queue(3, Some(1), repeat).step(1), Some(2));
            assert_eq!(queue(3, Some(1), repeat).step(-1), Some(0));
            assert_eq!(queue(3, Some(2), repeat).step(1), None);
            assert_eq!(queue(3, Some(0), repeat).step(-1), None);
        }
        assert_eq!(queue(3, Some(2), Repeat::All).step(1), Some(0));
        assert_eq!(queue(3, Some(0), Repeat::All).step(-1), Some(2));
        assert_eq!(queue(3, None, Repeat::All).step(1), None);
        assert_eq!(queue(0, Some(0), Repeat::All).step(1), None);
    }
}
