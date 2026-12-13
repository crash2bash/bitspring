// The Rust core through the C door: it starts in a temporary folder, answers commands with the
// shapes apps/desktop/src/lib/api.ts describes, and sends its events to every subscriber.
//
// The core starts once per process, so every test here shares one (`Core.backend`), and none
// depends on another's changes. Nothing here plays: no command that opens an audio output is
// called (the Mac running the tests may be someone's listening room), and the user's own
// folders are never touched (crates/app-native/tests/door.rs keeps to the same rules).

import Foundation
import Testing

@testable import BitSpringCore
import BitSpringModel

@MainActor
enum Core {
    /// Folders of its own, under the temporary folder.
    /// Everything the core under test keeps or reads: its folders, and the silent music some
    /// tests make (`music`).
    nonisolated static let root = FileManager.default.temporaryDirectory.appending(path: "bitspring-core-tests-\(UUID().uuidString)")

    static let folders: CoreFolders = {
        func dir(_ name: String) -> URL {
            let url = root.appending(path: name, directoryHint: .isDirectory)
            try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }
        return CoreFolders(data: dir("data"), cache: dir("cache"), localData: dir("local"), documents: dir("documents"), downloads: dir("downloads"))
    }()

    static let backend: RustBackend = try! RustBackend.start(folders: folders, version: "9.8.7")
}

// The few answers the tests read, as api.ts has them.

struct LibraryStatus: Decodable {
    let folders: [String]
    let skipped: [String]
    let fixed: [String]
    let scanning: [Int]?
    let albums: Int
    let tracks: Int
    let failed: Int
    let revision: Int
}

struct Device: Decodable {
    let uid: String
    let key: String
    let name: String
    let transport: String
    let channels: Int
    let rates: [Double]
    let nominalRate: Double
    let isDefault: Bool
    let bitPerfectCapable: Bool
    let maxDop: Int?
    let network: Bool
    let model: String?
    let `protocol`: String?
}

/// The first event named `name` in `stream`, or nil after `seconds`.
func firstEvent(named name: String, in stream: AsyncStream<CoreEvent>, within seconds: Double = 10) async -> CoreEvent? {
    await withTaskGroup(of: CoreEvent?.self) { group in
        group.addTask {
            for await event in stream where event.name == name {
                return event
            }
            return nil
        }
        group.addTask {
            try? await Task.sleep(for: .seconds(seconds))
            return nil
        }
        let first = await group.next() ?? nil
        group.cancelAll()
        return first
    }
}

@Suite struct RustBackendTests {
    @Test func theSimpleQueriesAnswerAndDecode() async throws {
        let core = await Core.backend

        let library: LibraryStatus = try await core.call("library_status")
        // (The playlists' tests add a folder of silent files of their own, under the same root.)
        #expect(library.folders.allSatisfy { $0.hasPrefix(Core.root.path(percentEncoded: false)) }, "a fresh data folder has no music folders of the user's")

        let locales: [String] = try await core.call("system_locales")
        #expect(!locales.isEmpty)

        // `search: false`: no looking for network players, only the outputs this Mac has.
        let devices: [Device] = try await core.call("list_devices", ["search": false])
        #expect(devices.allSatisfy { !$0.uid.isEmpty })

        // A command answering null decodes into an optional.
        let cover: String? = try await core.call("cover_path", CoverPath(id: "0123abcd", small: false))
        #expect(cover == nil)
    }

