import BitSpringModel
import SwiftUI

/// How the equalizer is laid out in the space its tab is given, never by device or orientation
/// (the web UI's phone layout is a width up to 700 or a height up to 500):
enum EqArrangement: Equatable {
    /// One column that scrolls: the presets, the curve at a usable height, the bands below (an
    /// upright phone, the folded Duo).
    case narrow
    /// The curve on the leading side, as tall as the space; the rest scrolling beside it (a phone
    /// on its side).
    case side
    /// The curve and the bands on the leading side, the presets, the headphones and the
    /// convolution on the other (the unfolded Duo, a Mac window).
    case wide

    init(size: CGSize) {
        if size.width >= 700 && size.height >= 420 {
            self = .wide
        } else if size.width > size.height && size.width >= 560 {
            self = .side
        } else {
            self = .narrow
        }
    }

    /// The curve's height for a column `width` wide: wide enough to aim at a band, never a strip.
    static func curveHeight(width: CGFloat, wide: Bool) -> CGFloat {
        wide ? min(max(width * 0.56, 240), 420) : min(max(width * 0.62, 220), 340)
    }
}

/// The Equalizer tab (Equalizer.svelte): the presets, the editor of the one the picked output
/// shows (its switch, name and tools, compare and phase, the curve, preamp, balance and scale, the
/// bands), import and export, the headphone profiles and the convolution file. Its state lives in
/// ``EqStore``, above every layout, so a fold or a resize keeps the draft, the band selected,
/// the undo steps and an open picker.
struct EqualizerScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @Environment(\.layoutDirection) private var direction
    @State private var size = CGSize.zero
    @State private var split: CGFloat?
    @State private var bandsExpanded = false
    @State private var bandKeys = BandKeys()

    var body: some View {
        let eq = model.eq
        let arrangement = EqArrangement(size: size)
        Group {
            if eq.eqs == nil {
                // (Until the first answer: nothing to say yet.)
                Color.clear
            } else if eq.eqs?.presets.isEmpty == true {
                ScrollView {
                    EmptyEditor()
                        .padding(.horizontal, 20)
                        .padding(.vertical, 12)
                        .frame(maxWidth: 620)
                        .frame(maxWidth: .infinity)
                }
            } else {
                switch arrangement {
                case .narrow: NarrowEqualizer(width: size.width, bandsExpanded: $bandsExpanded)
                case .side: SideEqualizer(size: size, bandsExpanded: $bandsExpanded)
                case .wide: WideEqualizer(size: size, split: split, bandsExpanded: $bandsExpanded)
                }
            }
        }
        // Measured on the space the tab gives, not on what is in it (which would hold the
        // widest arrangement it ever had).
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onGeometry({ $0.size }) { size = $0 }
        .onGeometry({ [direction] geo in
            Midline.split(geo, direction: direction, least: MidlineColumns.narrowest + 16)
        }) { split = $0 }
        .environment(\.equalizerBandKeys, bandKeys)
        .safeAreaInset(edge: .bottom, spacing: 0) { EqMessages() }
        .task { await eq.open().value }
        // Another output picked, or the state changed: its own preset.
        .task(id: "\(eq.deviceKey)|\(eq.editId ?? "")") { eq.follow() }
        // The headphone hint was taken up: the picker with the model typed in, then let go.
        .task(id: model.eqPick) {
            guard let pick = model.eqPick else { return }
            eq.picking = pick
            model.eqPick = nil
        }
        .modifier(EqSheets())
    }
}

/// One column, with the instrument before the presets and accessories.
private struct NarrowEqualizer: View {
    let width: CGFloat
    @Binding var bandsExpanded: Bool
    @Environment(AppModel.self) private var model

    var body: some View {
        let eq = model.eq
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if eq.draft != nil {
                        EditorHead()
                        EditorModes()
                        CurveInstrument(height: EqArrangement.curveHeight(width: width - 40, wide: false))
                        SelectedBandPanel()
                        EditorStrip()
                        BandDisclosure(expanded: $bandsExpanded).id("bands")
                    }
                    PresetColumn()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .frame(maxWidth: 720)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .task(id: eq.draft != nil) {
                guard eq.draft != nil, model.sheet == nil, let part = model.sheetScroll else { return }
                if part == "bands" { bandsExpanded = true }
                do {
                    try await Task.sleep(for: .milliseconds(500))
                    proxy.scrollTo(part, anchor: .top)
                    model.sheetScroll = nil
                } catch {}
            }
        }
    }
}

/// A phone on its side: the instrument holds still while its controls scroll beside it.
private struct SideEqualizer: View {
    let size: CGSize
    @Binding var bandsExpanded: Bool
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let eq = model.eq
        let overBar: CGFloat = MiniPlayerAccessory.inTabBar(at: dynamicTypeSize) && model.store.now != nil ? 60 : 0
        let height = max(130, size.height - 30 - overBar)
        let curveWidth = min(size.width * 0.55, height * 2.2)
        HStack(alignment: .top, spacing: 16) {
            ScrollView {
                if eq.draft != nil {
                    CurveInstrument(height: height)
                        .padding(.vertical, 8)
                }
            }
            .scrollIndicators(.hidden)
            .frame(width: curveWidth)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if eq.draft != nil {
                        EditorHead()
                        EditorModes()
                        SelectedBandPanel()
                        EditorStrip()
                        BandDisclosure(expanded: $bandsExpanded)
                    }
                    PresetColumn()
                }
                .padding(.vertical, 8)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .padding(.horizontal, 16)
    }
}

