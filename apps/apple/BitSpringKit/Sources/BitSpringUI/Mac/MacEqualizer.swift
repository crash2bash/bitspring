#if os(macOS)
import AppKit
import BitSpringModel
import SwiftUI
import UniformTypeIdentifiers

/// The Equalizer on the Mac (design/mock/mac-eq.html): two columns 36 apart, 16 under the
/// header, 44 in from the leading edge and 36 from the trailing one, 96 over the bottom while the
/// mini player floats there. The editor on the leading side: the switch for this output, the
/// preset's name (typed in place), whose output it is, the tools (undo, redo, export, duplicate,
/// delete); Compare and the phase with what it means; the curve in a pane of glass with its dark
/// screen inside, as tall as the window leaves; the selected band's numbers in one strip under
/// it with the preamp and Auto at its end; under that all the bands, the balance and the scale,
/// folded away until asked for. The side column (288): the presets with Import and New, the
/// headphone profiles, the convolution. All of ``EqStore``'s abilities stay; the curve's are
/// MacEqCurve's.
struct MacEqualizer: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @Environment(\.webViewport) private var viewport

    var body: some View {
        let eq = model.eq
        Group {
            if eq.eqs == nil {
                Color.clear
            } else if eq.eqs?.presets.isEmpty == true {
                ScrollView {
                    MacEmptyEditor()
                        .padding(.vertical, 20)
                        .frame(maxWidth: 620, alignment: .leading)
                }
                .padding(.leading, 44)
                .padding(.trailing, 36)
            } else {
                HStack(alignment: .top, spacing: 36) {
                    EqEditorColumn()
                        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    // (A narrow window: the side column gives the editor some of its width.)
                    EqSideColumn()
                        .frame(width: viewport.width < 1000 ? 240 : 288)
                        .frame(maxHeight: .infinity, alignment: .top)
                }
                .frame(maxWidth: 1500)
                .padding(.top, 16)
                .padding(.leading, 44)
                .padding(.trailing, 36)
                .padding(.bottom, model.store.now != nil ? 96 : 30)
                .frame(maxWidth: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottom) {
            MacEqMessages()
                .padding(.bottom, model.store.now != nil ? 96 : 16)
        }
        .task { await eq.open().value }
        .task(id: "\(eq.deviceKey)|\(eq.editId ?? "")") { eq.follow() }
        .task(id: model.eqPick) {
            guard let pick = model.eqPick else { return }
            eq.picking = pick
            model.eqPick = nil
        }
        #if DEBUG
        // `-eqBand <n>` (screenshots): that band selected once the preset is in.
        .task(id: eq.draft != nil) {
            let n = UserDefaults.standard.integer(forKey: "eqBand")
            guard n > 0, let d = eq.draft, d.bands.indices.contains(n - 1), eq.selectedBand == nil else { return }
            eq.selectedBand = n - 1
        }
        #endif
        .modifier(EqSheets())
        .background(MacEqUndoKeys(eq: eq))
    }
}

// MARK: - The editor

private struct EqEditorColumn: View {
    @Environment(AppModel.self) private var model
    @State private var bandsOpen = false
    @State private var width: CGFloat = 716

    var body: some View {
        let eq = model.eq
        VStack(alignment: .leading, spacing: 0) {
            if eq.draft != nil {
                EqHead()
                EqModes()
                    .padding(.top, 12)
                EqScope()
                    .frame(minHeight: 200, maxHeight: .infinity)
                    .padding(.top, 12)
                BandStrip(labels: width >= 660, oneLine: width >= 520)
                    .padding(.top, 12)
                EqMore(open: $bandsOpen)
                    .padding(.top, 10)
            }
        }
        .frame(minWidth: 0)
        .onGeometry({ $0.size.width.rounded() }) { width = $0 }
    }
}

/// The switch, the name, whose output, the tools (mac-eq.html `.eqhead`).
/// No presets yet, on the Mac (the shared EmptyEditor drawn as the Mac's other pages are, the
/// empty library's in particular): the heading, what can be done; the templates as keys of glass;
/// under them the headphone profiles, the way most begin, lit as the library's Choose a folder,
/// beside a file and pasted text; what can be read, under those.
private struct MacEmptyEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let eq = model.eq
        VStack(alignment: .leading, spacing: 0) {
            Text(s.t("eq.emptyTitle"))
                .font(Web.font(.displaySemibold, 28))
                .foregroundStyle(Web.porcelain)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text(s.t("eq.emptyText"))
                .font(Web.font(.regular, 15))
                .foregroundStyle(Web.mist)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 10)
            Wrap(spacing: 10) {
                ForEach(EqTemplate.all) { tpl in
                    GlassKey(action: { eq.create(tpl.make(s.t("eq.tpl.\(tpl.key)"))) }) {
                        Text(s.t("eq.tpl.\(tpl.key)")).font(Web.font(.medium, 14)).foregroundStyle(Web.porcelain)
                    }
                }
            }
            .padding(.top, 22)
            Wrap(spacing: 10) {
                Button { eq.picking = "" } label: {
                    Text(s.t("eq.importHeadphones"))
                        .font(Web.font(.semibold, 14))
                        .foregroundStyle(Web.ink)
                        .lineLimit(1)
                        .frame(height: 32)
                        .padding(.horizontal, 16)
                        .background(Capsule().fill(Web.porcelain))
                        .contentShape(Capsule())
                }
                .buttonStyle(MacKeyStyle())
                GlassKey(action: { eq.choosingFiles = true }) {
                    Text(s.t("eq.importFile")).font(Web.font(.medium, 14)).foregroundStyle(Web.porcelain)
                }
                GlassKey(action: { eq.pasting = true }) {
                    Text(s.t("eq.importPaste")).font(Web.font(.medium, 14)).foregroundStyle(Web.porcelain)
                }
            }
            .padding(.top, 14)
            Text(s.t("eq.importHelp"))
                .font(Web.font(.regular, 13))
                .foregroundStyle(Web.mockMistDim)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 12)
        }
    }
}

