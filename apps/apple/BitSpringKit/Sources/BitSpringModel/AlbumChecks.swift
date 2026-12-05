import Foundation
import Observation

/// How far a check of an album has come.
public struct CheckProgress: Sendable, Hashable {
    public var album: String
    public var done: Int
    public var total: Int

    public init(album: String, done: Int, total: Int) {
        self.album = album
        self.done = done
        self.total = total
    }
}

/// What the album pages found out about their files (Library.svelte's quality check and rip
/// check; Android's AlbumChecks): the quality check's reports by path, the rip check's answers
/// by album, the one check of each kind that runs, and the report open. Kept for as long as the
/// app runs, above every layout, so an album opened again (or the Duo folded mid-check) shows
/// what was found, and a check in progress goes on.
@MainActor
@Observable
public final class AlbumChecks {
    public private(set) var quality: [String: QualityReport] = [:]
    public private(set) var checking: CheckProgress?
    /// A track that couldn't be checked: its album, its title and why.
    public private(set) var qualityError: (album: String, title: String, error: EngineError)?

    public private(set) var rips: [String: RipResult] = [:]
    public private(set) var ripping: CheckProgress?
    /// Why the rip check of an album failed (offline, the database out of reach).
    public private(set) var ripError: (album: String, error: EngineError)?
    /// "Verify the rip" was pressed for this album and waits for a yes: it is the one thing in
    /// the app that goes online.
    public var ripAsking: String?

    /// The track whose quality report is open (its sheet).
    public var shown: LibTrack?

    @ObservationIgnored private let api: PlayerApi
    @ObservationIgnored private let library: LibraryStore

    public init(api: PlayerApi, library: LibraryStore) {
        self.api = api
        self.library = library
    }

    /// Results from earlier checks show as soon as the album opens.
    public func loadCached(_ album: Album) async {
        let tracks = library.tracks(of: album)
        let paths = tracks.map(\.path).filter { quality[$0] == nil }
        if !paths.isEmpty, let reports = try? await api.qualityCached(paths) {
            for (i, r) in reports.enumerated() where i < paths.count {
                if let r { quality[paths[i]] = r }
            }
        }
        if ripFit(tracks), rips[album.id] == nil, let cached = try? await api.ripCached(tracks.map(\.path)) {
            rips[album.id] = cached
        }
    }

    /// The album's reports so far, in its order.
    public func reports(_ album: Album) -> [QualityReport] {
        library.tracks(of: album).compactMap { quality[$0.path] }
    }

    /// Every track checked and measured: the check isn't offered any more.
    public func checked(_ album: Album) -> Bool {
        albumChecked(library.tracks(of: album).map(\.path), quality: quality, dynamics: library.dynamics)
    }

    /// Check the album's tracks not checked (or measured) yet, three at once as the web page does
    /// (each decodes a whole file, and the disk may be slow); then the dynamics are fetched.
    @discardableResult
    public func checkQuality(_ album: Album) -> Task<Void, Never> {
        guard checking == nil else { return Task {} }
        let dynamics = library.dynamics
        let todo = library.tracks(of: album).filter { quality[$0.path] == nil || dynamics[$0.path] == nil }
        checking = CheckProgress(album: album.id, done: 0, total: todo.count)
        if qualityError?.album == album.id { qualityError = nil }
        toCheck = todo
        return Task {
            await withTaskGroup(of: Void.self) { group in
                for _ in 0..<3 {
                    group.addTask { await self.drain(album.id) }
                }
            }
            await library.loadDynamics()
            checking = nil
        }
    }

    /// The tracks a running check has still to do.
    @ObservationIgnored private var toCheck: [LibTrack] = []

    /// One of the check's workers: the next track not taken yet, until none is left. (All on the
    /// main actor: the list and the count need no lock.)
    private func drain(_ album: String) async {
        while !toCheck.isEmpty {
            let track = toCheck.removeFirst()
            do {
                quality[track.path] = try await api.qualityCheck(track.path)
            } catch {
                qualityError = (album, track.title, engineError(error))
            }
            checking?.done += 1
        }
    }

    /// Check one track (its menu's "Check quality"), then show its report.
    @discardableResult
    public func checkTrack(_ track: LibTrack) -> Task<Void, Never> {
        if quality[track.path] != nil && library.dynamics[track.path] != nil {
            shown = track
            return Task {}
        }
        guard checking == nil else { return Task {} }
        checking = CheckProgress(album: track.albumId, done: 0, total: 1)
        if qualityError?.album == track.albumId { qualityError = nil }
        return Task {
            do {
                quality[track.path] = try await api.qualityCheck(track.path)
                shown = track
            } catch {
                qualityError = (track.albumId, track.title, engineError(error))
            }
            await library.loadDynamics()
            checking = nil
        }
    }

    /// Read the album and ask the CUETools Database, after the yes; its progress is asked for
    /// while it runs.
    @discardableResult
    public func checkRip(_ album: Album) -> Task<Void, Never> {
        guard ripping == nil else { return Task {} }
        ripAsking = nil
        if ripError?.album == album.id { ripError = nil }
        let paths = library.tracks(of: album).map(\.path)
        ripping = CheckProgress(album: album.id, done: 0, total: paths.count)
        return Task {
            let watch = Task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(400))
                    if let p = (try? await api.ripProgress()) ?? nil, p.count == 2, !Task.isCancelled {
                        ripping?.done = p[0]
                        ripping?.total = p[1]
                    }
                }
            }
            do {
                rips[album.id] = try await api.ripCheck(paths)
            } catch {
                ripError = (album.id, engineError(error))
            }
            watch.cancel()
            ripping = nil
        }
    }
}
