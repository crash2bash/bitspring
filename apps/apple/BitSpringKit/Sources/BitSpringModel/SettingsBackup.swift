import Foundation

/// All of the user's settings as one file they keep where they like, and back (Android's
/// core/SettingsBackup.kt, rule for rule, in the same file format: a backup saved on a phone
/// restores on a Mac, and the other way round).
///
/// What it holds: the app's settings (`ui-settings.json`: the language, the processing of each
/// output, the outputs in Bit-perfect mode...), the EQ presets (`eq.json`), the playlists
/// (`playlists.json`) and the library's folders, added and skipped (from `library.json`, without
/// its index of the tracks: the library scans them again). All four in the core's data folder
/// (``CoreFolders/data``). Never the passwords and sign-ins (the Keychain), nor what the app only
/// measured or found (loudness, quality, rip checks): those are made again.
///
/// Each file goes into the backup as the very text it has, and comes out of it the same: what
/// the core wrote is what it reads again, numbers and all.
///
/// Restoring goes through the next start: ``stage(dataDir:text:)`` leaves the file beside the
/// settings, and ``applyStaged(dataDir:folders:exists:)`` puts it in place at the start, before
/// the core or the screens read anything, so nothing still running can write its old settings
/// over it.
public enum SettingsBackup {
    public static let format = "bitspring-settings"
    public static let version = 1

    /// Bigger than a backup is let be: the same bound on saving it and on reading it back.
    public static let maxBytes = 16 << 20

    /// Waits beside the settings for the next start.
    public static let staged = "settings-restore.json"

    /// Beside the library's index: the backup's folder lists, for the core's next load to take
    /// in place of its own (library.rs `Restore`), the index of tracks left as it is.
    public static let libraryRestore = "library-restore.json"

    /// The files a backup holds whole, in the order they are put in place.
    static let fileNames = [uiSettings, "eq.json", "playlists.json"]

    /// ``UiSettings``'s file (its own name is the main actor's).
    static let uiSettings = "ui-settings.json"

    /// The files of a backup that the core reads itself, to be checked by its own readers
    /// (``PlayerStore/backupReads(_:)``).
    public static let coreStores: Set<String> = ["eq.json", "playlists.json"]

    private static let library = "library.json"

    /// Why a backup couldn't be made or put in place, in a few words (shown after "Couldn't do it:").
    public struct Failure: Error, CustomStringConvertible, Sendable {
        public let description: String

        public init(_ description: String) {
            self.description = description
        }
    }

    /// What a backup file holds, read: each file's text by name (nil: the backup had none of it,
    /// so there is none after a restore either; a name not there: the backup says nothing of
    /// it), and the library's `folders` and `skipped` (folders nil: the backup has no library).
    public struct Backup: Sendable, Hashable {
        public let app: String
        public let files: [String: String?]
        public let folders: [String]?
        public let skipped: [String]
        /// How many folders the backup's list named, those of another system (`D:\Music`, a
        /// relative path) counted: a list that named some, none of them usable here, leaves this
        /// device's lists as they are; only a list that was empty empties them.
        public let named: Int

        public init(app: String, files: [String: String?], folders: [String]?, skipped: [String], named: Int? = nil) {
            self.app = app
            self.files = files
            self.folders = folders
            self.skipped = skipped
            self.named = named ?? folders?.count ?? 0
        }

        /// Nothing in it (a file of this format with no settings).
        public var isEmpty: Bool { files.values.allSatisfy { $0 == nil } && folders == nil }
    }

    // MARK: Saving

