import BitSpringCore
import CoreGraphics
import Foundation
import ImageIO
import os

/// A scene the stand-in core starts in: what the screens look like in each state, for
/// screenshots, previews and checks without the engine (`-demo <scene>`).
public enum DemoScene: String, CaseIterable, Sendable {
    /// A 192 kHz / 24-bit FLAC to a USB DAC, untouched.
    case bitPerfect = "bitperfect"
    /// A 44.1 kHz / 16-bit FLAC upsampled to 192 kHz with an equalizer on.
    case processed
    /// A DSD128 file to the DAC as DoP, bit for bit.
    case dsd
    /// An MP3, decoded and otherwise untouched.
    case lossy
    /// Nothing playing, an empty queue.
    case none
    /// The output failed: the DAC was unplugged while a track played.
    case error
    /// The queue couldn't go on to the next track: the DAC refused its format.
    case advance
}

/// A stand-in for the Rust core: one album on a FiiO Q7, with a clock that runs and meters that
/// move, in one of the ``DemoScene``s. It answers the commands the player screens use, as the
/// core does (api.ts's shapes), and plays nothing. Android's FakeBackend.kt is its twin.
public final class FakeBackend: Backend {
    private struct Track {
        let path: String
        let title: String
        let duration: Double
        let signal: Signal
    }

    private struct State {
        var queue: [String]
        var index: Int?
        var now: NowPlaying?
        var rev: Int64 = 1
        var paused = false
        var shuffle = false
        var `repeat` = "off"
        /// The position at `since` while playing; the position itself while paused.
        var position: Double = 0
        var since = ContinuousClock.now
        var marks = Marks()
        var error: EngineError?
        var advanceError: AdvanceError?
        var random = SeededRandom(seed: 7)
        var filterStep: FilterStep?
        var dsdStep: DsdStep?
        /// What the screens asked for, for tests: `play_file` calls, `set_dsp` calls in order.
        var playFiles = 0
        var dspSent: [(uid: String, settings: DspSettings)] = []
    }

    private let state: OSAllocatedUnfairLock<State>
    private let devices: [Device]
    private let tracks: [Track]

    /// The queue the demo starts with: the whole album.
    public let sampleQueue: [String]
    /// Where the queue starts (the scene's track).
    public let startIndex: Int
    public let scene: DemoScene

