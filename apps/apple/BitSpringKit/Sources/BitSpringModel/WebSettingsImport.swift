import Foundation
import SQLite3

/// The settings the web UI of the Tauri app (0.26.1 and older) kept in its web view's
/// localStorage, taken over once, at the first start of the native app, into `ui-settings.json`
/// (Android's WebSettingsImport does the same from its WebView).
///
/// Where WebKit keeps them (checked against WebKit's own source and a store WebKit wrote on this
/// Mac: Tests/BitSpringModelTests/Reference/webkit-store.json):
///
/// - The app's default data store is `<home>/Library/WebKit/<bundle id>/WebsiteData/Default`
///   (the website's Mac app: `~/Library/WebKit/dev.local.hifi/…`; the iPhone:
///   `<container>/Library/WebKit/app.bitspring.player/…`). For a sandboxed Mac app WebKit's
///   source leaves the bundle id out (`<container>/Library/WebKit/WebsiteData/Default`): both
///   are looked in.
/// - Under it each origin has `<top origin>/<origin>/` (salted SHA-256, base64url: they can't be
///   worked out, only found), with a binary `origin` file naming both origins (WebKit's
///   persistence encoding: each string a 32-bit length, an 8-bit flag and its characters, then
///   an optional port) and `LocalStorage/localstorage.sqlite3`.
/// - That database has `ItemTable(key TEXT, value BLOB)`; each value is the string's UTF-16
///   code units in the machine's order (little-endian), no BOM. The web UI wrote every value as
///   JSON text but `language`, written as it is.
/// - It is in write-ahead-log mode, and WebKit leaves its writes in the `-wal` file, unmerged,
///   even after the app has quit (seen on this Mac). So the database and its `-wal` are copied
///   to a folder of our own and the copy is read: opening the original, even read-only, would
///   write to its `-shm` file (and fails without one). Nothing of WebKit's is ever changed.
/// - Older WebKit kept localStorage in `WebsiteData/LocalStorage/<origin>.localstorage` (the
///   same table): looked in when there is no newer store.
public enum WebSettingsImport {
    /// The web UI's origin in the Tauri app on macOS and iOS.
    public static let scheme = "tauri"
    public static let host = "localhost"

    /// What a start did about the old settings.
    public enum Outcome: Sendable, Equatable {
        /// `ui-settings.json` exists: nothing to do, ever again.
        case notNeeded
        /// Taken over (the keys written) from that database.
        case imported(keys: [String], dropped: [String], from: String)
        /// No old settings anywhere (a new user): the app starts with its defaults.
        case nothing
        /// The old store was there but couldn't be read: the app starts with its defaults.
        case failed(String)
    }

    // MARK: Where

    /// The WebKit `WebsiteData` folders an app with this home and (Tauri) bundle identifier may
    /// have: with the identifier, and without it (a sandboxed Mac app, per WebKit's source).
    public static func websiteDataFolders(home: URL, identifier: String) -> [URL] {
        let webKit = home.appending(path: "Library/WebKit", directoryHint: .isDirectory)
        return [
            webKit.appending(path: identifier, directoryHint: .isDirectory).appending(path: "WebsiteData", directoryHint: .isDirectory),
            webKit.appending(path: "WebsiteData", directoryHint: .isDirectory),
        ]
    }

    /// The web UI's localStorage database in these `WebsiteData` folders (or folders of
    /// per-origin folders, as `Default` is), or nil. Where several are the web UI's, the one
    /// written last.
    public static func locate(in folders: [URL]) -> URL? {
        let fm = FileManager.default
        var found: [URL] = []
        for folder in folders {
            // A WebsiteData folder has Default/ in it; else the folder is such a Default itself.
            let general = fm.fileExists(atPath: folder.appending(path: "Default").path) ? folder.appending(path: "Default", directoryHint: .isDirectory) : folder
            for top in (try? fm.contentsOfDirectory(at: general, includingPropertiesForKeys: nil)) ?? [] {
                for origin in (try? fm.contentsOfDirectory(at: top, includingPropertiesForKeys: nil)) ?? [] {
                    let db = origin.appending(path: "LocalStorage/localstorage.sqlite3")
                    guard fm.fileExists(atPath: db.path),
                          let data = try? Data(contentsOf: origin.appending(path: "origin")),
                          let origins = readOrigins(data), origins.count == 2,
                          origins.allSatisfy({ $0.scheme == scheme && $0.host == host })
                    else { continue }
                    found.append(db)
                }
            }
        }
        if found.isEmpty {
            // The store of older WebKit (its origin's own file, named after it).
            for folder in folders {
                let old = folder.appending(path: "LocalStorage/\(scheme)_\(host)_0.localstorage")
                if fm.fileExists(atPath: old.path) { found.append(old) }
            }
        }
        return found.max { modified($0) < modified($1) }
    }

    private static func modified(_ db: URL) -> Date {
        // (The -wal holds the latest writes.)
        let fm = FileManager.default
        let dates = [db, URL(filePath: db.path + "-wal")].compactMap { (try? fm.attributesOfItem(atPath: $0.path))?[.modificationDate] as? Date }
        return dates.max() ?? .distantPast
    }

