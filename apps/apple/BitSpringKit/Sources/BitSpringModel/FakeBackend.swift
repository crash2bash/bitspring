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
    /// Nothing playing and nothing in the library: what the Library says to do first.
    case libraryEmpty = "empty"
    /// The library mid-scan: half of its albums found so far, the scan's progress showing.
    case scanning
}

/// A stand-in for the Rust core: one album on a FiiO Q7, with a clock that runs and meters that
/// move, and a library of a dozen albums around it, in one of the ``DemoScene``s. It answers the
/// commands the player and library screens use, as the core does (api.ts's shapes), and plays
/// nothing. Android's FakeBackend.kt is its twin.
public final class FakeBackend: Backend {
    private struct Track {
        let path: String
        let title: String
        let duration: Double
        let signal: Signal
        var artist = "Halvorsen Quartet"
        var album = "Strings in Winter"
        var year: String? = "2019"
    }

    /// The library's folders and files as the stand-in keeps them: every file it knows
    /// (`all`), and what the folders and skipped folders leave of them.
    private struct Shelf {
        var all: FakeLibrary
        var status: LibraryStatus
        var library = FakeLibrary.empty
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
        var shelf: Shelf
        /// Library commands answered, for tests (`library_albums` fetches).
        var albumFetches = 0
    }

    private let state: OSAllocatedUnfairLock<State>
    private let hub = EventHub()
    /// Where the demo library's files are.
    public let libraryRoot: String
    private let devices: [Device]
    private let tracks: [Track]

    /// The queue the demo starts with: the whole album.
    public let sampleQueue: [String]
    /// Where the queue starts (the scene's track).
    public let startIndex: Int
    public let scene: DemoScene

