import Foundation
import Observation

/// The streaming service a queue entry belongs to ("qobuz" for qobuz:track:123), or nil for a file.
public func serviceOf(_ path: String?) -> String? {
    guard let path, let m = path.wholeMatch(of: /(qobuz|tidal):track:\d+/) else { return nil }
    return String(m.1)
}

/// A track that can carry a mark: a file, not a streaming service's track (those have that
/// service's own favourites), not one on the network (nothing of a file's applies to it) and not
/// a playlist line whose file was never found.
public func markable(_ path: String?) -> Bool {
    guard let path, !path.isEmpty else { return false }
    return !isRemotePath(path) && !path.hasPrefix("missing:")
}

/// What the listener marked: favourite tracks and albums, and ratings (marks.svelte.ts,
/// Android's MarksStore). Kept by the core (on this device only); a change made here shows at
/// once and is then confirmed by it.
@MainActor
@Observable
public final class MarksStore {
    public private(set) var tracks: [String: Mark] = [:]
    public private(set) var albums: [String: AlbumMark] = [:]
    /// Bumped whenever the core has the marks as shown (a change confirmed, or all of them
    /// fetched): what depends on the core's own copy (a smart playlist of favourites) asks again
    /// then.
    public private(set) var confirmed = 0

    @ObservationIgnored private let api: PlayerApi
    /// The core's revision we show (see `Marks.rev`).
    @ObservationIgnored private var rev: Int64 = -1

    public init(api: PlayerApi) {
        self.api = api
    }

    public func isFavorite(_ path: String) -> Bool { tracks[path]?.fav ?? false }
    /// 1 to 5 stars; 0: not rated.
    public func rating(_ path: String) -> Int { tracks[path]?.rating ?? 0 }
    public func isAlbumFavorite(_ id: String) -> Bool { albums[id] != nil }

    /// What the library's lists need of the marks, as a copy they can take off the main actor.
    public var snapshot: MarkSnapshot {
        var s = MarkSnapshot()
        for (path, m) in tracks {
            if m.fav { s.favTracks.insert(path) }
            if m.rating != 0 { s.ratings[path] = m.rating }
        }
        s.favAlbums = Set(albums.keys)
        return s
    }

    /// Fetch everything marked: at the start, and when the core says the marks changed without
    /// us (the phone remote, the API, a scan).
    public func load() async {
        // (Nothing to show yet on failure; the next change or announcement asks again.)
        guard let all = try? await api.marks() else { return }
        rev = all.rev
        tracks = all.tracks
        albums = all.albums
        confirmed += 1
    }

    /// ``load()``, unless they have been fetched: for what goes by them at the start.
    public func loadedOnce() async {
        if rev < 0 { await load() }
    }

    /// Wait for the core's word on a change shown already. Its revision is the one after ours
    /// (or ours: nothing changed) unless something else changed meanwhile, or the change
    /// couldn't be saved: then what it has is fetched and shown instead.
    private func settle(_ change: @escaping @Sendable (PlayerApi) async throws -> Int64) -> Task<Void, Never> {
        let api = api
        return Task {
            let r = try? await change(api)
            if let r, r == rev || r == rev + 1 {
                rev = r
                confirmed += 1
            } else {
                await load()
            }
        }
    }

    private func put(_ path: String, _ mark: Mark) {
        tracks[path] = mark.fav || mark.rating != 0 ? mark : nil
    }

    /// The heart on `path`: shown at once, then the core's word on it.
    @discardableResult
    public func setFavorite(_ path: String, _ on: Bool) -> Task<Void, Never> {
        guard markable(path) else { return Task {} }
        var mark = tracks[path] ?? Mark()
        mark.fav = on
        mark.at = on ? Int64(Date().timeIntervalSince1970) : 0
        put(path, mark)
        return settle { try await $0.markFavorite(path, on: on) }
    }

    /// `rating`: 1 to 5; 0 takes the stars away.
    @discardableResult
    public func setRating(_ path: String, _ rating: Int) -> Task<Void, Never> {
        guard markable(path), (0...5).contains(rating) else { return Task {} }
        var mark = tracks[path] ?? Mark()
        mark.rating = rating
        put(path, mark)
        return settle { try await $0.markRating(path, rating: rating) }
    }

    /// The heart on an album (by its library id).
    @discardableResult
    public func setAlbumFavorite(_ id: String, _ on: Bool) -> Task<Void, Never> {
        albums[id] = on ? AlbumMark(at: Int64(Date().timeIntervalSince1970)) : nil
        return settle { try await $0.markAlbum(id, on: on) }
    }
}
