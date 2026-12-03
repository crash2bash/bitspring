import BitSpringModel
import SwiftUI
import UniformTypeIdentifiers

// The presets (Equalizer.svelte's preset column): the heading with Import and New, the presets
// in a row (narrow) or a list (wide), the empty state with the templates; and the sheets and
// panels the screen opens: the headphone picker, the paste sheet, the open and save panels.

/// "Presets", Import (headphone profiles, a file, pasted text) and New (from a template).
struct PresetsHead: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let eq = model.eq
        HStack(spacing: 8) {
            Text(s.t("eq.presets"))
                .font(BrandType.section)
                .foregroundStyle(Palette.on)
                .accessibilityAddTraits(.isHeader)
                .minimumScaleFactor(0.7)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            ImportMenu()
            Menu {
                Section(s.t("eq.newFrom")) {
                    ForEach(EqTemplate.all) { tpl in
                        Button(s.t("eq.tpl.\(tpl.key)")) { eq.create(tpl.make(eq.freshName(s.t("eq.tpl.\(tpl.key)")))) }
                    }
                }
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 32, height: 32)
            }
            .menuIndicator(.hidden)
            .glassButton()
            .tint(Palette.on)
            .accessibilityLabel(s.t("eq.new"))
            .help(s.t("eq.new"))
        }
    }
}

/// Import: the headphone profiles, a file, pasted text.
private struct ImportMenu: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let eq = model.eq
        Menu {
            Button(s.t("eq.importHeadphones"), systemImage: "headphones") { eq.picking = "" }
            Button(s.t("eq.importFile"), systemImage: "doc") { eq.choosingFiles = true }
            Button(s.t("eq.importPaste"), systemImage: "doc.on.clipboard") { eq.pasting = true }
            Section(s.t("eq.importHelp")) {}
        } label: {
            Text(s.t("eq.import"))
                .font(BrandType.label)
                .padding(.horizontal, 4)
                .frame(minHeight: 32)
        }
        .menuIndicator(.hidden)
        .glassButton()
        .tint(Palette.on)
        .fixedSize()
    }
}

/// The presets side by side, the one shown marked (a phone, a phone on its side): a tap plays
/// it on the picked output.
struct PresetStrip: View {
    var inset: CGFloat = 16
    @Environment(AppModel.self) private var model
    /// The safe area beyond the strip's trailing end (the folded Duo's system rail, a phone on
    /// its side): the strip keeps out of it, so its tiles never run under the rail's keys.
    @State private var trailingSafe: CGFloat = 0

    var body: some View {
        let eq = model.eq
        let presets = eq.eqs?.presets ?? []
        let editId = eq.editId
        let heard = eq.heard
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 8) {
                    ForEach(presets) { p in
                        PresetTile(name: p.name, meta: p.preset, selected: p.id == editId, live: p.id == editId && heard) { eq.choose(p.id) }
                            .frame(minWidth: 140, maxWidth: 230)
                            .id(p.id)
                    }
                }
                .padding(.horizontal, inset)
                .fixedSize(horizontal: false, vertical: true)
            }
            .scrollIndicators(.hidden)
            // (A scroll view that meets the safe area's edge draws on into it: one point short
            // of it, it stays inside.)
            .padding(.trailing, trailingSafe > 0 ? 1 : 0)
            .onGeometry({ $0.safeAreaInsets.trailing }) { trailingSafe = $0 }
            .task(id: editId) {
                guard let editId else { return }
                withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo(editId, anchor: .center) }
            }
        }
    }
}

/// The presets one under another (a wide window's side), and the backup of them all.
struct PresetList: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let eq = model.eq
        let editId = eq.editId
        let heard = eq.heard
        VStack(alignment: .leading, spacing: 6) {
            ForEach(eq.eqs?.presets ?? []) { p in
                PresetTile(name: p.name, meta: p.preset, selected: p.id == editId, live: p.id == editId && heard) { eq.choose(p.id) }
            }
            Button(s.t("eq.backup")) { eq.exporting = EqExport(format: .hifi, all: true) }
                .font(BrandType.label)
                .foregroundStyle(Palette.mist)
                .buttonStyle(.plain)
                .frame(minHeight: 44)
            HelpText(s.t("eq.importHelp"))
        }
    }
}

/// One preset: its name, what it is made of, a dot while it plays here.
private struct PresetTile: View {
    let name: String
    let meta: EqPreset
    let selected: Bool
    let live: Bool
    let choose: () -> Void
    @Environment(\.strings) private var s

