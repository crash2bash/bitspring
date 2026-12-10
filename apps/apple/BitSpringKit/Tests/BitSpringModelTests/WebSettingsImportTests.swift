// The first start's import of the web UI's settings: from a store WebKit itself wrote on a Mac
// (Reference/webkit-store.json, made by Reference/webkit-store-probe.swift: a WKWebView on
// tauri://localhost setting keys from JavaScript, the files copied while it ran), and from
// stores built here the same way (WebKit's schema, UTF-16LE values, write-ahead log with the
// writes not merged, origin files), into the settings the stores then read.

import BitSpringCore
import Foundation
import SQLite3
import Testing

@testable import BitSpringModel

/// A folder of the test's own, gone when it ends.
private final class Scratch {
    let url: URL
    init() throws {
        url = FileManager.default.temporaryDirectory.appending(path: "web-import-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: url) }
}

/// The store WebKit wrote, laid out again under `scratch` as WebKit left it. The repository keeps
/// it as text, each file's path and its bytes in base64 (Reference/webkit-store.json), so a
/// source scan (F-Droid's) finds no binaries in it.
private func referenceStore(in scratch: Scratch) throws -> URL {
    let file = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Reference/webkit-store.json")
    let files = try JSONDecoder().decode([String: Data].self, from: Data(contentsOf: file))
    let root = scratch.url.appending(path: "WebKitStore", directoryHint: .isDirectory)
    for (path, bytes) in files {
        let url = root.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try bytes.write(to: url)
    }
    return root
}

/// WebKit's `origin` file for scheme://host (top origin and the origin itself the same).
private func originFile(_ scheme: String, _ host: String, port: UInt16? = nil) -> Data {
    var d = Data()
    func string(_ s: String) {
        let bytes = Array(s.utf8)
        withUnsafeBytes(of: UInt32(bytes.count).littleEndian) { d.append(contentsOf: $0) }
        d.append(1)
        d.append(contentsOf: bytes)
    }
    for _ in 0..<2 {
        string(scheme)
        string(host)
        if let port {
            d.append(1)
            withUnsafeBytes(of: port.littleEndian) { d.append(contentsOf: $0) }
        } else {
            d.append(0)
        }
    }
    return d
}

private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// A localStorage database as WebKit makes one, at `<general>/<name>/<name>/`, for `origin`:
/// the table, the values as UTF-16LE blobs (or raw bytes), in WAL mode. The files are copied
/// into place while the writing connection is still open, so the writes are in the `-wal`
/// only, as WebKit leaves them. `table: false`: a database without ItemTable.
private func makeStore(in general: URL, name: String, origin: Data, items: [String: String], raw: [String: Data] = [:], table: Bool = true) throws -> URL {
    let folder = general.appending(path: "\(name)/\(name)", directoryHint: .isDirectory)
    let local = folder.appending(path: "LocalStorage", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
    try origin.write(to: folder.appending(path: "origin"))
    let work = general.appending(path: "work-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: work) }
    let path = work.appending(path: "localstorage.sqlite3").path
    var db: OpaquePointer?
    #expect(sqlite3_open(path, &db) == SQLITE_OK)
    func exec(_ sql: String) { #expect(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK, "\(sql)") }
    exec("PRAGMA journal_mode=WAL")
    exec("PRAGMA wal_autocheckpoint=0")
    if table {
        exec("CREATE TABLE ItemTable (key TEXT UNIQUE ON CONFLICT REPLACE, value BLOB NOT NULL ON CONFLICT FAIL)")
    } else {
        exec("CREATE TABLE Other (x)")
    }
    var all = items.mapValues { Data($0.utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] }) }
    all.merge(raw) { _, new in new }
    for (key, blob) in all where table {
        var st: OpaquePointer?
        #expect(sqlite3_prepare_v2(db, "INSERT INTO ItemTable VALUES (?, ?)", -1, &st, nil) == SQLITE_OK)
        sqlite3_bind_text(st, 1, key, -1, transient)
        _ = blob.withUnsafeBytes { sqlite3_bind_blob(st, 2, $0.baseAddress ?? UnsafeRawPointer(bitPattern: 1), Int32(blob.count), transient) }
        #expect(sqlite3_step(st) == SQLITE_DONE)
        sqlite3_finalize(st)
    }
    // The files as they are while the writer runs: everything still in the log.
    let db0 = local.appending(path: "localstorage.sqlite3")
    try FileManager.default.copyItem(atPath: path, toPath: db0.path)
    try FileManager.default.copyItem(atPath: path + "-wal", toPath: db0.path + "-wal")
    sqlite3_close(db)
    return db0
}

/// The localStorage text of each value, as the web UI wrote it (JSON.stringify, `language` raw).
private func json(_ value: Any) -> String {
    String(decoding: try! JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed]), as: UTF8.self)
}

/// Every key the native app reads, with a value that differs from its default.
private let everyKey: [String: String] = [
    "device": json("AppleUSBAudioEngine:Fiio:Q7:123:1"),
    "exclusive": json(false),
    "dopDevices": json(["AppleUSBAudioEngine:Fiio:Q7:123:1", 7]),
    "fades": json(false),
    "crossfade": json(3),
    "shuffle": json(true),
    "repeat": json("all"),
    "screen": json("library"),
    "lyrics": json(true),
    "npFace": json("signal"),
    "eqHintDismissed": json(["bt:airpods"]),
    "lib.view": json("tracks"),
    "lib.albumSort": json("year"),
    "lib.trackSort": json("duration"),
    "lib.trackAsc": json(false),
    "lib.hiResOnly": json(true),
    "lib.favOnly": json(true),
    "ratings": json(true),
    "lyricsOnline": json(true),
    "stream.service": json("tidal"),
    "stream.tab": json("playlists"),
    "language": "ru",
    "look": json("classic"),
    "dspByDevice": json([
        "AppleUSBAudioEngine:Fiio:Q7:123:1": ["name": "FiiO Q7", "settings": ["upsampleKhz": 192, "upsampleFilter": "linear", "upsampleTaps": 1_048_576, "crossfeed": "light", "level": "album"]],
        "BuiltInSpeakerDevice": ["name": "MacBook Pro Speakers", "settings": ["headroom": false]],
    ]),
    "someLaterKey": json(["kept": true]),
]

@MainActor
@Suite struct WebSettingsImportTests {
    // MARK: WebKit's own store

