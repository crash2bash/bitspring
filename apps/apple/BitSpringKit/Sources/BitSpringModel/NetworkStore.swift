import BitSpringCore
import Foundation
import Observation

/// A step on the way into a server: its top (`folder` nil) or a folder, with its name.
public struct NetStep: Sendable, Hashable {
    public let folder: String?
    public let title: String

    public init(folder: String?, title: String) {
        self.folder = folder
        self.title = title
    }
}

/// Where the listener is in the Network section: a server, and the folders walked into (the
/// first step its top).
public struct NetPlace: Sendable, Hashable {
    public var server: NetServer
    public var steps: [NetStep]

    public var folder: String? { steps.last?.folder }
    public var title: String { steps.last?.title ?? server.label }
    /// At the server's top.
    public var atTop: Bool { steps.count <= 1 }

    /// What a folder's entries are kept under for the session.
    public var key: String { key(depth: steps.count - 1) }

    /// The key of the step at `depth` (0: the server's top).
    public func key(depth: Int) -> String {
        server.id + "\n" + (steps.indices.contains(depth) ? steps[depth].folder ?? "" : "")
    }
}

/// The form that adds a computer with shared folders, or signs in to one that asked
/// (`networkLogin`): its address, user name and password (both empty: a guest), a share (for
/// servers that don't list theirs), a name.
public struct NetForm: Sendable, Hashable, Identifiable {
    /// Stays the same while it is typed into (a sheet is shown for it).
    public let id: Int
    /// The computer asked for a sign-in (its address filled in); else one is added by hand.
    public let asked: Bool
    public var host: String
    public var user = ""
    public var password = ""
    public var share = ""
    public var name = ""

    public init(id: Int, asked: Bool, host: String = "", name: String = "") {
        self.id = id
        self.asked = asked
        self.host = host
        self.name = name
    }

    /// The address is there.
    public var ready: Bool { !host.trimmingCharacters(in: .whitespaces).isEmpty }
}

/// The Network section (docs/network-sources.md; the web UI's Network screen, Android's
/// NetworkState): the media servers and computers known (those saved, and those found by a
/// search), the server open and the folders walked into, a folder's entries (kept for the
/// session: going back up is instant), playing them, the form that adds a computer or signs in
/// to one, and what the last command said.
@MainActor
@Observable
public final class NetworkStore {
    /// The media servers and computers, as the core lists them (with, on the iPhone, the
    /// computers found by Bonjour).
    public private(set) var servers: [NetServer] = []
    /// A search for servers is under way.
    public private(set) var searching = false
    /// A search has finished since the section opened.
    public private(set) var searched = false
    /// The server open and the way into it; nil: the list of servers.
    public private(set) var place: NetPlace?
    /// The open folder's entries, folders first; nil while they come.
    public var entries: [NetEntry]? { place.flatMap { listings[$0.key] } }
    /// The entries of the step at `depth` of the way in (a page under the open one).
    public func entries(depth: Int) -> [NetEntry]? {
        guard let place, place.steps.indices.contains(depth) else { return nil }
        return listings[place.key(depth: depth)]
    }
    public private(set) var loading = false
    public var error: EngineError?
    /// The sign-in form shown.
    public var form: NetForm?
    /// The form's server is being checked.
    public private(set) var checking = false
    /// What the server said to the form.
    public var formError: EngineError?

    /// The order of a folder's tracks on a media server (`net.sort`): the server's own, or as
    /// the track list sorts. A share's files are listed by name, with no tags to sort by: they
    /// keep theirs.
    public var sort: FolderSort {
        didSet {
            guard sort != oldValue else { return }
            settings.put("net.sort", sort.rawValue)
        }
    }

    public let player: PlayerStore
    @ObservationIgnored private let api: PlayerApi
    @ObservationIgnored private let settings: UiSettings
    /// Computers looking for which the core can't (the iPhone: its mDNS needs Apple's multicast
    /// entitlement, Bonjour doesn't): those found, merged into the list.
    @ObservationIgnored private let findShares: (@Sendable () async -> [FoundShare])?
    @ObservationIgnored private var found: [FoundShare] = []
    /// Each folder's entries, as last listed this session.
    public private(set) var listings: [String: [NetEntry]] = [:]
    /// The row each list was left at (its top one), by the open folder's ``NetPlace/key``
    /// (``serversPlace``: the list of servers), as Android keeps them: going up lands where the
    /// folder below was opened from. For the session.
    @ObservationIgnored public var places: [String: String] = [:]
    public static let serversPlace = ""
    @ObservationIgnored private var request = 0
    @ObservationIgnored private var browsing: Task<Void, Never>?
    @ObservationIgnored private var forms = 0
    @ObservationIgnored private var loaded = false

