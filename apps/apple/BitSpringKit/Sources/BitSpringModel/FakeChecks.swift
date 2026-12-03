import Foundation

// The stand-in core's quality check, dynamics, rip check and blind test (FakeBackend's
// `quality_*`, `dynamics`, `rip_*` and `abx_*`): a verdict for every demo file chosen by its
// album (a genuine hi-res album, an upsampled one, one made from MP3, a recording that can't be
// told, 16 bits in 24, lossy and DSD files), its spectrum drawn to match; the DR and loudness
// range of whatever has been measured; a rip check per CD album (verified, one track differing,
// unknown to the database, not a whole number of frames); and a blind test with a hidden X that
// answers like the core's.

struct FakeChecks: Sendable {
    /// Reports the core would have kept from earlier checks, by path.
    var cached: [String: QualityReport] = [:]
    /// What has been measured of each track, by path, and the revision `dynamics` answers with.
    var measured: [String: Dynamics] = [:]
    var rev: Int64 = 0
    /// Earlier rip checks, by the album's first path.
    var rips: [String: RipResult] = [:]
    /// The rip check that runs: when it started, and how many tracks it reads.
    var ripStarted: ContinuousClock.Instant?
    var ripTotal = 0
    /// The blind test that runs.
    var abx: Session?
    /// Starts and stops of blind tests so far, and the number of the command being answered.
    var asked = 0
    var ticket = 0
    /// How many quality checks were asked for, and how many may finish (the `checking` scene
    /// holds the rest, so its progress stays on screen).
    var qualityCalls = 0
    var qualityLimit = Int.max
    /// The rip check can't reach the database (the `ripoffline` scene).
    var offline = false
    /// Lookups that went to the database, for tests.
    var lookups = 0

    struct Session: Sendable {
        var request: AbxRequest.Kind
        var prepared: AbxPrepared
        var total: Int
        var xIsA: Bool
        var listening: AbxWhich = .a
        var answers: [AbxTrial] = []
        var random: SeededRandom

        mutating func coin() -> Bool { random.next() & 1 == 1 }

        var result: AbxResult? {
            guard answers.count >= total else { return nil }
            let correct = answers.filter(\.right).count
            return AbxResult(correct: correct, total: total, p: abxPValue(correct: correct, total: total), trials: answers)
        }
    }

    // MARK: Verdicts

    /// What the check says of `track` (`album`: its album's title).
    static func report(_ track: LibTrack, album: String) -> QualityReport {
        let rate = track.sampleRate
        let n = track.trackNumber ?? 1
        var r = QualityReport(verdict: QualityVerdict(kind: "genuine"), sampleRate: rate, bits: track.bits, effectiveBits: track.bits == 24 ? 24 : nil, peakDb: -0.4, analysedSecs: min(track.duration, 600))
        if track.format == "DSF" {
            r = QualityReport(verdict: QualityVerdict(kind: "dsd"), sampleRate: 352_800, bits: 1, analysedSecs: r.analysedSecs)
            r.spectrum = spectrum(nyquist: 176_400, cutoff: nil, shape: .dsd, seed: UInt64(n))
            return r
        }
        if !track.lossless {
            r.verdict.kind = "lossy"
            r.bits = nil
            r.effectiveBits = nil
            r.cutoffHz = 16_000
            r.wall = true
            r.spectrum = spectrum(nyquist: Double(rate) / 2, cutoff: 16_000, shape: .wall, seed: UInt64(n))
            return r
        }
        let nyquist = Double(rate) / 2
        func set(_ kind: String, cutoff: Double?, _ shape: Shape) {
            r.verdict.kind = kind
            r.cutoffHz = cutoff
            r.wall = shape == .wall
            r.spectrum = spectrum(nyquist: nyquist, cutoff: cutoff, shape: shape, seed: UInt64(n) &* 31 &+ UInt64(rate))
        }
        switch (album, n) {
        case ("Polar Night Suite", 2):
            // A cheap resampler: no wall, the music mirrored above the old file's limit.
            set("upsampled", cutoff: 24_000, .mirror)
        case ("Polar Night Suite", _), ("Strings in Winter", 4):
            set("upsampled", cutoff: 22_050, .wall)
        case ("Late Night Sessions", 2):
            set("fromLossy", cutoff: 16_000, .wall)
            r.peakDb = -0.1
            r.clipped = 14
        case ("Late Night Sessions", _), ("Strings in Winter", 2), ("Basement Demos", 2):
            set("genuine", cutoff: 19_800, .fade)
        case ("Зимние песни", _):
            set("inconclusive", cutoff: 15_500, .fade)
        case ("Basement Demos", 1):
            set("inconclusive", cutoff: 19_500, .wall)
        case ("Basement Demos", _):
            set("inconclusive", cutoff: 19_000, .fade)
            r.analysedSecs = 2.1
        case ("Bach: Cello Suites", 3):
            set("padded", cutoff: 41_000, .fade)
            r.verdict.bits = 16
            r.effectiveBits = 16
        case ("Small Hours", 4...), ("Strings in Winter", 1), ("Bach: Cello Suites", _), ("Fjord Light", _):
            set("genuine", cutoff: min(nyquist - 2_000, 38_000 + Double(n) * 1_500), .fade)
        default:
            set("genuine", cutoff: nil, .full)
        }
        return r
    }

    enum Shape: Sendable { case full, fade, wall, mirror, dsd }