    var body: some View {
        Button(action: choose) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(name)
                        .font(BrandType.labelLarge)
                        .foregroundStyle(Palette.on)
                        .lineLimit(1)
                    Text(s.presetMeta(meta))
                        .font(BrandType.small)
                        .foregroundStyle(Palette.mist)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if live {
                    // Playing here: porcelain (the curve alone carries the signal's colours).
                    Circle()
                        .fill(Palette.porcelain)
                        .frame(width: 7, height: 7)
                        .shadow(color: Palette.porcelain.opacity(0.5), radius: 4)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(selected ? Color.white.opacity(0.14) : Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(selected ? Palette.porcelain.opacity(0.55) : .clear, lineWidth: 1)
            }
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityValue(live ? s.t("eq.playing") : "")
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
    }
}

/// No presets yet: the templates, the headphone profiles, a file, pasted text.
struct EmptyEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let eq = model.eq
        VStack(alignment: .leading, spacing: 16) {
            Text(s.t("eq.emptyTitle"))
                .font(BrandType.heading)
                .foregroundStyle(Palette.on)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            HelpText(s.t("eq.emptyText"))
            Wrap(spacing: 8) {
                ForEach(EqTemplate.all) { tpl in
                    Button(s.t("eq.tpl.\(tpl.key)")) { eq.create(tpl.make(s.t("eq.tpl.\(tpl.key)"))) }
                        .font(BrandType.label)
                        .glassButton()
                        .tint(Palette.on)
                }
            }
            Wrap(spacing: 10) {
                Button { eq.picking = "" } label: {
                    Text(s.t("eq.importHeadphones")).foregroundStyle(Palette.ink)
                }
                .glassButton(prominent: true)
                Button(s.t("eq.importFile")) { eq.choosingFiles = true }
                    .glassButton()
                Button(s.t("eq.importPaste")) { eq.pasting = true }
                    .glassButton()
            }
            .font(BrandType.labelLarge)
            .tint(Palette.porcelain)
            HelpText(s.t("eq.importHelp"))
        }
    }
}

/// Views in rows, as many to a row as fit, wrapping to the next (the web's flex-wrap).
struct Wrap: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        return CGSize(width: proposal.width ?? rows.map(\.width).max() ?? 0, height: rows.last.map { $0.y + $0.height } ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for row in arrange(width: bounds.width, subviews: subviews) {
            for (i, x) in zip(row.items, row.xs) {
                let size = subviews[i].sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
                subviews[i].place(at: CGPoint(x: bounds.minX + x, y: bounds.minY + row.y), proposal: ProposedViewSize(width: min(size.width, bounds.width), height: size.height))
            }
        }
    }

    private struct Row {
        var items: [Int] = []
        var xs: [CGFloat] = []
        var width: CGFloat = 0
        var y: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var row = Row()
        for (i, sub) in subviews.enumerated() {
            let size = sub.sizeThatFits(ProposedViewSize(width: width, height: nil))
            let w = min(size.width, width)
            if !row.items.isEmpty && row.width + spacing + w > width {
                let y = row.y + row.height + spacing
                rows.append(row)
                row = Row(y: y)
            }
            row.xs.append(row.items.isEmpty ? 0 : row.width + spacing)
            row.width = row.items.isEmpty ? w : row.width + spacing + w
            row.items.append(i)
            row.height = max(row.height, size.height)
        }
        if !row.items.isEmpty { rows.append(row) }
        return rows
    }
}

// MARK: The sheets and panels

/// The preset files the open panel offers (the web's filter); any file in the iPhone's picker,
/// which knows no such types.
private let presetTypes: [UTType] = {
    #if os(macOS)
    ["txt", "cfg", "json", "csv", "tsv", "feq"].compactMap { UTType(filenameExtension: $0) }
    #else
    [.item]
    #endif
}()

/// A preset as the core wrote it, for the save panel (or the document picker) to write.
struct EqTextFile: FileDocument {
    static var readableContentTypes: [UTType] { [.plainText, .json, .commaSeparatedText] }

    var text: String

    init(text: String) {
        self.text = text
    }

    init(configuration: ReadConfiguration) throws {
        text = configuration.file.regularFileContents.map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }

    static func type(of format: EqFormat) -> UTType {
        switch format.ext {
        case "json": .json
        case "csv": .commaSeparatedText
        default: .plainText
        }
    }
}

