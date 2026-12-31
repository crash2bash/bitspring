#if os(macOS)
import BitSpringModel
import SwiftUI

/// Which popover is open: the header's (Enhancers, the output) or the player's sleep timer. The
/// keys present them, the shell opens one asked for elsewhere (`-sheet enhancers`, a debug path) in
/// place of a sheet.
@MainActor
@Observable
final class MacPopovers {
    enum Kind: Hashable {
        case enhancers, output, sleep
    }

    var open: Kind?
    /// Settings, a sheet of the Mac's own (MacSettingsSheet).
    var settings = false
}

extension EnvironmentValues {
    @Entry var macPopovers: MacPopovers?
}

// MARK: - Enhancers

/// The processing of the output picked, as a popover under its key (design/mock/mac-enhancers.html
/// `.pop`, 430 wide): whose settings they are (and the other outputs' to copy), upsampling with
/// its filter and length (its load, what the core stepped down to, the blind test of the filter),
/// DSD output with its modulator, crossfeed, the headroom for peaks, volume levelling with its
/// measurement, the corrections for MP3 and AAC, the equalizer and convolution in a line (the
/// Equalizer tab edits them), the blind test of it all, and what is left of bit-perfect at the
/// foot. Sections between hairlines; it scrolls inside itself where the window is short.
struct MacEnhancersPopover: View {
    let tallest: CGFloat
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @Environment(\.macPopovers) private var popovers
    /// The settings being sent: shown at once, before the core has answered.
    @State private var pending: DspSettings?
    @State private var sends = 0

    private var settings: DspSettings { pending ?? model.store.dsp }

    var body: some View {
        let store = model.store
        PopFrame(width: 430, tallest: tallest) {
            VStack(alignment: .leading, spacing: 0) {
                if let error = store.error, error.key == "err.dsp" {
                    PopHint(s.errorLine(error), color: Web.alarm)
                        .padding(.bottom, 10)
                }
                PopWhose()
                // Bit-perfect mode passes all of it by: only that, what is kept for when it is
                // off, and the way out. Nothing here can be changed until then.
                if store.bitPerfectMode {
                    PopBitPerfectBanner()
                } else {
                    processing
                }
            }
        }
    }

    @ViewBuilder private var processing: some View {
        let store = model.store
        PopRule()
        PopUpsampling(settings: settings, set: set)
        PopRule()
        PopDsd(settings: settings, set: set)
        PopRule()
        VStack(alignment: .leading, spacing: 0) {
            PopHeading(s.t("enh.crossfeed"))
            PopSeg(label: s.t("enh.crossfeed"), choices: EnhancerOptions.crossfeeds, selection: settings.crossfeed, name: { $0.map { s.t("enh.cf.\($0)") } ?? s.t("enh.offShort") }) { v in set { $0.crossfeed = v } }
                .padding(.top, 9)
                .help(s.t("enh.crossfeedHelp"))
        }
        PopRule()
        PopSwitchLine(title: s.t("enh.peak"), help: s.t("enh.peakHelp"), isOn: settings.peakHeadroom) { on in set { $0.peakHeadroom = on } }
        PopRule()
        PopLevelling(settings: settings, set: set)
        PopRule()
        VStack(alignment: .leading, spacing: 12) {
            PopHeading(s.t("enh.lossy"))
            PopSwitchLine(title: s.t("enh.headroom"), help: s.t("enh.headroomHelp"), isOn: settings.headroom) { on in set { $0.headroom = on } }
            PopSwitchLine(title: s.t("enh.restore"), help: s.t("enh.restoreHelp"), isOn: settings.restoreHighs) { on in set { $0.restoreHighs = on } }
            PopHint(s.t("enh.losslessNote"))
        }
        PopRule()
        PopEqualizerLine()
        if let now = store.testing ? nil : store.now, canTestProcessing(path: now.path, eqName: store.eqName, settings: settings) {
            PopRule()
            VStack(alignment: .leading, spacing: 6) {
                PopKey(s.t("enh.abx")) {
                    model.blindTest(.processing)
                    popovers?.open = nil
                }
                PopHint(s.t("enh.abxHelp"))
            }
        }
        PopFoot(settings: settings)
    }

