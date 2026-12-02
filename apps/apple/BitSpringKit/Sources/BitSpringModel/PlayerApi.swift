import BitSpringCore
import Foundation

/// The commands the screens use, typed. Command and argument names are those of the web UI
/// (api.ts's `api` object and the Rust commands behind it), as Android's PlayerApi.kt has them.
/// Every call runs off the main actor (the backend's own business); an optional argument left
/// `nil` is left out, which the core reads as null.
public struct PlayerApi: Sendable {
    public let backend: any Backend

    public init(backend: any Backend) {
        self.backend = backend
    }

    public var events: AsyncStream<CoreEvent> { backend.events }

    public func status() async throws -> Status { try await backend.call("status") }
    public func nowPlaying() async throws -> NowPlaying? { try await backend.call("now_playing") }

    /// `search`: also look for network players (they answer a few seconds later).
    public func listDevices(search: Bool = false) async throws -> [Device] {
        try await backend.call("list_devices", ["search": search])
    }

    public func systemLocales() async throws -> [String] { try await backend.call("system_locales") }

    /// The loudest peak per channel (dBFS) since the last call.
    public func meter() async throws -> [Double] { try await backend.call("meter") }

    private struct SetQueue: Encodable {
        let paths: [String]
        let index: Int?
        let rev: Int64
    }

    /// The queue as the UI has it, and the entry playing: the core goes on from it by itself.
    public func setQueue(_ paths: [String], index: Int?, rev: Int64) async throws {
        try await backend.call("set_queue", SetQueue(paths: paths, index: index, rev: rev))
    }

    private struct PlayFile: Encodable {
        let path: String
        let deviceUid: String
        let exclusive: Bool
        let startAt: Double
        let dop: Bool
        let index: Int?
        let paused: Bool
    }

    public func playFile(
        _ path: String, deviceUid: String, exclusive: Bool, startAt: Double = 0, dop: Bool = false,
        index: Int? = nil, paused: Bool = false
    ) async throws -> NowPlaying {
        try await backend.call("play_file", PlayFile(path: path, deviceUid: deviceUid, exclusive: exclusive, startAt: startAt, dop: dop, index: index, paused: paused))
    }

    /// Fade over a few ms at pause, seek, stop and a change of track (applies at once).
    public func setFades(_ on: Bool) async throws { try await backend.call("set_fades", ["on": on]) }

    /// Crossfades between tracks of different albums, `secs` long; 0 = off.
    public func setCrossfade(_ secs: Double) async throws { try await backend.call("set_crossfade", ["secs": secs]) }

    public func setPaused(_ paused: Bool) async throws { try await backend.call("set_paused", ["paused": paused]) }
    public func seek(_ seconds: Double) async throws { try await backend.call("seek", ["seconds": seconds]) }
    public func stop() async throws { try await backend.call("stop") }

    private struct PlayModes: Encodable {
        let shuffle: Bool
        let `repeat`: String
    }

    /// How shuffle and repeat stand ("off" | "all" | "one"): the core goes by them when a track ends.
    public func setPlayModes(shuffle: Bool, repeat: String) async throws {
        try await backend.call("set_play_modes", PlayModes(shuffle: shuffle, repeat: `repeat`))
    }

    /// Dropped or picked files and folders as a flat list of audio files: folders walked, in
    /// path order (an album lands in track order), an album ripped to one file with a CUE sheet
    /// as its tracks.
    public func expandPaths(_ paths: [String]) async throws -> [ExpandedFile] {
        try await backend.call("expand_paths", ["paths": paths])
    }

    /// iPhone: copies of picked files, moved into the app's own music folder (Documents, which
    /// is the library there); answers the kept files, in the given order. The files given are
    /// deleted once copied: pass only copies the app made.
    public func importFiles(_ paths: [String]) async throws -> [String] {
        try await backend.call("import_files", ["paths": paths])
    }

    private struct SetDsp: Encodable {
        let deviceUid: String
        let settings: DspSettings

        func encode(to encoder: any Encoder) throws {
            try settings.encode(to: encoder)
            var c = encoder.container(keyedBy: Key.self)
            try c.encode(deviceUid, forKey: .deviceUid)
        }

        enum Key: String, CodingKey { case deviceUid }
    }

    /// The processing of output `deviceUid`: kept for it, and what plays there continues in
    /// place with it (only if it plays there).
    public func setDsp(_ deviceUid: String, _ settings: DspSettings) async throws -> DspResult {
        try await backend.call("set_dsp", SetDsp(deviceUid: deviceUid, settings: settings))
    }

    /// A network player's own volume (0...100), or nil.
    public func outputVolume(_ uid: String) async throws -> OutputVolume? {
        try await backend.call("output_volume", ["uid": uid])
    }

    private struct SetVolume: Encodable {
        let uid: String
        let volume: Int
    }

    public func setOutputVolume(_ uid: String, _ volume: Int) async throws {
        try await backend.call("set_output_volume", SetVolume(uid: uid, volume: volume))
    }

    /// A low tone on the left, then a high one on the right, on output `deviceUid`, at a rate
    /// it runs at already, past every processing: answers the test's signal path.
    public func channelTest(_ deviceUid: String) async throws -> Signal {
        try await backend.call("channel_test", ["deviceUid": deviceUid])
    }

    // MARK: Volume levelling

    public func loudnessStatus() async throws -> LoudnessStatus { try await backend.call("loudness_status") }

