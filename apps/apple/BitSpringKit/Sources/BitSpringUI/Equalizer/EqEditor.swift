import BitSpringModel
import SwiftUI

// The editor of the preset the picked output shows (Equalizer.svelte's editor): its head (the
// switch for this output, the name, undo, redo, export, duplicate, delete), compare and phase,
// preamp, balance and scale, the bands with the selected one's precise editor. System controls
// in porcelain: brass and violet are the signal's, and in this screen only the curve shows them.

/// The switch for this output, whose EQ it is, the preset name, and its tools.
struct EditorHead: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let eq = model.eq
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Toggle(isOn: Binding(get: { eq.bound }, set: { _ in eq.toggleOn() })) {
                    Text(s.t("eq.switch"))
                }
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(Palette.porcelain)
                .disabled(eq.device.isEmpty)
                .accessibilityLabel(s.t("eq.switch"))
                .accessibilityHint(eq.deviceName.map { s.t("enh.forDevice", ["device": s.deviceLabel($0)]) } ?? "")
                // Whose EQ this is: each output has its own.
                if let name = eq.deviceName {
                    Text(s.t("enh.forDevice", ["device": s.deviceLabel(name)]))
                        .font(BrandType.small)
                        .foregroundStyle(Palette.mist)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityHidden(true)
                }
            }
            PresetName()
            EditorTools()
        }
    }
}

/// The preset's name, edited in place: kept when the field is left or submitted (an empty name
/// keeps the old). A name longer than the field runs to its end and back while the field isn't
/// being typed in (Equalizer.svelte's `name-run`: a pause, about 40 points a second, a pause, back);
/// with Reduce Motion it stays cut, as a field's text is.
private struct PresetName: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var text = ""
    @FocusState private var focused: Bool
    /// How much wider the name is than the field.
    @State private var overflow: CGFloat = 0
    @State private var fieldWidth: CGFloat = 0
    @State private var nameWidth: CGFloat = 0

    var body: some View {
        let eq = model.eq
        let name = eq.draft?.name ?? ""
        let running = overflow > 0.5 && !focused && !reduceMotion && fieldWidth > 0
        TextField(s.t("eq.name"), text: $text)
            .font(BrandType.title)
            .foregroundStyle(running ? .clear : Palette.on)
            .textFieldStyle(.plain)
            // At the leading edge in every language, whatever script the name is in.
            .multilineTextAlignment(.leading)
            .submitLabel(.done)
            .focused($focused)
            .lineLimit(1)
            .frame(minWidth: 140, maxWidth: .infinity, alignment: .leading)
            .onGeometry({ $0.size.width }) { fieldWidth = $0; measure() }
            .background(alignment: .leading) {
                // The name's own width, unseen.
                Text(text)
                    .font(BrandType.title)
                    .lineLimit(1)
                    .fixedSize()
                    .hidden()
                    .onGeometry({ $0.size.width }) { nameWidth = $0; measure() }
            }
            .overlay(alignment: .leading) {
                if running { NameRun(text: text, shift: overflow + 28, width: fieldWidth) }
            }
            .accessibilityLabel(s.t("eq.name"))
            .onSubmit { eq.rename(text) }
            .onChange(of: focused) { _, now in
                if !now {
                    eq.rename(text)
                    text = eq.draft?.name ?? text
                }
            }
            .onChange(of: name, initial: true) { _, now in
                if !focused { text = now }
            }
    }

    private func measure() {
        overflow = max(0, nameWidth - fieldWidth)
    }
}

/// The name running inside the field: held at its start, slid until its end shows, held, back;
/// its edges fading so the letters slide under them rather than being cut.
private struct NameRun: View {
    let text: String
    /// How far it slides (the overflow and room for the end to come clear of the fade).
    let shift: CGFloat
    /// The field's width.
    let width: CGFloat

