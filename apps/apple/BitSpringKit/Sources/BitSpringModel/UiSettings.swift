import Foundation
import Observation

/// A JSON value as it is, for settings written by any of the apps: what isn't ours is kept.
public enum JSONValue: Sendable, Hashable, Codable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: any Decoder) throws {
        let c = try decoder.singleValueContainer()
        // Bool before Double: JSONDecoder reads `true` as no number, and `1` as no Bool.
        if c.decodeNil() {
            self = .null
        } else if let b = try? c.decode(Bool.self) {
            self = .bool(b)
        } else if let n = try? c.decode(Double.self) {
            self = .number(n)
        } else if let s = try? c.decode(String.self) {
            self = .string(s)
        } else if let a = try? c.decode([JSONValue].self) {
            self = .array(a)
        } else {
            self = .object(try c.decode([String: JSONValue].self))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .number(let n): try c.encode(n)
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }
}

/// The UI's own settings, kept in one JSON object in `ui-settings.json` in the core's data
/// folder. The keys and values are those the web UI keeps in localStorage and the Android app in
/// the same file (`language`, `npFace`, `lyrics`, `shuffle`, `repeat`, `device`, `exclusive`,
/// `dopDevices`, `fades`, `crossfade`, `screen`, ...), so the apps read each other's file; keys
/// this app doesn't know are kept as they were. A change is saved at once, off the main thread.
@MainActor
@Observable
public final class UiSettings {
    public static let fileName = "ui-settings.json"

    public private(set) var values: [String: JSONValue]

    @ObservationIgnored private let file: URL?
    /// Saves run one after another, in the order made, so the newest is the one on disk.
    @ObservationIgnored private let saves = DispatchQueue(label: "app.bitspring.ui-settings", qos: .utility)

    /// The settings in `file` (none yet: empty). `nil`: kept in memory only (previews, tests).
    public init(file: URL?, warn: (String) -> Void = { NSLog("BitSpring: %@", $0) }) {
        self.file = file
        values = file.map { Self.load($0, warn: warn) } ?? [:]
    }

    /// The settings `file` holds; empty when there is none yet. A file that can't be read as a
    /// JSON object (damaged, or written by a newer version before a downgrade) is moved aside to
    /// `<name>.bad-<unix time>` first, as the core's stores do: started on empty, the next save
    /// would otherwise overwrite every setting the listener had.
    private static func load(_ file: URL, warn: (String) -> Void) -> [String: JSONValue] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [:] }
        do {
            return try JSONDecoder().decode([String: JSONValue].self, from: Data(contentsOf: file))
        } catch {
            setAside(file, why: "can't read (\(error))", warn: warn)
            return [:]
        }
    }

    /// Settings in memory, starting from `values`.
    public init(values: [String: JSONValue]) {
        self.file = nil
        self.values = values
    }

    public subscript(key: String) -> JSONValue? {
        get { values[key] }
        set {
            guard values[key] != newValue else { return }
            values[key] = newValue
            save()
        }
    }

    public func string(_ key: String, _ fallback: String) -> String {
        if case .string(let s) = values[key] { return s }
        return fallback
    }

    public func bool(_ key: String, _ fallback: Bool) -> Bool {
        if case .bool(let b) = values[key] { return b }
        return fallback
    }

    public func double(_ key: String, _ fallback: Double) -> Double {
        if case .number(let n) = values[key] { return n }
        return fallback
    }

    /// A list of strings (`dopDevices`); anything else in it is left out, as the web's loaders do.
    public func stringList(_ key: String) -> [String] {
        guard case .array(let items) = values[key] else { return [] }
        return items.compactMap { if case .string(let s) = $0 { s } else { nil } }
    }

    /// A string setting limited to `allowed` values, else `fallback`.
    public func choice(_ key: String, _ allowed: [String], _ fallback: String) -> String {
        let s = string(key, fallback)
        return allowed.contains(s) ? s : fallback
    }

    public func put(_ key: String, _ value: String) { self[key] = .string(value) }
    public func put(_ key: String, _ value: Bool) { self[key] = .bool(value) }
    public func put(_ key: String, _ value: Double) { self[key] = .number(value) }
    public func put(_ key: String, _ value: [String]) { self[key] = .array(value.map(JSONValue.string)) }

    /// The value under `key` read as `T` (a structure the web UI keeps as JSON: `dspByDevice`),
    /// or nil when there is none or it doesn't read as one.
    public func decoded<T: Decodable>(_ key: String, as type: T.Type = T.self) -> T? {
        guard let value = values[key], let data = try? JSONEncoder().encode(value) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    /// Keep `value` under `key` as the JSON it encodes to.
    public func put<T: Encodable>(_ key: String, encoding value: T) {
        guard let data = try? JSONEncoder().encode(value),
              let json = try? JSONDecoder().decode(JSONValue.self, from: data)
        else { return }
        self[key] = json
    }

    private func save() {
        guard let file else { return }
        let snapshot = values
        saves.async {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            guard let data = try? encoder.encode(snapshot) else { return }
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            // A whole new file, then a rename: a crash mid-write leaves the old one whole.
            try? data.write(to: file, options: .atomic)
        }
    }

    /// Waits until every change made so far is on disk (tests).
    public func flush() async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            saves.async { done.resume() }
        }
    }
}