    public init(api: PlayerApi, settings: UiSettings, player: PlayerStore, findShares: (@Sendable () async -> [FoundShare])? = nil) {
        self.api = api
        self.settings = settings
        self.player = player
        // (No format order here: a media server sends no bits or rate.)
        let kept = FolderSort.of(settings.string("net.sort", FolderSort.name.rawValue))
        sort = FolderSort.network.contains(kept) ? kept : .name
        self.findShares = findShares
        pins = settings.netPins
    }

    // MARK: The servers

    /// The servers known, at once; then (the first time the section opens) a search.
    @discardableResult
    public func open() -> Task<Void, Never> {
        Task {
            await refreshServers()
            if !loaded {
                loaded = true
                await discover().value
            }
        }
    }

    /// The servers the core knows now (no search).
    public func refreshServers() async {
        if let list = try? await api.networkServers() { servers = merged(list) }
    }

    /// Look for servers on the network ("Search again").
    @discardableResult
    public func discover() -> Task<Void, Never> {
        guard !searching else { return Task {} }
        searching = true
        let finder = findShares
        return Task {
            async let core = api.networkDiscover()
            async let shares = finder?() ?? []
            var list = try? await core
            found = await shares
            // Known to the core too: a queue or playlist with tracks there is playable. Then
            // its list again: the one above still had the last search's finds.
            if finder != nil {
                try? await api.networkFoundSmb(found)
                if list != nil { list = (try? await api.networkServers()) ?? list }
            }
            if let list { servers = merged(list) } else { servers = merged(servers.filter { !isFound($0) }) }
            searching = false
            searched = true
        }
    }

    /// Those found by Bonjour that the core doesn't list already (by address).
    private func merged(_ list: [NetServer]) -> [NetServer] {
        var out = list
        for f in found {
            let host = f.host.lowercased()
            guard !out.contains(where: { $0.host?.lowercased() == host || $0.id.lowercased() == "smb://\(host)" }) else { continue }
            // (After the core's computers, before its media servers.)
            let at = out.lastIndex(where: \.isShare).map { $0 + 1 } ?? 0
            out.insert(NetServer(id: "smb://\(host)", kind: "smb", name: f.name, detail: f.host, saved: false, online: true), at: at)
        }
        return out
    }

    private func isFound(_ s: NetServer) -> Bool {
        !s.saved && found.contains { "smb://\($0.host.lowercased())" == s.id.lowercased() }
    }

    /// A saved server forgotten (a computer's password with it).
    @discardableResult
    public func forget(_ server: NetServer) -> Task<Void, Never> {
        listings = listings.filter { !$0.key.hasPrefix(server.id + "\n") }
        sortedKept = sortedKept.filter { !$0.key.hasPrefix(server.id + "\n") }
        places = places.filter { !$0.key.hasPrefix(server.id + "\n") }
        if place?.server.id == server.id { close() }
        servers.removeAll { $0.id == server.id && !isFound($0) }
        return Task {
            // (Not written away: it says why, and stays listed as the core still has it.)
            do {
                try await api.networkForget(server.id)
                // Its folders pinned go with it: they would open as a guest, or not at all.
                pins = pins.filter { $0.server != server.id }
            } catch {
                self.error = engineError(error)
            }
            await refreshServers()
        }
    }

    // MARK: Walking into folders

    /// A server's top.
    public func open(_ server: NetServer) {
        place = NetPlace(server: server, steps: [NetStep(folder: nil, title: server.label)])
        browse()
    }

    /// A folder of the one open.
    public func open(folder entry: NetEntry) {
        guard entry.isFolder, var p = place else { return }
        p.steps.append(NetStep(folder: entry.id, title: entry.label))
        place = p
        browse()
    }

    /// One step back up: the folder above, or (from the server's top) the list of servers.
    public func back() {
        guard var p = place else { return }
        if p.steps.count > 1 {
            p.steps.removeLast()
            place = p
            browse()
        } else {
            close()
        }
    }

    /// Back to a step of the way (a crumb of the path).
    public func go(to step: Int) {
        guard var p = place, p.steps.indices.contains(step), step < p.steps.count - 1 else { return }
        p.steps.removeLast(p.steps.count - 1 - step)
        place = p
        browse()
    }

    /// Back to the list of servers.
    public func close() {
        cancelBrowse()
        place = nil
        error = nil
    }