    @Test func readsTheStoreWebKitWrote() throws {
        let scratch = try Scratch()
        let reference = try referenceStore(in: scratch)
        let origin = try Data(contentsOf: reference.appending(path: "Default/JxsnQshmeq_L2kcMWWfDqVAknC3Kr5jW5r_4JGlG-xg/JxsnQshmeq_L2kcMWWfDqVAknC3Kr5jW5r_4JGlG-xg/origin"))
        let origins = try #require(WebSettingsImport.readOrigins(origin))
        #expect(origins == [.init(scheme: "tauri", host: "localhost", port: nil), .init(scheme: "tauri", host: "localhost", port: nil)])

        let db = try #require(WebSettingsImport.locate(in: [reference]))
        #expect(db.lastPathComponent == "localstorage.sqlite3")
        // WebKit left every write in the log: the database alone has no table yet.
        var bare: OpaquePointer?
        let alone = scratch.url.appending(path: "alone.sqlite3")
        try FileManager.default.copyItem(at: db, to: alone)
        sqlite3_open(alone.path, &bare)
        #expect(sqlite3_prepare_v2(bare, "SELECT * FROM ItemTable", -1, nil, nil) != SQLITE_OK)
        sqlite3_close(bare)

        let before = try FileManager.default.contentsOfDirectory(atPath: db.deletingLastPathComponent().path).sorted()
        let walBefore = try Data(contentsOf: URL(filePath: db.path + "-wal"))
        let local = try WebSettingsImport.read(db)
        #expect(local["language"] == "ru")
        #expect(local["screen"] == "\"library\"")
        #expect(local["dopDevices"] == "[\"a\",\"Зимние ✓ 🎧\"]")
        #expect(local.count == 7)
        // Read from a copy: nothing of WebKit's changed, no -shm made beside it.
        #expect(try FileManager.default.contentsOfDirectory(atPath: db.deletingLastPathComponent().path).sorted() == before)
        #expect(try Data(contentsOf: URL(filePath: db.path + "-wal")) == walBefore)

        let (values, dropped) = WebSettingsImport.map(local)
        #expect(dropped.isEmpty)
        #expect(values["language"] == .string("ru"))
        #expect(values["shuffle"] == .bool(true))
        #expect(values["crossfade"] == .number(2.5))
        #expect(values["lib.view"] == .string("tracks"))
        #expect(values["dopDevices"] == .array([.string("a"), .string("Зимние ✓ 🎧")]))
        let settings = UiSettings(values: values)
        #expect(settings.decoded("dspByDevice", as: [String: DspEntry].self)?["uid1"]?.settings.upsampleKhz == 192)
    }

    // MARK: Stores made here