    var body: some View {
        // About 40 points a second over the part of the round that moves, six seconds at least.
        let round = max(6, 2 * shift / 40 / 0.64)
        KeyframeAnimator(initialValue: CGFloat(0), repeating: true) { x in
            Text(text)
                .font(BrandType.title)
                .foregroundStyle(Palette.on)
                .lineLimit(1)
                .fixedSize()
                // (Starting where the field's own text does, the fade before it.)
                .padding(.leading, 7)
                .offset(x: -x)
        } keyframes: { _ in
            KeyframeTrack {
                LinearKeyframe(0, duration: round * 0.18)
                LinearKeyframe(shift, duration: round * 0.32, timingCurve: .easeInOut)
                LinearKeyframe(shift, duration: round * 0.18)
                LinearKeyframe(0, duration: round * 0.32, timingCurve: .easeInOut)
            }
        }
        .frame(width: width + 7, alignment: .leading)
        .clipped()
        .mask {
            HStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing).frame(width: 7)
                Color.black
                LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: 28)
            }
        }
        .padding(.leading, -7)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Undo, redo, export, duplicate, delete.
private struct EditorTools: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let eq = model.eq
        let name = eq.draft?.name ?? ""
        HStack(spacing: 2) {
            ToolKey(symbol: "arrow.uturn.backward", label: s.t("eq.undo"), enabled: eq.canUndo) { eq.undo() }
            ToolKey(symbol: "arrow.uturn.forward", label: s.t("eq.redo"), enabled: eq.canRedo) { eq.redo() }
            ExportMenu()
            ToolKey(symbol: "plus.square.on.square", label: s.t("eq.duplicate")) { eq.duplicate(named: s.t("eq.copyName", ["name": name])) }
            // The first press arms it, the second deletes (for 3 seconds).
            Button { eq.remove() } label: {
                if eq.confirmDelete {
                    Text(s.t("eq.deleteShort"))
                        .font(BrandType.label)
                        .foregroundStyle(Palette.ink)
                        .padding(.horizontal, 10)
                        .frame(minHeight: 32)
                        .background(Palette.alarm, in: Capsule())
                } else {
                    Image(systemName: "trash")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(Palette.mist)
                        .frame(width: 40, height: 40)
                }
            }
            .buttonStyle(.plain)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
            .accessibilityLabel(eq.confirmDelete ? s.t("eq.deleteConfirm", ["name": name]) : s.t("eq.delete"))
            .help(eq.confirmDelete ? s.t("eq.deleteConfirm", ["name": name]) : s.t("eq.delete"))
        }
        .fixedSize()
    }
}

/// A round key with a symbol, named for VoiceOver and the pointer.
struct ToolKey: View {
    let symbol: String
    let label: String
    var enabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(enabled ? Palette.on : Palette.mistDim)
                .frame(width: 40, height: 40)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(minWidth: 44, minHeight: 44)
        .disabled(!enabled)
        .accessibilityLabel(label)
        .help(label)
    }
}

/// Export: each format to a file, the text to the clipboard; on the iPhone the file to share.
private struct ExportMenu: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let eq = model.eq
        Menu {
            ForEach(EqFormat.menu, id: \.self) { f in
                Button(s.t("eq.fmt.\(f.rawValue)")) { eq.exporting = EqExport(format: f, all: false) }
            }
            Button(s.t("eq.copy"), systemImage: "doc.on.doc") { eq.copyText { Clipboard.copy($0) } }
            #if os(iOS)
            ShareLink(item: EqShared(eq: eq, format: .apo), preview: SharePreview(eq.exportName(.apo, all: false))) {
                Label(s.t("native.eqShare"), systemImage: "square.and.arrow.up")
            }
            #endif
        } label: {
            Image(systemName: "square.and.arrow.up")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(Palette.on)
                .frame(width: 40, height: 40)
                .contentShape(Rectangle())
        }
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .frame(minWidth: 44, minHeight: 44)
        .accessibilityLabel(s.t("eq.export"))
        .help(s.t("eq.export"))
    }
}

#if os(iOS)
/// The preset shown as a file to share: written by the core when the share sheet asks for it,
/// into the app's temporary folder.
struct EqShared: Transferable {
    let eq: EqStore
    let format: EqFormat

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .plainText) { item in
            let folder = FileManager.default.temporaryDirectory.appending(path: "Shared presets", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = try await item.eq.exportFile(item.format, all: false, into: folder)
            return SentTransferredFile(url)
        }
    }
}
#endif