private struct EqHead: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @State private var width: CGFloat = 0

    /// Narrower than this (the editor beside the queue's pane in a small window), the tools go
    /// under the name: on one line they leave the name no room.
    static let oneLine: CGFloat = 430

    var body: some View {
        let eq = model.eq
        let twoLines = width > 0 && width < Self.oneLine
        // (One layout or the other around the same views: a name being typed keeps its field.)
        let layout = twoLines ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 36))
        layout {
            HStack(spacing: 14) {
                WebSwitch(label: s.t("eq.switch"), isOn: eq.bound, enabled: !eq.device.isEmpty) { _ in eq.toggleOn() }
                    .help(s.t("eq.switch"))
                    .accessibilityHint(eq.deviceName.map { s.t("enh.forDevice", ["device": s.deviceLabel($0)]) } ?? "")
                MacPresetName()
                    .layoutPriority(1)
                if let name = eq.deviceName {
                    // (Where the line is short, whose output it is gives way before the name.)
                    ViewThatFits(in: .horizontal) {
                        Text(s.t("enh.forDevice", ["device": s.deviceLabel(name)]).lowercasedFirst(s.locale.code))
                            .font(Web.font(.regular, 13.5))
                            .foregroundStyle(Web.mist)
                            .lineLimit(1)
                            .fixedSize()
                        Color.clear.frame(width: 0, height: 0)
                    }
                    .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 34)
            EqTools()
                .frame(height: 34)
        }
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width = $0 }
    }
}

extension String {
    /// "For FiiO Q7" as the design writes it after a name, "for FiiO Q7": the first letter in
    /// lower case where the language has cases (English, the languages written like it).
    func lowercasedFirst(_ language: String) -> String {
        guard ["en", "nl", "da", "nb", "sv", "fi", "pt-br", "es", "it", "fr", "ro", "pl", "cs", "hu", "tr"].contains(language), let first else { return self }
        return first.lowercased() + dropFirst()
    }
}

/// The preset's name, typed in place (28, Barlow Semi Condensed 600): kept when left or
/// submitted (an empty name keeps the old).
private struct MacPresetName: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @State private var text = ""
    @State private var editing = false
    @FocusState private var focused: Bool

    var body: some View {
        let eq = model.eq
        let name = eq.draft?.name ?? ""
        Group {
            if editing {
                TextField(s.t("eq.name"), text: $text)
                    .textFieldStyle(.plain)
                    .font(Web.font(.displaySemibold, 28))
                    .foregroundStyle(Web.porcelain)
                    .lineLimit(1)
                    .focused($focused)
                    .frame(minWidth: 120, maxWidth: 360, alignment: .leading)
                    .accessibilityLabel(s.t("eq.name"))
                    .onAppear { focused = true }
                    .onSubmit { focused = false }
                    .onExitCommand {
                        text = name
                        editing = false
                    }
                    .onChange(of: focused) { _, now in
                        if !now && editing {
                            eq.rename(text)
                            editing = false
                        }
                    }
            } else {
                // The name as a heading; a click types over it.
                Button {
                    text = name
                    editing = true
                } label: {
                    Hovering { over in
                        Text(name)
                            .font(Web.font(.displaySemibold, 28))
                            .foregroundStyle(Web.porcelain)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .underline(over, color: Web.porcelain.opacity(0.3))
                            .contentShape(Rectangle())
                    }
                }
                .buttonStyle(.plain)
                .help(s.t("eq.name"))
                .accessibilityLabel(s.t("eq.name"))
                .accessibilityValue(name)
            }
        }
        .frame(height: 34)
    }
}

