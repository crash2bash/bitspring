import BitSpringModel
import SwiftUI
#if os(macOS)
import AppKit
#endif

/// The library's folders (LibraryFolders.svelte): which are scanned, how much each holds, which
/// folders inside them are skipped (each one included again with a tap), "Skip a folder…" to walk
/// into one and leave a folder out, and the way to add music: a folder on the Mac (the open
/// panel), files on the iPhone, whose library is the app's own folder. Rescan, a scan's progress,
/// and the files that couldn't be read.
struct FoldersSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    /// The folders walked into, for "Skip a folder…".
    @State private var trail: [String] = []
    /// What each library folder holds, by path (asked again whenever the library changes).
    @State private var held: [String: LibrarySubfolder] = [:]

    var body: some View {
        let library = model.library
        let status = library.status ?? LibraryStatus()
        let phone = model.platform == .iPhone
        // Only a scan or a change of the lists is a reason to count again.
        let shape = ([String(status.revision)] + status.folders + [""] + status.skipped).joined(separator: "\n")
        SheetFrame(title: s.t("lib.foldersDialog"), path: $trail) {
            Group {
                #if os(macOS)
                MacLibraryFolders(status: status, held: held, trail: $trail)
                #else
                List {
                    Section {
                        if phone {
                            Text(s.t("lib.iosHelp"))
                                .font(BrandType.body)
                                .foregroundStyle(Palette.mist)
                            Text(s.t("lib.iosOnlyFolder"))
                                .font(BrandType.body)
                                .foregroundStyle(Palette.mist)
                        }
                        ForEach(status.folders, id: \.self) { path in
                            LibraryFolderRow(path: path, status: status, held: held[path], skipInside: { trail = [path] })
                                #if os(iOS)
                                .listRowBackground(Color.clear)
                                .listRowSeparatorTint(Look.rule)
                                #endif
                        }
                        if status.folders.isEmpty {
                            Text(s.t("lib.noFolders"))
                                .font(BrandType.body)
                                .foregroundStyle(Palette.mist)
                        }
                    } header: {
                        Text(s.t(phone ? "lib.iosTitle" : "lib.foldersTitle"))
                            .font(BrandType.section)
                            .foregroundStyle(Palette.mist)
                            .textCase(nil)
                    }
                    Section {
                        Button {
                            if phone {
                                model.sheet = nil
                                model.importTarget = .library
                                model.importing = true
                            } else {
                                model.chooseLibraryFolder()
                            }
                        } label: {
                            Label(s.t(phone ? "common.addFiles" : "lib.addFolder"), systemImage: phone ? "plus" : "folder.badge.plus")
                                .font(BrandType.bodyLarge)
                                .foregroundStyle(Palette.on)
                                .frame(minHeight: 44)
                        }
                        Button {
                            Task { await library.rescan() }
                        } label: {
                            Label(s.t("common.rescan"), systemImage: "arrow.clockwise")
                                .font(BrandType.bodyLarge)
                                .foregroundStyle(Palette.on)
                                .frame(minHeight: 44)
                        }
                        .disabled(status.progress != nil)
                        if let p = status.progress {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(s.t("lib.scanning", ["done": s.num(p.done), "total": s.num(p.total)]))
                                    .font(BrandType.body)
                                    .foregroundStyle(Palette.mist)
                                ProgressView(value: Double(p.done), total: Double(max(p.total, 1)))
                                    .tint(Palette.porcelain)
                            }
                            .padding(.vertical, 4)
                        }
                    } footer: {
                        VStack(alignment: .leading, spacing: 6) {
                            if let error = library.error {
                                Text(s.errorText(error)).foregroundStyle(Palette.alarm)
                            }
                            if status.failed > 0 {
                                Text(s.tn("lib.failed", Double(status.failed))).foregroundStyle(Palette.mist)
                            }
                        }
                        .font(BrandType.small)
                    }
                }
                .listStyle(.plain)
                #endif
            }
            .navigationDestination(for: String.self) { path in
                SkipPicker(path: path, trail: $trail)
            }
            .task(id: shape) {
                let roots = await library.subfolders(nil)
                held = Dictionary(roots.map { ($0.path, $0) }) { first, _ in first }
            }
            #if DEBUG
            // `-skipIn <folder>` (with `-sheet folders`): "Skip a folder…" open in that folder,
            // for checks and screenshots.
            .task {
                if trail.isEmpty, let folder = UserDefaults.standard.string(forKey: "skipIn") { trail = [folder] }
            }
            #endif
        }
    }
}