    /// Change the settings and send them: a track playing on the output continues with them.
    private func set(_ change: (inout DspSettings) -> Void) {
        var next = settings
        change(&next)
        guard next != settings else { return }
        pending = next
        sends += 1
        let mine = sends
        let store = model.store
        Task {
            await store.applyDsp(next)
            if mine == sends { pending = nil }
        }
    }
}

/// What the popover says while Bit-perfect mode is on for its output (Android's
/// BitPerfectBanner): all of it passed by, what is kept for when it is off, the way out.
private struct PopBitPerfectBanner: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let store = model.store
        let kept = activeProcessing(store.dsp, eqName: store.eqName)
        VStack(alignment: .leading, spacing: 4) {
            PopHeading(s.t("bp.bypassed"))
            PopHint(kept.isEmpty ? s.t("bp.bypassedNothing") : s.t("bp.bypassedKept", ["what": s.enhancerList(kept)]))
            PopKey(s.t("bp.turnOff")) { store.setBitPerfectMode(false) }
                .padding(.top, 8)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.05)))
        .padding(.top, 14)
    }
}

/// "For FiiO Q7", what that means, and the other outputs' settings to copy.
private struct PopWhose: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let store = model.store
        let earlier = s.t("enh.earlierOutput")
        let others = store.dspOthers(earlier: earlier)
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                if let device = store.dspDeviceName ?? (store.dspByDevice[store.selectedKey] != nil ? earlier : nil) {
                    PopHeading(s.t("enh.forDevice", ["device": s.deviceLabel(device)]))
                }
                Spacer(minLength: 0)
                // (Not while Bit-perfect mode passes them by: nothing here changes until it is off.)
                if !others.isEmpty && !store.bitPerfectMode {
                    Menu {
                        ForEach(others) { o in
                            Button(s.deviceLabel(o.name ?? earlier)) { model.store.copyDsp(from: o.key) }
                        }
                    } label: {
                        Text(s.t("enh.copyFrom"))
                            .font(Web.font(.medium, 12.5))
                            .foregroundStyle(Web.mist)
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .fixedSize()
                }
            }
            PopHint(s.t("enh.perDevice"))
        }
    }
}

private struct PopUpsampling: View {
    let settings: DspSettings
    let set: ((inout DspSettings) -> Void) -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @Environment(\.macPopovers) private var popovers