    /// An origin as WebKit's `origin` file has it.
    public struct Origin: Sendable, Hashable {
        public var scheme: String
        public var host: String
        public var port: Int?
    }

    /// The origins an `origin` file names (the top one, then the one that stored), or nil when it
    /// doesn't read as one.
    public static func readOrigins(_ data: Data) -> [Origin]? {
        let bytes = [UInt8](data)
        var at = 0
        func u32() -> UInt32? {
            guard at + 4 <= bytes.count else { return nil }
            defer { at += 4 }
            return UInt32(bytes[at]) | UInt32(bytes[at + 1]) << 8 | UInt32(bytes[at + 2]) << 16 | UInt32(bytes[at + 3]) << 24
        }
        func byte() -> UInt8? {
            guard at < bytes.count else { return nil }
            defer { at += 1 }
            return bytes[at]
        }
        func string() -> String? {
            guard let n = u32(), n != .max, n < 4096, let latin1 = byte() else { return nil }
            let size = Int(n) * (latin1 == 1 ? 1 : 2)
            guard at + size <= bytes.count else { return nil }
            defer { at += size }
            let part = Data(bytes[at..<at + size])
            return String(data: part, encoding: latin1 == 1 ? .isoLatin1 : .utf16LittleEndian)
        }
        var origins: [Origin] = []
        while at < bytes.count {
            guard let scheme = string(), let host = string(), let hasPort = byte() else { return nil }
            var port: Int?
            if hasPort == 1 {
                guard at + 2 <= bytes.count else { return nil }
                port = Int(bytes[at]) | Int(bytes[at + 1]) << 8
                at += 2
            } else if hasPort != 0 {
                return nil
            }
            origins.append(Origin(scheme: scheme, host: host, port: port))
        }
        return origins.isEmpty ? nil : origins
    }

    // MARK: Reading

    public struct ReadError: Error, CustomStringConvertible, Sendable {
        public let description: String
        init(_ description: String) { self.description = description }
    }

