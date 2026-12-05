import Foundation

/// The level meters' ballistics, as Display.svelte (and Android's LevelMeters.kt) have them:
/// instant attack, a release of 0.8 dB per 40 ms frame (about 20 dB/s), and a peak mark that
/// holds for 1.5 s, then sinks at about 10 dB/s until the level meets it. 30 segments from −60 dB.
public struct MeterBallistics: Sendable, Hashable {
    public static let floor = -60.0
    public static let segments = 30
    /// How often the meters ask for the level and step.
    public static let frame: Duration = .milliseconds(40)

    public private(set) var level = [floor, floor]
    public private(set) var hold = [floor, floor]
    private var holdAt: [Int64] = [0, 0]

    public init() {}

    /// Top edge (dB) of segment `i`.
    public static func segmentDb(_ i: Int) -> Double {
        floor + Double(i + 1) * -floor / Double(segments)
    }

    /// One frame: `peaks` (dBFS per channel, empty for silence) at `nowMs`.
    public mutating func step(_ peaks: [Double], nowMs: Int64) {
        for c in 0..<2 {
            level[c] = max(c < peaks.count ? peaks[c] : Self.floor, level[c] - 0.8, Self.floor)
            if level[c] >= hold[c] {
                hold[c] = level[c]
                holdAt[c] = nowMs
            } else if nowMs - holdAt[c] > 1500 {
                hold[c] = max(level[c], hold[c] - 0.4)
            }
        }
    }

    /// Moved on to `nowMs` with the last `peaks` heard, the release and the sinking hold
    /// scaled to the time since the last call (`step`'s rates per 40 ms), so a display can draw
    /// every one of its frames (120 a second where it has them) with the same ballistics.
    public mutating func advance(_ peaks: [Double], nowMs: Int64, elapsedMs: Double) {
        let k = max(0, min(elapsedMs, 200)) / 40
        for c in 0..<2 {
            level[c] = max(c < peaks.count ? peaks[c] : Self.floor, level[c] - 0.8 * k, Self.floor)
            if level[c] >= hold[c] {
                hold[c] = level[c]
                holdAt[c] = nowMs
            } else if nowMs - holdAt[c] > 1500 {
                hold[c] = max(level[c], hold[c] - 0.4 * k)
            }
        }
    }

    public var atRest: Bool { level.allSatisfy { $0 <= Self.floor } && hold.allSatisfy { $0 <= Self.floor } }

    /// The one segment the held peak falls in, or −1.
    public func holdSegment(_ c: Int) -> Int {
        if hold[c] <= Self.floor + 1 { return -1 }
        let seg = Int(((hold[c] - Self.floor) * Double(Self.segments) / -Self.floor).rounded(.up)) - 1
        return min(max(seg, 0), Self.segments - 1)
    }

    /// The level as whole decibels, as the figure beside the meter shows it ("−15", "−∞").
    public func figure(_ c: Int) -> String {
        level[c] <= Self.floor ? "−∞" : String(Int(level[c].rounded())).replacingOccurrences(of: "-", with: "−")
    }
}
