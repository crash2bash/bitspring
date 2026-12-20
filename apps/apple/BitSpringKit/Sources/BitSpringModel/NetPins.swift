import Foundation

// Folders on the network pinned to the top of the Network section, to open in one go without
// walking down from the server's top (docs/network-sources.md; Android's NetPins.kt, rule for
// rule). Kept as `net.pins` in `ui-settings.json`, so a settings backup carries them; a pinned
// folder of a server forgotten goes with it.

/// A folder opened on the way to a pinned one: what `network_browse` takes, and its name.
public struct PinStep: Codable, Sendable, Hashable {
    public let folder: String
    public let title: String

    public init(folder: String, title: String) {
        self.folder = folder
        self.title = title
    }
}

/// A folder pinned: the server it is on (its id, kind and name, for when it isn't listed now) and
/// the folders from the server's top down to it, so Back walks up the way it was reached.
public struct NetPin: Codable, Sendable, Hashable, Identifiable {
    public let server: String
    public let kind: String
    public let serverName: String
    /// (Never empty: a server's top can't be pinned, and a stored pin without it is left out.)
    public let path: [PinStep]

    public init(server: String, kind: String, serverName: String, path: [PinStep]) {
        self.server = server
        self.kind = kind
        self.serverName = serverName
        self.path = path
    }

    public var folder: String { path.last?.folder ?? "" }
    public var title: String { path.last?.title ?? "" }
    public var id: String { server + "\n" + folder }

    /// The server and the folders it is in: "QNAP › Music".
    public var place: String { ([serverName] + path.dropLast().map(\.title)).joined(separator: " › ") }

    public func isOf(_ server: String, _ folder: String?) -> Bool { self.server == server && self.folder == folder }
}

/// The pins as stored; one that can't be read (or leads nowhere) is left out, and a folder pinned
/// twice (a hand-edited or merged file) is listed once, where it first was.
public func netPins(_ stored: JSONValue?) -> [NetPin] {
    guard case .array(let items)? = stored else { return [] }
    var seen = Set<String>()
    return items.compactMap { item in
        guard let data = try? JSONEncoder().encode(item), let pin = try? JSONDecoder().decode(NetPin.self, from: data),
              !pin.path.isEmpty, seen.insert(pin.id).inserted
        else { return nil }
        return pin
    }
}

extension [NetPin] {
    /// With `pin` added at the end (once: pinned again, a folder keeps its place).
    public func adding(_ pin: NetPin) -> [NetPin] { contains { $0.id == pin.id } ? self : self + [pin] }

    /// Without the folder `folder` of `server`.
    public func removing(_ server: String, _ folder: String) -> [NetPin] { filter { !$0.isOf(server, folder) } }
}

extension UiSettings {
    /// The folders pinned, in the order they were pinned.
    public var netPins: [NetPin] {
        get { BitSpringModel.netPins(self["net.pins"]) }
        set { put("net.pins", encoding: newValue) }
    }
}
