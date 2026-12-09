import BitSpringModel
import SwiftUI
import UniformTypeIdentifiers

// The playlists' sheets and panels, hung on the whole app (they open from any tab): the picker
// that adds to a playlist (PlaylistPicker.svelte and AddToPlaylist.svelte in one), the smart
// playlist's editor (SmartEditor.svelte), the paste sheet, the open panel for playlist files,
// the save panel for an export, and the tag editor.

struct LibrarySheets: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    func body(content: Content) -> some View {
        @Bindable var playlists = model.playlists
        @Bindable var network = model.network
        @Bindable var model = model
        content
            .sheet(item: $playlists.picking) { _ in
                PlaylistPicker()
                    .modifier(SheetEnvironment(model: model, strings: s))
            }
            // (The Network section's form for a computer: from its list, or where one asked for a login.)
            .sheet(item: $network.form) { _ in
                NetworkForm()
                    .modifier(SheetEnvironment(model: model, strings: s))
            }
            .sheet(item: $playlists.smartEdit) { _ in
                SmartEditor()
                    .modifier(SheetEnvironment(model: model, strings: s))
            }
            .sheet(isPresented: $playlists.pasting) {
                PastePlaylist()
                    .modifier(SheetEnvironment(model: model, strings: s))
            }
            .sheet(item: $model.tagEditor) { editor in
                TagEditorSheet(editor: editor)
                    .modifier(SheetEnvironment(model: model, strings: s))
            }
            // A track's quality report; its "blind test against another file" starts once it
            // has gone.
            .sheet(item: Bindable(model.checks).shown, onDismiss: { model.startPendingAbx() }) { track in
                QualitySheet(track: track)
                    .modifier(SheetEnvironment(model: model, strings: s))
            }
            // The blind test: dismissed however (a swipe, Esc, the close key), the test ends and
            // the player is given back.
            .sheet(item: Binding(get: { model.abx.request }, set: { if $0 == nil { model.abx.close() } })) { _ in
                AbxSheet()
                    .modifier(SheetEnvironment(model: model, strings: s))
            }
            // (Each panel on a view of its own: two on one view, and only one of them opens.)
            .background {
                Color.clear.fileImporter(isPresented: $playlists.choosingFiles, allowedContentTypes: Self.importTypes, allowsMultipleSelection: true) { result in
                    guard case .success(let urls) = result else { return }
                    importFiles(urls)
                }
            }
            .modifier(PlaylistSavePanel())
    }

    /// What the core reads: M3U, PLS, XSPF, WPL and ZPL, iTunes and Music XML, CSV and TSV, text.
    /// XSPF, WPL and ZPL have no type of the system's: `UTType(filenameExtension:)` gives each its
    /// dynamic type, the one Files gives such a file too, so the picker offers them (checked in the
    /// iPhone simulator: all seven of the web UI's extensions can be picked, an audio file can't).
    static let importTypes: [UTType] = {
        let named = ["m3u", "m3u8", "pls", "xspf", "wpl", "zpl", "xml", "csv", "tsv", "txt"].compactMap { UTType(filenameExtension: $0) }
        return named + [.m3uPlaylist, .plainText, .xml, .commaSeparatedText, .tabSeparatedText]
    }()

    /// Each picked file read by the core, its security scope held until the core has read it.
    private func importFiles(_ urls: [URL]) {
        let playlists = model.playlists
        let scoped = urls.filter { $0.startAccessingSecurityScopedResource() }
        Task {
            await playlists.importFiles(urls.map { $0.path(percentEncoded: false) })
            for url in scoped { url.stopAccessingSecurityScopedResource() }
        }
    }
}

/// The Mac's save panel for an export: the text written by the core first, then the panel that
/// saves it, then the core writes it again where it went. (The iPhone's export goes into the
/// app's folder in Files, as the web UI's: ``PlaylistStore/exportToFiles(_:)``.)
private struct PlaylistSavePanel: ViewModifier {
    @Environment(AppModel.self) private var model
    @State private var document: PlaylistFile?
    @State private var saving = false

