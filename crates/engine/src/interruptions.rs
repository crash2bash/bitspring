//! A call or another app takes the audio on an iPhone, and gives it back: what becomes of the
//! music. iOS has stopped the output by the time it says so, but the player doesn't know. After
//! a call, or anything else that only borrows the audio, the music goes on by itself; another
//! player keeps it.
//!
//! Only the rules, tested everywhere, as Android's `AudioFocusRules.kt` has them for its audio
//! focus: each call answers what to do next. `ios_out` hears of it from iOS, the app's
//! `ios_session.rs` takes turns on this.

/// Why the audio was taken, from AVAudioSessionInterruptionReason.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Why {
    /// A call, Siri, an alarm, another player.
    Taken,
    /// The headphones or the DAC went (iOS 17 on, beside the change of route): nobody else plays,
    /// and there is no end to wait for.
    Unplugged,
    /// Told late: the app itself had been put to sleep. Or the microphone was covered, which is
    /// nothing to a player.
    Nothing,
}

impl Why {
    /// `reason`: iOS's own number, where it gives one. `suspended`: the older key for the same.
    pub fn of(reason: Option<usize>, suspended: bool) -> Self {
        match reason {
            _ if suspended => Self::Nothing,
            Some(1 | 2) => Self::Nothing,
            Some(4) => Self::Unplugged,
            _ => Self::Taken,
        }
    }
}

#[derive(Debug, Default)]
pub struct Interruptions {
    /// Someone else has the audio, as far as we know: another player may never say it is done.
    away: bool,
    /// The music goes on when it is over: we paused it, not the listener, or it was started
    /// meanwhile and couldn't.
    resume: bool,
    /// It is over and the music about to go on, but isn't heard yet (its headphones are on their
    /// way back, its file is being opened).
    starting: bool,
}

impl Interruptions {
    pub const fn new() -> Self {
        Self { away: false, resume: false, starting: false }
    }

    /// Someone takes the audio. `playing`: a track was playing (or would be, by now).
    pub fn began(&mut self, playing: bool) {
        // (The next call before the music was back: it goes on after that one.)
        self.resume = playing || self.starting || (self.away && self.resume);
        self.away = true;
        self.starting = false;
    }

    /// It is over. `may_resume`: iOS's word that music may go on. True: play on, and say
    /// [`Self::settled`] once that is done, or can't be.
    pub fn ended(&mut self, may_resume: bool) -> bool {
        self.starting = self.away && self.resume && may_resume;
        self.away = false;
        self.resume = false;
        self.starting
    }

    /// Whether the music is still to go on by itself, since [`Self::ended`] said so.
    pub fn starting(&self) -> bool {
        self.starting
    }

    /// The music went on, or couldn't: some later call doesn't start it.
    pub fn settled(&mut self) {
        self.starting = false;
    }

    /// Music was to start, and iOS keeps the audio for someone: it waits for the end.
    pub fn waits(&mut self) {
        self.away = true;
        self.resume = true;
        self.starting = false;
    }

    /// Music starts, and the audio is ours: there is no end to wait for any more.
    pub fn ours(&mut self) {
        *self = Self::new();
    }

    /// The listener paused or stopped it, loaded another track to stay paused, the sleep timer
    /// ended the music, or its output went: no going on by itself.
    pub fn stays_paused(&mut self) {
        self.resume = false;
        self.starting = false;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Interrupted while music plays.
    fn interrupted() -> Interruptions {
        let mut i = Interruptions::new();
        i.began(true);
        i
    }

    #[test]
    fn a_call_pauses_and_the_music_goes_on_after_it() {
        let mut i = interrupted();
        assert!(i.ended(true) && i.starting());
        i.ours();
        assert!(!i.starting());
        // And the next one.
        i.began(true);
        assert!(i.ended(true));
    }

    #[test]
    fn music_paused_before_the_call_stays_paused() {
        let mut i = Interruptions::new();
        i.began(false);
        assert!(!i.ended(true) && !i.starting());
    }

    #[test]
    fn paused_during_the_call_it_stays_paused() {
        let mut i = interrupted();
        i.stays_paused();
        assert!(!i.ended(true));
        // Or as the music was about to go on.
        let mut i = interrupted();
        assert!(i.ended(true));
        i.stays_paused();
        assert!(!i.starting());
    }

    /// The sleep timer ended the music before the call, or during it.
    #[test]
    fn a_call_after_the_sleep_timer_starts_nothing() {
        let mut i = Interruptions::new();
        i.stays_paused();
        i.began(false);
        assert!(!i.ended(true));
        let mut i = interrupted();
        i.stays_paused();
        assert!(!i.ended(true));
    }

    #[test]
    fn another_player_pauses_for_good() {
        let mut i = interrupted();
        assert!(!i.ended(false));
        assert!(!i.ended(true));
        // Or never says that it is done; Play takes the audio back.
        let mut i = interrupted();
        i.ours();
        assert!(!i.ended(true));
        i.began(true);
        assert!(i.ended(true));
    }

    #[test]
    fn another_player_started_during_the_call() {
        let mut i = interrupted();
        i.began(false);
        assert!(!i.ended(false));
        assert!(!i.ended(true));
    }

    #[test]
    fn started_during_a_call_it_waits_for_its_end() {
        let mut i = Interruptions::new();
        i.began(false);
        i.waits();
        assert!(i.ended(true));
        // Refused before we were told of the call.
        let mut i = Interruptions::new();
        i.waits();
        i.began(false);
        assert!(i.ended(true));
        // Paused again before the end.
        let mut i = Interruptions::new();
        i.began(false);
        i.waits();
        i.stays_paused();
        assert!(!i.ended(true));
    }

    #[test]
    fn a_second_call_before_the_music_is_back() {
        let mut i = interrupted();
        assert!(i.ended(true));
        i.began(false);
        assert!(!i.starting());
        assert!(i.ended(true));
        // Two at once, one end.
        i.settled();
        i.began(true);
        i.began(false);
        assert!(i.ended(true));
    }

    #[test]
    fn music_that_could_not_go_on_is_not_started_by_a_later_call() {
        let mut i = interrupted();
        assert!(i.ended(true));
        i.settled();
        i.began(false);
        assert!(!i.ended(true));
    }

    #[test]
    fn an_end_with_no_beginning_starts_nothing() {
        assert!(!Interruptions::new().ended(true));
    }

    #[test]
    fn only_someone_else_taking_the_audio_is_an_interruption() {
        assert_eq!(Why::of(None, false), Why::Taken);
        assert_eq!(Why::of(Some(0), false), Why::Taken);
        // (One added by a later iOS.)
        assert_eq!(Why::of(Some(99), false), Why::Taken);
        for asleep in [(Some(1), false), (Some(0), true), (None, true)] {
            assert_eq!(Why::of(asleep.0, asleep.1), Why::Nothing);
        }
        assert_eq!(Why::of(Some(2), false), Why::Nothing);
        assert_eq!(Why::of(Some(4), false), Why::Unplugged);
    }
}
