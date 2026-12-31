import Foundation
import os

/// Where listening stopped (``SavedPlace``), in files of their own beside `ui-settings.json`: it
/// changes every few seconds while music plays, and the settings file is rewritten whole at every
/// change. Two files, as Android's ResumeStore.kt has them: `resume.json`, the queue and the
/// place, written when the queue, the entry or the state changes (a track, a pause, a seek); and
/// `resume-position.json`, a hundred bytes or so, written in between while the same entry of the
/// same queue plays on (the ten-second saves: a queue of a whole shuffled library runs to hundreds
/// of kilobytes, too much to write that often).
///
/// Each file is written whole and renamed into place: a process killed mid-write leaves the one
/// before. A file that can't be read is moved aside (`<name>.bad-<unix time>`) and the start is
/// empty. Writes run one after another off the main thread, the newest asked for last.
public final class ResumeStore: @unchecked Sendable {
    public static let fileName = "resume.json"
    public static let positionFileName = "resume-position.json"

    private let dir: URL
    private let placeFile: URL
    private let positionFile: URL
    private let writes = DispatchQueue(label: "app.bitspring.resume", qos: .utility)
    private let warn: @Sendable (String) -> Void
    /// Only touched on `writes` (and by `load`, before any write).
    private var whole: SavedPlace?
    private let asked = OSAllocatedUnfairLock(initialState: Int64(0))
    private var written: Int64 = 0

    public init(dir: URL, warn: @escaping @Sendable (String) -> Void = { NSLog("BitSpring: %@", $0) }) {
        self.dir = dir
        placeFile = dir.appending(path: Self.fileName)
        positionFile = dir.appending(path: Self.positionFileName)
        self.warn = warn
    }

    /// The place kept, checked (see ``SavedPlace/checked()``); nil when there is none. Reads
    /// files: off the main thread.
    public func load() -> SavedPlace? {
        writes.sync {
            guard let raw = read(placeFile, as: SavedPlace.self) else { return nil }
            whole = raw
            let pos = FileManager.default.fileExists(atPath: positionFile.path) ? read(positionFile, as: SavedPosition.self) : nil
            return withPosition(raw, pos).checked()
        }
    }

    /// Keep `place` (nil: nothing to resume, the files go), soon, off the caller's thread.
    public func save(_ place: SavedPlace?) {
        let seq = next()
        writes.async { self.write(seq, place) }
    }

    /// Keep `place` now, and return once it is on disk (the app is going: the process may end
    /// any moment).
    public func saveNow(_ place: SavedPlace?) {
        let seq = next()
        writes.sync { write(seq, place) }
    }

    /// Waits until every save asked for so far is on disk (tests).
    public func flush() {
        writes.sync {}
    }

    private func next() -> Int64 {
        asked.withLock { n in
            n += 1
            return n
        }
    }

    private func write(_ seq: Int64, _ place: SavedPlace?) {
        // (A save asked for before one already written is older than it.)
        guard seq > written else { return }
        written = seq
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            if let place {
                if let before = whole, Self.samePlace(before, place) {
                    let pos = SavedPosition(of: before.savedAt, index: place.index, position: place.position, duration: place.duration, savedAt: place.savedAt)
                    try JSONEncoder().encode(pos).write(to: positionFile, options: .atomic)
                } else {
                    let encoder = JSONEncoder()
                    encoder.outputFormatting = [.sortedKeys]
                    try encoder.encode(place).write(to: placeFile, options: .atomic)
                    whole = place
                    // (Its position, if any, was another place's.)
                    try? FileManager.default.removeItem(at: positionFile)
                }
            } else {
                whole = nil
                try? FileManager.default.removeItem(at: positionFile)
                try? FileManager.default.removeItem(at: placeFile)
            }
        } catch {
            // (Storage full, say.) The next save writes the place whole again.
            whole = nil
            warn("listening place not saved: \(error)")
        }
    }

    private func read<T: Decodable>(_ file: URL, as type: T.Type) -> T? {
        let data: Data
        do {
            data = try Data(contentsOf: file)
        } catch {
            if FileManager.default.fileExists(atPath: file.path) { setAside(file, why: "can't read (\(error))", warn: warn) }
            return nil
        }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            setAside(file, why: "not a listening place (\(error))", warn: warn)
            return nil
        }
    }

    /// The same queue, entry, words and bookmarks: only the position (and the time) moved. (A
    /// bookmark renewed at the same path, gone stale, is another place: the old one wouldn't
    /// open the file at the next start.)
    public static func samePlace(_ a: SavedPlace, _ b: SavedPlace) -> Bool {
        a.index == b.index && a.nextPlace == b.nextPlace && a.album == b.album && a.cover == b.cover
            && a.paths == b.paths && a.straight == b.straight && a.labels == b.labels
            && a.bookmarks == b.bookmarks
    }
}

/// `file` moved aside as `<name>.bad-<unix time>`, saying why (the settings file too).
func setAside(_ file: URL, why: String, warn: (String) -> Void) {
    let to = file.deletingLastPathComponent().appending(path: "\(file.lastPathComponent).bad-\(Int64(Date().timeIntervalSince1970))")
    do {
        try? FileManager.default.removeItem(at: to)
        try FileManager.default.moveItem(at: file, to: to)
        warn("\(file.lastPathComponent): \(why), kept as \(to.lastPathComponent)")
    } catch {
        warn("\(file.lastPathComponent): \(why), and can't move it aside")
    }
}