    var body: some View {
        let store = model.store
        let options = EnhancerOptions(platform: model.platform)
        let signal = store.testing ? nil : store.now?.signal
        let load = loadPercent(signal, load: store.status.load)
        VStack(alignment: .leading, spacing: 0) {
            PopHeading(s.t("enh.upsampling"))
            PopSeg(label: s.t("enh.upsampling"), choices: EnhancerOptions.upsampleKhz, selection: settings.upsampleKhz, name: { $0.map { s.t("enh.upTo", ["rate": s.num($0)]) } ?? s.t("enh.offShort") }) { v in set { $0.upsampleKhz = v } }
                .padding(.top, 9)
            PopHint(s.t("enh.upsamplingHelp", ["a": s.num(44.1), "b": s.num(352.8)]))
                .padding(.top, 9)
            if settings.dsdOut != nil {
                PopHint(s.t("enh.dsdUpsampling")).padding(.top, 6)
                    .transition(.popPart)
            }
            if EnhancerOptions.showsFilter(settings) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(EnhancerOptions.filters, id: \.self) { f in
                        PopOption(title: s.t("enh.filter.\(f ?? "standard")"), detail: s.t("enh.filter.\(f ?? "standard")Help"), on: settings.upsampleFilter == f) {
                            set { $0.upsampleFilter = f }
                        }
                    }
                }
                .padding(.top, 10)
                .accessibilityElement(children: .contain)
                .accessibilityLabel(s.t("enh.filter"))
                .transition(.popPart)
                if options.hasLength(settings) {
                    HStack(spacing: 12) {
                        Text(s.t("enh.length"))
                            .font(Web.font(.medium, 14))
                            .foregroundStyle(Web.porcelain)
                        PopSeg(label: s.t("enh.length"), choices: EnhancerOptions.taps, selection: settings.upsampleTaps, name: { s.t("enh.len.\($0)") }) { v in set { $0.upsampleTaps = v } }
                            .frame(width: 150)
                    }
                    .padding(.top, 12)
                    PopHint(s.sentences(
                        s.t("enh.lengthHelp", ["a": s.num(EnhancerOptions.transitionHz[65536]!), "b": s.num(EnhancerOptions.transitionHz[1_048_576]!), "rate": s.num(44.1)]),
                        settings.upsampleFilter == "linear" && settings.upsampleTaps == 1_048_576 ? s.t("enh.lengthAhead") : nil
                    ))
                    .padding(.top, 8)
                    .transition(.popPart)
                }
                if let load, signal?.dsdOut == nil {
                    PopHint(s.loadText(load)).monospacedDigit().padding(.top, 8)
                }
                if let notice = FilterNotice(store.filterStepped, settings: settings) {
                    PopNotice(s.filterNoticeText(notice)).padding(.top, 8)
                        .transition(.popPart)
                }
                if let now = store.testing ? nil : store.now, canTestFilter(path: now.path, signal: now.signal) {
                    VStack(alignment: .leading, spacing: 6) {
                        PopKey(s.t("enh.abxFilter")) {
                            model.blindTest(.filters)
                            popovers?.open = nil
                        }
                        PopHint(s.t("enh.abxFilterHelp"))
                    }
                    .padding(.top, 12)
                }
            }
        }
        // Parts that come with a choice (the filters with upsampling on, their length, a notice)
        // grow in and fade, and go the same way.
        .animation(Motion.content, value: EnhancerOptions.showsFilter(settings))
        .animation(Motion.content, value: settings.upsampleFilter)
        .animation(Motion.content, value: FilterNotice(store.filterStepped, settings: settings) != nil)
    }
}

private struct PopDsd: View {
    let settings: DspSettings
    let set: ((inout DspSettings) -> Void) -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let store = model.store
        let options = EnhancerOptions(platform: model.platform)
        let signal = store.testing ? nil : store.now?.signal
        let chosen = options.dsdChosen(settings)
        let load = loadPercent(signal, load: store.status.load)
        VStack(alignment: .leading, spacing: 0) {
            PopHeading(s.t("enh.dsd"))
            PopSeg(label: s.t("enh.dsd"), choices: options.dsdOut, selection: chosen, name: { $0.map { "DSD\($0)" } ?? s.t("enh.offShort") }) { v in set { $0.dsdOut = v } }
                .padding(.top, 9)
                .help(s.sentences(s.t("enh.dsdHelp"), s.t("enh.dsdNeeds")))
            if let rate = chosen {
                PopHint(s.sentences(s.t("enh.dsdHelp"), s.t("enh.dsdNeeds"))).padding(.top, 9)
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(EnhancerOptions.dsdOrders, id: \.self) { o in
                        PopOption(title: s.t("enh.modulator.\(o)"), detail: s.t("enh.modulator.\(o)Help", ["db": s.num(EnhancerOptions.dsdSnr[rate]?[o] ?? 0)]), on: settings.dsdOrder == o) {
                            set { $0.dsdOrder = o }
                        }
                    }
                }
                .padding(.top, 10)
                .accessibilityElement(children: .contain)
                .accessibilityLabel(s.t("enh.modulator"))
                .transition(.popPart)
            }
            if let load, signal?.dsdOut != nil {
                PopHint(s.loadText(load)).monospacedDigit().padding(.top, 8)
            }
            if let notice = DsdNotice(store.dsdStepped, settings: settings, signal: signal, options: options) {
                PopNotice(s.dsdNoticeText(notice)).padding(.top, 8)
                    .transition(.popPart)
            }
        }
        .animation(Motion.content, value: chosen)
    }
}

