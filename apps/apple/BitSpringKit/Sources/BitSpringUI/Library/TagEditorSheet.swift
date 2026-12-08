import BitSpringModel
import SwiftUI

/// The tag editor (TagEditor.svelte), for an album or one track: the album's fields (a field
/// whose tracks differ says "Several values" until something is typed in it), then each track's
/// number, title and artist; Save writes only what changed, a few files at a time, and says how
/// far it has got. Files of a kind it can't write are left out and said to be; a file the core
/// refuses is named with its reason, and the sheet stays open.
struct TagEditorSheet: View {
    let editor: TagEditor
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @Environment(\.dynamicTypeSize) private var typeSize
    /// The sheet's own width: a track's three fields side by side where they fit.
    @State private var width: CGFloat = 400

    var body: some View {
        let draft = editor.draft
        let tableWide = width >= 520 && !typeSize.isAccessibilitySize
        let keys = [
            SheetKey(role: .cancel, label: s.t("pl.cancel"), disabled: editor.isSaving) { model.tagEditor = nil },
            SheetKey(role: .confirm, label: s.t("tags.save"), disabled: editor.isSaving || draft.writable.isEmpty) {
                let s = s
                Task { await editor.save { s.errorText($0) } }
            }
        ]
        frame(keys) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HelpText(s.t("tags.note"))
                    if !draft.writable.isEmpty {
                        SettingsCard {
                            ForEach(TagDraft.AlbumField.allCases, id: \.self) { f in
                                AlbumFieldRow(editor: editor, field: f)
                            }
                        }
                        SettingsCard(title: s.t("tags.tracks")) {
                            if tableWide {
                                // (Laid out as the rows are, so each name heads its column.)
                                HStack(spacing: 8) {
                                    HStack(spacing: 8) {
                                        Text(s.t("tags.number")).frame(width: 56, alignment: .leading)
                                        Text(s.t("tags.trackTitle")).frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    Text(s.t("tags.artist")).frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .font(BrandType.label)
                                .foregroundStyle(Palette.mist)
                                .accessibilityHidden(true)
                            }
                            ForEach(draft.rows) { row in
                                TrackFieldsRow(editor: editor, row: row, wide: tableWide)
                            }
                        }
                    }
                    if draft.readOnly > 0 {
                        NoticeText(s.t("tags.readOnly"))
                    }
                    ForEach(Array(editor.failures.enumerated()), id: \.offset) { _, failure in
                        Text(failure)
                            .font(BrandType.label)
                            .foregroundStyle(Palette.alarm)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .padding(16)
            }
            .scrollDismissesKeyboard(.interactively)
            .onGeometry({ $0.size.width }) { width = $0 }
            .disabled(editor.isSaving)
            .safeAreaInset(edge: .bottom) {
                if let p = editor.saving {
                    HStack(spacing: 10) {
                        ProgressView(value: Double(p.done), total: Double(max(p.total, 1)))
                            .tint(Palette.porcelain)
                            .frame(maxWidth: 160)
                        Text(s.t("tags.saving", ["done": s.num(p.done), "total": s.num(p.total)]))
                            .font(BrandType.label)
                            .foregroundStyle(Palette.on)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity)
                    .sheetGround(presentation: false)
                    .accessibilityElement(children: .combine)
                }
            }
        }
        // Not swiped away while files are being written.
        .interactiveDismissDisabled(editor.isSaving)
        .onChange(of: editor.finished) { _, done in
            if done { model.tagEditor = nil }
        }
    }

    /// The editor in the sheet's frame: the Mac's own (its name and keys at the top), or the
    /// navigation bar's on the iPhone.
    @ViewBuilder
    private func frame(_ keys: [SheetKey], @ViewBuilder content: () -> some View) -> some View {
        #if os(macOS)
        MacSheetChrome(title: s.t("tags.edit"), keys: keys, content: content)
            .frame(minWidth: 560, idealWidth: 680, minHeight: 480, idealHeight: 620)
        #else
        NavigationStack {
            content()
                .navigationTitle(s.t("tags.edit"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { SheetKeys(keys: keys) }
        }
        .sheetGround()
        #endif
    }
}

/// An album field: its name over the field, "Several values" in it while the tracks differ.
private struct AlbumFieldRow: View {
    let editor: TagEditor
    let field: TagDraft.AlbumField
    @Environment(\.strings) private var s

    var body: some View {
        let draft = editor.draft
        VStack(alignment: .leading, spacing: 4) {
            Text(s.t(field.labelKey))
                .font(BrandType.label)
                .foregroundStyle(Palette.mist)
            TextField(draft.isMixed(field) ? s.t("tags.mixed") : "", text: Binding(
                get: { editor.draft.album[field] ?? "" },
                set: { editor.draft.setAlbum(field, $0) }
            ))
            .font(BrandType.bodyLarge)
            .sheetField()
            #if os(iOS)
            .keyboardType(field == .year ? .numberPad : .default)
            #endif
            .accessibilityLabel(s.t(field.labelKey))
            .accessibilityValue(draft.isMixed(field) ? s.t("tags.mixed") : editor.draft.album[field] ?? "")
        }
    }
}

/// A track's number, title and artist: side by side where the sheet is wide, else the number
/// and the title on one line and the artist under them. One layout whose shape changes, so what
/// is being typed survives a resize.
private struct TrackFieldsRow: View {
    let editor: TagEditor
    let row: TagDraft.Row
    let wide: Bool
    @Environment(\.strings) private var s
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = wide ? AnyLayout(HStackLayout(spacing: 8)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
        layout {
            HStack(spacing: 8) {
                field(s.t("tags.number"), \.number)
                    .frame(width: typeSize.isAccessibilitySize ? 96 : 56)
                    #if os(iOS)
                    .keyboardType(.numberPad)
                    #endif
                field(s.t("tags.trackTitle"), \.title)
            }
            field(s.t("tags.artist"), \.artist)
        }
        .padding(.vertical, wide ? 0 : 4)
    }

    private func field(_ label: String, _ key: WritableKeyPath<TagDraft.Row, String>) -> some View {
        let editor = editor
        let path = row.path
        return TextField(wide ? "" : label, text: Binding(
            get: { editor.draft.rows.first { $0.path == path }?[keyPath: key] ?? "" },
            set: { value in
                guard let i = editor.draft.rows.firstIndex(where: { $0.path == path }) else { return }
                editor.draft.rows[i][keyPath: key] = value
            }
        ))
        .font(BrandType.bodyLarge)
        .sheetField()
        .frame(maxWidth: .infinity)
        .accessibilityLabel(label)
    }
}