    /// `library`: the library to stand in with (a big one for timing); the demo's dozen albums
    /// when left out.
    public init(scene: DemoScene = .bitPerfect, platform: Platform = .current, library: FakeLibrary? = nil) {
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

        let root = platform == .mac ? "/Users/listener/Music" : "/var/mobile/Documents"
        libraryRoot = root
        let folder = "\(root)/Halvorsen Quartet/Strings in Winter"
        tracks = [
            Track(path: "\(folder)/01 I. Allegro.flac", title: "I. Allegro", duration: 251, signal: direct),
            Track(path: "\(folder)/02 II. Adagio.flac", title: "II. Adagio", duration: 438, signal: processed),
            Track(path: "\(folder)/03 III. Scherzo.mp3", title: "III. Scherzo", duration: 296, signal: lossy),
            Track(path: "\(folder)/04 IV. Finale.flac", title: "IV. Finale", duration: 342, signal: finale),
            Track(path: "\(folder)/05 V. Coda.dsf", title: "V. Coda", duration: 205, signal: dsd),
        ]
        let paths = tracks.map(\.path)

        // The library: the player's album among a dozen; none at all in the empty scene; half of
        // it found so far mid-scan. A phone's library is its app folder, always there; a Mac's
        // starts with none chosen.
        let all = library ?? FakeLibrary.demo(root: root, playerPaths: paths)
        var status = LibraryStatus(folders: [all.root], fixed: platform == .iPhone ? [all.root] : [], revision: 1)
        if scene == .libraryEmpty && platform == .mac { status.folders = [] }
        if scene == .scanning { status.scanning = [57, 140] }
        var shelf = Shelf(all: scene == .libraryEmpty ? .empty : all, status: status)
        if scene == .scanning {
            shelf.all = FakeLibrary(albums: Array(all.albums.prefix(7)), tracks: all.tracks, covers: all.covers, root: all.root)
        }
        Self.reshelve(&shelf)

        var s = State(queue: paths, shelf: shelf)
        let start: Int
        switch scene {
        case .bitPerfect, .error, .scanning: start = 0
        case .processed: start = 1
        case .lossy, .advance: start = 2
        case .dsd: start = 4
        case .none, .libraryEmpty: start = 0
        }
        let idle = scene == .none || scene == .libraryEmpty
        if !idle {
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
        sampleQueue = idle ? [] : paths
        startIndex = idle ? -1 : start
        if idle { s.queue = [] }
        if !idle && scene != .advance {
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

    /// Every file the stand-in's library knows (whatever its folders leave of them), for tests.
    public var library: FakeLibrary { state.withLock { $0.shelf.all } }

    /// How many times the screens fetched the library's albums, for tests.
    public var albumFetches: Int { state.withLock { $0.albumFetches } }

    /// What the core announces: here only what a test or the stand-in itself says (`library`
    /// after a change of its folders); the player screens poll it.
    public var events: AsyncStream<CoreEvent> { hub.subscribe() }

    /// Announce `name` to every subscriber, as the core does (`library`, `marks`).
    public func announce(_ name: String) {
        hub.send(CoreEvent(name: name, payloadJSON: "null"))
    }

    /// The library from now on (a scan found new files, or lost some), its revision moved;
    /// `scanning`: a scan's progress, or none. Announced as the core does.
    public func setLibrary(_ library: FakeLibrary, scanning: [Int]? = nil) {
        state.withLock {
            $0.shelf.all = library
            $0.shelf.status.scanning = scanning
            $0.shelf.status.revision += 1
            Self.reshelve(&$0.shelf)
        }
        announce("library")
    }

    /// What the folders and skipped folders leave of every file the stand-in knows, as albums
    /// grouped anew; the counts of the status follow.
    private static func reshelve(_ shelf: inout Shelf) {
        let status = shelf.status
        let kept = shelf.all.tracks.indices.filter { i in
            let p = shelf.all.tracks[i].path
            return status.folders.contains { FolderPlace.isInside(p, $0) } && !status.skipped.contains { FolderPlace.isInside(p, $0) }
        }
        var newIndex: [Int: Int] = [:]
        for (n, i) in kept.enumerated() { newIndex[i] = n }
        let albums = shelf.all.albums.compactMap { a -> Album? in
            let tracks = a.tracks.compactMap { newIndex[$0] }
            guard !tracks.isEmpty else { return nil }
            var b = a
            b.tracks = tracks
            b.trackCount = tracks.count
            return b
        }
        shelf.library = FakeLibrary(albums: albums, tracks: kept.map { shelf.all.tracks[$0] }, covers: shelf.all.covers, root: shelf.all.root)
        shelf.status.albums = albums.count
        shelf.status.tracks = kept.count
    }

    public func invoke(_ command: String, argsJSON: String) async throws -> Data {
        let args = (try? JSONDecoder().decode([String: JSONValue].self, from: Data(argsJSON.utf8))) ?? [:]
        return try state.withLock { try answer(command, args, &$0) }
    }

    private static func nowPlaying(_ t: Track, device: Device, rev: Int64, cover: String? = coverDataURL) -> NowPlaying {
        NowPlaying(
            path: t.path, title: t.title, artist: t.artist, album: t.album, year: t.year,
            cover: cover, channels: 2, duration: t.duration, deviceName: device.name, signal: t.signal, rev: rev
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

    /// The track at `path`: one of the album's, else one of the library's (its own format,
    /// untouched), else a file of 4 seconds (a file opened in a test), named after itself.
    private func track(_ path: String, _ s: State) -> Track {
        if let t = tracks.first(where: { $0.path == path }) { return t }
        if let l = s.shelf.all.tracks.first(where: { $0.path == path }) {
            var signal = tracks[0].signal
            signal.sourceRate = l.sampleRate
            signal.sourceBits = l.bits
            signal.deviceRate = Double(l.bits == 1 ? 352_800 : l.sampleRate)
            signal.sourceLossy = !l.lossless
            signal.bitPerfect = l.lossless
            if l.bits == 1 {
                signal.dsdRate = l.sampleRate
                signal.dop = true
                signal.dacBits = 24
            }
            return Track(path: path, title: l.title, duration: l.duration, signal: signal, artist: l.artist ?? unknownArtist, album: l.album ?? "", year: l.year)
        }
        let name = URL(filePath: path).deletingPathExtension().lastPathComponent
        return Track(path: path, title: name, duration: 4, signal: tracks[0].signal)
    }

    private func start(_ i: Int, at: Double, paused: Bool, _ s: inout State) {
        let t = track(s.queue[i], s)
        s.rev += 1
        s.index = i
        // A library album's own artwork, else the demo album's.
        let id = s.shelf.all.tracks.first { $0.path == t.path }?.albumId
        let cover = id.map { s.shelf.all.coverFile($0).map { URL(filePath: $0).absoluteString } } ?? Self.coverDataURL
        s.now = Self.nowPlaying(t, device: devices[0], rev: s.rev, cover: tracks.contains { $0.path == t.path } ? Self.coverDataURL : cover)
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
            var mark = s.marks.tracks[path] ?? Mark()
            mark.fav = on
            mark.at = on ? Int64(Date().timeIntervalSince1970) : 0
            s.marks.tracks[path] = mark.fav || mark.rating != 0 ? mark : nil
            s.marks.rev += 1
            return try json.encode(s.marks.rev)
        case "mark_rating":
            guard case .string(let path) = args["path"], case .number(let n) = args["rating"] else {
                throw CoreError.other("mark_rating: arguments")
            }
            var mark = s.marks.tracks[path] ?? Mark()
            mark.rating = Int(n)
            s.marks.tracks[path] = mark.fav || mark.rating != 0 ? mark : nil
            s.marks.rev += 1
            return try json.encode(s.marks.rev)
        case "mark_album":
            guard case .string(let id) = args["id"], case .bool(let on) = args["on"] else {
                throw CoreError.other("mark_album: arguments")
            }
            s.marks.albums[id] = on ? AlbumMark(at: Int64(Date().timeIntervalSince1970)) : nil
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
        // Taken and forgotten: the stand-in has no output volume.
        case "set_fades", "set_crossfade", "output_volume", "set_output_volume":
            return Data("null".utf8)
        case "library_status":
            return try json.encode(s.shelf.status)
        case "library_albums":
            s.albumFetches += 1
            return try json.encode(s.shelf.library.albums)
        case "library_tracks":
            return try json.encode(s.shelf.library.tracks)
        case "cover_path":
            guard case .string(let id) = args["id"] else { throw CoreError.other("cover_path: arguments") }
            return try json.encode(s.shelf.all.coverFile(id))
        case "library_add_folder", "library_remove_folder", "library_skip_folder", "library_unskip_folder":
            guard case .string(let path) = args["path"] else { throw CoreError.other("\(command): arguments") }
            var st = s.shelf.status
            switch command {
            case "library_add_folder":
                if !st.folders.contains(path) { st.folders.append(path) }
                st.skipped.removeAll { $0 == path }
            case "library_remove_folder":
                if !st.fixed.contains(path) {
                    st.folders.removeAll { $0 == path }
                    st.skipped.removeAll { s in !st.folders.contains { FolderPlace.isInside(s, $0) } }
                }
            case "library_skip_folder":
                if !st.skipped.contains(path) { st.skipped.append(path) }
            default:
                st.skipped.removeAll { $0 == path }
            }
            st.revision += 1
            s.shelf.status = st
            Self.reshelve(&s.shelf)
            hub.send(CoreEvent(name: "library", payloadJSON: "null"))
            return try json.encode(s.shelf.status)
        case "library_rescan":
            s.shelf.status.revision += 1
            Self.reshelve(&s.shelf)
            return try json.encode(s.shelf.status)
        case "library_subfolders":
            var at: String?
            if case .string(let p) = args["path"] { at = p }
            return try json.encode(Self.subfolders(of: at, s.shelf))
        default:
            throw CoreError.other("\(command): not in the stand-in backend")
        }
    }

    /// The folders holding library tracks right inside `path` (the library's own folders for
    /// nil), as `library_subfolders` answers.
    private static func subfolders(of path: String?, _ shelf: Shelf) -> [LibrarySubfolder] {
        let tracks = shelf.library.tracks.map(\.path)
        func inside(_ folder: String) -> [String] { tracks.filter { FolderPlace.isInside($0, folder) } }
        func entry(_ folder: String) -> LibrarySubfolder {
            let held = inside(folder)
            let deeper = held.contains { FolderPlace.parent($0) != folder }
            return LibrarySubfolder(path: folder, name: FolderPlace.name(folder), tracks: held.count, hasSubfolders: deeper)
        }
        guard let path else { return shelf.status.folders.map(entry) }
        var children: [String] = []
        for t in inside(path) {
            let rest = FolderPlace.parts(String(t.dropFirst(path.count)))
            guard rest.count > 1 else { continue }
            let child = (path as NSString).appendingPathComponent(rest[0])
            if !children.contains(child) { children.append(child) }
        }
        return children.sorted().map(entry)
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