/// Volume levelling: off, by track, by album; and while on, how much of the library is measured,
/// with Measure (or Stop), and the tags to write.
private struct PopLevelling: View {
    let settings: DspSettings
    let set: ((inout DspSettings) -> Void) -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @State private var loudness: LoudnessStatus?
    @State private var confirmTags = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PopHeading(s.t("enh.level"))
            PopSeg(label: s.t("enh.level"), choices: EnhancerOptions.levels, selection: settings.level, name: { $0.map { s.t("enh.level.\($0)") } ?? s.t("enh.offShort") }) { v in set { $0.level = v } }
                .padding(.top, 9)
            PopHint(s.t("enh.levelHelp")).padding(.top, 9)
            if settings.level != nil, let l = loudness, l.tracks > 0 {
                measure(l)
                    .transition(.popPart)
            }
        }
        .animation(Motion.content, value: settings.level != nil && (loudness?.tracks ?? 0) > 0)
        .task(id: settings.level != nil) {
            guard settings.level != nil else { return }
            while !Task.isCancelled {
                loudness = await model.store.loudnessStatus()
                try? await Task.sleep(for: loudness?.pollEvery ?? .seconds(4))
            }
        }
        .alert(s.t("enh.tagsWrite"), isPresented: $confirmTags) {
            Button(s.t("enh.tagsYes")) { writeTags(true) }
            Button(s.t("pl.cancel"), role: .cancel) {}
        } message: {
            Text(s.t("enh.tagsConfirm", ["count": s.num(loudness?.untagged ?? 0)]))
        }
    }

    @ViewBuilder private func measure(_ l: LoudnessStatus) -> some View {
        if let running = l.running, running.count == 2 {
            row(s.t("enh.levelRunning", ["done": s.num(running[0]), "total": s.num(running[1])]), progress: Double(running[0]) / Double(max(running[1], 1)), action: s.t("enh.levelStop")) { analyze(false) }
        } else {
            row(s.t("enh.levelStatus", ["done": s.num(l.analysed), "total": s.num(l.tracks)]), action: l.analysed < l.tracks ? s.t("enh.levelAnalyze") : nil) { analyze(true) }
        }
        if let tagging = l.tagging, tagging.count == 2 {
            row(s.t("enh.tagsRunning", ["done": s.num(tagging[0]), "total": s.num(tagging[1])]), progress: Double(tagging[0]) / Double(max(tagging[1], 1)), action: s.t("enh.levelStop")) { writeTags(false) }
        } else {
            if let tagged = l.tagged, tagged.count == 2 {
                PopHint(s.sentences(s.t("enh.tagsDone", ["written": s.num(tagged[0])]), tagged[1] > 0 ? s.t("enh.tagsFailed", ["failed": s.num(tagged[1])]) : nil))
                    .padding(.top, 8)
            }
            if l.untagged > 0 && l.running == nil {
                row(s.t("enh.tagsOffer", ["count": s.num(l.untagged)]), action: s.t("enh.tagsWrite")) { confirmTags = true }
            }
        }
    }

    private func row(_ text: String, progress: Double? = nil, action: String?, _ act: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(text)
                .font(Web.font(.regular, 13, num: true))
                .foregroundStyle(Web.porcelain)
                .fixedSize(horizontal: false, vertical: true)
            if let progress {
                ProgressView(value: progress)
                    .tint(Web.porcelain)
                    .environment(\.layoutDirection, .leftToRight)
                    .accessibilityHidden(true)
            }
            if let action { PopKey(action, action: act) }
        }
        .padding(.top, 10)
    }

    private func analyze(_ start: Bool) {
        Task { loudness = await model.store.loudnessAnalyze(start) }
    }

    private func writeTags(_ start: Bool) {
        Task { loudness = await model.store.loudnessWriteTags(start) }
    }
}

/// The equalizer that plays on this output, and the convolution with it, in a line; Open takes
/// the Equalizer tab, which edits both.
private struct PopEqualizerLine: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @Environment(\.macPopovers) private var popovers

    var body: some View {
        let store = model.store
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                PopHeading(s.t("enh.eq"))
                Text(s.list(store.eqName ?? s.t("enh.offShort"), store.ir.map { s.t("enh.convolutionWith", ["name": $0.name]) }))
                    .font(Web.font(.regular, 12.5))
                    .foregroundStyle(store.eqName == nil ? Web.mist : Web.porcelain)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            PopKey(s.t("enh.eqOpen")) {
                popovers?.open = nil
                model.tab = .eq
            }
        }
        .help(s.t("enh.eqHelp"))
    }
}