/// Undo, redo, export (a menu), duplicate, delete (the first click arms it): 32 each, 4 apart,
/// their icons 17 in mist.
private struct EqTools: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let eq = model.eq
        let name = eq.draft?.name ?? ""
        HStack(spacing: 4) {
            QuietKey(icon: WebIcon.Mock.undo, size: 32, iconSize: 17, colour: Web.mist, enabled: eq.canUndo, label: s.t("eq.undo")) { eq.undo() }
                .help("\(s.t("eq.undo")) (⌘Z)")
            QuietKey(icon: WebIcon.Mock.redo, size: 32, iconSize: 17, colour: Web.mist, enabled: eq.canRedo, label: s.t("eq.redo")) { eq.redo() }
                .help("\(s.t("eq.redo")) (⇧⌘Z)")
            Menu {
                ForEach(EqFormat.menu, id: \.self) { f in
                    Button(s.t("eq.fmt.\(f.rawValue)")) { eq.exporting = EqExport(format: f, all: false) }
                }
                Button(s.t("eq.copy"), systemImage: "doc.on.doc") { eq.copyText { Clipboard.copy($0) } }
            } label: {
                Hovering { over in
                    SVGIcon(layers: WebIcon.Mock.export, box: CGSize(width: 20, height: 20), width: 17)
                        .foregroundStyle(over ? Web.porcelain : Web.mist)
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                        .animation(Motion.hover, value: over)
                }
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(s.t("eq.export"))
            .accessibilityLabel(s.t("eq.export"))
            QuietKey(icon: WebIcon.Mock.duplicate, size: 32, iconSize: 17, colour: Web.mist, label: s.t("eq.duplicate")) {
                eq.duplicate(named: s.t("eq.copyName", ["name": name]))
            }
            .help(s.t("eq.duplicate"))
            Group {
            if eq.confirmDelete {
                Button { eq.remove() } label: {
                    Text(s.t("eq.deleteShort"))
                        .font(Web.font(.semibold, 13))
                        .foregroundStyle(Web.ink)
                        .padding(.horizontal, 12)
                        .frame(height: 28)
                        .background(Capsule().fill(Web.alarm))
                        .contentShape(Capsule())
                }
                .buttonStyle(MacKeyStyle())
                .help(s.t("eq.deleteConfirm", ["name": name]))
                .accessibilityLabel(s.t("eq.deleteConfirm", ["name": name]))
            } else {
                QuietKey(icon: WebIcon.Mock.trash, size: 32, iconSize: 17, colour: Web.mist, label: s.t("eq.delete")) { eq.remove() }
                    .help(s.t("eq.delete"))
            }
            }
            // The first click arms delete: the word grows out of the key; it goes back the same way.
            .animation(Motion.control, value: eq.confirmDelete)
        }
        .fixedSize()
    }
}

/// Compare, the phase, and what the equalizer does now (mac-eq.html `.modes`).
private struct EqModes: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let eq = model.eq
        let phase = eq.draft?.phase ?? .minimum
        HStack(spacing: 10) {
            HStack(spacing: 10) {
                GlassKey(height: 32, on: eq.bypass && eq.heard, action: { eq.toggleCompare() }) {
                    Text(s.t("eq.compare"))
                        .font(Web.font(.medium, 13.5))
                        .foregroundStyle(Web.porcelain)
                }
                .disabled(!eq.heard)
                .opacity(eq.heard ? 1 : 0.5)
                .help(s.t("eq.compareHelp"))
                .accessibilityHint(s.t("eq.compareHelp"))
                GlassPills(items: EqPhase.allCases.map { ($0, phaseName($0)) }, selection: phase, label: s.t("eq.phase")) { p in
                    eq.patch { $0.phase = p }
                }
                .fixedSize()
            }
            .glassTogether(spacing: 10)
            Text(status(eq, phase))
                .font(Web.font(.regular, 13))
                .foregroundStyle(eq.heard ? (eq.bypass ? Web.porcelain : Web.mist) : Web.mockMistDim)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityAddTraits(.updatesFrequently)
        }
        .frame(minHeight: 35)
    }

    /// "Minimum phase", "Linear phase": the design's names, as the sentence about each starts
    /// ("Minimum phase, like an analog equalizer: …"), else the short word.
    private func phaseName(_ p: EqPhase) -> String {
        splitHelp(p)?.name ?? s.t("eq.phase.\(p.rawValue)")
    }

    private func status(_ eq: EqStore, _ phase: EqPhase) -> String {
        // (On, but Bit-perfect mode passes it by: that, not "off".)
        if eq.bypassedByMode { return s.t("bp.bypassed") }
        if !eq.heard { return s.t("eq.offForDevice", ["device": s.deviceLabel(eq.deviceName ?? "")]) }
        if eq.bypass { return s.t("eq.comparing") }
        // (After the pill's "Minimum phase", what it means without saying its name again.)
        return splitHelp(phase)?.rest ?? s.t("eq.phaseHelp.\(phase.rawValue)")
    }

    /// The phase's sentence cut after its name ("Minimum phase, like an analog equalizer: no
    /// pre-ringing, …": the name before the first comma or colon, what it means after the colon),
    /// where the name is short.
    private func splitHelp(_ p: EqPhase) -> (name: String, rest: String)? {
        let full = s.t("eq.phaseHelp.\(p.rawValue)")
        guard let cut = full.firstIndex(where: { $0 == ":" || $0 == "," || $0 == "：" || $0 == "，" }),
              full.distance(from: full.startIndex, to: cut) <= 24
        else { return nil }
        let name = String(full[..<cut])
        let after = full.firstIndex(where: { $0 == ":" || $0 == "：" }) ?? cut
        let rest = full[full.index(after: after)...].trimmingCharacters(in: .whitespaces)
        guard !rest.isEmpty else { return nil }
        return (name, rest.prefix(1).uppercased() + rest.dropFirst())
    }
}