    /// The open folder listed again (its entries may have changed).
    @discardableResult
    public func reload() -> Task<Void, Never> {
        guard let p = place else { return Task {} }
        listings[p.key] = nil
        return browse()
    }

    // MARK: Folders pinned

    /// The folders pinned to the top of the list of servers.
    public private(set) var pins: [NetPin] {
        didSet { settings.netPins = pins }
    }

    /// What pinning the step at `depth` of the way in (nil: the open folder), or the folder
    /// `entry` listed in it, keeps; nil: a server's top, which can't be pinned.
    private func pin(of entry: NetEntry?, depth: Int?) -> NetPin? {
        guard let place else { return nil }
        let steps = place.steps.prefix(depth.map { $0 + 1 } ?? place.steps.count)
        var path = steps.compactMap { step in step.folder.map { PinStep(folder: $0, title: step.title) } }
        if let entry { path.append(PinStep(folder: entry.id, title: entry.label)) }
        return path.isEmpty ? nil : NetPin(server: place.server.id, kind: place.server.kind, serverName: place.server.label, path: path)
    }

    /// Whether the open folder (or the step at `depth`) or one listed in it is pinned; nil: it
    /// can't be.
    public func pinned(_ entry: NetEntry? = nil, depth: Int? = nil) -> Bool? {
        pin(of: entry, depth: depth).map { p in pins.contains { $0.id == p.id } }
    }

    /// Pin the open folder (or the step at `depth`) or one listed in it, or unpin it.
    public func togglePin(_ entry: NetEntry? = nil, depth: Int? = nil) {
        guard let p = pin(of: entry, depth: depth) else { return }
        pins = pins.contains { $0.id == p.id } ? pins.removing(p.server, p.folder) : pins.adding(p)
    }

    public func unpin(_ pin: NetPin) {
        pins = pins.removing(pin.server, pin.folder)
    }

    /// Whether the server of a pinned folder is seen on the network now.
    public func online(_ pin: NetPin) -> Bool {
        servers.first { $0.id == pin.server }?.online ?? false
    }

    /// A pinned folder opened, with the folders above it on the way (each listed when gone up to).
    public func open(_ pin: NetPin) {
        let server = servers.first { $0.id == pin.server } ?? NetServer(id: pin.server, kind: pin.kind, name: pin.serverName, saved: true, online: false)
        place = NetPlace(server: server, steps: [NetStep(folder: nil, title: server.label)] + pin.path.map { NetStep(folder: $0.folder, title: $0.title) })
        browse()
    }

    private func cancelBrowse() {
        request += 1
        browsing?.cancel()
        browsing = nil
        loading = false
    }

    /// The open folder's entries: as listed before this session, else asked for.
    @discardableResult
    private func browse() -> Task<Void, Never> {
        cancelBrowse()
        error = nil
        guard let p = place else { return Task {} }
        if listings[p.key] != nil { return Task {} }
        loading = true
        let r = request
        let task = Task {
            do {
                let list = try await api.networkBrowse(p.server.id, folder: p.folder)
                guard r == request else { return }
                // Folders first, each kind in the server's order.
                let ordered = list.filter(\.isFolder) + list.filter { !$0.isFolder }
                listings[p.key] = ordered
            } catch {
                guard r == request else { return }
                let e = engineError(error)
                self.error = e
                if e.code == "networkLogin" { signIn(to: p.server) }
            }
            loading = false
            browsing = nil
        }
        browsing = task
        return task
    }

    /// Whether the open server's folders offer ``sort``: a media server's, with more than one
    /// track in `entries` (a share's are files by name, already in order).
    public func sortable(_ entries: [NetEntry]?) -> Bool {
        guard let place, !place.server.isShare, let entries else { return false }
        return entries.lazy.filter { !$0.isFolder }.prefix(2).count > 1
    }

    /// A folder's `entries` as listed: the folders first, as the server has them, then the
    /// tracks in ``sort``'s order (a share's in theirs). What Play and the queue take too. The
    /// last answer for each folder is kept: a list drawn again isn't sorted again. `depth`: the
    /// step of the way in the entries are of (nil: the open folder).
    public func shown(_ entries: [NetEntry], depth: Int? = nil, order: TextOrder) -> [NetEntry] {
        guard let place, !place.server.isShare, sort != .name else { return entries }
        let key = depth.map(place.key(depth:)) ?? place.key
        if let kept = sortedKept[key], kept.sort == sort, kept.locale == order.locale.identifier, kept.entries == entries {
            return kept.sorted
        }
        let sorted = entries.filter(\.isFolder) + sortNetTracks(entries.filter { !$0.isFolder }, sort, order: order)
        sortedKept[key] = (sort, order.locale.identifier, entries, sorted)
        return sorted
    }

