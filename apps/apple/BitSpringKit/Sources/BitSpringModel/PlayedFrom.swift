import Foundation

/// Where in the library the queue was started: an album's page, a folder, the track list, a
/// playlist (Android's PlayedFrom.kt). A tap on the playing track's cover leads back there; a
/// long press (on the Mac a right-click) offers the album, the artist and the folder whatever it
/// was started from.
public struct PlayedFrom: Sendable, Hashable {
    public enum Kind: String, Sendable, CaseIterable {
        case album, folder, tracks, playlist
    }

    public var kind: Kind
    /// The album's id, the folder's path, the playlist's id; empty for the track list.
    public var value: String

    public init(_ kind: Kind, _ value: String = "") {
        self.kind = kind
        self.value = value
    }

    /// As kept in the settings (`playedFrom`, Android's very words): "folder\t/Users/…".
    public var encoded: String { "\(kind.rawValue)\t\(value)" }

    /// A folder's path followed to where iOS moved the app's folder (an update), as the queue
    /// kept is (``relocatedPath(_:home:exists:)``); anything else as it is.
    public func relocated(home: String, exists: (String) -> Bool) -> PlayedFrom {
        guard kind == .folder, let next = relocatedPath(value, home: home, exists: exists) else { return self }
        return PlayedFrom(kind, next)
    }

    public static func decode(_ s: String) -> PlayedFrom? {
        guard !s.isEmpty else { return nil }
        let kindPart: Substring
        let valuePart: Substring
        if let tab = s.firstIndex(of: "\t") {
            kindPart = s[..<tab]
            valuePart = s[s.index(after: tab)...]
        } else {
            kindPart = Substring(s)
            valuePart = ""
        }
        guard let kind = Kind(rawValue: String(kindPart)) else { return nil }
        return PlayedFrom(kind, String(valuePart))
    }
}

/// Where a tap on the playing track's cover leads.
public enum CoverPlace: Sendable, Hashable {
    /// The Network section, where a track of a media server or a share was found: it isn't in the
    /// library.
    case network
    /// The track's album (also for anything started elsewhere: streaming, a file opened, the queue).
    case album
    /// The folder its file is in, in the Folders section.
    case folder
    /// The Tracks section.
    case tracks
    /// That playlist's page.
    case playlist(String)
}

/// Back to where the queue was started, while the track playing still belongs to it: a track
/// from elsewhere (added to the queue later) leads to its album. A folder counts the track's file
/// anywhere below it; a playlist and the track list take what they were given.
public func coverPlace(_ from: PlayedFrom?, trackPath: String) -> CoverPlace {
    if isNetworkPath(trackPath) { return .network }
    guard let from else { return .album }
    switch from.kind {
    case .folder:
        return !from.value.isEmpty && FolderPlace.isInside(Format.filePath(trackPath), from.value) ? .folder : .album
    case .tracks:
        return .tracks
    case .playlist:
        return from.value.isEmpty ? .album : .playlist(from.value)
    case .album:
        return .album
    }
}