    /// Every key of the localStorage database `db` with its text, read from a copy (the database
    /// and its write-ahead log) in a temporary folder, so the original is never opened.
    public static func read(_ db: URL) throws -> [String: String] {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appending(path: "web-settings-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        let copy = folder.appending(path: "localstorage.sqlite3")
        try fm.copyItem(at: db, to: copy)
        let wal = URL(filePath: db.path + "-wal")
        // (Not the -shm: SQLite builds its index anew from the log, as after a crash.)
        if fm.fileExists(atPath: wal.path) { try fm.copyItem(at: wal, to: URL(filePath: copy.path + "-wal")) }

        var handle: OpaquePointer?
        guard sqlite3_open_v2(copy.path, &handle, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK, let handle else {
            let why = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "can't open"
            sqlite3_close(handle)
            throw ReadError("open: \(why)")
        }
        defer { sqlite3_close(handle) }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, "SELECT key, value FROM ItemTable", -1, &statement, nil) == SQLITE_OK, let statement else {
            throw ReadError("ItemTable: \(String(cString: sqlite3_errmsg(handle)))")
        }
        defer { sqlite3_finalize(statement) }
        var items: [String: String] = [:]
        while true {
            let step = sqlite3_step(statement)
            if step == SQLITE_DONE { break }
            guard step == SQLITE_ROW else { throw ReadError("read: \(String(cString: sqlite3_errmsg(handle)))") }
            guard let k = sqlite3_column_text(statement, 0) else { continue }
            let key = String(cString: k)
            switch sqlite3_column_type(statement, 1) {
            case SQLITE_BLOB:
                let n = Int(sqlite3_column_bytes(statement, 1))
                // (An odd length is no UTF-16: that one value is left out.)
                guard n % 2 == 0 else { continue }
                let data = n == 0 ? Data() : Data(bytes: sqlite3_column_blob(statement, 1), count: n)
                if let text = String(data: data, encoding: .utf16LittleEndian) { items[key] = text }
            case SQLITE_TEXT:
                if let t = sqlite3_column_text(statement, 1) { items[key] = String(cString: t) }
            default:
                continue
            }
        }
        return items
    }

    // MARK: Mapping

    private enum Shape {
        case bool
        /// Text, one of these (nil: any).
        case text([String]?)
        /// A number, finite and not negative.
        case number
        /// A list of texts (anything else in it is left out, as the web's loaders do).
        case texts
    }

    /// Every key the native app reads, with the shape the web UI kept it in.
    private static let shapes: [String: Shape] = [
        "device": .text(nil),
        "exclusive": .bool,
        "dopDevices": .texts,
        "fixedVolumeOutputs": .texts,
        "fades": .bool,
        "crossfade": .number,
        "shuffle": .bool,
        "repeat": .text(["off", "all", "one"]),
        "screen": .text(["player", "library", "queue", "streaming", "eq"]),
        "lyrics": .bool,
        "npFace": .text(["cover", "signal"]),
        "eqHintDismissed": .texts,
        "lib.view": .text(LibView.allCases.map(\.rawValue)),
        "lib.albumSort": .text(AlbumSort.allCases.map(\.rawValue)),
        "lib.trackSort": .text(TrackSort.allCases.map(\.rawValue)),
        "lib.trackAsc": .bool,
        "lib.folderSort": .text(FolderSort.allCases.map(\.rawValue)),
        "net.sort": .text(FolderSort.network.map(\.rawValue)),
        "lib.hiResOnly": .bool,
        "lib.favOnly": .bool,
        "lib.tabs": .texts,
        "folderPlayOn": .bool,
        "playOnPlug": .bool,
        "ratings": .bool,
        "lyricsOnline": .bool,
        "stream.service": .text(["qobuz", "tidal"]),
        "stream.tab": .text(["search", "favorites", "playlists"]),
    ]

    /// Keys left behind on purpose: the web UI's look (the native app has one look).
    public static let notCarried: Set<String> = ["look"]

    /// localStorage as it was (key → its text) as the settings to start with, and the keys left
    /// out (a value of the wrong shape is dropped, as the web UI's loaders fell back to the
    /// default for it; it never stops the rest). Keys this app doesn't know are kept as they
    /// are, for a later version.
    public static func map(_ local: [String: String]) -> (values: [String: JSONValue], dropped: [String]) {
        var out: [String: JSONValue] = [:]
        var dropped: [String] = []
        for (key, text) in local {
            if notCarried.contains(key) {
                dropped.append(key)
                continue
            }
            let value: JSONValue?
            switch key {
            case "language":
                value = language(text).map(JSONValue.string)
            case "dspByDevice":
                value = dspByDevice(text)
            case "dsp":
                // The one set of processing settings of the versions before per-output
                // processing: PlayerStore gives it to its output (only while there is no
                // `dspByDevice`). Kept whole, its `eqPath` too.
                if case .object(let o)? = parse(text), (try? JSONDecoder().decode(DspSettings.self, from: JSONEncoder().encode(JSONValue.object(o)))) != nil {
                    value = .object(o)
                } else {
                    value = nil
                }
            default:
                if let shape = shapes[key] {
                    value = parse(text).flatMap { checked($0, shape) }
                } else {
                    value = parse(text) ?? .string(text)
                }
            }
            if let value { out[key] = value } else { dropped.append(key) }
        }
        return (out, dropped.sorted())
    }

    private static func parse(_ text: String) -> JSONValue? {
        try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
    }

    private static func checked(_ v: JSONValue, _ shape: Shape) -> JSONValue? {
        switch (shape, v) {
        case (.bool, .bool): return v
        case (.text(let allowed), .string(let s)): return allowed.map { $0.contains(s) } ?? true ? v : nil
        case (.number, .number(let n)): return n.isFinite && n >= 0 ? v : nil
        case (.texts, .array(let items)): return .array(items.filter { if case .string = $0 { true } else { false } })
        default: return nil
        }
    }

    /// The language as i18n.svelte.ts stored it (as typed, not as JSON; "auto" is the same as
    /// none), if it is one of the app's.
    private static func language(_ raw: String) -> String? {
        // (Take a value that went through JSON.stringify too: "\"de\"" as de.)
        var code = raw
        if case .string(let s)? = parse(raw) { code = s }
        return UiLocale.all.contains { $0.code == code } ? code : nil
    }

    /// Each output's processing; an entry this app can't read is left out, not the lot.
    private static func dspByDevice(_ text: String) -> JSONValue? {
        guard case .object(let all)? = parse(text) else { return nil }
        let kept = all.filter { _, entry in
            guard let data = try? JSONEncoder().encode(entry) else { return false }
            return (try? JSONDecoder().decode(DspEntry.self, from: data)) != nil
        }
        return .object(kept)
    }

    // MARK: Once, at the start

    /// The import, if `settings` (`ui-settings.json`) doesn't exist yet: the old settings found
    /// in `folders` (see ``websiteDataFolders(home:identifier:)``) are written to it. Whatever
    /// happens, the file is written (with what was found, or empty), so this never runs again;
    /// a failure leaves the app with its defaults and says why in the outcome.
    @discardableResult
    public static func runOnce(settings: URL, folders: [URL]) -> Outcome {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: settings.path) else { return .notNeeded }
        var values: [String: JSONValue] = [:]
        let outcome: Outcome
        if let db = locate(in: folders) {
            do {
                let (mapped, dropped) = map(try read(db))
                values = mapped
                outcome = .imported(keys: mapped.keys.sorted(), dropped: dropped, from: db.path)
            } catch {
                outcome = .failed("\(db.path): \(error)")
            }
        } else {
            outcome = .nothing
        }
        do {
            try fm.createDirectory(at: settings.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            try encoder.encode(values).write(to: settings, options: .atomic)
        } catch {
            return .failed("\(outcome): not written: \(error)")
        }
        return outcome
    }
}
