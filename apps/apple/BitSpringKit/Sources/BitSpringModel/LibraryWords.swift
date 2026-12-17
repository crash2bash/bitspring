import Foundation

// The library in words, as api.ts and Library.svelte put it: resolutions ("24/96"), long
// lengths ("1 h 12 min"), the untagged artist, an album's facts and format lines.

extension Strings {
    /// "24/96", "16/44.1": the shorthand audiophiles read formats in. DSD (1 bit): "DSD64".
    public func resolution(_ bits: Int?, _ rate: Int) -> String {
        if bits == 1 { return Format.dsdName(rate) }
        return "\(bits.map(String.init) ?? "?")/\(khz(rate))"
    }

    /// "48 min", "1 h 12 min".
    public func longDuration(_ secs: Double) -> String {
        let m = Int((secs / 60).rounded())
        return m >= 60 ? t("dur.hm", ["h": num(m / 60), "m": num(m % 60)]) : t("dur.m", ["m": num(m)])
    }

    /// An artist as shown: the untagged one in the UI language.
    public func artistLabel(_ name: String) -> String {
        name == unknownArtist ? t("lib.unknownArtist") : name
    }

    /// A group of the Artists or Genres index as shown.
    public func groupLabel(_ name: String) -> String {
        name == noGenre ? t("lib.noGenre") : artistLabel(name)
    }

    /// The tile's quality mark: "24/96" for hi-res (or any album whose bits are known), else
    /// the format's name (AlbumTile.svelte).
    public func albumBadge(_ a: Album) -> String {
        (a.hiRes || a.maxBits != nil) && a.maxRate > 0 ? resolution(a.maxBits, a.maxRate) : a.format
    }

    /// Under an album's title: year, genre, how many tracks, how long.
    public func albumFacts(_ a: Album) -> String {
        list(a.year, a.genre, tn("lib.nTracks", Double(a.trackCount)), longDuration(a.duration))
    }

    /// The album's format line: "FLAC, 24/96 kHz, hi-res", "DSF, DSD64".
    public func albumFormat(_ a: Album) -> String {
        let res = a.maxBits.map { bits in resolution(bits, a.maxRate) + (bits == 1 ? "" : " \(t("unit.khz"))") }
        return list(a.format, res, a.hiRes ? "hi-res" : nil)
    }

    /// A track's format in a list: "FLAC 24/96", "MP3 44.1 kHz" (TrackTable.svelte).
    public func trackFormat(_ t: LibTrack) -> String {
        guard t.lossless, t.sampleRate > 0 else { return t.format }
        if t.bits != nil { return "\(t.format) \(resolution(t.bits, t.sampleRate))" }
        return "\(t.format) \(khz(t.sampleRate)) \(self.t("unit.khz"))"
    }

    /// The count the library shows: albums, or tracks in the track list.
    public func libraryCount(_ view: LibView, albums: Int, tracks: Int) -> String {
        view == .tracks ? tn("lib.nTracks", Double(tracks)) : tn("lib.nAlbums", Double(albums))
    }

    /// A scan's progress: "Scanning 12 of 340", or, while the files are still being looked for,
    /// "Looking for music: 1,200 tracks". (Library.svelte's `scanText`.)
    public func scanText(done: Int, total: Int) -> String {
        total > 0
            ? t("lib.scanning", ["done": num(done), "total": num(total)])
            : t("lib.looking", ["tracks": tn("lib.nTracks", Double(done))])
    }

    /// The count in the playlists' section: the library's albums, as the web UI says it there.
    public func libraryCount(_ status: LibraryStatus?) -> String {
        tn("lib.nAlbums", Double(status?.albums ?? 0))
    }

    /// A folder's facts in its row: "3 folders, 72 tracks", or for a folder of files
    /// "12 tracks, 24/96" ("MP3" when lossy). (Android's `folderFacts`.)
    public func folderFacts(_ f: FolderNode) -> String {
        if !f.folders.isEmpty {
            return list(tn("lib.nFolders", Double(f.folders.count)), tn("lib.nTracks", Double(f.trackCount)))
        }
        return list(tn("lib.nTracks", Double(f.trackCount)), f.maxBits.map { resolution($0, f.maxRate) } ?? f.format)
    }

    /// The Folders section's count: the folders of the level shown, a folder of files' tracks; a
    /// search's finds (the tracks found, or the folders when only folders were).
    public func foldersCount(_ tree: FolderTree?, shown: FolderNode?, hits: FolderHits?) -> String {
        guard let tree else { return "" }
        if let hits {
            return hits.tracks.isEmpty && !hits.folders.isEmpty ? tn("lib.nFolders", Double(hits.folders.count)) : tn("lib.nTracks", Double(hits.tracks.count))
        }
        guard let shown else { return tn("lib.nFolders", Double(tree.roots.count)) }
        return shown.folders.isEmpty ? tn("lib.nTracks", Double(shown.tracks.count)) : tn("lib.nFolders", Double(shown.folders.count))
    }
}
