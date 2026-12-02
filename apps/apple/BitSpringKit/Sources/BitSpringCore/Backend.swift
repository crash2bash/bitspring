import Foundation

/// One event from the core: its name (`player`, `library`, `marks`, `remote`, `pad`,
/// `streaming-login`, ...) and its payload as JSON (often `null`: most events only say that
/// something changed, and the screen asks again).
public struct CoreEvent: Sendable, Hashable {
    public let name: String
    public let payloadJSON: String

    public init(name: String, payloadJSON: String) {
        self.name = name
        self.payloadJSON = payloadJSON
    }

    /// The payload read as `T`.
    public func payload<T: Decodable>(as type: T.Type = T.self) throws -> T {
        try JSONDecoder().decode(T.self, from: Data(payloadJSON.utf8))
    }
}

/// What the screens talk to: the Rust core (``RustBackend``) in the app, a stand-in in previews
/// and tests. The commands, their arguments and answers are the web UI's
/// (apps/desktop/src/lib/api.ts), by the same names.
public protocol Backend: Sendable {
    /// Run `command` with its arguments as one JSON object (camelCase keys, as api.ts passes
    /// them; `"{}"` for none). Returns the answer as JSON; throws a ``CoreError`` with the
    /// command's error. May take seconds; never blocks the caller's thread.
    func invoke(_ command: String, argsJSON: String) async throws -> Data

    /// Every event the core sends from now on. Each read of this property is a subscriber of
    /// its own: every subscriber gets every event, in the order each thread of the core sent
    /// them. Stop iterating (or cancel the task) to unsubscribe.
    var events: AsyncStream<CoreEvent> { get }
}

// The typed calls, for any backend.
extension Backend {
    /// `command` with `args` (a struct or dictionary whose keys are the argument names, as in
    /// api.ts), its answer read as `T`.
    public func call<T: Decodable>(_ command: String, _ args: some Encodable) async throws -> T {
        let answer = try await invoke(command, argsJSON: try Self.json(args))
        return try JSONDecoder().decode(T.self, from: answer)
    }

    /// `command` without arguments, its answer read as `T`.
    public func call<T: Decodable>(_ command: String) async throws -> T {
        let answer = try await invoke(command, argsJSON: "{}")
        return try JSONDecoder().decode(T.self, from: answer)
    }

    /// `command` with `args`, for a command that answers nothing (or whose answer isn't needed).
    public func call(_ command: String, _ args: some Encodable) async throws {
        _ = try await invoke(command, argsJSON: try Self.json(args))
    }

    /// `command` without arguments, for a command that answers nothing.
    public func call(_ command: String) async throws {
        _ = try await invoke(command, argsJSON: "{}")
    }

    private static func json(_ args: some Encodable) throws -> String {
        // (JSONEncoder writes UTF-8; this can't fail.)
        String(decoding: try JSONEncoder().encode(args), as: UTF8.self)
    }
}