/// The curve in its pane (mac-eq.html `.scope`): glass, radius 22, 10 in; inside it the dark
/// screen (radius 13, the readout's), the plot 6 in from its sides and 2 from its foot.
private struct EqScope: View {
    var body: some View {
        MacEqCurve()
            .padding(EdgeInsets(top: 6, leading: 6, bottom: 2, trailing: 6))
            .background {
                RoundedRectangle(cornerRadius: 13, style: .circular)
                    .fill(LinearGradient(colors: [Color(.sRGB, red: 3 / 255, green: 7 / 255, blue: 12 / 255, opacity: 0.78), Color(.sRGB, red: 6 / 255, green: 11 / 255, blue: 16 / 255, opacity: 0.66)], startPoint: .top, endPoint: .bottom))
            }
            .boxShadows(RoundedRectangle(cornerRadius: 13, style: .circular), [
                .inset(0, 1, 0, 0, .black.opacity(0.6)),
                .inset(0, 0, 0, 1, .white.opacity(0.05)),
                .inset(0, 10, 24, 0, .black.opacity(0.35)),
            ])
            .clipShape(RoundedRectangle(cornerRadius: 13, style: .circular))
            .padding(10)
            .padding(1)
            .glassSurface(RoundedRectangle(cornerRadius: 22, style: .circular))
    }
}

// MARK: - The selected band's strip

/// The selected band's numbers in one line (mac-eq.html `.strip`): its mark and name (a menu: on
/// or off, its channels, its removal), its kind, frequency, gain and Q (or slope) typed in place,
/// and at the line's end the preamp with Auto. With no band selected, how to pick one.
private struct BandStrip: View {
    /// The fields' names show (a column narrower than the strip leaves them out).
    let labels: Bool
    /// The preamp on the band's line (else on a line of its own under it).
    let oneLine: Bool
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let layout = oneLine ? AnyLayout(HStackLayout(spacing: 22)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
        layout {
            band
            if oneLine { Spacer(minLength: 0) }
            preampField
        }
        .frame(minHeight: 32)
    }

    @ViewBuilder private var band: some View {
        let eq = model.eq
        let draft = eq.draft ?? EqPreset()
        HStack(spacing: 22) {
            if let i = eq.selectedBand, let band = draft.bands[safe: i] {
                BandChip(index: i, band: band)
                HStack(spacing: 8) {
                    KindMenu(index: i, band: band)
                    if labels { StripLabel(s.t("eq.col.freq")) }
                    NumBox(label: s.t("eq.col.freq"), shown: s.plainNum(band.freq, maxFraction: 1), unit: s.t("unit.hz"), width: 44) { raw in
                        guard let v = EqMath.parseTyped(raw, k: true) else { return }
                        eq.patchBand(i) { $0.freq = min(40000, max(10, v)) }
                    } step: { up in eq.patchBand(i) { $0.freq = EqMath.steppedF($0.freq, up: up) } }
                    if band.kind.hasGain {
                        if labels { StripLabel(s.t("eq.col.gain")) }
                        NumBox(label: s.t("eq.col.gain"), shown: s.signed(band.gain), unit: s.t("unit.db"), width: 38) { raw in
                            guard let v = EqMath.parseTyped(raw) else { return }
                            eq.patchBand(i) { $0.gain = min(30, max(-30, v)) }
                        } step: { up in eq.patchBand(i) { $0.gain = EqMath.steppedG($0.gain, up: up) } }
                    }
                    if band.kind.hasSlope {
                        if labels { StripLabel(s.t("eq.col.slope")) }
                        Menu {
                            ForEach(EqMath.slopes, id: \.self) { v in
                                Button(s.t("eq.slopeValue", ["db": s.num(v)])) { eq.patchBand(i) { $0.slope = v } }
                            }
                        } label: {
                            NumLook { Text(s.t("eq.slopeValue", ["db": s.num(band.slope)])); Text(verbatim: "▾").font(Web.font(.regular, 12)).foregroundStyle(Web.mockMistDim) }
                        }
                        .menuStyle(.button)
                        .buttonStyle(.plain)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .accessibilityLabel(s.t("eq.col.slope"))
                    }
                    if !band.kind.hasSlope || band.slope == 12 {
                        if labels { StripLabel(s.t("eq.col.q")) }
                        NumBox(label: s.t("eq.col.q"), shown: s.plainNum(band.q, maxFraction: 3), unit: nil, width: 30) { raw in
                            guard let v = EqMath.parseTyped(raw) else { return }
                            eq.patchBand(i) { $0.q = min(50, max(0.05, v)) }
                        } step: { up in eq.patchBand(i) { $0.q = EqMath.steppedQ($0.q, up: up) } }
                    }
                }
                .fixedSize()
            } else {
                Text(s.t(draft.bands.isEmpty ? "eq.noBands" : "eq.editorHelp"))
                    .font(Web.font(.regular, 13))
                    .foregroundStyle(Web.mist)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var preampField: some View {
        let eq = model.eq
        let draft = eq.draft ?? EqPreset()
        let preamp = EqMath.effectivePreamp(draft)
        return HStack(spacing: 8) {
                StripLabel(s.t("eq.preamp"))
                NumBox(label: s.t("eq.preamp"), shown: s.signed(preamp), unit: s.t("unit.db"), width: 38) { raw in
                    guard let v = EqMath.parseTyped(raw) else { return }
                    eq.patch { $0.preamp = min(30, max(-60, v)) }
                } step: { up in eq.patch { $0.preamp = min(30, max(-60, (($0.preamp + (up ? 0.5 : -0.5)) * 10).rounded() / 10)) } }
                .disabled(draft.autoPreamp)
                GlassKey(height: 32, on: draft.autoPreamp, action: {
                    // Turning Auto off keeps the level it had.
                    eq.patch {
                        $0.autoPreamp.toggle()
                        if !$0.autoPreamp { $0.preamp = (preamp * 10).rounded() / 10 }
                    }
                }) {
                    Text(s.t("eq.auto"))
                        .font(Web.font(.medium, 13))
                        .foregroundStyle(Web.porcelain)
                }
                .help(s.t("eq.autoHelp"))
                .accessibilityHint(s.t("eq.autoHelp"))
            }
            .fixedSize()
    }
}

/// The selected band's mark (22, violet, its number in ink) and its name; a menu of what else
/// can be done to it.
private struct BandChip: View {
    let index: Int
    let band: EqBand
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let eq = model.eq
        let dim = !eq.heard || eq.bypass
        Menu {
            Toggle(s.t("eq.bandOn", ["n": s.num(index + 1)]), isOn: Binding(get: { band.enabled }, set: { on in eq.patchBand(index) { $0.enabled = on } }))
            Picker(s.t("eq.col.channels"), selection: Binding(get: { band.channels }, set: { c in eq.patchBand(index) { $0.channels = c } })) {
                ForEach(BandChannels.allCases, id: \.self) { Text(s.t("eq.ch.\($0.rawValue)")).tag($0) }
            }
            Divider()
            Button(s.t("eq.removeBand", ["n": s.num(index + 1)]), role: .destructive) { eq.removeBand(index) }
        } label: {
            HStack(spacing: 8) {
                Text(band.channels == .left ? "L" : band.channels == .right ? "R" : s.num(index + 1))
                    .font(Web.font(.semibold, 11, num: true))
                    .foregroundStyle(Web.ink)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(dim ? Web.mist : Web.violet))
                    .opacity(band.enabled ? 1 : 0.5)
                Text(s.t("eq.band", ["n": s.num(index + 1)]))
                    .font(Web.font(.semibold, 13.5))
                    .foregroundStyle(Web.porcelain)
            }
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(s.bandLabel(band, index))
    }
}

/// The band's kind, as a box with ▾ (a menu).
private struct KindMenu: View {
    let index: Int
    let band: EqBand
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let eq = model.eq
        Menu {
            ForEach(FilterKind.allCases, id: \.self) { k in
                Button(s.t("eq.kind.\(k.rawValue)")) { eq.patchBand(index) { $0.kind = k } }
            }
        } label: {
            NumLook {
                Text(s.t("eq.kind.\(band.kind.rawValue)"))
                Text(verbatim: "▾").font(Web.font(.regular, 12)).foregroundStyle(Web.mockMistDim)
            }
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(s.t("eq.col.type"))
        .accessibilityLabel(s.t("eq.col.type"))
        .accessibilityValue(s.t("eq.kind.\(band.kind.rawValue)"))
    }
}

/// A field's name in the strip (13.5, mist).
private struct StripLabel: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(Web.font(.regular, 13.5))
            .foregroundStyle(Web.mist)
            .lineLimit(1)
            .accessibilityHidden(true)
    }
}