/// Compare, the phase, and what the EQ does now.
struct EditorModes: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let eq = model.eq
        let phase = eq.draft?.phase ?? .minimum
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { compare(eq); phasePicker(eq, phase) }
                VStack(alignment: .leading, spacing: 8) { compare(eq); phasePicker(eq, phase) }
            }
            Text(status(eq, phase))
                .font(BrandType.small)
                .foregroundStyle(eq.heard ? (eq.bypass ? Palette.on : Palette.mist) : Palette.mistDim)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.updatesFrequently)
        }
    }

    private func compare(_ eq: EqStore) -> some View {
        Button { eq.toggleCompare() } label: {
            Text(s.t("eq.compare"))
                .font(BrandType.label)
                .foregroundStyle(eq.bypass && eq.heard ? Palette.ink : Palette.on)
                .padding(.horizontal, 14)
                .frame(minHeight: 36)
                .background(eq.bypass && eq.heard ? Palette.porcelain : Color.clear, in: Capsule())
                .overlay(Capsule().strokeBorder(Palette.outline, lineWidth: 1))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!eq.heard)
        .opacity(eq.heard ? 1 : 0.45)
        .frame(minHeight: 44)
        .accessibilityAddTraits(eq.bypass ? .isSelected : [])
        .accessibilityHint(s.t("eq.compareHelp"))
        .help(s.t("eq.compareHelp"))
    }

    private func phasePicker(_ eq: EqStore, _ phase: EqPhase) -> some View {
        ChoiceRow(label: s.t("eq.phase"), choices: EqPhase.allCases, selection: phase, name: { s.t("eq.phase.\($0.rawValue)") }) { p in
            eq.patch { $0.phase = p }
        }
        .frame(minWidth: 200, maxWidth: 260)
    }

    private func status(_ eq: EqStore, _ phase: EqPhase) -> String {
        // (On, but Bit-perfect mode passes it by: that, not "off".)
        if eq.bypassedByMode { return s.t("bp.bypassed") }
        if !eq.heard { return s.t("eq.offForDevice", ["device": s.deviceLabel(eq.deviceName ?? "")]) }
        if eq.bypass { return s.t("eq.comparing") }
        return s.t("eq.phaseHelp.\(phase.rawValue)")
    }
}

/// Preamp with Auto, balance, the curve's scale, and the clip warning.
struct EditorStrip: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let eq = model.eq
        let draft = eq.draft ?? EqPreset()
        let preamp = EqMath.effectivePreamp(draft)
        VStack(alignment: .leading, spacing: 10) {
            Wrap(spacing: 18) {
                HStack(spacing: 8) {
                    FieldLabel(s.t("eq.preamp"))
                    NumberField(label: s.t("eq.preamp"), shown: s.signed(preamp), width: 64) { raw in
                        guard let v = EqMath.parseTyped(raw) else { return }
                        eq.patch { $0.preamp = min(30, max(-60, v)) }
                    }
                    .disabled(draft.autoPreamp)
                    Unit(s.t("unit.db"))
                    Toggle(isOn: Binding(get: { draft.autoPreamp }, set: { on in
                        // Turning Auto off keeps the level it had.
                        eq.patch {
                            $0.autoPreamp = on
                            if !on { $0.preamp = (preamp * 10).rounded() / 10 }
                        }
                    })) {
                        Text(s.t("eq.auto"))
                            .font(BrandType.label)
                            .foregroundStyle(draft.autoPreamp ? Palette.on : Palette.mist)
                            .fixedSize()
                    }
                    .toggleStyle(.button)
                    .fixedSize()
                    .tint(Palette.porcelain)
                    .help(s.t("eq.autoHelp"))
                    .accessibilityHint(s.t("eq.autoHelp"))
                }
                BalanceField(balance: draft.balance)
                HStack(spacing: 8) {
                    FieldLabel(s.t("eq.range"))
                    ChoiceRow(label: s.t("eq.range"), choices: EqMath.ranges, selection: eq.range, name: { "±\(s.num($0))" }) { eq.range = $0 }
                        .frame(width: 170)
                }
            }
            if EqMath.clips(draft) {
                Text(s.t("eq.clipWarn"))
                    .font(BrandType.small)
                    .foregroundStyle(Palette.alarm)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !draft.curve.isEmpty {
                HStack(spacing: 14) {
                    Text(s.tn("eq.curveLayer", Double(draft.curve.count)))
                        .font(BrandType.label)
                        .foregroundStyle(Palette.mist)
                    Button(s.t("eq.curveRemove")) { eq.patch { $0.curve = [] } }
                        .font(BrandType.label)
                        .tint(Palette.on)
                }
            }
        }
    }
}