    @ObservationIgnored private var sortedKept: [String: (sort: FolderSort, locale: String, entries: [NetEntry], sorted: [NetEntry])] = [:]

    // MARK: Playing

    /// The tracks of `list` from the one at `i` on: the queue is the folder's tracks (their
    /// addresses as paths), their names and tags remembered for its rows.
    @discardableResult
    public func play(_ list: [NetEntry], from i: Int) -> Task<Void, Never> {
        guard list.indices.contains(i), !list[i].isFolder else { return Task {} }
        let tracks = list.filter { !$0.isFolder }
        let start = list.prefix(i).filter { !$0.isFolder }.count
        remember(tracks)
        return player.playPaths(tracks.map(\.id), start: start)
    }

    /// Play all: the folder's tracks from the first.
    @discardableResult
    public func playAll(_ list: [NetEntry]) -> Task<Void, Never> {
        guard let first = list.firstIndex(where: { !$0.isFolder }) else { return Task {} }
        return play(list, from: first)
    }

    @discardableResult
    public func shuffle(_ list: [NetEntry]) -> Task<Void, Never> {
        let tracks = list.filter { !$0.isFolder }
        guard !tracks.isEmpty else { return Task {} }
        remember(tracks)
        return player.playShuffled(tracks.map(\.id))
    }

    @discardableResult
    public func enqueue(_ list: [NetEntry]) -> Task<Void, Never> {
        let tracks = list.filter { !$0.isFolder }
        guard !tracks.isEmpty else { return Task {} }
        remember(tracks)
        return player.enqueue(tracks.map(\.id))
    }

    private func remember(_ tracks: [NetEntry]) {
        player.remember(labels: Dictionary(tracks.map { ($0.id, $0.label) }) { _, new in new })
        player.remember(details: Dictionary(tracks.map { ($0.id, EntryDetails(artist: $0.artist, album: $0.album, duration: $0.duration)) }) { _, new in new })
    }

    // MARK: Signing in

    /// The form for a computer added by hand.
    public func addComputer() {
        forms += 1
        formError = nil
        form = NetForm(id: forms, asked: false)
    }

    /// The form for a computer that wants a user name and password, its address filled in, and the
    /// share of the folder open on it (a pinned one, restored on another device, comes without
    /// its server's saved share: a computer that hides its list of shares needs it named).
    public func signIn(to server: NetServer) {
        guard let host = server.host else { return }
        forms += 1
        formError = nil
        // (By the name in the list only: a pin restored from a backup brings a name of its own,
        // and an account is given to the computer at the address.)
        let name = servers.first { $0.id == server.id }?.name ?? host
        var f = NetForm(id: forms, asked: true, host: host, name: name == host ? "" : name)
        if let place, place.server.id == server.id, place.steps.count > 1, let folder = place.steps[1].folder {
            f.share = String(folder.prefix { $0 != "/" })
        }
        form = f
    }

    public func cancelForm() {
        form = nil
        formError = nil
    }

    /// The form's computer checked and kept; then opened (signed in to the one open, the
    /// folder is listed again).
    @discardableResult
    public func submit() -> Task<Void, Never> {
        guard let f = form, f.ready, !checking else { return Task {} }
        checking = true
        formError = nil
        func given(_ s: String) -> String? {
            let t = s.trimmingCharacters(in: .whitespaces)
            return t.isEmpty ? nil : t
        }
        return Task {
            defer { checking = false }
            do {
                let server = try await api.networkAddSmb(host: f.host.trimmingCharacters(in: .whitespaces), user: f.user.trimmingCharacters(in: .whitespaces), password: f.password, name: given(f.name), share: given(f.share))
                guard form?.id == f.id else { return }
                form = nil
                await refreshServers()
                listings = listings.filter { !$0.key.hasPrefix(server.id + "\n") }
                if var p = place, p.server.host?.lowercased() == server.host?.lowercased() {
                    p.server = server
                    place = p
                    browse()
                } else {
                    open(server)
                }
            } catch {
                guard form?.id == f.id else { return }
                formError = engineError(error)
            }
        }
    }
}

/// A computer with shared folders that Bonjour announces (`_smb._tcp`): its address and name.
public struct FoundShare: Sendable, Hashable {
    public let host: String
    public let name: String

    public init(host: String, name: String) {
        self.host = host
        self.name = name
    }
}