/// The strip's box (mac-eq.html `.num`): 32 high, 12 in, radius 9, white 6 % with a faint ring;
/// the value in 13.5 tabular figures, its unit in 12 mist-dim.
private struct NumLook<Content: View>: View {
    var focused = false
    @ViewBuilder let content: Content
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        HStack(spacing: 5) { content }
            .font(Web.font(.regular, 13.5, num: true))
            .foregroundStyle(enabled ? Web.porcelain : Web.mist)
            .lineLimit(1)
            .padding(.horizontal, 12)
            .frame(height: 32)
            .background(RoundedRectangle(cornerRadius: 9, style: .circular).fill(Color.white.opacity(enabled ? 0.06 : 0.03)))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .circular).strokeBorder(focused ? Web.porcelain.opacity(0.6) : Color.white.opacity(0.08), lineWidth: 1))
            .contentShape(Rectangle())
    }
}

/// A number typed in place in the strip: what the model holds while it isn't being edited; kept
/// when submitted or left (text that isn't a number changes nothing); ↑ and ↓ step it.
private struct NumBox: View {
    let label: String
    let shown: String
    let unit: String?
    let width: CGFloat
    let commit: (String) -> Void
    let step: (Bool) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        NumLook(focused: focused) {
            ZStack(alignment: .trailing) {
                // (As wide as what it holds, as the design's boxes are.)
                Text(text.isEmpty ? shown : text)
                    .hidden()
                    .padding(.trailing, 1)
                TextField(label, text: $text)
                    .textFieldStyle(.plain)
                    .multilineTextAlignment(.trailing)
                    .focused($focused)
                .onSubmit { if text != shown { commit(text) } }
                .onKeyPress(.upArrow) { step(true); return .handled }
                .onKeyPress(.downArrow) { step(false); return .handled }
                .onChange(of: focused) { _, now in
                    if !now {
                        if text != shown { commit(text) }
                        text = shown
                    }
                }
                .onChange(of: shown, initial: true) { _, now in
                    if !focused || text.isEmpty { text = now }
                }
                .accessibilityLabel(label)
            }
            .frame(minWidth: 14)
            if let unit {
                Text(unit)
                    .font(Web.font(.regular, 12))
                    .foregroundStyle(Web.mockMistDim)
                    .accessibilityHidden(true)
            }
        }
        .onTapGesture { focused = true }
        .environment(\.layoutDirection, .leftToRight)
    }
}

// MARK: - All the bands

