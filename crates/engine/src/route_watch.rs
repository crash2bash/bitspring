//! What a change of an iPhone's output route means for what plays there. iOS has one route at a
//! time and changes it by itself: something is plugged in or pulled out, or the listener picks
//! another output in Control Center. Only the rules, tested everywhere: `ios_out` looks at the
//! route while a track is loaded, and does what comes out here.

use std::time::{Duration, Instant};

/// Why iOS says the route changed, the one that counts most last: a change can come with
/// several notices.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum Reason {
    /// Nothing that says what to do: a category or a rate that was set (by us too), say.
    Other,
    /// Another output was picked by hand, in Control Center.
    Picked,
    /// Headphones, a DAC, a car were connected.
    Plugged,
    /// What it played on went away.
    Unplugged,
}

impl Reason {
    /// From iOS's own number (AVAudioSessionRouteChangeReason).
    pub fn of(raw: usize) -> Self {
        match raw {
            1 => Self::Plugged,
            2 => Self::Unplugged,
            4 => Self::Picked,
            _ => Self::Other,
        }
    }
}

/// A route, as far as these rules go by it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Place {
    /// Of its port.
    pub uid: String,
    /// The phone's own speaker (or earpiece): what is left when everything else is gone.
    pub built_in: bool,
}

/// The ending of a Bluetooth port's uid while headphones carry a call; "-tacl" for music.
const CALLS: &str = "-tsco";

/// The Bluetooth address in a port's uid ("AA:BB:CC:DD:EE:FF-tacl"), the same for music and calls.
fn address(uid: &str) -> Option<&str> {
    let (address, _) = uid.rsplit_once('-')?;
    (address.matches(':').count() == 5).then_some(address)
}

impl Place {
    /// After a call: whether music that played here may go on at `now` by itself. Not where the
    /// headphones or the DAC went during the call: the room would hear it.
    /// `soon`: headphones that still have a call's sound are on their way back to music's.
    pub fn goes_on_at(&self, now: &Place, soon: bool) -> bool {
        self.uid == now.uid
            || self.built_in
            || (address(&self.uid).is_some_and(|a| address(&now.uid) == Some(a)) && !(soon && now.uid.ends_with(CALLS)))
    }
}

/// What a look at the route comes to.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Look {
    /// All is as it was, or it doesn't matter (nothing sounds, the output given back).
    Fine,
    /// The route is another one, and iOS hasn't said why yet: not a sound meanwhile. The
    /// samples were made for the output before (DoP is loud noise anywhere else).
    Hold,
    /// What it played on went away: it stays paused.
    Gone,
    /// The music goes on, started anew for the route there is now. Said once.
    Moved,
}

/// A change is looked at for this long before anything is done: a plug makes several in a row,
/// and a call that begins moves the route a moment before iOS says that it is a call.
const SETTLE: Duration = Duration::from_millis(250);
/// No longer than this for a reason that tells.
const REASON_WITHIN: Duration = Duration::from_millis(500);
/// iOS may tell of a change a little before it shows.
const EARLY: Duration = Duration::from_millis(100);

/// Follows the route for one player.
pub struct RouteWatch {
    /// Where the player was started.
    own: Place,
    /// Since when the route has been another one.
    since: Option<Instant>,
    /// The last look that found nothing new: what iOS said before it was about something else.
    fine: Instant,
    /// The route that came in a pause with the output given back: Play goes there, no news.
    taken: Option<String>,
    /// [`Look::Moved`] was said: silent until the player is replaced.
    moved: bool,
}

impl RouteWatch {
    pub fn new(own: Place, now: Instant) -> Self {
        Self { own, since: None, fine: now, taken: None, moved: false }
    }