    /// What Settings and the processing sheet read of the core, as api.ts has it. (The remote
    /// opens a port on this Mac for a moment, and closes it; nothing plays.)
    @Test func settingsAnswers() async throws {
        let core = await Core.backend
        struct Remote: Decodable { let enabled: Bool; let url: String?; let qr: String?; let error: String? }
        struct Update: Decodable { let enabled: Bool; let current: String }
        struct Loudness: Decodable { let analysed: Int; let tracks: Int; let running: [Int]?; let untagged: Int }
        // The native build has no updater: nothing about updates shows.
        let update: Update = try await core.call("update_check")
        #expect(!update.enabled && update.current == "9.8.7")
        let crash: String? = try await core.call("crash_report")
        #expect(crash == nil)
        let loudness: Loudness = try await core.call("loudness_status")
        #expect(loudness.tracks == 0 && loudness.running == nil)
        let off: Remote = try await core.call("remote_status")
        #expect(!off.enabled && off.url == nil)
        let on: Remote = try await core.call("remote_enable", ["enabled": true])
        #expect(on.enabled && on.error == nil)
        #expect(on.url?.hasPrefix("http://") == true)
        // The code as the qrcode crate writes it: what the app's QrCode reads.
        #expect(on.qr?.contains(#"viewBox="0 0 "#) == true)
        #expect(on.qr?.contains(##"<path fill="#000" d="M"##) == true)
        let renewed: Remote = try await core.call("remote_new_address")
        #expect(renewed.url != on.url)
        let closed: Remote = try await core.call("remote_enable", ["enabled": false])
        #expect(!closed.enabled && closed.url == nil)
        // A Bluetooth name the profiles know; a USB DAC is no headphones.
        let hint: String? = try await core.call("eq_suggest", ["name": "WH-1000XM4", "transport": "Bluetooth"])
        #expect(hint != nil)
        let none: String? = try await core.call("eq_suggest", ["name": "FiiO Q7", "transport": "Usb"])
        #expect(none == nil)
    }

    /// Bit-perfect mode and a settings backup's check, as the Apple apps send them. (With
    /// nothing playing, nothing restarts.)
    @Test func bitPerfectModeAndTheBackupsCheck() async throws {
        let api = PlayerApi(backend: await Core.backend)
        #expect(try await api.setBitPerfectOutputs(["coreaudio:Some DAC"]) == nil)
        #expect(try await api.setBitPerfectOutputs([], restart: false) == nil)
        #expect(try await api.storeReads("playlists.json", "[]"))
        #expect(try await !api.storeReads("playlists.json", "{}"))
        #expect(try await api.storeReads("eq.json", #"{"presets":[{"id":"x","name":"Flat","bands":[]}]}"#))
        #expect(try await !api.storeReads("eq.json", #"{"presets":[{"name":"No id"}]}"#))
        // A backup of the core's own folder, whatever it holds by now, reads back by its readers.
        let packed = try SettingsBackup.pack(dataDir: await Core.folders.data, version: "9.8.7")
        let backup = try #require(SettingsBackup.read(packed))
        for (name, text) in backup.files {
            guard let text, SettingsBackup.coreStores.contains(name) else { continue }
            #expect(try await api.storeReads(name, text), "\(name)")
        }
    }

    struct CoverPath: Encodable {
        let id: String
        let small: Bool
    }

