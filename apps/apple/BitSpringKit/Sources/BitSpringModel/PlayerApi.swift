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

    public func marks() async throws -> Marks { try await backend.call("marks") }

    private struct MarkFavorite: Encodable {
        let path: String
        let on: Bool
    }

    /// Answers with the marks' new `rev`.
    public func markFavorite(_ path: String, on: Bool) async throws -> Int64 {
        try await backend.call("mark_favorite", MarkFavorite(path: path, on: on))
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
