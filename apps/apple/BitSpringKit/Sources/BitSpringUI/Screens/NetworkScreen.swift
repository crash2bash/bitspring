import BitSpringModel
import SwiftUI

/// The Network tab (the iPhone's; docs/network-sources.md): the folders pinned, the media servers and computers with
/// shared folders on the network, a search for them, a computer added by hand; a tap opens one,
/// and each folder walked into is a page pushed over it (back pops it). A folder's page has its
/// folders, then its tracks (a tap plays the folder's tracks from that one), Play all, Shuffle
/// and Add to queue. A computer that wants a login says so, and its form opens.
struct NetworkScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    private static let top = "net.top"

    var body: some View {
        let network = model.network
        ScrollViewReader { proxy in
            List {
                Text(s.t("native.netIntro"))
                    .font(BrandType.body)
                    .foregroundStyle(Palette.mist)
                    .fixedSize(horizontal: false, vertical: true)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .id(Self.top)
                if !network.pins.isEmpty {
                    heading(s.t("net.pinned"))
                    ForEach(network.pins) { pin in
                        NetPinRow(pin: pin)
                    }
                    heading(s.t("net.servers"))
                }
                ForEach(network.servers) { server in
                    NetServerRow(server: server)
                }
                if network.searching {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text(s.t("net.searching"))
                            .font(BrandType.body)
                            .foregroundStyle(Palette.mist)
                    }
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                } else if network.searched && network.servers.isEmpty {
                    // (Nothing found is no dead end: a computer can still be added by its address.
                    // The hint that servers show up by themselves isn't the iPhone's: see below.)
                    Text(model.platform == .iPhone ? s.t("net.none") : s.t("net.none") + "\n" + s.t("net.noneHint"))
                        .font(BrandType.body)
                        .foregroundStyle(Palette.mist)
                        .fixedSize(horizontal: false, vertical: true)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
                keys
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                if model.platform == .iPhone {
                    // The iPhone looks for shared folders only (the media servers' search needs the
                    // multicast entitlement).
                    Text(s.t("native.netDlnaIos"))
                        .font(BrandType.small)
                        .foregroundStyle(Palette.mistDim)
                        .fixedSize(horizontal: false, vertical: true)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, 52)
            .animation(Motion.content, value: network.servers)
            .animation(Motion.content, value: network.pins)
            .animation(Motion.content, value: network.searching)
            .refreshable { await network.discover().value }
            .onChange(of: model.networkHome) {
                withAnimation(Motion.content) { proxy.scrollTo(Self.top, anchor: .top) }
            }
        }
        .navigationDestination(for: NetRoute.self) { route in
            NetFolderPage(depth: route.depth)
        }
        .task { await network.open().value }
    }

    private func heading(_ text: String) -> some View {
        Text(text)
            .font(BrandType.section)
            .foregroundStyle(Palette.mist)
            .accessibilityAddTraits(.isHeader)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }

    private var keys: some View {
        let network = model.network
        return HStack(spacing: 10) {
            Button { network.discover() } label: {
                Label(s.t("net.searchAgain"), systemImage: "arrow.clockwise")
                    .frame(maxWidth: .infinity, minHeight: 36)
            }
            .glassButton()
            .disabled(network.searching)
            Button { network.addComputer() } label: {
                Label(s.t("net.add"), systemImage: "plus")
                    .frame(maxWidth: .infinity, minHeight: 36)
            }
            .glassButton()
        }
        .font(BrandType.label)
        .foregroundStyle(Palette.on)
        .frame(maxWidth: 580)
    }
}

/// "Pin to Network" or "Unpin", in a menu or as a key.
private struct NetPinButton: View {
    let pinned: Bool
    let toggle: () -> Void
    @Environment(\.strings) private var s

    var body: some View {
        Button(s.t(pinned ? "net.unpin" : "net.pin"), systemImage: pinned ? "pin.slash" : "pin") {
            withAnimation(Motion.content) { toggle() }
        }
    }
}