/// L and R either side of a slider (towards R the right plays louder: the left is turned down,
/// a positive balance), and the value. Left to right in every language, as the channels are.
private struct BalanceField: View {
    let balance: Double
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @State private var live: Double?

    var body: some View {
        let eq = model.eq
        let shown = live ?? balance
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                FieldLabel(s.t("eq.balance"))
                slider(eq, shown)
            }
            VStack(alignment: .leading, spacing: 4) {
                FieldLabel(s.t("eq.balance"))
                slider(eq, shown)
            }
        }
    }

    private func slider(_ eq: EqStore, _ shown: Double) -> some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Unit("L")
                Slider(value: Binding(get: { shown }, set: { v in
                    let b = abs(v) < 0.15 ? 0 : (v * 10).rounded() / 10
                    live = b
                    guard var d = eq.draft, d.balance != b else { return }
                    d.balance = b
                    eq.edit(d, final: false)
                }), in: -6...6) { editing in
                    if !editing {
                        live = nil
                        eq.commit()
                    }
                }
                .tint(Palette.porcelain)
                .frame(width: 130)
                .accessibilityLabel(s.t("eq.balance"))
                .accessibilityValue(s.balanceSpoken(shown))
                Unit("R")
            }
            .environment(\.layoutDirection, .leftToRight)
            Text(s.balanceText(shown))
                .font(BrandType.figures)
                .foregroundStyle(Palette.mist)
                .frame(minWidth: 40, alignment: .leading)
                .accessibilityHidden(true)
        }
    }
}

/// A field's name beside it.
struct FieldLabel: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(BrandType.label)
            .foregroundStyle(Palette.mist)
            .accessibilityHidden(true)
    }
}

/// "dB", "Hz" after a number.
struct Unit: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(BrandType.caption)
            .foregroundStyle(Palette.mistDim)
            .accessibilityHidden(true)
    }
}

/// A number typed in place (Equalizer.svelte's `.numf`): what the model holds while it isn't
/// being edited; kept when submitted or left (`commit` gets the text; a text that isn't a
/// number changes nothing, and the field goes back).
struct NumberField: View {
    let label: String
    /// The value as shown.
    let shown: String
    var width: CGFloat = 72
    let commit: (String) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        TextField(label, text: $text)
            .font(BrandType.figures.weight(.medium))
            .monospacedDigit()
            .multilineTextAlignment(.trailing)
            .textFieldStyle(.plain)
            .padding(.horizontal, 8)
            .frame(minWidth: width, minHeight: 34)
            .fixedSize(horizontal: true, vertical: false)
            .background(enabled ? Color.black.opacity(0.3) : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(focused ? Palette.porcelain.opacity(0.7) : enabled ? Palette.outline : .clear, lineWidth: 1))
            .foregroundStyle(enabled ? Palette.on : Palette.mist)
            #if os(iOS)
            .keyboardType(.numbersAndPunctuation)
            #endif
            .autocorrectionDisabled()
            .submitLabel(.done)
            .focused($focused)
            .accessibilityLabel(label)
            .onSubmit { if text != shown { commit(text) } }
            .onChange(of: focused) { _, now in
                if !now {
                    // (Left as it was shown: nothing to keep.)
                    if text != shown { commit(text) }
                    text = shown
                }
            }
            .onChange(of: shown, initial: true) { _, now in
                if !focused { text = now }
            }
            // Numbers read left to right in every language.
            .environment(\.layoutDirection, .leftToRight)
    }
}

// MARK: The bands

/// The currently selected band stays within reach directly under the curve.
struct SelectedBandPanel: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let eq = model.eq
        if let index = eq.selectedBand, let band = eq.draft?.bands[safe: index] {
            BandRow(index: index, band: band, selected: true, showEditor: true)
                .padding(6)
                .id(index)
        }
    }
}