    public init(scene: DemoScene = .bitPerfect, platform: Platform = .current) {
        self.scene = scene
        let q7 = Device(
            uid: "usb:fiio-q7", key: "usb:fiio-q7", name: "FiiO Q7", transport: "Usb", channels: 2,
            rates: [44100, 48000, 88200, 96000, 176400, 192000, 352800, 384000, 705600, 768000],
            nominalRate: 192000, isDefault: true, bitPerfectCapable: true, maxDop: 256
        )
        let builtIn = platform == .mac
            ? Device(uid: "builtin:speakers", key: "builtin:speakers", name: "MacBook Pro Speakers", transport: "BuiltIn", channels: 2, rates: [44100, 48000, 88200, 96000], nominalRate: 48000, isDefault: false, bitPerfectCapable: true)
            : Device(uid: "builtin:speaker", key: "builtin:speaker", name: "Speaker", transport: "BuiltIn", channels: 2, rates: [48000], nominalRate: 48000, isDefault: false, bitPerfectCapable: false)
        devices = [q7, builtIn]

        var direct = Signal(sourceRate: 192000, sourceBits: 24, deviceRate: 192000, dacBits: 32, transport: "Usb", bitPerfect: true)
        direct.integerMode = true
        direct.exclusive = true
        var processed = direct
        processed.sourceRate = 44100
        processed.sourceBits = 16
        processed.resampled = true
        processed.upsampleFilter = "minimum"
        processed.upsampleTaps = 65536
        processed.eq = "HD 650"
        processed.bitPerfect = false
        var lossy = direct
        lossy.sourceRate = 44100
        lossy.sourceBits = nil
        lossy.deviceRate = 44100
        lossy.sourceLossy = true
        lossy.bitPerfect = false
        var finale = direct
        finale.sourceRate = 96000
        finale.deviceRate = 96000
        var dsd = direct
        dsd.sourceRate = 5_644_800
        dsd.sourceBits = 1
        dsd.deviceRate = 352_800
        dsd.dacBits = 24
        dsd.dsdRate = 5_644_800
        dsd.dop = true

        let folder = platform == .mac ? "/Users/listener/Music/Halvorsen Quartet/Strings in Winter" : "/var/mobile/Documents/Halvorsen Quartet/Strings in Winter"
        tracks = [
            Track(path: "\(folder)/01 I. Allegro.flac", title: "I. Allegro", duration: 251, signal: direct),
            Track(path: "\(folder)/02 II. Adagio.flac", title: "II. Adagio", duration: 438, signal: processed),
            Track(path: "\(folder)/03 III. Scherzo.mp3", title: "III. Scherzo", duration: 296, signal: lossy),
            Track(path: "\(folder)/04 IV. Finale.flac", title: "IV. Finale", duration: 342, signal: finale),
            Track(path: "\(folder)/05 V. Coda.dsf", title: "V. Coda", duration: 205, signal: dsd),
        ]
        let paths = tracks.map(\.path)

        var s = State(queue: paths)
        let start: Int
        switch scene {
        case .bitPerfect, .error: start = 0
        case .processed: start = 1
        case .lossy, .advance: start = 2
        case .dsd: start = 4
        case .none: start = 0
        }
        if scene != .none {
            s.index = start
            s.position = [0: 74.0, 1: 95.0, 2: 40.0, 4: 31.0][start] ?? 0
        }
        if scene == .error {
            s.paused = true
            s.error = EngineError(code: "deviceUnplugged")
        }
        if scene == .advance {
            // The core stopped at the track it couldn't open: nothing loaded, the queue on it.
            s.index = 2
            s.rev = 2
            s.advanceError = AdvanceError(name: "III. Scherzo", error: EngineError(code: "formatRefused"))
        }
        sampleQueue = scene == .none ? [] : paths
        startIndex = scene == .none ? -1 : start
        if scene == .none { s.queue = [] }
        if scene != .none && scene != .advance {
            s.now = Self.nowPlaying(tracks[start], device: q7, rev: s.rev)
        }
        state = OSAllocatedUnfairLock(initialState: s)
    }

    /// How many tracks the screens started themselves (`play_file`), for tests.
    public var playFileCalls: Int { state.withLock { $0.playFiles } }

    /// Every `set_dsp` so far, in order: the output's uid and the settings, for tests.
    public var dspSent: [(uid: String, settings: DspSettings)] { state.withLock { $0.dspSent } }

    /// The core stepping down by itself (the processor couldn't keep up), for tests.
    public func stepDown(filter: FilterStep? = nil, dsd: DsdStep? = nil) {
        state.withLock {
            if let filter { $0.filterStep = filter }
            if let dsd { $0.dsdStep = dsd }
        }
    }

    public var events: AsyncStream<CoreEvent> {
        // The stand-in announces nothing by itself: the screens poll it.
        AsyncStream { _ in }
    }

    public func invoke(_ command: String, argsJSON: String) async throws -> Data {
        let args = (try? JSONDecoder().decode([String: JSONValue].self, from: Data(argsJSON.utf8))) ?? [:]
        return try state.withLock { try answer(command, args, &$0) }
    }

    private static func nowPlaying(_ t: Track, device: Device, rev: Int64) -> NowPlaying {
        NowPlaying(
            path: t.path, title: t.title, artist: "Halvorsen Quartet", album: "Strings in Winter", year: "2019",
            cover: coverDataURL, channels: 2, duration: t.duration, deviceName: device.name, signal: t.signal, rev: rev
        )
    }

    private func position(_ s: State) -> Double {
        guard !s.paused, s.now != nil else { return s.position }
        let d = s.since.duration(to: .now)
        return s.position + Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
    }

    private func setPosition(_ p: Double, _ s: inout State) {
        s.position = p
        s.since = .now
    }

    /// The track at `path`: one of the album's, else a file of 4 seconds (a file opened in a
    /// test), named after itself.
    private func track(_ path: String) -> Track {
        if let t = tracks.first(where: { $0.path == path }) { return t }
        let name = URL(filePath: path).deletingPathExtension().lastPathComponent
        return Track(path: path, title: name, duration: 4, signal: tracks[0].signal)
    }

