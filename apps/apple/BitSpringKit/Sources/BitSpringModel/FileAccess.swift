import Foundation

// Music handed over from outside the library (the open panel, a drop, Finder) in the Mac App
// Store's sandbox: the access the system grants with it lasts until the app quits. The queue
// waiting to resume after a quit (Resume.swift) still names those files, so their access is kept
// as security-scoped bookmarks in the place kept (``SavedPlace/bookmarks``), made while it is
// live, as the core keeps the library's folders (apps/desktop/src-tauri/src/bookmarks.rs). The
// website's build isn't sandboxed: a bookmark grants nothing new there, but it still follows a
// folder that was moved. The iPhone copies what it is handed into the app's own folder: nothing
// to keep there.

/// What the system does with security-scoped bookmarks, apart so the tests can stand in for it.
public struct Bookmarker: Sendable {
    /// A bookmark (base64) for the file or folder at a path whose access is live; nil when the
    /// system refuses.
    public var make: @Sendable (String) -> String?
    /// A saved bookmark resolved, with its access started: where the item is now and, when the
    /// bookmark went stale, a fresh one to keep instead; nil when it can't be resolved (gone,
    /// a disk not there).
    public var open: @Sendable (String) -> Opened?
    /// Access to a resolved URL started by ``open`` or a ``FileAccess/grant(_:)`` let go.
    public var close: @Sendable (URL) -> Void

    public struct Opened: Sendable {
        public var url: URL
        public var path: String
        public var fresh: String?

        public init(url: URL, path: String, fresh: String? = nil) {
            self.url = url
            self.path = path
            self.fresh = fresh
        }
    }

    public init(make: @escaping @Sendable (String) -> String?, open: @escaping @Sendable (String) -> Opened?, close: @escaping @Sendable (URL) -> Void) {
        self.make = make
        self.open = open
        self.close = close
    }

    /// The system's, read-only (what the queue needs). Nothing on the iPhone.
    public static let system: Bookmarker = {
        #if os(macOS)
        Bookmarker(
            make: { path in
                let url = URL(filePath: path)
                let data = try? url.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess], includingResourceValuesForKeys: nil, relativeTo: nil)
                return data?.base64EncodedString()
            },
            open: { saved in
                guard let data = Data(base64Encoded: saved) else { return nil }
                var stale = false
                guard let url = try? URL(resolvingBookmarkData: data, options: [.withSecurityScope, .withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale),
                      url.startAccessingSecurityScopedResource()
                else { return nil }
                var path = url.path(percentEncoded: false)
                while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
                let fresh = stale ? (try? url.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess], includingResourceValuesForKeys: nil, relativeTo: nil))?.base64EncodedString() : nil
                return Opened(url: url, path: path, fresh: fresh)
            },
            close: { $0.stopAccessingSecurityScopedResource() }
        )
        #else
        none
        #endif
    }()

    /// No bookmarks at all (the iPhone, the stand-in core).
    public static let none = Bookmarker(make: { _ in nil }, open: { _ in nil }, close: { _ in })
}

/// The files and folders handed over to the app from outside the library, each with its access
/// held and its bookmark, by the path it was handed over at (a "root": a queue entry is in it
/// when its file is the root or below it). Access is let go when no entry of the queue is in it
/// any more (``settle(_:)``), once one has been: a root just handed over waits for its files to
/// reach the queue.
@MainActor
public final class FileAccess {
    private struct Grant {
        /// Its bookmark (base64): nil when the system made none (the access then lasts until
        /// the app quits, as before).
        var bookmark: String?
        /// The URL whose access was started, to let go.
        var url: URL?
        /// Some entry of the queue has been in it.
        var used: Bool
        /// Its bookmark didn't open at the start: kept for the next one (a disk not there now),
        /// its entries neither playable nor known to be gone.
        var unreachable = false
    }

    private let bookmarker: Bookmarker
    private var grants: [String: Grant] = [:]
    private var settled: [String]?

    public init(_ bookmarker: Bookmarker = .system) {
        self.bookmarker = bookmarker
    }

    /// Whether the file `file` is the handed-over item `root` or inside it.
    public nonisolated static func covers(_ root: String, _ file: String) -> Bool {
        file == root || file.hasPrefix(root.hasSuffix("/") ? root : root + "/")
    }

    /// A file or folder handed over (the open panel, a drop, Finder): its access is started and
    /// held, and its bookmark made while it is live.
    public func grant(_ url: URL) {
        guard url.isFileURL else { return }
        let started = url.startAccessingSecurityScopedResource()
        var path = url.path(percentEncoded: false)
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        if let old = grants[path], let oldURL = old.url { bookmarker.close(oldURL) }
        grants[path] = Grant(bookmark: bookmarker.make(path), url: started ? url : nil, used: false)
        settled = nil
    }

    /// The bookmarks to keep with a queue of `paths`: those of the roots that hold an entry
    /// outside every library folder (`libraryFolders`: the core opens those again itself; nil,
    /// not known yet: every entry counts). Nil when there are none.
    public func bookmarks(for paths: [String], libraryFolders: [String]?) -> [String: String]? {
        guard !grants.isEmpty else { return nil }
        let folders = libraryFolders ?? []
        var out: [String: String] = [:]
        let files = Set(paths.lazy.filter { serviceOf($0) == nil }.map(Format.filePath))
        for (root, g) in grants {
            guard let bookmark = g.bookmark else { continue }
            if files.contains(where: { file in Self.covers(root, file) && !folders.contains { Self.covers($0, file) } }) {
                out[root] = bookmark
            }
        }
        return out.isEmpty ? nil : out
    }

    /// The bookmarks kept with a place, resolved and their access started (off the main
    /// thread): the roots that moved since (where they were → where they are now). Those that
    /// don't resolve are kept as they were (``unreachable``).
    public func restore(_ saved: [String: String]) async -> [String: String] {
        guard !saved.isEmpty else { return [:] }
        let bookmarker = bookmarker
        let opened = await Task.detached(priority: .userInitiated) {
            saved.map { (root: $0.key, bookmark: $0.value, opened: bookmarker.open($0.value)) }
        }.value
        var moved: [String: String] = [:]
        settled = nil
        for o in opened {
            if let r = o.opened {
                if let old = grants[r.path], let oldURL = old.url { bookmarker.close(oldURL) }
                grants[r.path] = Grant(bookmark: r.fresh ?? o.bookmark, url: r.url, used: true)
                if r.path != o.root { moved[o.root] = r.path }
            } else if grants[o.root] == nil {
                grants[o.root] = Grant(bookmark: o.bookmark, url: nil, used: true, unreachable: true)
            }
        }
        return moved
    }

    /// The roots whose bookmark didn't open at the start.
    public var unreachable: [String] {
        grants.filter(\.value.unreachable).map(\.key)
    }

    /// The queue is `paths` now: a root it has entries in is in use; one in use before and not
    /// any more is let go.
    public func settle(_ paths: [String]) {
        // (The same queue as last time, the entry changed: nothing to look at again.)
        guard !grants.isEmpty, paths != settled else { return }
        settled = paths
        let files = Set(paths.lazy.filter { serviceOf($0) == nil }.map(Format.filePath))
        for (root, g) in grants {
            if files.contains(where: { Self.covers(root, $0) }) {
                if !g.used { grants[root]?.used = true }
            } else if g.used {
                if let url = g.url { bookmarker.close(url) }
                grants[root] = nil
            }
        }
    }

    /// The roots held (tests).
    var roots: Set<String> { Set(grants.keys) }
}