/// The open Duo: the editor and the preset column sit on either side of the fold.
private struct WideEqualizer: View {
    let size: CGSize
    let split: CGFloat?
    @Binding var bandsExpanded: Bool
    @Environment(AppModel.self) private var model

    static let editorWidest: CGFloat = 720
    static let presetsWidest: CGFloat = 400

    var body: some View {
        let eq = model.eq
        let layout = split.map { AnyLayout(MidlineColumns(split: $0, gap: 32, inset: 16, widest: [Self.editorWidest, Self.presetsWidest])) }
            ?? AnyLayout(HStackLayout(alignment: .top, spacing: 24))
        let editorWidth = split.map { max(0, min($0 - 32, Self.editorWidest)) } ?? min(max(size.width - Self.presetsWidest - 64, 300), Self.editorWidest)
        layout {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if eq.draft != nil {
                        EditorHead()
                        EditorModes()
                        CurveInstrument(height: EqArrangement.curveHeight(width: editorWidth - 16, wide: true))
                        SelectedBandPanel()
                        EditorStrip()
                        BandDisclosure(expanded: $bandsExpanded)
                    }
                }
                .padding(.vertical, 8)
                .frame(minWidth: 0, maxWidth: .infinity)
            }
            .frame(minWidth: 0, maxWidth: split == nil ? Self.editorWidest : .infinity)
            ScrollView {
                PresetColumn()
                    .padding(.vertical, 8)
                    .frame(minWidth: 0, maxWidth: .infinity)
            }
            .frame(minWidth: 0, maxWidth: split == nil ? Self.presetsWidest : .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .padding(.horizontal, split == nil ? 20 : 0)
        .frame(maxWidth: split == nil ? Self.editorWidest + Self.presetsWidest + 64 : .infinity)
        .frame(maxWidth: .infinity)
    }
}

private struct CurveInstrument: View {
    let height: CGFloat

    var body: some View {
        EqCurve(height: height)
            .padding(8)
            .glassPane(in: RoundedRectangle(cornerRadius: 25, style: .continuous))
    }
}

private struct PresetColumn: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Divider().overlay(Look.rule)
            PresetsHead()
            PresetList()
            Divider().overlay(Look.rule)
            Text(s.t("dev.headphones"))
                .font(BrandType.section)
                .foregroundStyle(Palette.on)
                .accessibilityAddTraits(.isHeader)
            Button {
                model.eq.picking = ""
            } label: {
                Label(s.t("eq.importHeadphones"), systemImage: "headphones")
                    .font(BrandType.label)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 44)
                    .modifier(GlassCapsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .foregroundStyle(Palette.on)
            Divider().overlay(Look.rule)
            IrSection().id("ir")
        }
    }
}

/// What the last command did or why it failed, over the screen's bottom where it is seen
/// whatever is scrolled: the error in the alarm colour, a note with Hide.
private struct EqMessages: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let eq = model.eq
        // (The paste sheet shows its own refusal.)
        if let error = eq.error, !eq.pasting {
            panel {
                Text(s.errorText(error))
                    .font(BrandType.label)
                    .foregroundStyle(Palette.alarm)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button(s.t("eq.dismiss")) { eq.error = nil }
                    .font(BrandType.labelLarge)
                    .tint(Palette.on)
            }
            .accessibilityElement(children: .contain)
        } else if let note = eq.note {
            panel {
                Text(s.eqNoteText(note))
                    .font(BrandType.label)
                    .foregroundStyle(Palette.on)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button(s.t("eq.dismiss")) { eq.dismissNote() }
                    .font(BrandType.labelLarge)
                    .tint(Palette.on)
            }
        }
    }

    private func panel(@ViewBuilder _ content: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) { content() }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(maxWidth: 560)
            .glassPane(in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
            .transition(.opacity)
    }
}

extension AppModel {
    /// The equalizer's demo scenes, set up as a listener would have left them.
    func prepareEqScene(_ scene: DemoScene) {
        switch scene {
        case .eqEdit:
            // A band moved a moment ago: selected, an undo step to go back.
            Task {
                await eq.open().value
                eq.selectedBand = 6
                eq.patchBand(6) {
                    $0.freq = 2500
                    $0.gain = 2.5
                }
                await eq.settled()
            }
        case .eqPick:
            // "Choose" on the hint: it isn't offered again, and the picker opens.
            store.dismissEqHint("bt:airpods-pro")
            eqPick = "AirPods Pro"
        case .eqImport:
            Task {
                await eq.open().value
                eq.pasting = true
                eq.pasteName = "My HD 650"
                eq.pasteText = "Bass +3, treble −2: sounds great on my HD 650!"
                await eq.importText(defaultName: strings.t("eq.defaultName")).value
            }
        default:
            break
        }
    }
}