/// Under the strip, folded away: every band in a row (a click selects it as its dot does; its
/// switch; its numbers), Add band, the balance and the curve's scale; the clip warning and an
/// imported curve's layer where there is one.
private struct EqMore: View {
    @Binding var open: Bool
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let eq = model.eq
        let draft = eq.draft ?? EqPreset()
        VStack(alignment: .leading, spacing: 8) {
            if EqMath.clips(draft) {
                Text(s.t("eq.clipWarn"))
                    .font(Web.font(.regular, 13))
                    .foregroundStyle(Web.alarm)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 14) {
                Button { withAnimation(MacMotion.or(Motion.content, reduceMotion)) { open.toggle() } } label: {
                    Hovering { over in
                        HStack(spacing: 7) {
                            SVGIcon(layers: WebIcon.Mock.chevronRight, box: CGSize(width: 16, height: 16), width: 11)
                                .rotationEffect(.degrees(open ? 90 : 0))
                            Text(s.tn("eq.bandsCount", Double(draft.bands.count)))
                                .font(Web.font(.regular, 13, num: true))
                                .contentTransition(.numericText(value: Double(draft.bands.count)))
                                .animation(Motion.content, value: draft.bands.count)
                        }
                        .foregroundStyle(over || open ? Web.porcelain : Web.mist)
                        .frame(height: 24)
                        .contentShape(Rectangle())
                    }
                }
                .buttonStyle(.plain)
                if !draft.curve.isEmpty {
                    Text(s.tn("eq.curveLayer", Double(draft.curve.count)))
                        .font(Web.font(.regular, 13))
                        .foregroundStyle(Web.mist)
                    Button(s.t("eq.curveRemove")) { eq.patch { $0.curve = [] } }
                        .buttonStyle(.plain)
                        .font(Web.font(.medium, 13))
                        .foregroundStyle(Web.porcelain)
                }
                Spacer(minLength: 0)
                Button { eq.addBand() } label: {
                    Hovering { over in
                        HStack(spacing: 6) {
                            SVGIcon(layers: WebIcon.Mock.plus, box: CGSize(width: 20, height: 20), width: 12)
                            Text(s.t("eq.addBand")).font(Web.font(.regular, 13))
                        }
                        .foregroundStyle(over ? Web.porcelain : Web.mist)
                        .frame(height: 24)
                        .contentShape(Rectangle())
                    }
                }
                .buttonStyle(.plain)
            }
            if open {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(draft.bands.indices, id: \.self) { i in
                            BandLine(index: i, band: draft.bands[i], selected: eq.selectedBand == i, first: i == 0)
                        }
                        HStack(spacing: 28) {
                            MacBalance(balance: draft.balance)
                            HStack(spacing: 10) {
                                StripLabel(s.t("eq.range"))
                                PopSeg(label: s.t("eq.range"), choices: EqMath.ranges, selection: eq.range, name: { "±\(s.num($0))" }) { eq.range = $0 }
                                    .frame(width: 170)
                            }
                        }
                        .padding(.top, 12)
                        .padding(.leading, 10)
                    }
                }
                .frame(maxHeight: 210)
                .scrollBounceBehavior(.basedOnSize)
                .transition(.popPart)
            }
        }
    }
}