    /// The backup of what is in `dataDir` (the core's data folder) now, by `version` of the
    /// app. Throws when a file that is there can't be read, or the whole is too big to read
    /// back: a backup that leaves something out mustn't be taken for a whole one.
    public static func pack(dataDir: URL, version: String) throws -> String {
        let fm = FileManager.default
        // (Before any is read: a store far too big mustn't be held whole to find that out.)
        let sizes = fileNames.map { (try? fm.attributesOfItem(atPath: dataDir.appending(path: $0).path)[.size] as? Int) ?? 0 }
        if sizes.reduce(0, +) > maxBytes { throw Failure("the settings are too big for one file") }
        var files: [String] = []
        for name in fileNames {
            let file = dataDir.appending(path: name)
            guard fm.fileExists(atPath: file.path) else {
                files.append("\(quoted(name)):null")
                continue
            }
            let data: Data
            let value: JSONValue
            do {
                data = try Data(contentsOf: file)
                value = try JSONDecoder().decode(JSONValue.self, from: data)
            } catch {
                throw Failure("\(name) can't be read: \(error.localizedDescription)")
            }
            guard fits(name, value) else { throw Failure("\(name) is not what it should be") }
            files.append("\(quoted(name)):\(String(decoding: data, as: UTF8.self))")
        }
        let lists = try readLists(dataDir.appending(path: library))
        let text = """
        {"format":\(quoted(format)),"version":\(Self.version),"app":\(quoted(version)),\
        "files":{\(files.joined(separator: ","))},\
        "library":{"folders":\(quoted(lists?.folders ?? [])),"skipped":\(quoted(lists?.skipped ?? []))}}
        """
        if text.utf8.count > maxBytes { throw Failure("the settings are too big for one file") }
        return text
    }

    // MARK: Reading

    /// `text` as a backup; nil when it is not one (another file picked, a newer format, or a
    /// part of it not what it should be: nothing of such a file is put in place).
    public static func read(_ text: String) -> Backup? {
        let data = Data(text.utf8)
        // The whole of it JSON first: the member scanner below keeps the members' own bytes, but
        // doesn't check what it passes over (a wrong closing bracket, something after the end).
        guard (try? JSONSerialization.jsonObject(with: data)) is [String: Any] else { return nil }
        guard let top = try? JSONMembers.read(["format", "version", "app", "files", "library"], from: data) else { return nil }
        guard case .string(let f)? = value(top["format"]), f == format else { return nil }
        guard case .number(let v)? = value(top["version"]), v == v.rounded(), v <= Double(Self.version) else { return nil }
        var files: [String: String?] = [:]
        // (Files it doesn't know are left out: a newer app's, or put in by hand. Not an
        // object at all: none.)
        if let raw = top["files"], let parts = try? JSONMembers.read(Set(fileNames), from: raw) {
            for (name, part) in parts {
                guard let v = value(part) else { return nil }
                if v == .null {
                    files[name] = .some(nil)
                } else if fits(name, v) {
                    files[name] = .some(String(decoding: part, as: UTF8.self))
                } else {
                    return nil
                }
            }
        }
        var folders: [String]?
        var named = 0
        var skipped: [String] = []
        if let raw = top["library"] {
            guard case .object(let lib)? = value(raw), let all = strings(lib["folders"]) else { return nil }
            // (Only folders as a computer or a phone names them: a hand-edited "/" or "Music"
            // would be walked at every start, or mean nothing.)
            folders = all.filter(isFolder)
            named = all.count
            if let s = lib["skipped"] {
                guard let list = strings(s) else { return nil }
                skipped = list
            }
        }
        var app = ""
        if case .string(let a)? = value(top["app"]) { app = a }
        return Backup(app: app, files: files, folders: folders, skipped: skipped, named: named)
    }

    /// The text of the backup file at `url`, refused when it is bigger than a backup is let be
    /// (before it is read: a film picked by mistake mustn't be read whole to find that out).
    public static func readFile(_ url: URL) throws -> String {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        if size > maxBytes { throw Failure("the file is too big for a settings backup") }
        let data = try Data(contentsOf: url)
        if data.count > maxBytes { throw Failure("the file is too big for a settings backup") }
        return String(decoding: data, as: UTF8.self)
    }

    /// An absolute folder, not the root, with no "." or ".." in it.
    static func isFolder(_ path: String) -> Bool {
        let parts = FolderPlace.parts(path)
        return path.hasPrefix("/") && !parts.isEmpty && !parts.contains(".") && !parts.contains("..")
    }

    // MARK: Restoring