    private func start(_ i: Int, at: Double, paused: Bool, _ s: inout State) {
        let t = track(s.queue[i])
        s.rev += 1
        s.index = i
        s.now = Self.nowPlaying(t, device: devices[0], rev: s.rev)
        s.paused = paused
        s.error = nil
        s.advanceError = nil
        setPosition(at, &s)
    }

    /// At the end of a track the queue moves on, as the core does.
    private func advanceIfDone(_ s: inout State) {
        guard let now = s.now, position(s) >= now.duration, let i = s.index else { return }
        let next: Int? = if s.repeat == "one" { i } else if i + 1 < s.queue.count { i + 1 } else if s.repeat == "all" { 0 } else { nil }
        guard let next else {
            setPosition(now.duration, &s)
            s.paused = true
            return
        }
        start(next, at: 0, paused: false, &s)
    }

    private func status(_ s: inout State) -> Status {
        advanceIfDone(&s)
        var st = Status()
        st.active = s.now != nil
        st.position = min(position(s), s.now?.duration ?? 0)
        st.duration = s.now?.duration ?? 0
        st.paused = s.paused
        st.finished = s.now != nil && s.paused && position(s) >= (s.now?.duration ?? 0)
        st.peakDb = s.now != nil && !s.paused ? -6 : nil
        st.queueIndex = s.index
        st.nowRev = s.rev
        st.error = s.error
        st.advanceError = s.advanceError
        st.filterStep = s.filterStep
        st.dsdStep = s.dsdStep
        return st
    }

    /// Something like a string quartet: a slow swell with quicker bow strokes on top.
    private func meter(_ s: inout State) -> [Double] {
        guard s.now != nil, !s.paused else { return [-200, -200] }
        let t = position(s)
        let swell = -17 + 6 * sin(t * 2 * .pi / 9)
        return (0..<2).map { c in
            let strokes = 3.5 * sin(t * 2 * .pi * (0.9 + Double(c) * 0.13)) + Double.random(in: -4...2.5, using: &s.random)
            return min(-0.5, swell + strokes - Double(c) * 0.8)
        }
    }