/// The screen's sheets and panels: the headphone picker, the paste sheet, the open panel for
/// presets and for an impulse response, the save panel for an export.
struct EqSheets: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @State private var document: EqTextFile?
    @State private var saving = false

    func body(content: Content) -> some View {
        @Bindable var eq = model.eq
        content
            .sheet(isPresented: Binding(get: { eq.picking != nil }, set: { if !$0 { eq.picking = nil } })) {
                HeadphonePicker(query: eq.picking ?? "")
                    .environment(model)
                    .environment(\.strings, s)
            }
            .sheet(isPresented: $eq.pasting) {
                PasteSheet()
                    .environment(model)
                    .environment(\.strings, s)
            }
            // (Each panel on a view of its own: two on one view, and only one of them opens.)
            .background {
                Color.clear.fileImporter(isPresented: $eq.choosingFiles, allowedContentTypes: presetTypes, allowsMultipleSelection: true) { result in
                    guard case .success(let urls) = result else { return }
                    importFiles(urls)
                }
            }
            // The text first, from the core; then the panel that writes it.
            .task(id: eq.exporting) {
                guard let ask = eq.exporting else { return }
                if let text = await eq.exportText(ask.format, all: ask.all) {
                    document = EqTextFile(text: text)
                    saving = true
                } else {
                    eq.exporting = nil
                }
            }
            .background {
                Color.clear.fileExporter(isPresented: $saving, document: document, contentType: eq.exporting.map { EqTextFile.type(of: $0.format) } ?? .plainText, defaultFilename: eq.exporting.map { eq.exportName($0.format, all: $0.all) }) { result in
                    switch result {
                    case .success(let url):
                        // On the Mac where it went; on the iPhone its name (the Files app's places
                        // aren't paths anyone reads).
                        eq.exported(to: model.platform == .mac ? url.path(percentEncoded: false) : url.lastPathComponent)
                    case .failure(let error):
                        eq.failed(error.localizedDescription)
                    }
                    eq.exporting = nil
                    document = nil
                }
            }
            .onChange(of: saving) { _, now in
                // (Cancelled: the panel closes without a result.)
                if !now && document != nil {
                    eq.exporting = nil
                    document = nil
                }
            }
    }

    /// Each picked file read by the core, its security scope held until the core has read it.
    private func importFiles(_ urls: [URL]) {
        let eq = model.eq
        let scoped = urls.filter { $0.startAccessingSecurityScopedResource() }
        Task {
            await eq.importFiles(urls.map { $0.path(percentEncoded: false) }).value
            for url in scoped { url.stopAccessingSecurityScopedResource() }
        }
    }
}

/// Paste a preset (Equalizer.svelte's paste dialog): its name, the text, Import.
private struct PasteSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @FocusState private var textFocused: Bool

    var body: some View {
        @Bindable var eq = model.eq
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    HelpText(s.t("eq.pasteHint"))
                    TextField(s.t("eq.defaultName"), text: $eq.pasteName)
                        .font(BrandType.bodyLarge)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityLabel(s.t("eq.name"))
                    // Filter lines are code: left to right, in a fixed-width face, whatever the language.
                    TextEditor(text: $eq.pasteText)
                        .font(.system(.footnote, design: .monospaced))
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                        .scrollContentBackground(.hidden)
                        .padding(8)
                        .frame(minHeight: 200)
                        .background(Palette.well, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(alignment: .topLeading) {
                            if eq.pasteText.isEmpty {
                                Text("Preamp: -6.4 dB\nFilter 1: ON LSC Fc 105 Hz Gain 6.0 dB Q 0.70\nFilter 2: ON PK Fc 2700 Hz Gain -3.1 dB Q 1.41")
                                    .font(.system(.footnote, design: .monospaced))
                                    .foregroundStyle(Palette.mistDim)
                                    .padding(.horizontal, 13)
                                    .padding(.vertical, 16)
                                    .allowsHitTesting(false)
                                    .accessibilityHidden(true)
                            }
                        }
                        .environment(\.layoutDirection, .leftToRight)
                        .focused($textFocused)
                        .accessibilityLabel(s.t("eq.pasteTitle"))
                    if let error = eq.error {
                        Text(s.errorText(error))
                            .font(BrandType.label)
                            .foregroundStyle(Palette.alarm)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityAddTraits(.isStaticText)
                    }
                }
                .padding(16)
            }
            .navigationTitle(s.t("eq.pasteTitle"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(s.t("eq.cancel")) {
                        eq.pasting = false
                        eq.error = nil
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(s.t("eq.pasteImport")) { eq.importText(defaultName: s.t("eq.defaultName")) }
                        .disabled(eq.pasteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .background(Palette.sheet)
        .presentationBackground(Palette.sheet)
        .preferredColorScheme(.dark)
        .environment(\.layoutDirection, s.locale.rtl ? .rightToLeft : .leftToRight)
        #if os(macOS)
        .frame(minWidth: 480, idealWidth: 560, minHeight: 420, idealHeight: 480)
        #endif
        .onAppear { if eq.pasteText.isEmpty { textFocused = true } }
    }
}