    /// `route`: the one there is. `away`: a call or another app has the audio, and moves the
    /// route as it needs. `released`: the player gave its output back in a pause. `reason`: the
    /// strongest reason iOS gave since a moment, if any.
    pub fn look(&mut self, now: Instant, route: Option<&Place>, away: bool, released: bool, reason: impl FnOnce(Instant) -> Option<Reason>) -> Look {
        let silent = if released { Look::Fine } else { Look::Hold };
        if self.moved && !released {
            return Look::Hold;
        }
        self.moved = false;
        let here = route.is_some_and(|r| r.uid == self.own.uid || (released && self.taken.as_ref() == Some(&r.uid)));
        // (A route that went and came back while something plays is another one all the same: a
        // DAC that starts over is back at a rate of its own.)
        if away || (here && (released || self.since.is_none())) {
            self.since = None;
            self.fine = now;
            return if here { Look::Fine } else { silent };
        }
        let waited = now.duration_since(*self.since.get_or_insert(now));
        let reason = reason(self.fine.checked_sub(EARLY).unwrap_or(self.fine)).unwrap_or(Reason::Other);
        if waited < SETTLE || (reason == Reason::Other && waited < REASON_WITHIN) {
            return silent;
        }
        let gone = match (route, reason) {
            (None, _) | (_, Reason::Unplugged) => true,
            (_, Reason::Plugged | Reason::Picked) => false,
            // iOS didn't tell. Its own speaker in place of anything else is what an unplugged
            // DAC leaves.
            (Some(r), Reason::Other) => r.built_in && !self.own.built_in,
        };
        if gone {
            return Look::Gone;
        }
        self.since = None;
        self.fine = now;
        self.taken = route.map(|r| r.uid.clone());
        if released {
            return Look::Fine;
        }
        self.moved = true;
        Look::Moved
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use Reason::*;

    fn place(uid: &str) -> Place {
        Place { uid: uid.into(), built_in: uid == "Speaker" }
    }

    /// A watch looked at every 40 ms (500 with the output given back) from `t0` on.
    struct Run {
        watch: RouteWatch,
        at: Instant,
        notices: Vec<(Instant, Reason)>,
        away: bool,
        released: bool,
    }

    impl Run {
        fn on(uid: &str) -> Self {
            // (Not at the clock's own start: a look back must have somewhere to go.)
            let at = Instant::now() + Duration::from_secs(10);
            Self { watch: RouteWatch::new(place(uid), at), at, notices: Vec::new(), away: false, released: false }
        }

        fn told(&mut self, reason: Reason) {
            self.notices.push((self.at, reason));
        }

        fn look(&mut self, route: Option<&str>) -> Look {
            self.at += Duration::from_millis(if self.released { 500 } else { 40 });
            let route = route.map(place);
            self.watch.look(self.at, route.as_ref(), self.away, self.released, |since| {
                self.notices.iter().filter(|(at, _)| *at >= since).map(|(_, r)| *r).max()
            })
        }

        /// The looks at `route` for `ms`, without repeats.
        fn looks(&mut self, route: Option<&str>, ms: u64) -> Vec<Look> {
            let until = self.at + Duration::from_millis(ms);
            let mut seen = Vec::new();
            while self.at < until {
                let look = self.look(route);
                if seen.last() != Some(&look) {
                    seen.push(look);
                }
            }
            seen
        }
    }

    use Look::*;

    #[test]
    fn plugged_in_the_music_moves_there_in_silence() {
        let mut r = Run::on("Speaker");
        assert_eq!(r.looks(Some("Speaker"), 1000), [Fine]);
        r.told(Plugged);
        // Silent from the first look on, moved once, and silent until it is replaced.
        assert_eq!(r.looks(Some("dac"), 2000), [Hold, Moved, Hold]);
        // Back on the first route before that: not the old samples again.
        assert_eq!(r.looks(Some("Speaker"), 1000), [Hold]);
    }

    #[test]
    fn pulled_out_it_pauses() {
        for next in [Some("Speaker"), Some("airpods"), None] {
            let mut r = Run::on("dac");
            r.looks(Some("dac"), 200);
            r.told(Unplugged);
            // (Whatever else iOS says of the same change.)
            r.told(Other);
            r.told(Plugged);
            let looks = r.looks(next, 320);
            assert_eq!(looks, [Hold, Gone]);
        }
    }

    #[test]
    fn picked_by_hand_it_plays_on_the_speaker_too() {
        let mut r = Run::on("airpods");
        r.told(Picked);
        assert_eq!(r.looks(Some("Speaker"), 400), [Hold, Moved, Hold]);
    }

    #[test]
    fn without_a_reason_only_the_speaker_in_place_of_something_else_pauses() {
        for reason in [None, Some(Other)] {
            for (own, next, then) in [("dac", "Speaker", Gone), ("dac", "airpods", Moved), ("Speaker", "airpods", Moved)] {
                let mut r = Run::on(own);
                if let Some(reason) = reason {
                    r.told(reason);
                }
                // (Time for a reason first.)
                assert_eq!(r.looks(Some(next), 520), [Hold]);
                assert_eq!(r.look(Some(next)), then);
            }
        }
    }

    /// Picked by hand once, then the DAC again; pulled out before iOS says so: the reason of
    /// the change before isn't this one's.
    #[test]
    fn an_old_reason_counts_no_more() {
        let mut r = Run::on("dac");
        r.told(Picked);
        r.looks(Some("dac"), 1000);
        assert_eq!(r.looks(Some("Speaker"), 200), [Hold]);
        r.told(Unplugged);
        assert_eq!(r.looks(Some("Speaker"), 120), [Hold, Gone]);
    }

    /// Our own session's notices (its category, the rate) change no route.
    #[test]
    fn notices_with_the_route_as_it_was_are_nothing() {
        let mut r = Run::on("dac");
        for reason in [Other, Plugged, Other] {
            r.told(reason);
            assert_eq!(r.looks(Some("dac"), 600), [Fine]);
        }
    }

    /// A call moves the route a moment before iOS says that it is one, and gives it back.
    #[test]
    fn a_call_is_no_change_of_route() {
        let mut r = Run::on("AA:BB:CC:DD:EE:FF-tacl");
        r.told(Unplugged);
        assert_eq!(r.looks(Some("AA:BB:CC:DD:EE:FF-tsco"), 160), [Hold]);
        r.away = true;
        assert_eq!(r.looks(Some("AA:BB:CC:DD:EE:FF-tsco"), 5000), [Hold]);
        r.released = true;
        assert_eq!(r.looks(Some("Speaker"), 60_000), [Fine]);
        r.away = false;
        assert_eq!(r.looks(Some("AA:BB:CC:DD:EE:FF-tacl"), 5000), [Fine]);
        // A test keeps its output: it is heard again once the route is back.
        let mut test = Run::on("dac");
        test.away = true;
        assert_eq!(test.looks(Some("Speaker"), 1000), [Hold]);
        test.away = false;
        assert_eq!(test.looks(Some("dac"), 1000), [Fine]);
    }

    /// In a long pause what comes is no news: Play goes there. What it was paused on going is,
    /// at the second look (woken by Play, the app starts it anew before that).
    #[test]
    fn in_a_long_pause_only_an_output_that_went_is_told() {
        let mut r = Run::on("dac");
        r.released = true;
        assert_eq!(r.look(Some("dac")), Fine);
        assert_eq!(r.look(Some("Speaker")), Fine);
        assert_eq!(r.look(Some("Speaker")), Gone);

        let mut r = Run::on("Speaker");
        r.released = true;
        r.told(Plugged);
        assert_eq!(r.looks(Some("dac"), 5000), [Fine]);
        // Pulled out again: it was on the speaker, where it can still play.
        r.told(Unplugged);
        assert_eq!(r.looks(Some("Speaker"), 5000), [Fine]);
        // Back for a moment only between two looks.
        let mut r = Run::on("dac");
        r.released = true;
        assert_eq!([r.look(Some("Speaker")), r.look(Some("dac")), r.look(Some("Speaker"))], [Fine; 3]);
    }

    /// Paused a second ago, its output still held, as something is plugged in: what holds it
    /// lets go, and it waits there as in a longer pause.
    #[test]
    fn moved_and_then_given_back_it_waits() {
        let mut r = Run::on("Speaker");
        r.told(Plugged);
        assert_eq!(r.looks(Some("dac"), 400), [Hold, Moved, Hold]);
        r.released = true;
        assert_eq!(r.looks(Some("dac"), 5000), [Fine]);
        r.told(Unplugged);
        assert_eq!(r.looks(Some("other"), 1000), [Fine, Gone]);
    }

    #[test]
    fn after_a_call_music_goes_on_where_it_played() {
        let (speaker, dac, music, call) = (place("Speaker"), place("dac"), place("AA:BB:CC:DD:EE:FF-tacl"), place("AA:BB:CC:DD:EE:FF-tsco"));
        for soon in [true, false] {
            assert!(dac.goes_on_at(&dac, soon));
            assert!(!dac.goes_on_at(&speaker, soon) && !music.goes_on_at(&speaker, soon) && !dac.goes_on_at(&music, soon));
            // From the speaker to headphones put on during the call.
            assert!(speaker.goes_on_at(&music, soon) && speaker.goes_on_at(&dac, soon));
        }
        // The headphones' music profile first; the call's only when that is what stays.
        assert!(!music.goes_on_at(&call, true) && music.goes_on_at(&call, false));
        // Started during the call.
        assert!(call.goes_on_at(&music, true));
        assert!(!place("11:22:33:44:55:66-tacl").goes_on_at(&call, false));
        assert_eq!(address("USB-Audio-0"), None);
    }

    #[test]
    fn ios_reasons() {
        assert_eq!([0, 1, 2, 3, 4, 6, 7, 8].map(Reason::of), [Other, Plugged, Unplugged, Other, Picked, Other, Other, Other]);
    }
}