    private func answer(_ command: String, _ args: [String: JSONValue], _ s: inout State) throws -> Data {
        let json = JSONEncoder()
        switch command {
        case "status":
            return try json.encode(status(&s))
        case "now_playing":
            return try json.encode(s.now)
        case "list_devices":
            return try json.encode(devices)
        case "system_locales":
            return Data("[]".utf8)
        case "meter":
            return try json.encode(meter(&s))
        case "set_queue":
            if case .array(let paths) = args["paths"] {
                s.queue = paths.compactMap { if case .string(let p) = $0 { p } else { nil } }
            }
            if case .number(let i) = args["index"] { s.index = Int(i) } else { s.index = nil }
            return Data("null".utf8)
        case "play_file":
            guard case .string(let path) = args["path"] else { throw CoreError.other("play_file: no path") }
            let i: Int
            if case .number(let n) = args["index"] {
                i = Int(n)
            } else if let found = s.queue.firstIndex(of: path) {
                i = found
            } else {
                throw CoreError.other("not in the queue: \(path)")
            }
            guard s.queue.indices.contains(i) else { throw CoreError.other("not in the queue: \(path)") }
            s.playFiles += 1
            // A file that isn't audio: the decoder's refusal.
            if path.lowercased().contains("broken") { throw CoreError.other("unsupported feature: core (probe): no suitable format reader found") }
            var at = 0.0
            if case .number(let n) = args["startAt"] { at = n }
            var paused = false
            if case .bool(let b) = args["paused"] { paused = b }
            start(i, at: at, paused: paused, &s)
            return try json.encode(s.now)
        case "set_paused":
            if case .bool(let p) = args["paused"], p != s.paused {
                setPosition(position(s), &s)
                s.paused = p
            }
            return Data("null".utf8)
        case "seek":
            if case .number(let secs) = args["seconds"] {
                setPosition(max(0, min(s.now?.duration ?? 0, secs)), &s)
            }
            return Data("null".utf8)
        case "stop":
            s.now = nil
            s.index = nil
            s.rev += 1
            s.error = nil
            setPosition(0, &s)
            return Data("null".utf8)
        case "set_play_modes":
            if case .bool(let on) = args["shuffle"] { s.shuffle = on }
            if case .string(let mode) = args["repeat"] { s.repeat = mode }
            return Data("null".utf8)
        case "marks":
            return try json.encode(s.marks)
        case "mark_favorite":
            guard case .string(let path) = args["path"], case .bool(let on) = args["on"] else {
                throw CoreError.other("mark_favorite: arguments")
            }
            if on {
                s.marks.tracks[path] = Mark(fav: true, at: Int64(Date().timeIntervalSince1970))
            } else {
                s.marks.tracks[path] = nil
            }
            s.marks.rev += 1
            return try json.encode(s.marks.rev)
        case "set_dsp":
            let json = try JSONEncoder().encode(args)
            let settings = try JSONDecoder().decode(DspSettings.self, from: json)
            if case .string(let uid) = args["deviceUid"] { s.dspSent.append((uid, settings)) }
            return Data(#"{"signal":null,"convolution":null}"#.utf8)
        case "expand_paths":
            guard case .array(let items) = args["paths"] else { throw CoreError.other("expand_paths: arguments") }
            let paths = items.compactMap { if case .string(let p) = $0 { p } else { nil } }
            return try json.encode(Self.expand(paths))
        case "import_files":
            // (Kept where they are: the stand-in has no music folder.)
            return try json.encode(args["paths"] ?? .array([]))
        // Taken and forgotten: the stand-in has no library and no output volume.
        case "set_fades", "set_crossfade", "output_volume", "set_output_volume", "cover_path":
            return Data("null".utf8)
        case "library_status":
            return Data(#"{"folders":[],"skipped":[],"fixed":[],"scanning":null,"albums":0,"tracks":0,"failed":0,"revision":0}"#.utf8)
        case "library_albums", "library_tracks":
            return Data("[]".utf8)
        default:
            throw CoreError.other("\(command): not in the stand-in backend")
        }
    }

    /// `expand_paths` as the core does it: folders walked in path order (hidden ones left out),
    /// audio files kept by their extension.
    static func expand(_ paths: [String]) -> [ExpandedFile] {
        let fm = FileManager.default
        func isAudio(_ p: String) -> Bool { audioExtensions.contains(URL(filePath: p).pathExtension.lowercased()) }
        func walk(_ dir: String, _ out: inout [String]) {
            guard let names = try? fm.contentsOfDirectory(atPath: dir) else { return }
            for name in names.sorted() where !name.hasPrefix(".") {
                let p = (dir as NSString).appendingPathComponent(name)
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: p, isDirectory: &isDir), isDir.boolValue {
                    walk(p, &out)
                } else if isAudio(p) {
                    out.append(p)
                }
            }
        }
        var out: [String] = []
        for p in paths {
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: p, isDirectory: &isDir), isDir.boolValue {
                walk(p, &out)
            } else if isAudio(p) {
                out.append(p)
            }
        }
        return out.map { ExpandedFile(path: $0) }
    }

    /// The album's artwork: a pale light low in a deep blue square (player-looks.html's
    /// radial-gradient), as a `data:` URL, the way the core hands a track's own artwork over.
    static let coverDataURL: String? = {
        let side = 480
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        func rgb(_ hex: UInt32) -> CGColor {
            CGColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        }
        let colors = [rgb(0xE6EEFF), rgb(0x8AA6DC), rgb(0x2F4D90), rgb(0x172850)] as CFArray
        let locations: [CGFloat] = [0, 0.16, 0.52, 1]
        guard let gradient = CGGradient(colorsSpace: space, colors: colors, locations: locations) else { return nil }
        let s = CGFloat(side)
        // (CoreGraphics counts y from the bottom: 62 % down is 38 % up.)
        let center = CGPoint(x: s * 0.5, y: s * 0.38)
        context.drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center, endRadius: s * 0.62 * 1.18, options: [.drawsAfterEndLocation])
        guard let image = context.makeImage() else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return "data:image/png;base64," + (data as Data).base64EncodedString()
    }()
}

/// A small random number generator with a seed (SplitMix64): the stand-in's meters move the
/// same way on every run, so screenshots compare.
struct SeededRandom: RandomNumberGenerator, Sendable {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
