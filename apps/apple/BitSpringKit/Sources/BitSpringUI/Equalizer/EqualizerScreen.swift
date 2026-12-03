import BitSpringModel
import SwiftUI
#if os(macOS)
import AppKit
#endif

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
                case .narrow: NarrowEqualizer(width: size.width)
                case .side: SideEqualizer(size: size)
                case .wide: WideEqualizer(size: size, split: split)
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
        #if os(macOS)
        .background(EqUndoKeys(eq: eq))
        #endif
    }
}

#if os(macOS)
/// ⌘Z and ⇧⌘Z anywhere on the Equalizer screen (Equalizer.svelte's window keys), not only on
/// the focused curve; never while typing (a field has its own undo) or while a sheet is up.
private struct EqUndoKeys: NSViewRepresentable {
    let eq: EqStore

    final class Coordinator {
        var monitor: Any?
        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let eq = eq
        let view = NSView()
        context.coordinator.monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak view] event in
            let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
            guard mods == .command || mods == [.command, .shift],
                  event.charactersIgnoringModifiers?.lowercased() == "z" || event.keyCode == 6,
                  let window = view?.window, event.window === window, window.attachedSheet == nil,
                  !(window.firstResponder is NSTextView)
            else { return event }
            MainActor.assumeIsolated {
                if mods.contains(.shift) { eq.redo() } else { eq.undo() }
            }
            return nil
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}
#endif

/// An upright phone, the folded Duo: one page that scrolls.
private struct NarrowEqualizer: View {
    let width: CGFloat
    @Environment(AppModel.self) private var model

    var body: some View {
        let eq = model.eq
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    PresetsHead()
                        .padding(.horizontal, 16)
                    PresetStrip()
                    if eq.draft != nil {
                        Group {
                            EditorHead()
                            EditorModes()
                        }
                        .padding(.horizontal, 16)
                        EqCurve(height: EqArrangement.curveHeight(width: width - 24, wide: false))
                            .padding(.horizontal, 12)
                        Group {
                            EditorStrip()
                            BandList().id("bands")
                            IrSection().id("ir")
                        }
                        .padding(.horizontal, 16)
                    }
                }
                .padding(.vertical, 8)
                .frame(maxWidth: 720)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .modifier(BandRowInView(proxy: proxy))
            // A part to start at (`-scrollTo bands|ir` with no sheet: screenshots).
            .task(id: eq.draft != nil) {
                guard eq.draft != nil, model.sheet == nil, let part = model.sheetScroll else { return }
                try? await Task.sleep(for: .milliseconds(500))
                proxy.scrollTo(part, anchor: .top)
                model.sheetScroll = nil
            }
        }
    }
}

/// A phone on its side: the curve on the leading side, as tall as the space; the rest scrolls
/// beside it.
private struct SideEqualizer: View {
    let size: CGSize
    @Environment(AppModel.self) private var model

    var body: some View {
        let eq = model.eq
        // The playing track over the tab bar takes no room from the screen's safe area: the
        // curve stops above it.
        let overBar: CGFloat = MiniPlayerAccessory.inTabBar && model.store.now != nil ? 60 : 0
        let height = max(150, size.height - 16 - overBar)
        let curveWidth = min(size.width * 0.55, height * 2.2)
        HStack(alignment: .top, spacing: 16) {
            // (In a scroll view of its own, should the bars over the screen's bottom still cover
            // its foot. Its dots hold still under a finger.)
            ScrollView {
                if eq.draft != nil {
                    EqCurve(height: height)
                        .padding(.vertical, 8)
                }
            }
            .scrollIndicators(.hidden)
            .frame(width: curveWidth)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        PresetsHead()
                        PresetStrip(inset: 0)
                        if eq.draft != nil {
                            EditorHead()
                            EditorModes()
                            EditorStrip()
                            BandList()
                            IrSection()
                        }
                    }
                    .padding(.vertical, 8)
                    .frame(minWidth: 0, maxWidth: .infinity)
                }
                .scrollDismissesKeyboard(.interactively)
                .modifier(BandRowInView(proxy: proxy))
            }
        }
        .padding(.horizontal, 16)
    }
}

/// The unfolded Duo, a Mac window: the curve and the bands on the leading side; the presets,
/// the headphones and the convolution on the other, the gutter on the window's midline on the
/// iPhone.
private struct WideEqualizer: View {
    let size: CGSize
    let split: CGFloat?
    @Environment(AppModel.self) private var model

    static let editorWidest: CGFloat = 720
    static let presetsWidest: CGFloat = 400

    var body: some View {
        let eq = model.eq
        let layout = split.map { AnyLayout(MidlineColumns(split: $0, gap: 32, inset: 16, widest: [Self.editorWidest, Self.presetsWidest])) }
            ?? AnyLayout(HStackLayout(alignment: .top, spacing: 24))
        let editorWidth = split.map { max(0, min($0 - 32, Self.editorWidest)) } ?? min(max(size.width - Self.presetsWidest - 64, 300), Self.editorWidest)
        layout {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if eq.draft != nil {
                            EditorHead(inline: true)
                            EditorModes()
                            EqCurve(height: EqArrangement.curveHeight(width: editorWidth, wide: true))
                            EditorStrip()
                            BandList()
                        }
                    }
                    .padding(.vertical, 8)
                    .frame(minWidth: 0, maxWidth: .infinity)
                }
                .modifier(BandRowInView(proxy: proxy))
            }
            .frame(minWidth: 0, maxWidth: split == nil ? Self.editorWidest : .infinity)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    PresetsHead()
                    PresetList()
                    IrSection()
                }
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