/// What is left of bit-perfect (mac-enhancers.html `.foot`): a dot and the sentence, in brass when
/// nothing breaks it, in violet naming what does.
private struct PopFoot: View {
    let settings: DspSettings
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let eq = model.store.eqName
        let active = activeProcessing(settings, eqName: eq)
        let key = footerKey(settings, eqName: eq)
        let text = active.isEmpty ? s.t(key) : s.t(key, ["what": s.enhancerList(active)])
        let colour = active.isEmpty ? Web.brass : Web.violet
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Circle()
                .fill(colour)
                .frame(width: 7, height: 7)
                .boxShadows(Circle(), [.outer(0, 0, 8, 0, colour.opacity(0.7))])
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
            Text(text)
                .font(Web.font(.regular, 13))
                .foregroundStyle(colour)
                .contentTransition(.opacity)
                .fixedSize(horizontal: false, vertical: true)
        }
        // The sentence cross-fades to the new one, its colour following the signal's.
        .animation(Motion.content, value: text)
        .animation(Motion.signal, value: active.isEmpty)
        .padding(.top, 14)
        .accessibilityElement(children: .combine)
    }
}

/// Something the core did by itself, or why something doesn't run.
private struct PopNotice: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            SVGIcon(layers: [WebIcon.Layer(d: "M17 10A7 7 0 1 1 3 10A7 7 0 1 1 17 10zM10 9v4.5", stroke: 1.5, cap: .round), WebIcon.Layer(d: "M10.8 6.5A.8 .8 0 1 1 9.2 6.5A.8 .8 0 1 1 10.8 6.5z", fill: true)], box: CGSize(width: 20, height: 20), width: 14)
                .foregroundStyle(Web.mist)
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
            Text(text)
                .font(Web.font(.regular, 13))
                .foregroundStyle(Web.porcelain)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A key in a popover (mac-output.html's "Test left and right"): glass, 34 high, 13.5 medium.
struct PopKey: View {
    let title: String
    let action: () -> Void

    init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    var body: some View {
        GlassKey(action: action) {
            Text(title)
                .font(Web.font(.medium, 13.5))
                .foregroundStyle(Web.porcelain)
        }
    }
}

/// A part of a popover coming with a choice: it grows in from its top and fades; going, the same
/// backwards. Under Reduce Motion it only fades.
struct MacPopPart: Transition {
    func body(content: Content, phase: TransitionPhase) -> some View {
        content.modifier(PopPartLook(shown: phase.isIdentity))
    }
}

private struct PopPartLook: ViewModifier {
    let shown: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .scaleEffect(shown || reduceMotion ? 1 : MacMotion.partScale, anchor: .top)
    }
}

extension Transition where Self == MacPopPart {
    static var popPart: MacPopPart { MacPopPart() }
}

// MARK: - The output

/// The outputs, as a popover under the output's key (design/mock/mac-output.html `.pop`, 380
/// wide): each device with a dot (brass where it can play bit-perfect, violet where it can't),
/// its name and what it is, the one picked on a wash with a tick; the network players in a group
/// of their own (looked for while the popover is open) and a network player's volume; exclusive
/// access and DSD over PCM as switches; the channel test. The list is read again while it is open.
struct MacOutputPopover: View {
    let tallest: CGFloat
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @Environment(\.macPopovers) private var popovers