    /// A plausible average spectrum, 400 points from 0 Hz to `nyquist`: the music falling with
    /// frequency, then where it ends (`cutoff`) a wall, a gradual fade, or its mirror image; a
    /// floor of noise under it all; DSD's noise rising at the top.
    static func spectrum(nyquist: Double, cutoff: Double?, shape: Shape, seed: UInt64) -> [Double] {
        var random = SeededRandom(seed: seed &+ 99)
        func ripple() -> Double { Double(random.next() % 1000) / 1000 * 4 - 2 }
        func music(_ f: Double) -> Double { -22 - 8.5 * log2(1 + f / 220) }
        let floor = -132.0
        return (0..<400).map { i in
            let f = (Double(i) + 0.5) / 400 * nyquist
            var d = music(f)
            switch shape {
            case .full:
                break
            case .fade:
                if let c = cutoff, f > c { d -= (f - c) / 1000 * 7 }
            case .wall:
                if let c = cutoff, f > c { d = floor }
            case .mirror:
                if let c = cutoff, f > c { d = f < 2 * c ? music(2 * c - f) - 72 : floor }
            case .dsd:
                if f > 24_000 { d = max(d, -118 + (f - 24_000) / (nyquist - 24_000) * 70) }
            }
            return max(floor + ripple() * 1.5, d + ripple())
        }
    }

    /// The DR, loudness range and loudness of a track: by its genre (classical keeps its
    /// dynamics, rock is loud), a little different per track.
    static func dynamics(_ track: LibTrack) -> Dynamics {
        // (A hash of the path that is the same on every run.)
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in track.path.utf8 {
            h ^= UInt64(b)
            h = h &* 0x100_0000_01b3
        }
        var random = SeededRandom(seed: h)
        let jitter = Double(random.next() % 300) / 100 - 1.5
        let (dr, lra, lufs): (Double, Double, Double) = switch track.genre {
        case "Classical": (14, 13, -21)
        case "Jazz": (12, 9, -17)
        case "Ambient": (11, 7, -19)
        case "Rock": (6, 4, -9)
        case "Folk": (10, 8, -15)
        default: (9, 6, -13)
        }
        return Dynamics(dr: dr + jitter, lra: max(1, lra + jitter), lufs: lufs - jitter, peakDb: -0.3 - abs(jitter) / 3)
    }

    /// `dynamics`' answer over `library`: everything measured, or nothing new since `rev`.
    func dynamicsAnswer(_ rev: Int64?, library: FakeLibrary) -> DynamicsUpdate {
        let now = self.rev + 1
        if rev == now { return DynamicsUpdate(rev: now) }
        var tracks: [String: Dynamics] = [:]
        for t in library.tracks {
            if let d = measured[t.path] { tracks[t.path] = d }
        }
        var albums: [String: Dynamics] = [:]
        for a in library.albums {
            let all = a.tracks.compactMap { library.tracks.indices.contains($0) ? measured[library.tracks[$0].path] : nil }
            guard !all.isEmpty, all.count == a.tracks.count else { continue }
            let drs = all.compactMap(\.dr)
            let lras = all.compactMap(\.lra)
            albums[a.id] = Dynamics(
                dr: drs.isEmpty ? nil : (drs.reduce(0, +) / Double(drs.count)).rounded(),
                lra: lras.max().map { $0 + 1.5 },
                lufs: all.compactMap(\.lufs).max(),
                peakDb: all.compactMap(\.peakDb).max()
            )
        }
        return DynamicsUpdate(rev: now, tracks: tracks, albums: albums)
    }

    /// Measure `track` (as the quality check's pass or levelling does).
    mutating func measure(_ track: LibTrack) {
        guard measured[track.path] == nil, track.format != "DSF" else { return }
        measured[track.path] = Self.dynamics(track)
        rev += 1
    }

    // MARK: The rip check

    /// What the database says of `album` (its tracks in disc order), or that it isn't a rip.
    static func rip(album: String, tracks: [LibTrack]) -> RipResult {
        let at: Int64 = 1_764_800_000
        switch album {
        case "Late Night Sessions":
            return RipResult(kind: "checked", status: "partly", matching: 0, known: 12, tracks: tracks.indices.map { $0 != 1 }, checkedAt: at)
        case "ليالي القاهرة":
            return RipResult(kind: "checked", status: "verified", matching: 7, known: 9, offset: 6, checkedAt: at)
        case "Basement Demos":
            return RipResult(kind: "unfit", why: "frames")
        default:
            return RipResult(kind: "checked", status: "unknown", known: 0, checkedAt: at)
        }
    }

    /// The blind test as the core prepares it: the same file with the equalizer (B brought to
    /// A's loudness, both turned down a little so B doesn't clip), the long filter against the
    /// standard one (both down for the overshoot), or two editions (B a CD rip lined up and
    /// resampled to A's rate).
    static func prepare(_ kind: AbxRequest.Kind, seconds: Double, rate: Int) -> AbxPrepared {
        switch kind {
        case .processing:
            return AbxPrepared(rate: rate, a: AbxSide(rate: rate, bits: 24, gainDb: -1.4), b: AbxSide(rate: rate, bits: 24, gainDb: -1.4), likeness: 0.97, seconds: seconds)
        case .filters:
            let f = AbxFilter(kind: "linear", taps: 1_048_576)
            return AbxPrepared(rate: 352_800, a: AbxSide(rate: 44_100, bits: 16, resampled: true, gainDb: -0.3), b: AbxSide(rate: 44_100, bits: 16, resampled: true, gainDb: -0.3, filter: f), likeness: 0.9999, seconds: min(seconds, 180), shortened: seconds > 180)
        case .files:
            // (The hi-res edition against its CD: both at the hi-res file's rate.)
            return AbxPrepared(rate: 96000, a: AbxSide(rate: 96000, bits: 24, gainDb: -0.8), b: AbxSide(rate: 44_100, bits: 16, resampled: true), offsetMs: 212, likeness: 0.92, seconds: seconds)
        }
    }
}