/// A library folder: its name (the app's own folder by what it is), what it holds and where it
/// is, the folders skipped inside it, and what can be done with it: removed (a folder the user
/// added), skipped (a phone's own, but not on the iPhone, where it is the whole library), or
/// included again (skipped as a whole).
struct LibraryFolderRow: View {
    let path: String
    let status: LibraryStatus
    let held: LibrarySubfolder?
    let skipInside: () -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let library = model.library
        let phone = model.platform == .iPhone
        let fixed = status.fixed.contains(path)
        let own = fixed && phone
        let off = status.skipped.contains(path)
        let name = own ? s.t("lib.ownFolder") : FolderPlace.name(path)
        // The folders skipped inside this one (each belongs to the nearest library folder holding it).
        let except = status.skipped.filter { skipped in
            status.folders.filter { $0 != skipped && FolderPlace.isInside(skipped, $0) }.max { $0.count < $1.count } == path
        }
        let facts = s.list(
            off ? s.t("lib.skippedState") : held.flatMap { own && $0.tracks == 0 ? nil : s.tn("lib.nTracks", Double($0.tracks)) },
            phone ? nil : FolderPlace.parent(path)
        )
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Image(systemName: off ? "folder.badge.minus" : "folder")
                    .foregroundStyle(off ? Palette.mistDim : Palette.mist)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name)
                        .font(BrandType.bodyLarge)
                        .foregroundStyle(off ? Palette.mist : Palette.on)
                    if !facts.isEmpty {
                        Text(facts)
                            .font(BrandType.small)
                            .foregroundStyle(Palette.mist)
                            .lineLimit(2)
                            .truncationMode(.middle)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(path)
                if off {
                    Button(s.t("lib.include")) { Task { await library.unskipFolder(path) } }
                        .accessibilityLabel(s.t("lib.includeFolder", ["path": name]))
                        .glassButton()
                } else if fixed {
                    if !phone {
                        Button(s.t("lib.skip")) { Task { await library.skipFolder(path) } }
                            .accessibilityLabel(s.t("lib.skipThis", ["path": name]))
                            .glassButton()
                    }
                } else {
                    Button(s.t("lib.remove"), role: .destructive) { Task { await library.removeFolder(path) } }
                        .accessibilityLabel(s.t("lib.removeFolder", ["path": path]))
                        .glassButton()
                }
            }
            .font(BrandType.label)
            if !off && (!except.isEmpty || held?.hasSubfolders == true) {
                // What is left out of this folder reads on from its name: "Music, except Recordings".
                HStack(spacing: 6) {
                    if !except.isEmpty {
                        Text(s.t("lib.except"))
                            .font(BrandType.small)
                            .foregroundStyle(Palette.mist)
                    }
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(except, id: \.self) { skipped in
                                let below = FolderPlace.parts(String(skipped.dropFirst(path.count))).joined(separator: " / ")
                                Button { Task { await library.unskipFolder(skipped) } } label: {
                                    HStack(spacing: 4) {
                                        Text(below)
                                        Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                                    }
                                    .font(BrandType.small)
                                    .padding(.horizontal, 10)
                                    .frame(minHeight: 30)
                                }
                                .buttonStyle(.plain)
                                .glassPane(in: Capsule(), interactive: true)
                                .accessibilityLabel(s.t("lib.includeFolder", ["path": below]))
                            }
                            if held?.hasSubfolders == true {
                                Button(action: skipInside) {
                                    Text(s.t("lib.skipFolder"))
                                        .font(BrandType.small)
                                        .underline()
                                        .frame(minHeight: 30)
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(Palette.mist)
                            }
                        }
                    }
                }
                .padding(.leading, 34)
            }
        }
        .padding(.vertical, 4)
    }
}

/// "Skip a folder…": the folders holding library tracks inside one, each to walk into (where it
/// has folders of its own) or skip with everything in it.
private struct SkipPicker: View {
    let path: String
    @Binding var trail: [String]
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @State private var choices: [LibrarySubfolder]?

    var body: some View {
        #if os(macOS)
        MacSkipList(path: path, trail: $trail)
        #else
        list
        #endif
    }

    private var list: some View {
        let library = model.library
        return List {
            Section {
                Text(s.t("lib.skipHelp"))
                    .font(BrandType.body)
                    .foregroundStyle(Palette.mist)
            }
            if let choices {
                if choices.isEmpty {
                    Text(s.t("lib.skipNone"))
                        .font(BrandType.body)
                        .foregroundStyle(Palette.mist)
                }
                ForEach(choices) { folder in
                    HStack(spacing: 12) {
                        Button {
                            trail.append(folder.path)
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(folder.name).font(BrandType.bodyLarge).foregroundStyle(Palette.on)
                                    Text(s.tn("lib.nTracks", Double(folder.tracks))).font(BrandType.small).foregroundStyle(Palette.mist)
                                }
                                Spacer(minLength: 0)
                                if folder.hasSubfolders {
                                    Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(Palette.mistDim)
                                }
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(!folder.hasSubfolders)
                        .accessibilityLabel(folder.hasSubfolders ? s.t("lib.openFolder", ["name": folder.name]) : folder.name)
                        Button(s.t("lib.skip")) {
                            Task {
                                await library.skipFolder(folder.path)
                                trail = []
                            }
                        }
                        .font(BrandType.label)
                        .glassButton()
                        .accessibilityLabel(s.t("lib.skipThis", ["path": folder.name]))
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .navigationTitle(FolderPlace.name(path))
        .task { choices = await library.subfolders(path) }
    }
}

extension AppModel {
    /// Mac: "Add folder" / "Choose folder": the open panel, for folders; the one chosen joins
    /// the library (the core keeps the sandbox's bookmark for it, made while the panel's
    /// permission is live). iPhone: the library is the app's folder; nothing to choose.
    public func chooseLibraryFolder() {
        #if os(macOS)
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.title = strings.t("dialog.musicFolder")
        panel.prompt = strings.t("lib.chooseFolder")
        let library = library
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            _ = url.startAccessingSecurityScopedResource()
            // (A folder's URL ends in a slash; the core's folders don't.)
            var path = url.path(percentEncoded: false)
            while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
            Task { @MainActor in await library.addFolder(path) }
        }
        #endif
    }
}