    var body: some View {
        let store = model.store
        let current = store.devices.first { $0.uid == store.selected }
        let local = store.devices.filter { !$0.network }
        let network = store.devices.filter(\.network)
        PopFrame(width: 380, tallest: tallest) {
            VStack(alignment: .leading, spacing: 0) {
                PopHeading(s.t("dev.dialog"))
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(local) { row($0) }
                }
                .padding(.top, 8)
                .accessibilityElement(children: .contain)
                .accessibilityLabel(s.t("dev.list"))
                PopRule()
                Text(s.t("dev.network"))
                    .font(Web.font(.medium, 14))
                    .foregroundStyle(Web.mist)
                    .accessibilityAddTraits(.isHeader)
                VStack(alignment: .leading, spacing: 0) {
                    if network.isEmpty {
                        PopHint(s.t("dev.networkSearching")).padding(.top, 2)
                    } else {
                        ForEach(network) { row($0) }
                    }
                }
                .padding(.top, 6)
                if let current {
                    PopRule()
                    MacBitPerfectLine(device: current)
                }
                if let current {
                    MacOutputVolume(device: current)
                }
                if current?.network != true || current?.maxDop != nil {
                    PopRule()
                    VStack(alignment: .leading, spacing: 12) {
                        if current?.network != true {
                            PopSwitchLine(title: s.t("dev.exclusive"), help: s.t("dev.exclusiveHelp"), isOn: store.exclusive) { store.pickExclusive($0) }
                        }
                        if let current, let max = current.maxDop {
                            PopSwitchLine(title: s.t("dev.dop"), help: s.t("dev.dopHelp", ["device": s.deviceLabel(current.name), "max": String(max)]), isOn: store.dop) { store.setDop($0) }
                        }
                    }
                }
                PopRule()
                VStack(alignment: .leading, spacing: 6) {
                    PopKey(s.t("dev.test")) {
                        popovers?.open = nil
                        store.channelTest(title: s.t("test.title"), subtitle: s.t("test.subtitle"))
                    }
                    .disabled(current == nil)
                    .help(s.t("dev.testHelp"))
                }
            }
        }
        .task {
            await store.refreshDevices(search: true)
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                if Task.isCancelled { break }
                await store.refreshDevices(search: true)
            }
        }
    }

    private func row(_ device: Device) -> some View {
        let picked = device.uid == model.store.selected
        return Button {
            model.store.pickDevice(device.uid)
            popovers?.open = nil
        } label: {
            Hovering { over in
                HStack(spacing: 12) {
                    Circle()
                        .fill(device.network ? Web.mockMistDim : device.bitPerfectCapable ? Web.brass : Web.violet)
                        .frame(width: 7, height: 7)
                        .frame(width: 10)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(device.isDefault ? s.t("dev.default", ["name": s.deviceLabel(device.name)]) : s.deviceLabel(device.name))
                            .font(Web.font(.regular, 14))
                            .foregroundStyle(Web.porcelain)
                        Text(details(device))
                            .font(Web.font(.regular, 12.5))
                            .foregroundStyle(Web.mist)
                    }
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if picked {
                        SVGIcon(layers: WebIcon.Mock.check, box: CGSize(width: 16, height: 16), width: 15)
                            .foregroundStyle(Web.porcelain)
                    }
                }
                .padding(.vertical, 9)
                .padding(.horizontal, 10)
                .background(RoundedRectangle(cornerRadius: 11, style: .circular).fill(Color.white.opacity(picked ? 0.07 : over ? 0.035 : 0)))
                .contentShape(Rectangle())
                .animation(Motion.hover, value: over)
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, -10)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(picked ? [.isSelected, .isButton] : .isButton)
    }

    /// "USB, up to 768 kHz, DSD256", "Built-in, up to 96 kHz, no bit-perfect", "UPnP, up to 192 kHz".
    private func details(_ device: Device) -> String {
        let upTo = device.rates.max().map { s.t("dev.upTo", ["rate": s.khz($0)]) }
        let kind: [String?] = device.network ? [device.model, device.protocol, upTo] : [s.transportLabel(device.transport), upTo, device.maxDop.map { "DSD\($0)" }]
        return s.list(kind + [device.bitPerfectCapable ? nil : s.t("dev.noBitPerfect")])
    }
}