/// The complete band list is available below the selected band.
struct BandDisclosure: View {
    @Binding var expanded: Bool
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            BandList()
                .padding(.top, 7)
        } label: {
            Text(s.tn("eq.bandsCount", Double(model.eq.draft?.bands.count ?? 0)))
                .font(BrandType.section)
                .foregroundStyle(Palette.on)
                .frame(minHeight: 44)
        }
        .tint(Palette.on)
    }
}

private struct BandList: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @Environment(\.equalizerBandKeys) private var sharedKeys
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var localKeys = BandKeys()

    var body: some View {
        let eq = model.eq
        let draft = eq.draft ?? EqPreset()
        let selected = eq.selectedBand
        let keys = sharedKeys ?? localKeys
        VStack(alignment: .leading, spacing: 4) {
            if draft.bands.isEmpty {
                HelpText(s.t(model.platform == .mac ? "eq.noBands" : "native.eqNoBandsTouch"))
                    .padding(.vertical, 6)
            }
            ForEach(keys.of(draft, id: eq.editId), id: \.key) { _, i in
                BandRow(index: i, band: draft.bands[i], selected: selected == i, showEditor: false)
                    .overlay(alignment: .bottom) {
                        Rectangle().fill(Look.rule).frame(height: 1).allowsHitTesting(false)
                    }
            }
            Button {
                eq.addBand()
            } label: {
                Label(s.t("eq.addBand"), systemImage: "plus")
                    .font(BrandType.labelLarge)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 44)
                    .overlay(Capsule().strokeBorder(Palette.outline, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .foregroundStyle(Palette.on)
            .padding(.top, 6)
        }
        .animation(Motion.moving(Motion.control, reduceMotion), value: draft.bands.count)
    }
}

/// One band in a line (on, number, kind, frequency, gain, Q), and when selected its editor.
private struct BandRow: View {
    let index: Int
    let band: EqBand
    let selected: Bool
    let showEditor: Bool
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    var body: some View {
        let eq = model.eq
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Button {
                    eq.patchBand(index) { $0.enabled.toggle() }
                } label: {
                    Image(systemName: band.enabled ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 20))
                        .foregroundStyle(band.enabled ? Palette.on : Palette.mist)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                // A switch to VoiceOver, as it is.
                .accessibilityRepresentation {
                    Toggle(s.t("eq.bandOn", ["n": s.num(index + 1)]), isOn: Binding(get: { band.enabled }, set: { on in eq.patchBand(index) { $0.enabled = on } }))
                }
                Button {
                    eq.selectedBand = selected ? nil : index
                } label: {
                    summary
                        .opacity(band.enabled ? 1 : 0.5)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(s.bandLabel(band, index))
                .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
            }
            if selected, showEditor {
                BandEditor(index: index, band: band)
                    .padding(.bottom, 6)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 2)
        .background(selected ? Color.white.opacity(0.07) : .clear, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var summary: some View {
        let parts = Group {
            Text(band.channels == .both ? s.num(index + 1) : band.channels == .left ? "L" : "R")
                .font(BrandType.figures.weight(.semibold))
                .foregroundStyle(Palette.mist)
                .frame(minWidth: 18, alignment: .leading)
            Text(s.t("eq.kind.\(band.kind.rawValue)"))
                .font(BrandType.label)
                .foregroundStyle(Palette.on)
            Text("\(s.num(band.freq, maxFraction: 1)) \(s.t("unit.hz"))")
            if band.kind.hasGain {
                Text("\(s.signed(band.gain)) \(s.t("unit.db"))")
            }
            Text(band.kind.hasSlope && band.slope != 12 ? s.t("eq.slopeValue", ["db": s.num(band.slope)]) : "Q \(s.num(band.q, maxFraction: 3))")
        }
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { parts }
            Wrap(spacing: 10) { parts }
        }
        .font(BrandType.figures)
        .foregroundStyle(Palette.mist)
        .lineLimit(1)
        .frame(minHeight: 44)
    }
}

/// The selected band's numbers: its kind and channels, frequency, gain and Q (or slope), each
/// typed or stepped, and its removal.
private struct BandEditor: View {
    let index: Int
    let band: EqBand
    @Environment(\.equalizerBandKeys) private var keys
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let eq = model.eq
        VStack(alignment: .leading, spacing: 10) {
            Wrap(spacing: 10) {
                Picker(s.t("eq.col.type"), selection: Binding(get: { band.kind }, set: { k in eq.patchBand(index) { $0.kind = k } })) {
                    ForEach(FilterKind.allCases, id: \.self) { Text(s.t("eq.kind.\($0.rawValue)")).tag($0) }
                }
                .pickerStyle(.menu)
                .tint(Palette.on)
                .accessibilityLabel(s.t("eq.col.type"))
                Picker(s.t("eq.col.channels"), selection: Binding(get: { band.channels }, set: { c in eq.patchBand(index) { $0.channels = c } })) {
                    ForEach(BandChannels.allCases, id: \.self) { Text(s.t("eq.ch.\($0.rawValue)")).tag($0) }
                }
                .pickerStyle(.menu)
                .tint(Palette.on)
                .accessibilityLabel(s.t("eq.col.channels"))
            }
            StepRow(label: s.t("eq.col.freq"), shown: s.plainNum(band.freq, maxFraction: 1), unit: s.t("unit.hz")) { raw in
                guard let v = EqMath.parseTyped(raw, k: true) else { return }
                eq.patchBand(index) { $0.freq = min(40000, max(10, v)) }
            } step: { up in
                eq.patchBand(index) { $0.freq = EqMath.steppedF($0.freq, up: up) }
            }
            if band.kind.hasGain {
                StepRow(label: s.t("eq.col.gain"), shown: s.signed(band.gain), unit: s.t("unit.db")) { raw in
                    guard let v = EqMath.parseTyped(raw) else { return }
                    eq.patchBand(index) { $0.gain = min(30, max(-30, v)) }
                } step: { up in
                    eq.patchBand(index) { $0.gain = EqMath.steppedG($0.gain, up: up) }
                }
            }
            if band.kind.hasSlope {
                HStack(spacing: 8) {
                    FieldLabel(s.t("eq.col.slope"))
                    Picker(s.t("eq.col.slope"), selection: Binding(get: { band.slope }, set: { v in eq.patchBand(index) { $0.slope = v } })) {
                        ForEach(EqMath.slopes, id: \.self) { Text(s.t("eq.slopeValue", ["db": s.num($0)])).tag($0) }
                    }
                    .pickerStyle(.menu)
                    .tint(Palette.on)
                    .accessibilityLabel(s.t("eq.col.slope"))
                }
            }
            // A pass's Q is its own only at 12 dB/oct (the others are Butterworth).
            if !band.kind.hasSlope || band.slope == 12 {
                StepRow(label: s.t("eq.col.q"), shown: s.plainNum(band.q, maxFraction: 3), unit: nil) { raw in
                    guard let v = EqMath.parseTyped(raw) else { return }
                    eq.patchBand(index) { $0.q = min(50, max(0.05, v)) }
                } step: { up in
                    eq.patchBand(index) { $0.q = EqMath.steppedQ($0.q, up: up) }
                }
            }
            Button(role: .destructive) {
                if let keys { keys.remove(index, from: eq) } else { eq.removeBand(index) }
            } label: {
                Label(s.t("eq.removeBand", ["n": s.num(index + 1)]), systemImage: "minus.circle")
                    .font(BrandType.label)
                    .frame(minHeight: 36)
            }
            .buttonStyle(.plain)
            .foregroundStyle(Palette.alarm)
        }
    }
}

/// A number with its name, a field to type it and a stepper to nudge it.
private struct StepRow: View {
    let label: String
    let shown: String
    let unit: String?
    let commit: (String) -> Void
    let step: (Bool) -> Void

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // The name beside the number, or above it where the type is large. (One layout whose
        // shape changes: the field keeps its focus and what is typed.)
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 8))
        layout {
            FieldLabel(label)
                .frame(minWidth: typeSize.isAccessibilitySize ? nil : 80, alignment: .leading)
            value
        }
    }

    private var value: some View {
        HStack(spacing: 8) {
            NumberField(label: label, shown: shown, width: 76, commit: commit)
            if let unit { Unit(unit) }
            Spacer(minLength: 4)
            Stepper(label, onIncrement: { step(true) }, onDecrement: { step(false) })
                .labelsHidden()
                .accessibilityLabel(label)
                .accessibilityValue(shown)
        }
    }
}