    func body(content: Content) -> some View {
        #if os(macOS)
        @Bindable var playlists = model.playlists
        content
            // The text first, written by the core; then the panel that saves it.
            .task(id: playlists.exporting) {
                guard let format = playlists.exporting else { return }
                do {
                    let folder = FileManager.default.temporaryDirectory.appending(path: "Exported playlists", directoryHint: .isDirectory)
                    let url = try await playlists.exportFile(format, into: folder)
                    document = PlaylistFile(text: try String(contentsOf: url, encoding: .utf8))
                    saving = true
                } catch {
                    playlists.failed(error.localizedDescription)
                    playlists.exporting = nil
                }
            }
            .background {
                Color.clear.fileExporter(isPresented: $saving, document: document, contentType: playlists.exporting.map(PlaylistFile.type) ?? .plainText, defaultFilename: playlists.exporting.map { playlists.exportName($0) }) { result in
                    switch result {
                    case .success(let url):
                        // Written again by the core where it went: a file below the playlist is
                        // named relative to it, so a folder of music and its playlist can move
                        // as a whole (the web UI hands the core the path the same way).
                        let scoped = url.startAccessingSecurityScopedResource()
                        Task {
                            await playlists.export(to: url.path(percentEncoded: false))
                            if scoped { url.stopAccessingSecurityScopedResource() }
                        }
                    case .failure(let error):
                        playlists.failed(error.localizedDescription)
                    }
                    playlists.exporting = nil
                    document = nil
                }
            }
            .onChange(of: saving) { _, now in
                // (Cancelled: the panel closes without a result.)
                if !now && document != nil {
                    playlists.exporting = nil
                    document = nil
                }
            }
        #else
        content
        #endif
    }
}

/// What a sheet needs from the app (sheets inherit no environment): the model, the language and
/// its direction, the dark look.
struct SheetEnvironment: ViewModifier {
    let model: AppModel
    let strings: Strings

    func body(content: Content) -> some View {
        content
            .environment(model)
            .environment(\.strings, strings)
            .environment(\.live, LiveColors(model.store.signal))
            .environment(\.layoutDirection, strings.locale.rtl ? .rightToLeft : .leftToRight)
            .environment(\.locale, strings.systemLocale)
            .preferredColorScheme(.dark)
            .tint(Palette.porcelain)
    }
}

/// A playlist written out, for the save panel.
struct PlaylistFile: FileDocument {
    static let readableContentTypes: [UTType] = [.plainText]
    let text: String

    init(text: String) {
        self.text = text
    }

    init(configuration: ReadConfiguration) throws {
        text = String(decoding: configuration.file.regularFileContents ?? Data(), as: UTF8.self)
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }

    static func type(of format: PlaylistFormat) -> UTType {
        switch format {
        case .m3u8: UTType(filenameExtension: "m3u8", conformingTo: .m3uPlaylist) ?? .m3uPlaylist
        case .pls: UTType(filenameExtension: "pls", conformingTo: .plainText) ?? .plainText
        case .xspf: UTType(filenameExtension: "xspf", conformingTo: .xml) ?? .xml
        case .csv: .commaSeparatedText
        }
    }
}

/// A sheet's frame for the playlists' sheets: its own navigation for the title and the keys, the
/// sheet's solid ground, a size of its own on the Mac.
private struct PlaylistSheetFrame<Content: View>: View {
    let title: String
    let keys: [SheetKey]
    @ViewBuilder let content: Content

    var body: some View {
        #if os(macOS)
        MacSheetChrome(title: title, keys: keys) {
            content.scrollContentBackground(.hidden)
        }
        .frame(minWidth: 480, idealWidth: 560, minHeight: 440, idealHeight: 560)
        #else
        NavigationStack {
            content
                .scrollContentBackground(.hidden)
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { SheetKeys(keys: keys) }
        }
        .sheetGround()
        #endif
    }
}

// MARK: The picker