/// Bit-perfect mode for the output picked (Android's BitPerfectRow): a switch with what it does
/// there, or why this output can't have it. On a Mac's own output it takes exclusive access with
/// it; exclusive access off takes it away again (``PlayerStore/setBitPerfectMode(_:)``).
private struct MacBitPerfectLine: View {
    let device: Device
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let offer = bitPerfectOffer(device, platform: .mac)
        if offer.possible {
            PopSwitchLine(title: s.t("bp.title"), help: s.t(offer.textKey), isOn: model.store.bitPerfectMode) { model.store.setBitPerfectMode($0) }
        } else {
            VStack(alignment: .leading, spacing: 3) {
                Text(s.t("bp.title"))
                    .font(Web.font(.displaySemibold, 16))
                    .foregroundStyle(Web.mist)
                PopHint(s.t(offer.textKey))
            }
            .accessibilityElement(children: .combine)
        }
    }
}

/// The output's own volume (0...100), set as the slider moves (a little after, so a drag isn't
/// a flood of requests): a network player's, read when the popover opens; or a local device's
/// where it has one (a DAC that leaves its volume to the computer), read again every second, as
/// the keyboard's volume keys and the system's slider move it too. Nothing for a local device
/// without one. On a DAC it can be held at full level instead (Fixed volume, once the listener
/// says yes to that): a switch then, and no slider.
private struct MacOutputVolume: View {
    let device: Device
    private var uid: String { device.uid }
    private var network: Bool { device.network }
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @State private var level: Double?
    @State private var sending: Task<Void, Never>?
    @State private var lastInput = Date.distantPast
    /// The DAC the listener is asked about: the answer is for that one, whatever is picked by then.
    @State private var asking: Device?

    var body: some View {
        let fixed = model.store.fixedVolume
        let name = s.deviceLabel(device.name)
        VStack(alignment: .leading, spacing: 0) {
            if network || level != nil {
                PopRule()
            }
            if network || (level != nil && !fixed) {
                HStack(spacing: 12) {
                    PopHeading(s.t("dev.volume"))
                    if let level {
                        Slider(value: Binding(get: { level }, set: set), in: 0...100, step: 1)
                            .tint(Web.porcelain)
                            .accessibilityLabel(s.t("dev.volume"))
                        Text(s.num(Int(level.rounded())))
                            .font(Web.font(.regular, 13, num: true))
                            .foregroundStyle(Web.mist)
                            .frame(width: 28, alignment: .trailing)
                    } else {
                        Spacer(minLength: 0)
                    }
                }
                if network {
                    PopHint(s.t("dev.networkHelp")).padding(.top, 6)
                }
            }
            if !network, level != nil, device.canFixVolume {
                PopSwitchLine(title: s.t("dev.fixedVolume"), help: s.t("dev.fixedVolumeHelp", ["device": name]), isOn: fixed) { on in
                    if on { asking = device } else { model.store.setFixedVolume(false, for: device.key) }
                }
                .padding(.top, fixed ? 0 : 12)
            }
        }
        .onChange(of: uid) { asking = nil }
        .alert(s.t("dev.fixedVolumeAsk", ["device": s.deviceLabel((asking ?? device).name)]), isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }), presenting: asking) { asked in
            Button(s.t("dev.fixedVolumeYes")) {
                // (A move of the slider still on its way would be refused, or come too late.)
                sending?.cancel()
                model.store.setFixedVolume(true, for: asked.key)
            }
            Button(s.t("pl.cancel"), role: .cancel) {}
        } message: { _ in
            Text(s.t("dev.fixedVolumeConfirm"))
        }
        .task(id: uid) {
            level = nil
            while !Task.isCancelled {
                // (Not right after the slider moved, nor when it moved during the read: the read
                // could lag behind it.)
                let asked = lastInput
                if Date.now.timeIntervalSince(asked) > 1.5 {
                    let read = await model.store.outputVolume(uid).map { Double($0.level) }
                    if !Task.isCancelled, lastInput == asked { level = read }
                }
                if network { break }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func set(_ v: Double) {
        level = v
        lastInput = .now
        sending?.cancel()
        let store = model.store
        sending = Task {
            try? await Task.sleep(for: .milliseconds(120))
            if !Task.isCancelled { store.setOutputVolume(uid, Int(v.rounded())) }
        }
    }
}
#endif