    /// Leave `text` (a backup ``read(_:)`` took) in `dataDir` for the next start to put in place.
    public static func stage(dataDir: URL, text: String) throws {
        try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: dataDir.appending(path: staged), options: .atomic)
    }

    /// Which of a backup's library folders this device takes.
    public enum FolderRule: Sendable {
        /// The iPhone: the library is the app's own folder (Files › BitSpring), the only one the
        /// core keeps there, so a backup's folders don't apply. Its skipped folders do where
        /// they are inside an iPhone app's own folder (the core moves those into this app's, as
        /// it does after an update moved the app); a backup with no iPhone's folder in it
        /// (another computer's, a phone's) leaves the lists as they are.
        case phone
        /// A Mac: the folders that are here, and those on a drive (`/Volumes/…`) that may be
        /// unplugged now. Another computer's, or a phone's, are left out.
        case mac
        /// The Mac App Store's build, in the sandbox: only the folders this Mac's library has
        /// already opened (it holds their bookmarks, library.json's `bookmarks`): any other the
        /// sandbox keeps the app out of until it is added again from the open panel.
        case macSandboxed
        /// Every folder the backup names (tests).
        case any

        /// This build's rule.
        public static var current: FolderRule {
            #if os(macOS)
            ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] == nil ? .mac : .macSandboxed
            #else
            .phone
            #endif
        }
    }

    /// At start, before anything reads the settings: the backup ``stage(dataDir:text:)`` left,
    /// put in place (a file it had none of goes). The library's folder lists wait for the core
    /// (``libraryRestore``), as many of them as `rule` takes; where it takes no folder of those
    /// the backup has, the lists stay as they are. All of it or none: every file is written
    /// beside its place first, and only when all are there do they take their places (a full
    /// disk leaves the settings as they were, not half restored). The staged file goes either
    /// way: one that can't be read or put in place is let go, not tried again over what the
    /// user changes after. True when settings were restored; throws when they couldn't be.
    /// (`exists`: whether a folder is on this Mac, for ``FolderRule/mac``.)
    @discardableResult
    public static func applyStaged(dataDir: URL, folders rule: FolderRule, exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) throws -> Bool {
        let stagedFile = dataDir.appending(path: staged)
        guard FileManager.default.fileExists(atPath: stagedFile.path) else { return false }
        defer { try? FileManager.default.removeItem(at: stagedFile) }
        guard let text = try? String(contentsOf: stagedFile, encoding: .utf8), let backup = read(text) else { return false }
        // Each file's place and what goes there (nil: it goes).
        var writes: [(file: URL, text: String?)] = []
        for name in fileNames {
            guard let text = backup.files[name] else { continue }
            // The app's own settings are never taken away, only emptied: with no file, the next
            // start would take itself for a first one and take the web UI's old settings over
            // (AppStart.importWebSettings).
            writes.append((dataDir.appending(path: name), name == uiSettings ? text ?? "{}" : text))
        }
        if let lists = lists(backup, rule: rule, dataDir: dataDir, exists: exists) {
            writes.append((dataDir.appending(path: libraryRestore), "{\"folders\":\(quoted(lists.folders)),\"skipped\":\(quoted(lists.skipped))}"))
        }
        // The new files written beside their places; then each file there now moved aside
        // (kept until the end), then the new ones put in place. Anything failing on the way puts
        // back what was there.
        var ready: [(tmp: URL, file: URL)] = []
        var aside: [(old: URL, file: URL)] = []
        var placed: [URL] = []
        do {
            for (file, text) in writes {
                guard let text else { continue }
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                let tmp = sibling(file, ".restore-tmp")
                ready.append((tmp, file))
                // (The owner's alone, as the core makes its stores: written fresh, they'd take
                // the process's default and could be readable to others.)
                unlink(tmp.path)
                guard FileManager.default.createFile(atPath: tmp.path, contents: Data(text.utf8), attributes: [.posixPermissions: 0o600]) else {
                    throw Failure("can't write \(file.lastPathComponent)")
                }
            }
            for (file, _) in writes where FileManager.default.fileExists(atPath: file.path) {
                let old = sibling(file, ".restore-old")
                unlink(old.path)
                guard rename(file.path, old.path) == 0 else { throw Failure("can't move \(file.lastPathComponent) aside") }
                aside.append((old, file))
            }
            for (tmp, file) in ready {
                guard rename(tmp.path, file.path) == 0 else { throw Failure("can't put \(file.lastPathComponent) in place") }
                placed.append(file)
            }
        } catch {
            for (tmp, _) in ready { unlink(tmp.path) }
            for file in placed { unlink(file.path) }
            for (old, file) in aside { rename(old.path, file.path) }
            throw error
        }
        for (old, _) in aside { unlink(old.path) }
        return true
    }

    /// The folder lists this device takes from `backup` (see ``FolderRule``); nil: its own stay.
    static func lists(_ backup: Backup, rule: FolderRule, dataDir: URL, exists: (String) -> Bool) -> (folders: [String], skipped: [String])? {
        guard let folders = backup.folders else { return nil }
        // Folders named, none of them as this system names one (a Windows backup's `D:\Music`):
        // not an empty library, so the lists stay.
        if backup.named > 0 && folders.isEmpty { return nil }
        let kept: [String]
        switch rule {
        case .any:
            return (folders, backup.skipped)
        case .phone:
            // (The core puts the app's own folder in their place. An empty list empties the
            // skipped ones too.)
            guard folders.isEmpty || folders.contains(where: isPhoneFolder) else { return nil }
            return ([], backup.skipped.filter(isPhoneFolder))
        case .mac:
            kept = folders.filter { exists($0) || $0.hasPrefix("/Volumes/") }
        case .macSandboxed:
            let opened = (try? JSONMembers.read(["bookmarks"], from: dataDir.appending(path: library))["bookmarks"])
                .flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
            kept = folders.filter { opened[$0] != nil }
        }
        if !folders.isEmpty && kept.isEmpty { return nil }
        return (kept, backup.skipped.filter { s in kept.contains { FolderPlace.isInside(s, $0) } })
    }

    /// A folder in an iPhone app's own (`…/Application/<id>/Documents/…`): what the core's
    /// `folders::rebase` moves into this app's.
    static func isPhoneFolder(_ path: String) -> Bool {
        let parts = FolderPlace.parts(path)
        return parts.indices.dropLast(2).contains { parts[$0] == "Application" && parts[$0 + 2] == "Documents" }
    }

    // MARK: Parts

    /// The index's folder lists; nil when there is no index. Read as a stream: the tracks of a
    /// large library are never held. Throws when it is there and can't be read.
    private static func readLists(_ file: URL) throws -> (folders: [String], skipped: [String])? {
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        do {
            let found = try JSONMembers.read(["folders", "skipped"], from: file)
            let decode = { (key: String) throws -> [String] in
                try found[key].map { try JSONDecoder().decode([String].self, from: $0) } ?? []
            }
            return (try decode("folders"), try decode("skipped"))
        } catch {
            throw Failure("\(file.lastPathComponent) can't be read: \(error)")
        }
    }

    /// What the store's reader needs of a file (a part that doesn't fit would be set aside by
    /// the core, after the good file it replaced).
    private static func fits(_ name: String, _ v: JSONValue) -> Bool {
        switch name {
        case uiSettings:
            if case .object = v { return true }
            return false
        case "eq.json":
            // EqFile: its presets, each with an id and a name.
            guard case .object(let o) = v else { return false }
            guard let presets = o["presets"] else { return true }
            guard case .array(let list) = presets else { return false }
            return list.allSatisfy { p in
                guard case .object(let p) = p else { return false }
                return isString(p["id"]) && isString(p["name"])
            }
        case "playlists.json":
            // A list of them, each with an id, a name, when made and changed, its entries. (The
            // whole is checked by the core's own reader too: PlayerStore.backupReads.)
            guard case .array(let list) = v else { return false }
            return list.allSatisfy { p in
                guard case .object(let p) = p else { return false }
                guard case .array? = p["entries"] else { return false }
                return isString(p["id"]) && isString(p["name"]) && isWhole(p["created"]) && isWhole(p["updated"])
            }
        default:
            return false
        }
    }

    private static func isString(_ v: JSONValue?) -> Bool {
        if case .string? = v { return true }
        return false
    }

    private static func isWhole(_ v: JSONValue?) -> Bool {
        if case .number(let n)? = v { return n == n.rounded() }
        return false
    }

    private static func value(_ data: Data?) -> JSONValue? {
        data.flatMap { try? JSONDecoder().decode(JSONValue.self, from: $0) }
    }

    /// A list of strings; nil when `v` is anything else.
    private static func strings(_ v: JSONValue?) -> [String]? {
        guard case .array(let list)? = v else { return nil }
        var out: [String] = []
        for item in list {
            guard case .string(let s) = item else { return nil }
            out.append(s)
        }
        return out
    }

    private static func quoted(_ value: some Encodable) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        // (A string or a list of strings: this can't fail.)
        return (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? "null"
    }

    private static func sibling(_ file: URL, _ suffix: String) -> URL {
        file.deletingLastPathComponent().appending(path: file.lastPathComponent + suffix)
    }
}