    @Test func everyKeyReachesTheStores() async throws {
        let scratch = try Scratch()
        let general = scratch.url.appending(path: "WebsiteData/Default", directoryHint: .isDirectory)
        _ = try makeStore(in: general, name: "tauri", origin: originFile("tauri", "localhost"), items: everyKey)
        let file = scratch.url.appending(path: "data/ui-settings.json")
        let outcome = WebSettingsImport.runOnce(settings: file, folders: [scratch.url.appending(path: "WebsiteData")])
        guard case .imported(let keys, let dropped, _) = outcome else { Issue.record("\(outcome)"); return }
        #expect(dropped == ["look"])
        #expect(keys.count == everyKey.count - 1)

        let settings = UiSettings(file: file)
        #expect(settings["look"] == nil)
        #expect(settings["someLaterKey"] == .object(["kept": .bool(true)]))
        #expect(UiLocale.resolve(settings.string("language", UiLocale.auto), systemTags: ["en"]).code == "ru")
        #expect(settings.string("screen", "player") == "library")
        #expect(settings.bool("lyrics", false) && settings.string("npFace", "cover") == "signal")
        #expect(settings.string("stream.service", "qobuz") == "tidal")
        #expect(settings.string("stream.tab", "search") == "playlists")

        let backend = FakeBackend(scene: .none, platform: .mac)
        let api = PlayerApi(backend: backend)
        let player = PlayerStore(api: api, settings: settings, platform: .mac)
        #expect(player.shuffle && player.repeatMode == "all")
        #expect(player.selected == "AppleUSBAudioEngine:Fiio:Q7:123:1" && !player.exclusive)
        #expect(player.dopDevices == ["AppleUSBAudioEngine:Fiio:Q7:123:1"])
        #expect(!player.fades && player.crossfade == 3)
        #expect(player.eqHintDismissed == ["bt:airpods"])
        let q7 = player.dspOf("AppleUSBAudioEngine:Fiio:Q7:123:1")
        #expect(q7.upsampleKhz == 192 && q7.upsampleFilter == "linear" && q7.upsampleTaps == 1_048_576 && q7.crossfeed == "light" && q7.level == "album")
        #expect(!player.dspOf("BuiltInSpeakerDevice").headroom)
        #expect(player.dspOthers(earlier: "").map(\.name).contains("MacBook Pro Speakers"))

        let library = LibraryStore(api: api, settings: settings, player: player, strings: english)
        #expect(library.view == .tracks && library.albumSort == .year && library.trackSort == .duration && !library.trackAscending)
        #expect(library.hiResOnly && library.favOnly && library.ratingsShown)
        #expect(SettingsStore(api: api, settings: settings).lyricsOnline)

        let streaming = StreamingStore(api: api, settings: settings, player: player)
        #expect(streaming.service == "tidal" && streaming.tab == .playlists)
    }

    @Test func theTauriOriginIsPickedAmongOthers() throws {
        let scratch = try Scratch()
        let general = scratch.url.appending(path: "Default", directoryHint: .isDirectory)
        _ = try makeStore(in: general, name: "other", origin: originFile("https", "example.com", port: 8443), items: ["language": "de", "shuffle": json(false)])
        let mine = try makeStore(in: general, name: "tauri", origin: originFile("tauri", "localhost"), items: ["language": "uk"])
        // (The folder given may be the Default folder itself.)
        #expect(WebSettingsImport.locate(in: [general])?.resolvingSymlinksInPath().path == mine.resolvingSymlinksInPath().path)
        #expect(try WebSettingsImport.read(mine) == ["language": "uk"])
        #expect(WebSettingsImport.readOrigins(originFile("https", "example.com", port: 8443))?.first?.port == 8443)
    }

    @Test func aValueOfTheWrongShapeIsDroppedAlone() throws {
        let scratch = try Scratch()
        let general = scratch.url.appending(path: "Default", directoryHint: .isDirectory)
        let db = try makeStore(in: general, name: "tauri", origin: originFile("tauri", "localhost"), items: [
            "shuffle": json("yes"),
            "repeat": json("sometimes"),
            "crossfade": json(-2),
            "screen": "{",
            "lib.view": json("tracks"),
            "dopDevices": json("not a list"),
            "language": "xx",
            "dspByDevice": "{\"good\":{\"name\":\"Q7\",\"settings\":{\"dsdOut\":128}},\"bad\":{\"name\":\"X\",\"settings\":{\"upsampleKhz\":\"fast\"}},\"worse\":7}",
        ], raw: ["fades": Data([0x31, 0x00, 0x32])])
        let local = try WebSettingsImport.read(db)
        // (An odd-length blob is no UTF-16: that value alone is left out.)
        #expect(local["fades"] == nil && local.count == 8)
        let (values, dropped) = WebSettingsImport.map(local)
        #expect(dropped == ["crossfade", "dopDevices", "language", "repeat", "screen", "shuffle"])
        #expect(values["lib.view"] == .string("tracks"))
        guard case .object(let dsp)? = values["dspByDevice"] else { Issue.record("no dspByDevice"); return }
        #expect(Array(dsp.keys) == ["good"])
        #expect(UiSettings(values: values).decoded("dspByDevice", as: [String: DspEntry].self)?["good"]?.settings.dsdOut == 128)
    }