/// Which playlist something goes into (a track, an album, the queue, what plays): the
/// playlists (not smart ones) with how many tracks, a tick where the one track is in already
/// (picking that one takes it out), a search over their names, and a new playlist made of it.
struct PlaylistPicker: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @FocusState private var naming: Bool

    var body: some View {
        @Bindable var playlists = model.playlists
        let pick = playlists.picking
        PlaylistSheetFrame(title: s.t("pl.addDialog"), keys: [SheetKey(role: .close, label: s.t("q.close")) { playlists.picking = nil }]) {
            List {
                if let pick {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(pick.title)
                            .font(BrandType.labelLarge)
                            .foregroundStyle(Palette.on)
                            .lineLimit(2)
                        if let sub = pick.subtitle {
                            Text(sub)
                                .font(BrandType.body)
                                .foregroundStyle(Palette.mist)
                                .lineLimit(1)
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .listRowBackground(Color.clear)
                }
                Section {
                    if playlists.pickNaming {
                        HStack(spacing: 10) {
                            // Back to the playlists (none to go back to: naming is all there is).
                            if !(playlists.pickLists?.isEmpty ?? true) {
                                Button { playlists.pickNaming = false } label: {
                                    Image(systemName: "chevron.backward")
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(Palette.on)
                                        .frame(width: model.platform == .mac ? 36 : 44, height: model.platform == .mac ? 36 : 44)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .help(s.t("lib.back"))
                                .accessibilityLabel(s.t("lib.back"))
                            }
                            TextField(s.t("pl.name"), text: $playlists.pickName)
                                .font(BrandType.bodyLarge)
                                .sheetField()
                                .focused($naming)
                                .submitLabel(.done)
                                .onSubmit { playlists.pickCreate(defaultName: s.t("pl.defaultName")) }
                                .accessibilityLabel(s.t("pl.newName"))
                            Button(s.t("pl.create")) { playlists.pickCreate(defaultName: s.t("pl.defaultName")) }
                                .disabled(playlists.pickingBusy)
                                .font(BrandType.labelLarge)
                                .glassButton(prominent: true)
                                .tint(Palette.porcelain.opacity(0.35))
                        }
                        .frame(minHeight: 48)
                        .onAppear { naming = true }
                        .listRowBackground(Color.clear)
                    } else {
                        Button { playlists.pickNaming = true } label: {
                            Label(s.t("pl.newEllipsis"), systemImage: "plus")
                                .font(BrandType.labelLarge)
                                .foregroundStyle(Palette.on)
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(Color.clear)
                    }
                }
                if let error = playlists.pickError {
                    Text(s.errorText(error))
                        .font(BrandType.label)
                        .foregroundStyle(Palette.alarm)
                        .listRowBackground(Color.clear)
                }
                Section {
                    ForEach(playlists.pickShown) { p in
                        row(p)
                    }
                }
            }
            .listStyle(.plain)
            #if os(macOS)
            // (In line with the sheet's name and search field.)
            .padding(.horizontal, 14)
            #endif
            .environment(\.defaultMinListRowHeight, 52)
            .modifier(PickerSearch(text: $playlists.pickQuery, shown: (playlists.pickLists?.count ?? 0) > 0, prompt: s.t("lib.search")))
        }
        .presentationDetents([.medium, .large])
    }

    private func row(_ p: PlaylistSummary) -> some View {
        let playlists = model.playlists
        let here = playlists.holds(p)
        return Button { playlists.pickInto(p) } label: {
            HStack(spacing: 12) {
                Image(systemName: "checkmark")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Palette.on)
                    .opacity(here ? 1 : 0)
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 1) {
                    Text(p.name)
                        .font(BrandType.bodyLarge)
                        .foregroundStyle(Palette.on)
                        .lineLimit(1)
                    Text(s.tn("lib.nTracks", Double(p.count)))
                        .font(BrandType.small)
                        .foregroundStyle(Palette.mist)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(s.t(here ? "pl.removeShort" : "pl.addShort"))
                    .font(BrandType.label)
                    .foregroundStyle(here ? Palette.mist : Palette.on)
            }
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(playlists.pickingBusy)
        .listRowBackground(Color.clear)
        .listRowSeparatorTint(Look.rule)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(s.t(here ? "pl.removeFrom" : "pl.addTo", ["name": p.name]))
        .accessibilityValue(s.tn("lib.nTracks", Double(p.count)))
        .accessibilityAddTraits(here ? [.isButton, .isSelected] : .isButton)
    }
}

/// The picker's search over the playlists' names, once there are any.
private struct PickerSearch: ViewModifier {
    @Binding var text: String
    let shown: Bool
    let prompt: String
    @Environment(\.strings) private var s

    func body(content: Content) -> some View {
        if shown {
            #if os(iOS)
            content.searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always), prompt: Text(prompt))
            #else
            // (No toolbar on the Mac's sheets to hold the system's search: the app's own field
            // of glass, over the list, as the headphone profiles have it.)
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Web.mist)
                        .accessibilityHidden(true)
                    TextField(prompt, text: $text)
                        .textFieldStyle(.plain)
                        .font(Web.font(.regular, 14))
                        .foregroundStyle(Web.porcelain)
                        .onExitCommand { text = "" }
                    if !text.isEmpty {
                        Button { text = "" } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(Web.mist)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(s.t("queue.clear"))
                    }
                }
                .padding(.horizontal, 13)
                .frame(height: 34)
                .glassSurface(Capsule(), interactive: true)
                .padding(.horizontal, 24)
                .padding(.top, 8)
                .padding(.bottom, 6)
                content
            }
            #endif
        } else {
            content
        }
    }
}

// MARK: Paste a list