    /// Measure every library track not measured yet, in the background (`start`), or stop.
    public func loudnessAnalyze(_ start: Bool) async throws { try await backend.call("loudness_analyze", ["start": start]) }

    /// Write what was measured into the library files' tags (ReplayGain), or stop doing so.
    public func loudnessWriteTags(_ start: Bool) async throws { try await backend.call("loudness_write_tags", ["start": start]) }

    // MARK: The equalizer, as far as the processing sheet needs it

    public func eqState() async throws -> EqState { try await backend.call("eq_state") }

    /// Take over an earlier version's one EQ for every output (done once; later calls do
    /// nothing): it becomes the EQ of output `deviceUid`. Answers the state after it.
    public func eqAdopt(_ deviceUid: String) async throws -> EqState {
        let changed: EqChanged = try await backend.call("eq_adopt", ["deviceUid": deviceUid])
        return changed.state
    }

    /// The headphones a Bluetooth output looks like, as the correction profiles name them; nil
    /// when its name says nothing (or it isn't Bluetooth).
    public func eqSuggest(name: String, transport: String) async throws -> String? {
        try await backend.call("eq_suggest", ["name": name, "transport": transport])
    }

    // MARK: Settings

    public func remoteStatus() async throws -> RemoteStatus { try await backend.call("remote_status") }
    public func remoteEnable(_ enabled: Bool) async throws -> RemoteStatus { try await backend.call("remote_enable", ["enabled": enabled]) }
    /// A new token: the old address stops working.
    public func remoteNewAddress() async throws -> RemoteStatus { try await backend.call("remote_new_address") }

    /// The crash reports of earlier runs, kept on this device; nil: none.
    public func crashReport() async throws -> String? { try await backend.call("crash_report") }
    public func crashDismiss() async throws { try await backend.call("crash_dismiss") }

    public func updateCheck() async throws -> UpdateCheck { try await backend.call("update_check") }

    public func marks() async throws -> Marks { try await backend.call("marks") }

    private struct MarkFavorite: Encodable {
        let path: String
        let on: Bool
    }

    /// Answers with the marks' new `rev`.
    public func markFavorite(_ path: String, on: Bool) async throws -> Int64 {
        try await backend.call("mark_favorite", MarkFavorite(path: path, on: on))
    }

    private struct MarkRating: Encodable {
        let path: String
        let rating: Int
    }

    /// `rating`: 1 to 5; 0 takes the stars away. Answers with the marks' new `rev`.
    public func markRating(_ path: String, rating: Int) async throws -> Int64 {
        try await backend.call("mark_rating", MarkRating(path: path, rating: rating))
    }

    private struct MarkAlbum: Encodable {
        let id: String
        let on: Bool
    }

    /// The heart on an album (by its library id). Answers with the marks' new `rev`.
    public func markAlbum(_ id: String, on: Bool) async throws -> Int64 {
        try await backend.call("mark_album", MarkAlbum(id: id, on: on))
    }

    // MARK: The library

    public func libraryStatus() async throws -> LibraryStatus { try await backend.call("library_status") }
    public func libraryAlbums() async throws -> [Album] { try await backend.call("library_albums") }
    public func libraryTracks() async throws -> [LibTrack] { try await backend.call("library_tracks") }

    /// A folder into the library (the Mac; the sandbox's bookmark for it is made by the core).
    public func libraryAddFolder(_ path: String) async throws -> LibraryStatus {
        try await backend.call("library_add_folder", ["path": path])
    }

    public func libraryRemoveFolder(_ path: String) async throws -> LibraryStatus {
        try await backend.call("library_remove_folder", ["path": path])
    }

    /// Leave a folder, with everything in it, out of the library.
    public func librarySkipFolder(_ path: String) async throws -> LibraryStatus {
        try await backend.call("library_skip_folder", ["path": path])
    }

    public func libraryUnskipFolder(_ path: String) async throws -> LibraryStatus {
        try await backend.call("library_unskip_folder", ["path": path])
    }

    private struct Subfolders: Encodable {
        let path: String?

        func encode(to encoder: any Encoder) throws {
            var c = encoder.container(keyedBy: Key.self)
            // (null: the library's own folders.)
            try c.encode(path, forKey: .path)
        }

        enum Key: String, CodingKey { case path }
    }

    /// The folders holding library tracks right inside `path`; nil: the library's own folders.
    public func librarySubfolders(_ path: String?) async throws -> [LibrarySubfolder] {
        try await backend.call("library_subfolders", Subfolders(path: path))
    }

    public func libraryRescan() async throws -> LibraryStatus { try await backend.call("library_rescan") }

    private struct CoverPath: Encodable {
        let id: String
        let small: Bool
    }

    /// The file of an album's artwork (`small`: the grid's copy, at most 512 px a side, made
    /// now if it isn't yet), or nil for an album without one. What the web UI's
    /// `cover://localhost/<id>[/small]` served.
    public func coverPath(_ id: String, small: Bool) async throws -> String? {
        try await backend.call("cover_path", CoverPath(id: id, small: small))
    }
}

/// What a command's failure was, as the core says it (`{"code": ...}`), else its text.
public func engineError(_ error: any Error) -> EngineError {
    if let core = error as? CoreError {
        if let e = try? core.decode(as: EngineError.self) { return e }
        return EngineError(code: "other", message: core.message ?? core.code)
    }
    return EngineError(code: "other", message: String(describing: error))
}
