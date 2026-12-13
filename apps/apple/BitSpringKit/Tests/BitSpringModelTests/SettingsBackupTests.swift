// Every setting in one file, and back on another Mac or iPhone or after a reinstall (Android's
// SettingsBackupTest.kt, case for case, in the core's data folder as the Apple apps have it), and
// the Apple apps' own: which library folders a Mac or an iPhone takes from a backup, files that
// come back as they went, a backup from Android.

import Foundation
import Testing

@testable import BitSpringModel

private func folder() -> URL {
    let d = FileManager.default.temporaryDirectory.appending(path: "backup-\(UUID().uuidString)", directoryHint: .isDirectory)
    try! FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    return d
}

private func write(_ d: URL, _ name: String, _ text: String) {
    let file = d.appending(path: name)
    try! FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try! Data(text.utf8).write(to: file)
}

private func text(_ d: URL, _ name: String) -> String? {
    try? String(contentsOf: d.appending(path: name), encoding: .utf8)
}

private func exists(_ d: URL, _ name: String) -> Bool {
    FileManager.default.fileExists(atPath: d.appending(path: name).path)
}

/// A Mac's data folder, as the core and the app keep it.
private func mac() -> URL {
    let d = folder()
    write(d, "ui-settings.json", #"{"language":"ru","exclusive":true,"dspByDevice":{"usb:1":{"settings":{"headroom":true}}}}"#)
    write(d, "eq.json", #"{"presets":[{"id":"a","name":"HD 600","preamp":-2.0,"bands":[]}]}"#)
    write(d, "playlists.json", #"[{"id":"p1","name":"Road","created":1,"updated":2,"entries":[]}]"#)
    write(d, "library.json", #"{"folders":["/Users/me/Music","/Volumes/NAS/Hi-Res"],"tracks":[{"path":"/x.flac","title":"{\"}"}],"bookmarks":{"/Users/me/Music":"Ym9vaw=="},"skipped":["/Users/me/Music/Podcasts"]}"#)
    // Not in a backup: what holds sign-ins, and what the app measured.
    write(d, "network.json", #"{"smb":[{"host":"nas"}]}"#)
    write(d, "loudness.json", "{}")
    return d
}

@Suite struct SettingsBackupTests {
    @Test func aBackupHoldsTheSettingsNotTheSecretsNorTheIndex() throws {
        let packed = try SettingsBackup.pack(dataDir: mac(), version: "0.30.2")
        let top = try JSONDecoder().decode(JSONValue.self, from: Data(packed.utf8))
        guard case .object(let o) = top, case .object(let files)? = o["files"] else { Issue.record("not an object"); return }
        #expect(Set(files.keys) == ["ui-settings.json", "eq.json", "playlists.json"])
        #expect(o["format"] == .string("bitspring-settings"))
        #expect(o["version"] == .number(1))
        #expect(!packed.contains("network.json"))
        #expect(!packed.contains("/x.flac"))
        let back = try #require(SettingsBackup.read(packed))
        #expect(back.app == "0.30.2")
        #expect(back.folders == ["/Users/me/Music", "/Volumes/NAS/Hi-Res"])
        #expect(back.skipped == ["/Users/me/Music/Podcasts"])
    }

    @Test func restoringWaitsForTheNextStartThenPutsItAllInPlace() throws {
        let src = mac()
        let packed = try SettingsBackup.pack(dataDir: src, version: "0.30.2")
        // A new Mac: its own library index, no EQ yet.
        let fresh = folder()
        let index = #"{"folders":["/Users/me/Music"],"tracks":[{"path":"/y.flac"}],"bookmarks":{}}"#
        write(fresh, "library.json", index)
        try SettingsBackup.stage(dataDir: fresh, text: packed)
        #expect(!exists(fresh, "eq.json"))

        #expect(try SettingsBackup.applyStaged(dataDir: fresh, folders: .any))
        #expect(!exists(fresh, SettingsBackup.staged))
        // Each file as it went: the very text the core wrote (its numbers too, "-2.0").
        #expect(text(fresh, "eq.json") == text(src, "eq.json"))
        #expect(text(fresh, "ui-settings.json") == text(src, "ui-settings.json"))
        #expect(text(fresh, "playlists.json") == text(src, "playlists.json"))
        // The folder lists wait for the core; this Mac's own index isn't touched.
        #expect(text(fresh, "library.json") == index)
        let lists = try JSONDecoder().decode([String: [String]].self, from: Data(try #require(text(fresh, SettingsBackup.libraryRestore)).utf8))
        #expect(lists["folders"]?.count == 2)
        #expect(lists["skipped"] == ["/Users/me/Music/Podcasts"])
        // Once only.
        #expect(try !SettingsBackup.applyStaged(dataDir: fresh, folders: .any))
    }

    @Test func whatTheBackedUpDeviceHadNoneOfGoes() throws {
        // Saved on a Mac that never made a playlist, restored on one with playlists.
        let src = mac()
        try FileManager.default.removeItem(at: src.appending(path: "playlists.json"))
        let packed = try SettingsBackup.pack(dataDir: src, version: "0.30.2")
        let dest = mac()
        try SettingsBackup.stage(dataDir: dest, text: packed)
        try SettingsBackup.applyStaged(dataDir: dest, folders: .any)
        #expect(!exists(dest, "playlists.json"))
    }

    @Test func aStoreThatCantBeReadFailsTheBackup() {
        let d = mac()
        write(d, "eq.json", "{broken")
        #expect(throws: SettingsBackup.Failure.self) { try SettingsBackup.pack(dataDir: d, version: "0.30.2") }
        // Nor an index that can't be.
        let e = mac()
        write(e, "library.json", #"{"folders":["/a"#)
        #expect(throws: SettingsBackup.Failure.self) { try SettingsBackup.pack(dataDir: e, version: "0.30.2") }
    }

    @Test func otherFilesAreNotBackups() throws {
        #expect(SettingsBackup.read(#"{"format":"hifi-eq","presets":[]}"#) == nil)
        #expect(SettingsBackup.read("not json") == nil)
        #expect(SettingsBackup.read(#"{"format":"bitspring-settings","version":99,"files":{}}"#) == nil)
        // A part of the wrong shape: nothing of it is taken.
        #expect(SettingsBackup.read(#"{"format":"bitspring-settings","version":1,"files":{"playlists.json":{"lists":[]}}}"#) == nil)
        #expect(SettingsBackup.read(#"{"format":"bitspring-settings","version":1,"files":{"ui-settings.json":[]}}"#) == nil)
        #expect(SettingsBackup.read(#"{"format":"bitspring-settings","version":1,"library":{"folders":[1]}}"#) == nil)
        // A playlist or a preset its reader can't take.
        #expect(SettingsBackup.read(#"{"format":"bitspring-settings","version":1,"files":{"playlists.json":[{}]}}"#) == nil)
        #expect(SettingsBackup.read(#"{"format":"bitspring-settings","version":1,"files":{"playlists.json":[{"id":"p","name":"N","entries":[]}]}}"#) == nil)
        #expect(SettingsBackup.read(#"{"format":"bitspring-settings","version":1,"files":{"eq.json":{"presets":[{"id":"a"}]}}}"#) == nil)
        // Only folders as a computer or a phone names them.
        let lists = try #require(SettingsBackup.read(#"{"format":"bitspring-settings","version":1,"library":{"folders":["/","Music","/Users/me/Music","/Users/me/../..","/a/./b"]}}"#))
        #expect(lists.folders == ["/Users/me/Music"])
        // A wrong closing bracket, or something after the end: the member scanner would pass
        // over either.
        #expect(SettingsBackup.read(#"{"format":"bitspring-settings","version":1,"files":{"eq.json":{"presets":[]}}]"#) == nil)
        #expect(SettingsBackup.read(#"{"format":"bitspring-settings","version":1,"files":{"eq.json":{"presets":[]}}} {"#) == nil)
        #expect(SettingsBackup.read(#"{"format":"bitspring-settings","version":1,"files":{"eq.json":{"presets":[}}}"#) == nil)
        // Files it doesn't know are left out (a newer app's, or put in by hand).
        let b = try #require(SettingsBackup.read(#"{"format":"bitspring-settings","version":1,"files":{"network.json":{"smb":[]},"eq.json":{"presets":[]}}}"#))
        #expect(Set(b.files.keys) == ["eq.json"])
        #expect(b.folders == nil)
        #expect(try #require(SettingsBackup.read(#"{"format":"bitspring-settings","version":1}"#)).isEmpty)
    }

    @Test func aRestoreThatCantBeWrittenWholeChangesNothing() throws {
        let src = mac()
        write(src, "eq.json", #"{"presets":[{"id":"b","name":"HE-1"}]}"#)
        let packed = try SettingsBackup.pack(dataDir: src, version: "0.30.2")
        let d = mac()
        let eq = text(d, "eq.json")
        let playlists = text(d, "playlists.json")
        try SettingsBackup.stage(dataDir: d, text: packed)
        // The playlists can't be written (as on a full disk): the EQ, written before them, isn't put in place either.
        try FileManager.default.createDirectory(at: d.appending(path: "playlists.json.restore-tmp"), withIntermediateDirectories: true)
        #expect(throws: (any Error).self) { try SettingsBackup.applyStaged(dataDir: d, folders: .any) }
        #expect(text(d, "eq.json") == eq)
        #expect(text(d, "playlists.json") == playlists)
        #expect(!exists(d, "eq.json.restore-tmp"))
        #expect(!exists(d, SettingsBackup.libraryRestore))
        // Not tried again at the next start, over what is changed meanwhile.
        #expect(!exists(d, SettingsBackup.staged))
    }

    @Test func aRestoreThatStopsHalfWayInPlacePutsBackWhatWasThere() throws {
        let src = mac()
        write(src, "eq.json", #"{"presets":[{"id":"b","name":"HE-1"}]}"#)
        let packed = try SettingsBackup.pack(dataDir: src, version: "0.30.2")
        let d = mac()
        let ui = text(d, "ui-settings.json")
        let eq = text(d, "eq.json")
        let playlists = text(d, "playlists.json")
        try SettingsBackup.stage(dataDir: d, text: packed)
        // The settings and the EQ go aside, then the playlists can't: what went aside comes back.
        try FileManager.default.createDirectory(at: d.appending(path: "playlists.json.restore-old/x"), withIntermediateDirectories: true)
        #expect(throws: SettingsBackup.Failure.self) { try SettingsBackup.applyStaged(dataDir: d, folders: .any) }
        #expect(text(d, "ui-settings.json") == ui)
        #expect(text(d, "eq.json") == eq)
        #expect(text(d, "playlists.json") == playlists)
        #expect(!exists(d, "eq.json.restore-tmp"))
        #expect(!exists(d, "eq.json.restore-old"))
        #expect(!exists(d, SettingsBackup.libraryRestore))
    }

    @Test func settingsTooBigAreRefusedBeforeTheyAreRead() throws {
        let d = mac()
        let handle = try FileHandle(forWritingTo: d.appending(path: "playlists.json"))
        try handle.truncate(atOffset: UInt64(SettingsBackup.maxBytes + 1))
        try handle.close()
        do {
            _ = try SettingsBackup.pack(dataDir: d, version: "0.30.2")
            Issue.record("packed")
        } catch {
            #expect("\(error)".contains("too big"))
        }
        // And a file that big isn't read as a backup.
        #expect(throws: SettingsBackup.Failure.self) { try SettingsBackup.readFile(d.appending(path: "playlists.json")) }
    }

    @Test func aDamagedStagedFileChangesNothing() throws {
        let d = mac()
        let before = text(d, "eq.json")
        write(d, SettingsBackup.staged, "{broken")
        #expect(try !SettingsBackup.applyStaged(dataDir: d, folders: .any))
        #expect(text(d, "eq.json") == before)
        #expect(!exists(d, SettingsBackup.staged))
        #expect(!exists(d, SettingsBackup.libraryRestore))
    }

    // MARK: The Apple apps' own

    private func restoredLists(_ packed: String, into d: URL, _ rule: SettingsBackup.FolderRule, here: Set<String> = []) throws -> [String: [String]]? {
        try SettingsBackup.stage(dataDir: d, text: packed)
        try SettingsBackup.applyStaged(dataDir: d, folders: rule) { here.contains($0) }
        guard let t = text(d, SettingsBackup.libraryRestore) else { return nil }
        return try JSONDecoder().decode([String: [String]].self, from: Data(t.utf8))
    }

    @Test func aMacTakesItsOwnFoldersAndItsDrives() throws {
        let packed = try SettingsBackup.pack(dataDir: mac(), version: "0.30.2")
        // The home folder is here; the NAS is a drive, unplugged now maybe.
        let lists = try #require(try restoredLists(packed, into: folder(), .mac, here: ["/Users/me/Music"]))
        #expect(lists["folders"] == ["/Users/me/Music", "/Volumes/NAS/Hi-Res"])
        #expect(lists["skipped"] == ["/Users/me/Music/Podcasts"])
        // Another Mac's home folder isn't here: only the drive, and nothing skipped in what is left out.
        let other = try #require(try restoredLists(packed, into: folder(), .mac))
        #expect(other["folders"] == ["/Volumes/NAS/Hi-Res"])
        #expect(other["skipped"] == [])
    }

    @Test func aPhonesFoldersLeaveAMacsLibraryAsItIs() throws {
        // A backup from Android: its storages mean nothing on a Mac.
        let android = #"{"format":"bitspring-settings","version":1,"app":"0.30.2","files":{"ui-settings.json":{"language":"de"},"eq.json":null,"playlists.json":null},"library":{"folders":["/storage/emulated/0","/storage/1234-ABCD/Hi-Res"],"skipped":["/storage/emulated/0/Podcasts"]}}"#
        let d = folder()
        #expect(try restoredLists(android, into: d, .mac) == nil)
        // The settings come all the same.
        #expect(text(d, "ui-settings.json") == #"{"language":"de"}"#)
    }

    @Test func anotherSystemsFoldersLeaveTheListsAsTheyAre() throws {
        // Windows names its folders by drive: not one of them is a Mac's or an iPhone's.
        let windows = #"{"format":"bitspring-settings","version":1,"app":"0.30.2","files":{},"library":{"folders":["D:\\Music"],"skipped":["D:\\Music\\Podcasts"]}}"#
        let backup = try #require(SettingsBackup.read(windows))
        #expect(backup.folders == [] && backup.named == 1)
        #expect(try restoredLists(windows, into: folder(), .mac, here: ["/Users/me/Music"]) == nil)
        #expect(try restoredLists(windows, into: folder(), .any) == nil)
        #expect(try restoredLists(windows, into: folder(), .phone) == nil)
        // Android's storages: folders as a Mac names them, but none here.
        let android = #"{"format":"bitspring-settings","version":1,"app":"0.30.2","files":{},"library":{"folders":["/storage/emulated/0/Music"],"skipped":[]}}"#
        #expect(try restoredLists(android, into: folder(), .mac) == nil)
        // A library that was empty empties this one's.
        let empty = #"{"format":"bitspring-settings","version":1,"app":"0.30.2","files":{},"library":{"folders":[],"skipped":[]}}"#
        #expect(try restoredLists(empty, into: folder(), .mac) == ["folders": [], "skipped": []])
        #expect(try restoredLists(empty, into: folder(), .phone) == ["folders": [], "skipped": []])
    }

    @Test func settingsTheBackupHadNoneOfAreEmptiedNotRemoved() throws {
        // With no ui-settings.json the next start would take itself for a first one, and take
        // the web UI's old settings over.
        let d = mac()
        let backup = #"{"format":"bitspring-settings","version":1,"app":"0.30.2","files":{"ui-settings.json":null,"eq.json":null}}"#
        try SettingsBackup.stage(dataDir: d, text: backup)
        #expect(try SettingsBackup.applyStaged(dataDir: d, folders: .any))
        #expect(text(d, "ui-settings.json") == "{}")
        #expect(!exists(d, "eq.json"))
    }

    @Test func theSandboxedMacTakesOnlyFoldersItHasOpened() throws {
        let packed = try SettingsBackup.pack(dataDir: mac(), version: "0.30.2")
        // This Mac's library has opened the home folder before (its bookmark), never the NAS.
        let d = folder()
        write(d, "library.json", #"{"folders":["/Users/me/Music"],"tracks":[],"bookmarks":{"/Users/me/Music":"Ym9vaw=="}}"#)
        let lists = try #require(try restoredLists(packed, into: d, .macSandboxed, here: ["/Users/me/Music", "/Volumes/NAS/Hi-Res"]))
        #expect(lists["folders"] == ["/Users/me/Music"])
        #expect(lists["skipped"] == ["/Users/me/Music/Podcasts"])
        // None opened: the lists stay as they are.
        #expect(try restoredLists(packed, into: folder(), .macSandboxed) == nil)
    }

    @Test func anIPhoneTakesOnlyAnIPhonesSkippedFolders() throws {
        let docs = "/private/var/mobile/Containers/Data/Application/1F2E/Documents"
        let iphone = #"{"format":"bitspring-settings","version":1,"app":"0.30.2","files":{},"library":{"folders":["\#(docs)"],"skipped":["\#(docs)/Podcasts","/Users/me/Old"]}}"#
        let lists = try #require(try restoredLists(iphone, into: folder(), .phone))
        // (The core puts this app's own folder in place of the folders, and moves the skipped ones into it.)
        #expect(lists["folders"] == [])
        #expect(lists["skipped"] == ["\(docs)/Podcasts"])
        // A Mac's backup: the iPhone's lists stay as they are.
        let fromMac = try SettingsBackup.pack(dataDir: mac(), version: "0.30.2")
        #expect(try restoredLists(fromMac, into: folder(), .phone) == nil)
    }

    @Test func membersAreFoundWithoutReadingTheRest() throws {
        let data = Data(#" { "tracks" : [{"t":"}],\"{"}, {"n": [1, {"x": "]"}]}], "folders":["/a", "/b"],"n":-1.50e3, "s":"x,y", "skipped" : [ ] } "#.utf8)
        let found = try JSONMembers.read(["folders", "skipped", "n", "s", "none"], from: data)
        #expect(String(decoding: try #require(found["folders"]), as: UTF8.self) == #"["/a", "/b"]"#)
        #expect(try JSONDecoder().decode([String].self, from: try #require(found["skipped"])) == [])
        #expect(String(decoding: try #require(found["n"]), as: UTF8.self) == "-1.50e3")
        #expect(String(decoding: try #require(found["s"]), as: UTF8.self) == #""x,y""#)
        #expect(found["tracks"] == nil && found["none"] == nil)
        #expect(throws: (any Error).self) { try JSONMembers.read(["a"], from: Data(#"{"a":[1,2"#.utf8)) }
        #expect(throws: (any Error).self) { try JSONMembers.read(["a"], from: Data("[1]".utf8)) }
    }
}