/// A band in the folded list: its switch, number, kind, frequency, gain, Q (or slope).
private struct BandLine: View {
    let index: Int
    let band: EqBand
    let selected: Bool
    let first: Bool
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let eq = model.eq
        HStack(spacing: 14) {
            Button { eq.patchBand(index) { $0.enabled.toggle() } } label: {
                Circle()
                    .strokeBorder(band.enabled ? Web.porcelain : Web.mockMistDim, lineWidth: band.enabled ? 5 : 1.5)
                    .frame(width: 14, height: 14)
                    .frame(width: 20, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityRepresentation {
                Toggle(s.t("eq.bandOn", ["n": s.num(index + 1)]), isOn: Binding(get: { band.enabled }, set: { on in eq.patchBand(index) { $0.enabled = on } }))
            }
            Button { eq.selectedBand = selected ? nil : index } label: {
                HStack(spacing: 14) {
                    Text(band.channels == .both ? s.num(index + 1) : band.channels == .left ? "L" : "R")
                        .font(Web.font(.semibold, 12.5, num: true))
                        .foregroundStyle(Web.mist)
                        .frame(width: 18, alignment: .trailing)
                    Text(s.t("eq.kind.\(band.kind.rawValue)"))
                        .foregroundStyle(Web.porcelain)
                        .frame(width: 96, alignment: .leading)
                    Text("\(s.num(band.freq, maxFraction: 1)) \(s.t("unit.hz"))")
                        .frame(width: 84, alignment: .trailing)
                    Text(band.kind.hasGain ? "\(s.signed(band.gain)) \(s.t("unit.db"))" : "")
                        .frame(width: 70, alignment: .trailing)
                    Text(band.kind.hasSlope && band.slope != 12 ? s.t("eq.slopeValue", ["db": s.num(band.slope)]) : "Q \(s.num(band.q, maxFraction: 3))")
                        .frame(width: 84, alignment: .trailing)
                    Spacer(minLength: 0)
                }
                .font(Web.font(.regular, 13, num: true))
                .foregroundStyle(Web.mist)
                .opacity(band.enabled ? 1 : 0.5)
                .lineLimit(1)
                .contentTransition(.numericText())
                .animation(Motion.control, value: band)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(s.bandLabel(band, index))
            .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
        }
        .padding(.horizontal, 10)
        .frame(height: 32)
        .background(RoundedRectangle(cornerRadius: 9, style: .circular).fill(Color.white.opacity(selected ? 0.07 : 0)))
        .overlay(alignment: .top) {
            if !first && !selected { Rectangle().fill(Web.hairline).frame(height: 1) }
        }
        .contextMenu {
            Button(s.t("eq.removeBand", ["n": s.num(index + 1)]), role: .destructive) { eq.removeBand(index) }
        }
    }
}

/// L and R either side of a slider (towards R the right plays louder), and the value. Left to
/// right in every language, as the channels are.
private struct MacBalance: View {
    let balance: Double
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @State private var live: Double?

    var body: some View {
        let eq = model.eq
        let shown = live ?? balance
        HStack(spacing: 10) {
            StripLabel(s.t("eq.balance"))
            HStack(spacing: 6) {
                Text(verbatim: "L").font(Web.font(.regular, 12)).foregroundStyle(Web.mockMistDim)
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
                .tint(Web.porcelain)
                .frame(width: 130)
                .accessibilityLabel(s.t("eq.balance"))
                .accessibilityValue(s.balanceSpoken(shown))
                Text(verbatim: "R").font(Web.font(.regular, 12)).foregroundStyle(Web.mockMistDim)
            }
            .environment(\.layoutDirection, .leftToRight)
            Text(s.balanceText(shown))
                .font(Web.font(.regular, 13, num: true))
                .foregroundStyle(Web.mist)
                .frame(minWidth: 40, alignment: .leading)
                .accessibilityHidden(true)
        }
    }
}

// MARK: - The side column

/// Presets, Headphones, Convolution (mac-eq.html `.side`).
private struct EqSideColumn: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let eq = model.eq
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    Text(s.t("eq.presets"))
                        .font(Web.font(.displaySemibold, 17))
                        .foregroundStyle(Web.porcelain)
                        .lineLimit(1)
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 0)
                    GlassMenuKey(height: 28, padding: 11) {
                        Button(s.t("eq.importHeadphones"), systemImage: "headphones") { eq.picking = "" }
                        Button(s.t("eq.importFile"), systemImage: "doc") { eq.choosingFiles = true }
                        Button(s.t("eq.importPaste"), systemImage: "doc.on.clipboard") { eq.pasting = true }
                        Section(s.t("eq.importHelp")) {}
                    } label: {
                        Text(s.t("eq.import")).font(Web.font(.medium, 12.5)).foregroundStyle(Web.porcelain)
                    }
                    GlassMenuKey(height: 28, padding: 11) {
                        Section(s.t("eq.newFrom")) {
                            ForEach(EqTemplate.all) { tpl in
                                Button(s.t("eq.tpl.\(tpl.key)")) { eq.create(tpl.make(eq.freshName(s.t("eq.tpl.\(tpl.key)")))) }
                            }
                        }
                    } label: {
                        Text(s.t("pl.new")).font(Web.font(.medium, 12.5)).foregroundStyle(Web.porcelain)
                    }
                    .help(s.t("eq.new"))
                    .accessibilityLabel(s.t("eq.new"))
                }
                .glassTogether(spacing: 6)
                .frame(height: 28)
                .padding(.bottom, 8)
                let presets = eq.eqs?.presets ?? []
                // (Made as they scroll into sight: imported headphone profiles add up.)
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(presets.enumerated()), id: \.element.id) { i, p in
                        let on = p.id == eq.editId
                        let previousOn = i > 0 && presets[i - 1].id == eq.editId
                        PresetRow(name: p.name, meta: p.preset, on: on, live: on && eq.heard, rule: i > 0 && !on && !previousOn) { eq.choose(p.id) }
                    }
                }
                Button { eq.exporting = EqExport(format: .hifi, all: true) } label: {
                    Hovering { over in
                        Text(s.t("eq.backup"))
                            .font(Web.font(.regular, 12.5))
                            .foregroundStyle(over ? Web.porcelain : Web.mockMistDim)
                    }
                }
                .buttonStyle(.plain)
                .padding(.top, 8)
                .padding(.leading, 12)
                // Its way back, beside it: the file picker, for the backup wherever it was saved.
                Button { eq.choosingFiles = true } label: {
                    Hovering { over in
                        Text(s.t("eq.restoreBackup"))
                            .font(Web.font(.regular, 12.5))
                            .foregroundStyle(over ? Web.porcelain : Web.mockMistDim)
                    }
                }
                .buttonStyle(.plain)
                .padding(.top, 6)
                .padding(.leading, 12)
                Color.clear.frame(height: 18)
                ColumnHeading(s.t("dev.headphones"))
                    .padding(.bottom, 8)
                GlassKey(action: { eq.picking = "" }) {
                    Text(s.t("eq.importHeadphones")).font(Web.font(.medium, 13.5)).foregroundStyle(Web.porcelain)
                }
                SideHint(s.t("eq.hpCredit"))
                Color.clear.frame(height: 18)
                MacIrSection()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.never)
        .scrollBounceBehavior(.basedOnSize)
    }
}

