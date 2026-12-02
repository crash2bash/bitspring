import Foundation
import Observation

/// The streaming service a queue entry belongs to ("qobuz" for qobuz:track:123), or nil for a file.
public func serviceOf(_ path: String?) -> String? {
    guard let path, let m = path.wholeMatch(of: /(qobuz|tidal):track:\d+/) else { return nil }
    return String(m.1)
}

/// A track that can carry a mark: a file, not a streaming service's track (those have that
/// service's own favourites) and not a playlist line whose file was never found.
public func markable(_ path: String?) -> Bool {
    guard let path, !path.isEmpty else { return false }
    return serviceOf(path) == nil && !path.hasPrefix("missing:")
}

/// What the listener marked: favourite tracks and albums (marks.svelte.ts, Android's
/// MarksStore). Kept by the core (on this device only); a change made here shows at once and is
/// then confirmed by it.
@MainActor
@Observable
public final class MarksStore {
    public private(set) var tracks: [String: Mark] = [:]
    public private(set) var albums: [String: AlbumMark] = [:]

    @ObservationIgnored private let api: PlayerApi
    /// The core's revision we show (see `Marks.rev`).
    @ObservationIgnored private var rev: Int64 = -1

    public init(api: PlayerApi) {
        self.api = api
    }

    public func isFavorite(_ path: String) -> Bool { tracks[path]?.fav ?? false }

    /// Fetch everything marked: at the start, and when the core says the marks changed without
    /// us (the phone remote, the API, a scan).
    public func load() async {
        // (Nothing to show yet on failure; the next change or announcement asks again.)
        guard let all = try? await api.marks() else { return }
        rev = all.rev
        tracks = all.tracks
        albums = all.albums
    }

    /// The heart on `path`: shown at once, then the core's word on it. Its revision is the one
    /// after ours (or ours: nothing changed) unless something else changed meanwhile, or the
    /// change couldn't be saved: then what it has is fetched and shown instead.
    @discardableResult
    public func setFavorite(_ path: String, _ on: Bool) -> Task<Void, Never> {
        guard markable(path) else { return Task {} }
        var mark = tracks[path] ?? Mark()
        mark.fav = on
        mark.at = on ? Int64(Date().timeIntervalSince1970) : 0
        tracks[path] = mark.fav || mark.rating != 0 ? mark : nil
        return Task {
            let r = try? await api.markFavorite(path, on: on)
            if let r, r == rev || r == rev + 1 {
                rev = r
            } else {
                await load()
            }
        }
    }
}