/// A list pasted in (Playlists.svelte's paste form): "Artist — Title" lines, file paths, a
/// playlist file's contents; its name; Import.
private struct PastePlaylist: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @FocusState private var textFocused: Bool

    var body: some View {
        @Bindable var playlists = model.playlists
        PlaylistSheetFrame(title: s.t("pl.paste"), keys: [
            SheetKey(role: .cancel, label: s.t("pl.cancel")) {
                playlists.pasting = false
                playlists.error = nil
            },
            SheetKey(role: .confirm, label: s.t("pl.importButton"), disabled: playlists.busy || playlists.pasteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
                Task { await playlists.importText(defaultName: s.t("pl.importedName")) }
            }
        ]) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    // (No links to a streaming service: the Apple builds have no streaming yet.)
                    HelpText(s.t("pl.pasteHintLocal"))
                    TextEditor(text: $playlists.pasteText)
                        .font(BrandType.bodyLarge)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                        .scrollContentBackground(.hidden)
                        .padding(8)
                        .frame(minHeight: 200)
                        .background(Palette.well, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(alignment: .topLeading) {
                            if playlists.pasteText.isEmpty {
                                Text("Miles Davis — So What\nJohn Coltrane — Naima")
                                    .font(BrandType.bodyLarge)
                                    .foregroundStyle(Palette.mistDim)
                                    .padding(.horizontal, 13)
                                    .padding(.vertical, 16)
                                    .allowsHitTesting(false)
                                    .accessibilityHidden(true)
                            }
                        }
                        .focused($textFocused)
                        .accessibilityLabel(s.t("pl.trackList"))
                    TextField(s.t("pl.name"), text: $playlists.pasteName)
                        .font(BrandType.bodyLarge)
                        .sheetField()
                        .accessibilityLabel(s.t("pl.name"))
                        // Return in the name imports (the web UI's form submits).
                        .onSubmit {
                            guard !playlists.busy, !playlists.pasteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                            Task { await playlists.importText(defaultName: s.t("pl.importedName")) }
                        }
                    if let error = playlists.error {
                        Text(s.errorText(error))
                            .font(BrandType.label)
                            .foregroundStyle(Palette.alarm)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(16)
            }
        }
        .onAppear { if playlists.pasteText.isEmpty { textFocused = true } }
    }
}

// MARK: The smart playlist's editor

/// A smart playlist's rules (SmartEditor.svelte): its name, all or any of the rules, each rule
/// a field, a condition and what to compare with, the order, and a limit.
private struct SmartEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @Environment(\.dynamicTypeSize) private var typeSize
    /// The editor's own width: the rules' three parts side by side where they fit.
    @State private var width: CGFloat = 400

    var body: some View {
        @Bindable var playlists = model.playlists
        let ratings = model.library.ratingsShown
        PlaylistSheetFrame(title: s.t("sp.title"), keys: [
            SheetKey(role: .cancel, label: s.t("pl.cancel")) { playlists.smartEdit = nil },
            SheetKey(role: .confirm, label: s.t("tags.save")) { playlists.saveSmart(defaultName: s.t("sp.defaultName")) }
        ]) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HelpText(s.t("sp.note"))
                    if let draft = playlists.smartEdit {
                        SettingsCard {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(s.t("pl.name")).font(BrandType.label).foregroundStyle(Palette.mist)
                                TextField(s.t("pl.name"), text: Binding(get: { playlists.smartEdit?.name ?? "" }, set: { playlists.smartEdit?.name = $0 }))
                                    .font(BrandType.bodyLarge)
                                    .sheetField()
                                    .accessibilityLabel(s.t("pl.name"))
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(s.t("sp.match")).font(BrandType.label).foregroundStyle(Palette.mist)
                                MenuChoice(label: s.t("sp.match"), selection: draft.matchAll, options: [(true, s.t("sp.all")), (false, s.t("sp.any"))]) {
                                    playlists.smartEdit?.matchAll = $0
                                }
                            }
                        }
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(draft.rows) { row in
                                RuleRow(row: row, fields: Smart.fields(ratings: ratings, rules: draft.rows.map(\.rule)), sideBySide: width >= 560 && !typeSize.isAccessibilitySize)
                            }
                            Button { playlists.smartEdit?.add() } label: {
                                Label(s.t("sp.add"), systemImage: "plus")
                                    .font(BrandType.labelLarge)
                                    .frame(minHeight: 36)
                            }
                            .glassButton()
                            .foregroundStyle(Palette.on)
                        }
                        SettingsCard {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(s.t("sp.sort")).font(BrandType.label).foregroundStyle(Palette.mist)
                                MenuChoice(label: s.t("sp.sort"), selection: draft.sort, options: Smart.sorts(ratings: ratings, sort: draft.sort).map { ($0, s.t("sp.sort.\($0)")) }) {
                                    playlists.smartEdit?.sort = $0
                                }
                            }
                            Toggle(isOn: Binding(get: { playlists.smartEdit?.limited ?? false }, set: { playlists.smartEdit?.limited = $0 })) {
                                Text(s.t("sp.limit")).font(BrandType.labelLarge).foregroundStyle(Palette.on)
                            }
                            .toggleStyle(.switch)
                            .tint(Palette.porcelain)
                            .frame(minHeight: 44)
                            TextField("100", text: Binding(get: { playlists.smartEdit?.limit ?? "" }, set: { playlists.smartEdit?.limit = $0 }))
                                .font(BrandType.bodyLarge)
                                .sheetField()
                                .frame(maxWidth: 160)
                                #if os(iOS)
                                .keyboardType(.numberPad)
                                #endif
                                .disabled(!draft.limited)
                                .accessibilityLabel(s.t("sp.limit"))
                        }
                    }
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .padding(16)
            }
            .scrollDismissesKeyboard(.interactively)
            .onGeometry({ $0.size.width }) { width = $0 }
        }
    }
}

