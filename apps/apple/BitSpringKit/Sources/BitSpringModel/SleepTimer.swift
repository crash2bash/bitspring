import Foundation

/// The sleep timer the core has set (``Status/sleep``; nil there: none), as Android's
/// SleepTimer.kt. It runs in the core, with the queue: the music pauses with the screen off and
/// the app out of sight too, and the core then takes the timer off by itself.
public struct SleepTimer: Codable, Sendable, Hashable {
    /// When the music pauses, in milliseconds on the core's clock (``clock()``); nil: when the
    /// track that plays ends. (The core's `leftMs`, new in every answer, is for the apps that
    /// can't read that clock.)
    public var endsAt: Int64?

    public init(endsAt: Int64? = nil) {
        self.endsAt = endsAt
    }

    /// The times offered, in minutes.
    public static let minutes = [10, 15, 20, 30, 45, 60, 90, 120]

    /// Now, on the clock the core counts on (`hifi_engine::boot_clock`): it goes on while the
    /// device sleeps, and the time of day being set doesn't move it.
    public static func clock() -> Int64 {
        Int64(clock_gettime_nsec_np(CLOCK_MONOTONIC) / 1_000_000)
    }

    /// Seconds left at `now` (on that clock), whole ones, rounded up: 0 only once it is over.
    /// Nil for the end of the track.
    public func secondsLeft(at now: Int64 = SleepTimer.clock()) -> Int? {
        endsAt.map { Int((max(0, $0 - now) + 999) / 1000) }
    }

    /// How long after `now` (milliseconds) the seconds left change, each time until it is over:
    /// a twentieth of a second into each new one, so that a look a frame early still finds it.
    /// Never for the end of the track.
    public func changes(from now: Int64) -> StrideThrough<Int64> {
        let left = endsAt.map { max(0, $0 - now) } ?? 0
        return stride(from: left % 1000 + 50, through: left > 0 ? left + 50 : 0, by: 1000)
    }
}

/// Whether the timer `was` ended the music since: one by the clock that is there no more, or whose
/// time is up at `now`. (One set anew meanwhile is another.)
public func ranOut(_ was: SleepTimer?, now timer: SleepTimer?, at now: Int64 = SleepTimer.clock()) -> Bool {
    guard was?.endsAt != nil else { return false }
    guard let timer else { return true }
    return timer.endsAt.map { $0 <= now } ?? false
}

extension Strings {
    /// What the timer will do, with `left` seconds to go: "The music pauses in 24:10", or when
    /// the track ends. Nil: none is set.
    public func sleepState(_ timer: SleepTimer?, left: Int?) -> String? {
        guard timer != nil else { return nil }
        guard let left else { return t("sleep.leftTrack") }
        return t("sleep.left", ["time": Format.clock(Double(left))])
    }
}

extension PlayerApi {
    private struct SetSleepTimer: Encodable {
        let minutes: Int?
        let endOfTrack: Bool
    }

    /// The sleep timer: the music pauses `minutes` from now, or when the track that plays ends
    /// (`endOfTrack`); neither takes it off. Set again, it starts over.
    public func setSleepTimer(minutes: Int? = nil, endOfTrack: Bool = false) async throws {
        try await backend.call("set_sleep_timer", SetSleepTimer(minutes: minutes, endOfTrack: endOfTrack))
    }
}