/// A folder pinned: its name, the server and the folders it is in (the server away: dimmed). A
/// tap opens it; a swipe or a long press unpins it.
private struct NetPinRow: View {
    let pin: NetPin
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let network = model.network
        Button { network.open(pin) } label: {
            HStack(spacing: 12) {
                Image(systemName: "pin")
                    .font(.system(size: 16, weight: .regular))
                    .foregroundStyle(Palette.brass)
                    .frame(width: 40, height: 40)
                    .glassPane(in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(pin.title)
                        .font(BrandType.bodyLarge)
                        .foregroundStyle(Palette.on)
                    Text(pin.place)
                        .font(BrandType.small)
                        .foregroundStyle(Palette.mist)
                        .truncationMode(.middle)
                }
                .lineLimit(1)
                Spacer(minLength: 4)
                Image(systemName: "chevron.forward")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.mistDim)
            }
            .contentShape(Rectangle())
            .opacity(network.online(pin) ? 1 : 0.55)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(pin.title)
        .accessibilityValue(pin.place)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(s.t("lib.openFolder", ["name": pin.title]))
        .listRowBackground(Color.clear)
        .swipeActions(edge: .trailing) {
            NetPinButton(pinned: true) { network.unpin(pin) }
        }
        .contextMenu {
            NetPinButton(pinned: true) { network.unpin(pin) }
        }
    }
}

/// A server in the list: its sign, its name, what and where it is (away: dimmed); a tap opens
/// it; a saved one can be forgotten (a swipe, a long press).
private struct NetServerRow: View {
    let server: NetServer
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let network = model.network
        Button { network.open(server) } label: {
            HStack(spacing: 12) {
                Image(systemName: server.symbol)
                    .font(.system(size: 17, weight: .regular))
                    .foregroundStyle(Palette.porcelain)
                    .frame(width: 40, height: 40)
                    .glassPane(in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(server.label)
                        .font(BrandType.bodyLarge)
                        .foregroundStyle(Palette.on)
                    Text(s.netFacts(server))
                        .font(BrandType.small)
                        .foregroundStyle(Palette.mist)
                }
                .lineLimit(1)
                Spacer(minLength: 4)
                Image(systemName: "chevron.forward")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.mistDim)
            }
            .contentShape(Rectangle())
            .opacity(server.online ? 1 : 0.55)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(server.label)
        .accessibilityValue(s.netFacts(server))
        .accessibilityAddTraits(.isButton)
        .listRowBackground(Color.clear)
        .swipeActions(edge: .trailing) {
            if server.saved {
                Button(s.t("net.forget"), role: .destructive) { network.forget(server) }
            }
        }
        .contextMenu {
            if server.saved && server.isShare {
                Button(s.t("net.changeSignIn"), systemImage: "person.badge.key") { network.signIn(to: server) }
            }
            if server.saved {
                Button(s.t("net.forget"), systemImage: "trash", role: .destructive) { network.forget(server) }
            }
        }
    }
}

/// A page of the way into a server: the step at `depth` (0: its top). Its folders, then its
/// tracks; while it is being listed, a spinner; where it failed, why (and the sign-in where a
/// login is wanted).
private struct NetFolderPage: View {
    let depth: Int
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let network = model.network
        let place = network.place
        let open = place.map { depth == $0.steps.count - 1 } ?? false
        // A media server's tracks in the order chosen (its own, unless another is): the one Play
        // all plays.
        let entries = network.entries(depth: depth).map { network.shown($0, depth: depth, order: model.library.textOrder) }
        let tracks = entries?.filter { !$0.isFolder } ?? []
        List {
            if let entries {
                if !tracks.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 8) {
                            Text(s.tn("lib.nTracks", Double(tracks.count)))
                                .font(Look.font(.regular, 13.5, .footnote))
                                .foregroundStyle(Palette.mist)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            if network.sortable(entries) { NetSortMenu() }
                        }
                        LibraryDetailKeys(
                            play: { network.playAll(entries) },
                            shuffle: { network.shuffle(entries) },
                            canPlay: true,
                            playLabel: s.t("lib.playAll"),
                            moreLabel: s.t("lib.folderActions")
                        ) {
                            Button(s.t("lib.enqueue"), systemImage: "text.badge.plus") { network.enqueue(entries) }
                        }
                    }
                    .frame(maxWidth: 580, alignment: .leading)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 2, leading: 16, bottom: 14, trailing: 16))
                }
                if entries.isEmpty {
                    note(s.t("net.empty"))
                }
                // (By place: a server's playlist may hold the same track twice.)
                ForEach(Array(entries.enumerated()), id: \.offset) { i, entry in
                    if entry.isFolder {
                        NetFolderRow(entry: entry, depth: depth)
                    } else {
                        NetTrackRow(entry: entry) { network.play(entries, from: i) }
                            .contextMenu {
                                Button(s.t("common.play"), systemImage: "play") { network.play(entries, from: i) }
                                Button(s.t("lib.enqueue"), systemImage: "text.badge.plus") { network.enqueue([entry]) }
                            }
                    }
                }
            } else if open, let error = network.error {
                note(s.errorText(error), color: Palette.alarm)
                if error.code == "networkLogin", let server = place?.server {
                    Button { network.signIn(to: server) } label: {
                        Text(s.t("net.signInTitle", ["server": server.label]))
                            .frame(minHeight: 36)
                    }
                    .glassButton(prominent: true)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
            } else {
                HStack(spacing: 10) {
                    ProgressView()
                    Text(s.t("stream.loading"))
                        .font(BrandType.body)
                        .foregroundStyle(Palette.mist)
                }
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 52)
        .animation(Motion.content, value: entries == nil)
        .refreshable { if open { await network.reload().value } }
        .navigationTitle(place.flatMap { $0.steps.indices.contains(depth) ? $0.steps[depth].title : nil } ?? "")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.large)
        #endif
        .toolbar {
            if let pinned = network.pinned(depth: depth) {
                ToolbarItem(placement: .primaryAction) {
                    NetPinButton(pinned: pinned) { network.togglePin(depth: depth) }
                }
            }
        }
        .modifier(TabChrome(tab: .network, wordmark: false))
    }

    private func note(_ text: String, color: Color = Palette.mist) -> some View {
        Text(text)
            .font(BrandType.body)
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }
}