/// One rule: the field, the condition, and the value (typed, the quality check's word, or none
/// for a yes or no), and the way to take it out. The three side by side where the editor is
/// wide; the value under the other two where it isn't (a phone, the large type sizes). One layout whose
/// shape changes, so a value being typed survives a resize.
private struct RuleRow: View {
    let row: SmartDraft.Row
    let fields: [String]
    let sideBySide: Bool
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let playlists = model.playlists
        let rule = row.rule
        let kind = Smart.kind(of: rule.field)
        let layout = sideBySide ? AnyLayout(HStackLayout(alignment: .center, spacing: 14)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
        HStack(alignment: sideBySide ? .center : .top, spacing: 8) {
            layout {
                let ops = Smart.ops(kind)
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    MenuChoice(label: s.t("sp.field"), selection: rule.field, options: (fields.contains(rule.field) ? fields : fields + [rule.field]).map { ($0, s.t("sp.f.\($0)")) }) {
                        playlists.smartEdit?.setField(row.id, $0)
                    }
                    MenuChoice(label: s.t("sp.condition"), selection: rule.op, options: (ops.contains(rule.op) ? ops : ops + [rule.op]).map { ($0, s.t("sp.op.\($0)")) }) {
                        binding(\.op).wrappedValue = $0
                    }
                }
                switch kind {
                case .quality:
                    MenuChoice(label: s.t("sp.value"), selection: rule.value, options: (Smart.quality.contains(rule.value) ? Smart.quality : Smart.quality + [rule.value]).map { ($0, s.t("sp.q.\($0)")) }) {
                        binding(\.value).wrappedValue = $0
                    }
                case .flag:
                    EmptyView()
                default:
                    TextField(s.t("sp.value"), text: binding(\.value))
                        .font(BrandType.bodyLarge)
                        .sheetField()
                        .frame(minWidth: 80, maxWidth: sideBySide ? 200 : .infinity)
                        #if os(iOS)
                        .keyboardType(kind == .text ? .default : kind == .days ? .numberPad : .decimalPad)
                        #endif
                        .accessibilityLabel(s.t("sp.value"))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button { playlists.smartEdit?.rows.removeAll { $0.id == row.id } } label: {
                Image(systemName: "minus.circle")
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(Palette.mist)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(s.t("sp.remove"))
            .help(s.t("sp.remove"))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func binding(_ key: WritableKeyPath<SmartRule, String>) -> Binding<String> {
        let playlists = model.playlists
        let id = row.id
        return Binding(
            get: { playlists.smartEdit?.rows.first { $0.id == id }?.rule[keyPath: key] ?? "" },
            set: { value in
                guard let i = playlists.smartEdit?.rows.firstIndex(where: { $0.id == id }) else { return }
                playlists.smartEdit?.rows[i].rule[keyPath: key] = value
            }
        )
    }
}

/// One of several choices as a menu that shows the one chosen, in the app's type, its words
/// wrapping rather than squeezed: the rule editor's fields, conditions and orders.
struct MenuChoice<Value: Hashable>: View {
    let label: String
    let selection: Value
    let options: [(Value, String)]
    let pick: (Value) -> Void

    var body: some View {
        let shown = options.first { $0.0 == selection }?.1 ?? ""
        Menu {
            ForEach(options, id: \.0) { value, name in
                Button {
                    if value != selection { pick(value) }
                } label: {
                    if value == selection {
                        Label(name, systemImage: "checkmark")
                    } else {
                        Text(name)
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text(shown)
                    .font(BrandType.labelLarge)
                    .foregroundStyle(Palette.on)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Palette.mist)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityValue(shown)
    }
}