    @Test func aStoreWithoutItsTableStartsWithDefaults() throws {
        let scratch = try Scratch()
        let general = scratch.url.appending(path: "Default", directoryHint: .isDirectory)
        _ = try makeStore(in: general, name: "tauri", origin: originFile("tauri", "localhost"), items: [:], table: false)
        let file = scratch.url.appending(path: "ui-settings.json")
        let outcome = WebSettingsImport.runOnce(settings: file, folders: [general])
        guard case .failed(let why) = outcome else { Issue.record("\(outcome)"); return }
        #expect(why.contains("ItemTable"))
        // Written empty: the next start doesn't try again, and starts with the defaults.
        #expect(UiSettings(file: file).values.isEmpty)
        #expect(WebSettingsImport.runOnce(settings: file, folders: [general]) == .notNeeded)
    }

    @Test func aCorruptDatabaseStartsWithDefaults() throws {
        let scratch = try Scratch()
        let general = scratch.url.appending(path: "Default", directoryHint: .isDirectory)
        let db = try makeStore(in: general, name: "tauri", origin: originFile("tauri", "localhost"), items: ["shuffle": json(true)])
        try FileManager.default.removeItem(at: URL(filePath: db.path + "-wal"))
        try Data(repeating: 0x5A, count: 4096).write(to: db)
        let file = scratch.url.appending(path: "ui-settings.json")
        guard case .failed = WebSettingsImport.runOnce(settings: file, folders: [general]) else { Issue.record("not failed"); return }
        #expect(UiSettings(file: file).values.isEmpty)
    }

    @Test func anEmptyStoreAndNoStoreAtAll() throws {
        let scratch = try Scratch()
        let general = scratch.url.appending(path: "Default", directoryHint: .isDirectory)
        let file = scratch.url.appending(path: "a/ui-settings.json")
        #expect(WebSettingsImport.runOnce(settings: file, folders: [general]) == .nothing)
        #expect(UiSettings(file: file).values.isEmpty)

        _ = try makeStore(in: general, name: "tauri", origin: originFile("tauri", "localhost"), items: [:])
        let second = scratch.url.appending(path: "b/ui-settings.json")
        guard case .imported(let keys, _, _) = WebSettingsImport.runOnce(settings: second, folders: [general]) else { Issue.record("not imported"); return }
        #expect(keys.isEmpty)
    }

    @Test func onlyOnceAndNeverOverASettingsFile() throws {
        let scratch = try Scratch()
        let general = scratch.url.appending(path: "Default", directoryHint: .isDirectory)
        _ = try makeStore(in: general, name: "tauri", origin: originFile("tauri", "localhost"), items: ["shuffle": json(true)])
        let file = scratch.url.appending(path: "ui-settings.json")
        try Data("{\"shuffle\":false}".utf8).write(to: file)
        #expect(WebSettingsImport.runOnce(settings: file, folders: [general]) == .notNeeded)
        #expect(UiSettings(file: file)["shuffle"] == .bool(false))
    }

    @Test func theProcessingOfBeforePerOutputSettingsGoesToItsOutput() throws {
        let local = ["device": json("AppleUSBAudioEngine:Fiio:Q7:123:1"), "dsp": json(["upsampleKhz": 96, "eqPath": "/Users/x/eq.txt"]), "language": json("de")]
        let (values, dropped) = WebSettingsImport.map(local)
        #expect(dropped.isEmpty)
        // (A language that went through JSON.stringify reads as the code.)
        #expect(values["language"] == .string("de"))
        let settings = UiSettings(values: values)
        let player = PlayerStore(api: PlayerApi(backend: FakeBackend(scene: .none, platform: .mac)), settings: settings, platform: .mac)
        #expect(player.dspOf("AppleUSBAudioEngine:Fiio:Q7:123:1").upsampleKhz == 96)
    }

    @Test func whereTheAppsKeptIt() {
        let home = URL(filePath: "/Users/u", directoryHint: .isDirectory)
        #expect(WebSettingsImport.websiteDataFolders(home: home, identifier: "dev.local.hifi").map(\.path) == [
            "/Users/u/Library/WebKit/dev.local.hifi/WebsiteData", "/Users/u/Library/WebKit/WebsiteData",
        ])
    }
}