/// The order of a media server's tracks (`net.sort`): its own ("as on the server"), or as the
/// track list sorts; a menu with the order's name, at the end of the folder's facts.
private struct NetSortMenu: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        @Bindable var network = model.network
        let label = s.t(network.sort.labelKey(ownOrder: "lib.trackSort.server"))
        Menu {
            Picker(s.t("lib.trackSortLabel"), selection: $network.sort) {
                ForEach(FolderSort.network, id: \.self) { sort in
                    Text(s.t(sort.labelKey(ownOrder: "lib.trackSort.server"))).tag(sort)
                }
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: 4) {
                Text(label)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 10, weight: .semibold))
            }
            .font(Look.font(.medium, 13.5, .footnote))
            .foregroundStyle(Palette.on)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .accessibilityLabel(s.t("lib.trackSortLabel"))
        .accessibilityValue(label)
    }
}

/// A folder of the server: its picture (where the server has one) or the folder sign, its name,
/// a chevron. A tap walks into it.
private struct NetFolderRow: View {
    let entry: NetEntry
    let depth: Int
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let network = model.network
        let pinned = network.pinned(entry, depth: depth) ?? false
        Button {
            // (From a page under the open one: back to it first.)
            if let place = network.place, depth < place.steps.count - 1 { network.go(to: depth) }
            network.open(folder: entry)
        } label: {
            HStack(spacing: 12) {
                NetArtView(art: entry.art, side: 40) {
                    Image(systemName: "folder")
                        .font(.system(size: 17))
                        .foregroundStyle(Palette.mist)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .glassPane(in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                Text(entry.label)
                    .font(BrandType.bodyLarge)
                    .foregroundStyle(Palette.on)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if pinned {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.brass)
                        .accessibilityLabel(s.t("net.pinnedOne"))
                }
                Image(systemName: "chevron.forward")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.mistDim)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .listRowBackground(Color.clear)
        .contextMenu {
            NetPinButton(pinned: pinned) { network.togglePin(entry, depth: depth) }
        }
    }
}

/// A track of the server: its picture (or its number), its title (the signal's colour while it
/// plays), whose and how long, and its format (hi-res in porcelain). No heart, no tags, no
/// checks: it is no file of this device.
private struct NetTrackRow: View {
    let entry: NetEntry
    let play: () -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @Environment(\.live) private var live

    var body: some View {
        let current = model.store.now?.path == entry.id
        Button(action: play) {
            HStack(spacing: 12) {
                NetArtView(art: entry.art, side: 40) {
                    Text(entry.trackNumber.map { s.num($0) } ?? "")
                        .font(Look.font(.regular, 13.5, .footnote).monospacedDigit())
                        .foregroundStyle(Palette.mistDim)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.label)
                        .font(BrandType.bodyLarge)
                        .foregroundStyle(current ? live.text : Palette.on)
                    Text(s.list(entry.artist.map(s.artistLabel), entry.duration.map { Format.clock($0) }))
                        .font(BrandType.small)
                        .foregroundStyle(Palette.mist)
                }
                .lineLimit(1)
                Spacer(minLength: 4)
                if let format = entry.format {
                    Text(format)
                        .font(BrandType.figures)
                        .foregroundStyle(entry.hiRes ? Palette.porcelain : entry.lossy ? Palette.mistDim : Palette.mist)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(entry.label)
        .accessibilityValue(s.list(current ? s.t(model.store.playing ? "common.playing" : "common.pause") : nil, s.netTrackFacts(entry)))
        .accessibilityAddTraits(current ? [.isButton, .isSelected] : .isButton)
        .listRowBackground(Color.clear)
    }
}