    @Test func anUnknownCommandIsAnErrorOfCodeOther() async throws {
        let core = await Core.backend
        let error = await #expect(throws: CoreError.self) {
            try await core.call("no_such_command")
        }
        #expect(error?.code == "other")
        #expect(error?.message?.contains("no_such_command") == true)
    }

    struct Queue: Encodable {
        let paths: String
        let index: Int
        let rev: Int
    }

    @Test func argumentsThatDontFitAreErrors() async throws {
        let core = await Core.backend

        let wrongType = await #expect(throws: CoreError.self) {
            try await core.call("set_queue", Queue(paths: "not a list", index: 0, rev: 0))
        }
        #expect(wrongType?.code == "other")
        #expect(wrongType?.message?.contains("`paths`") == true, "\(String(describing: wrongType))")

        let missing = await #expect(throws: CoreError.self) {
            try await core.call("set_queue", ["index": 0, "rev": 0])
        }
        #expect(missing?.message == "command set_queue missing required key paths")

        let notJSON = await #expect(throws: CoreError.self) {
            _ = try await core.invoke("status", argsJSON: "{not json")
        }
        #expect(notJSON?.code == "other")

        // An error of the command itself comes with the engine's code, as in the web UI.
        let notFound = await #expect(throws: CoreError.self) {
            try await core.call("playlist_get", ["id": "no such playlist"])
        }
        #expect(notFound?.code.isEmpty == false)
    }

    @Test func tenCallsAtOnceAllAnswer() async throws {
        let core = await Core.backend
        let answered = try await withThrowingTaskGroup(of: Int.self) { group in
            for i in 0..<10 {
                group.addTask {
                    if i.isMultiple(of: 2) {
                        let status: LibraryStatus = try await core.call("library_status")
                        return status.tracks
                    } else {
                        let locales: [String] = try await core.call("system_locales")
                        return locales.count
                    }
                }
            }
            var count = 0
            for try await _ in group {
                count += 1
            }
            return count
        }
        #expect(answered == 10)
    }

    @Test @MainActor func aSecondStartIsAnError() throws {
        _ = Core.backend
        let error = #expect(throws: CoreError.self) {
            try RustBackend.start(folders: Core.folders, version: "0")
        }
        #expect(error?.code == "other")
    }

    @Test func everySubscriberGetsEveryEvent() async throws {
        let core = await Core.backend
        let first = core.events
        let second = core.events
        async let one = firstEvent(named: "library", in: first)
        async let two = firstEvent(named: "library", in: second)

        // A scan of no folders at all: it starts and ends, and says so with `library` events.
        let _: LibraryStatus = try await core.call("library_rescan")

        let (a, b) = await (one, two)
        #expect(a != nil, "the first subscriber got the `library` event")
        #expect(b != nil, "the second subscriber got the `library` event")
        #expect(a?.payloadJSON == "null")
    }
}

@Suite struct CoreErrorTests {
    @Test func anErrorObjectKeepsItsCodeAndFields() throws {
        let error = CoreError(json: Data(#"{"code":"rateStuck","khz":96,"current":44.1}"#.utf8))
        #expect(error.code == "rateStuck")
        #expect(error.message == nil)
        #expect(error.field("khz", as: Double.self) == 96)
        #expect(error.field("current", as: Double.self) == 44.1)
        #expect(error.field("device", as: String.self) == nil)
    }

    @Test func plainTextIsCodeOther() throws {
        let error = CoreError(json: Data(#""the file is gone""#.utf8))
        #expect(error.code == "other")
        #expect(error.message == "the file is gone")
        #expect(error.field("message", as: String.self) == "the file is gone", "kept as an error object")

        let garbage = CoreError(json: Data("not json".utf8))
        #expect(garbage.code == "other")
        #expect(garbage.message == "not json")
    }
}

@Suite struct CoreFoldersTests {
    @Test func theWebsiteMacAppsFoldersAreInTheUsersLibrary() {
        let home = URL(filePath: "/Users/someone", directoryHint: .isDirectory)
        let f = CoreFolders.standard(bundleIdentifier: CoreFolders.websiteMacIdentifier, home: home)
        #expect(f.data.path(percentEncoded: false) == "/Users/someone/Library/Application Support/dev.local.hifi/")
        #expect(f.cache.path(percentEncoded: false) == "/Users/someone/Library/Caches/dev.local.hifi/")
        #expect(f.localData == f.data)
        #expect(f.documents?.path(percentEncoded: false) == "/Users/someone/Documents/")
        #expect(f.downloads?.path(percentEncoded: false) == "/Users/someone/Downloads/")
    }

    @Test func aSandboxedAppsFoldersAreInItsContainer() {
        let home = URL(filePath: "/Users/someone/Library/Containers/app.bitspring.player/Data", directoryHint: .isDirectory)
        let f = CoreFolders.standard(bundleIdentifier: CoreFolders.storeIdentifier, home: home)
        #expect(f.data.path(percentEncoded: false) == "/Users/someone/Library/Containers/app.bitspring.player/Data/Library/Application Support/app.bitspring.player/")
        #expect(f.cache.path(percentEncoded: false) == "/Users/someone/Library/Containers/app.bitspring.player/Data/Library/Caches/app.bitspring.player/")
        #expect(f.documents?.path(percentEncoded: false) == "/Users/someone/Library/Containers/app.bitspring.player/Data/Documents/")
    }
}