/// A preset (mac-eq.html `.preset`): 9 12 in, radius 10, the name (14.5) and what it is made of
/// (12.5, mist); the one shown on white 7 %, a violet dot while it plays here.
private struct PresetRow: View {
    let name: String
    let meta: EqPreset
    let on: Bool
    let live: Bool
    let rule: Bool
    let choose: () -> Void
    @Environment(\.strings) private var s

    var body: some View {
        Button(action: choose) {
            Hovering { over in
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(name)
                            .font(Web.font(.regular, 14.5))
                            .foregroundStyle(Web.porcelain)
                            .frame(height: 18)
                        Text(s.presetMeta(meta))
                            .font(Web.font(.regular, 12.5))
                            .foregroundStyle(Web.mist)
                            .frame(height: 15)
                    }
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if live {
                        Circle().fill(Web.violet).frame(width: 7, height: 7)
                    }
                }
                .padding(.vertical, 9)
                .padding(.horizontal, 12)
                .background(RoundedRectangle(cornerRadius: 10, style: .circular).fill(Color.white.opacity(on ? 0.07 : over ? 0.035 : 0)))
                .overlay(alignment: .top) {
                    if rule { Rectangle().fill(Web.hairline).frame(height: 1) }
                }
                .contentShape(Rectangle())
                .animation(Motion.hover, value: over)
                .animation(Motion.control, value: on)
            }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityValue(live ? s.t("eq.playing") : "")
        .accessibilityAddTraits(on ? [.isSelected, .isButton] : .isButton)
    }
}

/// The side column's small print (12.5, mist-dim, 1.4 apart), 6 under its key.
private struct SideHint: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(Web.font(.regular, 12.5))
            .foregroundStyle(Web.mockMistDim)
            .cssLines(12.5, 1.4)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 6)
    }
}

/// Convolution: the file loaded (its name and what it is) with Remove, else the key that loads
/// one; it is the output's processing, applied after the equalizer.
private struct MacIrSection: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @State private var picking = false

    var body: some View {
        let store = model.store
        VStack(alignment: .leading, spacing: 0) {
            ColumnHeading(s.t("eq.ir"))
                .padding(.bottom, 8)
            if let ir = store.ir {
                HStack(alignment: .center, spacing: 10) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(ir.name)
                            .font(Web.font(.regular, 14.5))
                            .foregroundStyle(Web.porcelain)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(s.list(
                            s.t(ir.channels == 1 ? "eq.mono" : "eq.stereo"),
                            s.t("eq.seconds", ["s": s.num(ir.seconds, maxFraction: 2)]),
                            "\(s.num(ir.rate / 1000)) \(s.t("unit.khz"))"
                        ))
                        .font(Web.font(.regular, 12.5, num: true))
                        .foregroundStyle(Web.mist)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                    GlassKey(height: 28, padding: 11, action: remove) {
                        Text(s.t("eq.irRemove")).font(Web.font(.medium, 12.5)).foregroundStyle(Web.porcelain)
                    }
                }
            } else {
                GlassKey(action: { picking = true }) {
                    Text(s.t("eq.irLoad") + "…").font(Web.font(.medium, 13.5)).foregroundStyle(Web.porcelain)
                }
            }
            if let error = store.error, error.key == "err.dsp" {
                Text(s.errorLine(error))
                    .font(Web.font(.regular, 12.5))
                    .foregroundStyle(Web.alarm)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 6)
            }
            SideHint(s.t("eq.irHelp"))
        }
        .background {
            Color.clear
                .fileImporter(isPresented: $picking, allowedContentTypes: IrSection.types) { result in
                    guard case .success(let url) = result else { return }
                    use(url)
                }
                .modifier(FileDialogMessage(text: s.t("dialog.ir")))
        }
    }

    private func remove() {
        var next = model.store.dsp
        next.convolution = nil
        let store = model.store
        Task { await store.applyDsp(next) }
    }

    /// Convolve with the file where it is (the Mac's open panel gives its own access).
    private func use(_ url: URL) {
        let store = model.store
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        var next = store.dsp
        next.convolution = url.path(percentEncoded: false)
        Task { await store.applyDsp(next) }
    }
}

/// What the last command did or why it failed, floating over the screen's foot in glass: the
/// error in alarm, a note; each with Dismiss.
private struct MacEqMessages: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let eq = model.eq
        Group {
            if let error = eq.error, !eq.pasting {
                panel(s.errorText(error), colour: Web.alarm) { eq.error = nil }
            } else if let note = eq.note {
                panel(s.eqNoteText(note), colour: Web.porcelain) { eq.dismissNote() }
            }
        }
        .animation(Motion.content, value: eq.error != nil || eq.note != nil)
    }

    private func panel(_ text: String, colour: Color, dismiss: @escaping () -> Void) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text(text)
                .font(Web.font(.regular, 13.5))
                .foregroundStyle(colour)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(s.t("eq.dismiss"), action: dismiss)
                .buttonStyle(.plain)
                .font(Web.font(.medium, 13.5))
                .foregroundStyle(Web.porcelain)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .frame(maxWidth: 560)
        .glassSurface(RoundedRectangle(cornerRadius: 18, style: .circular))
        .padding(.horizontal, 44)
        .transition(.opacity)
    }
}

/// ⌘Z and ⇧⌘Z anywhere on the Equalizer (Equalizer.svelte's window keys), not only on the
/// focused curve; never while typing (a field has its own undo) or while a sheet is up.
private struct MacEqUndoKeys: NSViewRepresentable {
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
