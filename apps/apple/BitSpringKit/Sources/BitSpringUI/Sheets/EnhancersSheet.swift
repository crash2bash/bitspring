import BitSpringModel
import SwiftUI
import UniformTypeIdentifiers

/// The sound processing of the output picked (Enhancers.svelte): whose settings they are and
/// where to copy them from, upsampling and its filter, DSD output, the equalizer and convolution,
/// crossfeed, the headroom for peaks, volume levelling, the lossy corrections, and what is left
/// of bit-perfect. Each output keeps its own (``PlayerStore/applyDsp(_:uid:)`` sends and keeps
/// them). One column, or two side by side where the sheet has room (the Mac, a large sheet).
struct EnhancersSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    /// The settings being sent: shown at once, before the core has answered (a restart with a
    /// long filter takes a moment).
    @State private var pending: DspSettings?
    @State private var sends = 0
    @State private var wide = false

    private var settings: DspSettings { pending ?? model.store.dsp }

    var body: some View {
        SheetFrame(title: s.t("enh.dialog"), wide: true) {
            ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 14) {
                // A setting the core refused (an unreadable impulse response), in its words.
                if let error = model.store.error, error.key == "err.dsp" {
                    Label {
                        Text(s.errorLine(error))
                            .font(BrandType.label)
                            .foregroundStyle(Palette.alarm)
                            .fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Palette.alarm)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 4)
                    .accessibilityElement(children: .combine)
                }
                CardColumns(columns: wide ? 2 : 1, split: 4) {
                    WhoseCard(settings: settings)
                    UpsamplingCard(settings: settings, set: set).id("upsampling")
                    DsdOutCard(settings: settings, set: set).id("dsd")
                    EqualizerCard(settings: settings, set: set).id("eq")
                    SettingsCard(title: s.t("enh.crossfeed")) {
                        ChoiceRow(label: s.t("enh.crossfeed"), choices: EnhancerOptions.crossfeeds, selection: settings.crossfeed, name: { $0.map { s.t("enh.cf.\($0)") } ?? s.t("enh.offShort") }) { v in set { $0.crossfeed = v } }
                        HelpText(s.t("enh.crossfeedHelp"))
                    }
                    .id("crossfeed")
                    // Right after the three it protects against: it acts only while one of them is on.
                    SettingsCard {
                        SwitchRow(title: s.t("enh.peak"), help: s.t("enh.peakHelp"), isOn: settings.peakHeadroom) { on in set { $0.peakHeadroom = on } }
                    }
                    LevellingCard(settings: settings, set: set).id("level")
                    SettingsCard(title: s.t("enh.lossy")) {
                        SwitchRow(title: s.t("enh.headroom"), help: s.t("enh.headroomHelp"), isOn: settings.headroom) { on in set { $0.headroom = on } }
                        SwitchRow(title: s.t("enh.restore"), help: s.t("enh.restoreHelp"), isOn: settings.restoreHighs) { on in set { $0.restoreHighs = on } }
                        HelpText(s.t("enh.losslessNote"))
                    }
                    .id("lossy")
                    Footer(settings: settings)
                }
                }
                .padding(16)
                .frame(maxWidth: wide ? 1040 : 620)
                .frame(maxWidth: .infinity)
            }
            .task {
                guard let part = model.sheetScroll else { return }
                try? await Task.sleep(for: .milliseconds(600))
                proxy.scrollTo(part, anchor: .top)
                model.sheetScroll = nil
            }
            }
            // Two columns from the room the sheet has (measured on the scroll view, not on what
            // it holds, so a narrower sheet goes back to one).
            .onGeometry({ $0.size.width >= 660 }) { wide = $0 }
        }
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

/// Whose settings these are, and the other outputs' to copy.
private struct WhoseCard: View {
    let settings: DspSettings
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let store = model.store
        let earlier = s.t("enh.earlierOutput")
        let others = store.dspOthers(earlier: earlier)
        SettingsCard {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline) { name; Spacer(minLength: 12); copy(others, earlier) }
                VStack(alignment: .leading, spacing: 8) { name; copy(others, earlier) }
            }
            HelpText(s.t("enh.perDevice"))
        }
    }

    @ViewBuilder private var name: some View {
        if let device = model.store.dspDeviceName ?? (model.store.dspByDevice[model.store.selectedKey] != nil ? s.t("enh.earlierOutput") : nil) {
            Text(s.t("enh.forDevice", ["device": s.deviceLabel(device)]))
                .font(BrandType.labelLarge)
                .foregroundStyle(Palette.on)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The other outputs with settings of their own: an action, not a setting.
    @ViewBuilder private func copy(_ others: [DspSource], _ earlier: String) -> some View {
        if !others.isEmpty {
            Menu {
                ForEach(others) { o in
                    Button(s.deviceLabel(o.name ?? earlier)) { model.store.copyDsp(from: o.key) }
                }
            } label: {
                Label(s.t("enh.copyFrom"), systemImage: "doc.on.doc")
                    .font(BrandType.label)
                    .frame(minHeight: 44)
            }
            .fixedSize()
            .tint(Palette.porcelain)
        }
    }
}

private struct UpsamplingCard: View {
    let settings: DspSettings
    let set: ((inout DspSettings) -> Void) -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let store = model.store
        let options = EnhancerOptions(platform: model.platform)
        let signal = store.testing ? nil : store.now?.signal
        let load = loadPercent(signal, load: store.status.load)
        SettingsCard(title: s.t("enh.upsampling")) {
            ChoiceRow(label: s.t("enh.upsampling"), choices: EnhancerOptions.upsampleKhz, selection: settings.upsampleKhz, name: { $0.map { s.t("enh.upTo", ["rate": s.num($0)]) } ?? s.t("enh.offShort") }) { v in set { $0.upsampleKhz = v } }
            HelpText(s.t("enh.upsamplingHelp", ["a": s.num(44.1), "b": s.num(352.8)]))
            if settings.dsdOut != nil {
                HelpText(s.t("enh.dsdUpsampling"))
            }
            // DSD output upsamples too (to its own rate), through the filter chosen here.
            if EnhancerOptions.showsFilter(settings) {
                SubTitle(s.t("enh.filter"))
                DescribedChoices(
                    choices: EnhancerOptions.filters, selection: settings.upsampleFilter,
                    name: { s.t("enh.filter.\($0 ?? "standard")") },
                    detail: { s.t("enh.filter.\($0 ?? "standard")Help") }
                ) { f in set { $0.upsampleFilter = f } }
                if options.hasLength(settings) {
                    SubTitle(s.t("enh.length"))
                    ChoiceRow(label: s.t("enh.length"), choices: EnhancerOptions.taps, selection: settings.upsampleTaps, name: { s.t("enh.len.\($0)") }) { v in set { $0.upsampleTaps = v } }
                    HelpText(s.sentences(
                        s.t("enh.lengthHelp", ["a": s.num(EnhancerOptions.transitionHz[65536]!), "b": s.num(EnhancerOptions.transitionHz[1_048_576]!), "rate": s.num(44.1)]),
                        settings.upsampleFilter == "linear" && settings.upsampleTaps == 1_048_576 ? s.t("enh.lengthAhead") : nil
                    ))
                }
                if let load, signal?.dsdOut == nil {
                    HelpText(s.loadText(load)).monospacedDigit()
                }
                if let notice = FilterNotice(store.filterStepped, settings: settings) {
                    NoticeText(s.filterNoticeText(notice))
                }
            }
        }
    }
}

/// Next to upsampling: DSD output sets the rate, and the filter above serves both.
private struct DsdOutCard: View {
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
        SettingsCard(title: s.t("enh.dsd")) {
            ChoiceRow(label: s.t("enh.dsd"), choices: options.dsdOut, selection: chosen, name: { $0.map { "DSD\($0)" } ?? s.t("enh.offShort") }) { v in set { $0.dsdOut = v } }
            HelpText(s.sentences(s.t("enh.dsdHelp"), s.t("enh.dsdNeeds")))
            if let rate = chosen {
                SubTitle(s.t("enh.modulator"))
                DescribedChoices(
                    choices: EnhancerOptions.dsdOrders, selection: settings.dsdOrder,
                    name: { s.t("enh.modulator.\($0)") },
                    detail: { s.t("enh.modulator.\($0)Help", ["db": s.num(EnhancerOptions.dsdSnr[rate]?[$0] ?? 0)]) }
                ) { o in set { $0.dsdOrder = o } }
            }
            if let load, signal?.dsdOut != nil {
                HelpText(s.loadText(load)).monospacedDigit()
            }
            // Outside the block above: "turned off" stays readable while the row shows "Off".
            if let notice = DsdNotice(store.dsdStepped, settings: settings, signal: signal, options: options) {
                NoticeText(s.dsdNoticeText(notice))
            }
        }
    }
}

/// The equalizer that plays on this output (its own tab edits it), and the convolution with an
/// impulse response (on the web UI's equalizer screen; here until the Equalizer tab is built).
private struct EqualizerCard: View {
    let settings: DspSettings
    let set: ((inout DspSettings) -> Void) -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @State private var picking = false

    var body: some View {
        let store = model.store
        SettingsCard(title: s.t("enh.eq")) {
            VStack(alignment: .leading, spacing: 2) {
                Text(store.eqName ?? s.t("enh.offShort"))
                    .font(store.eqName == nil ? BrandType.bodyLarge : BrandType.labelLarge)
                    .foregroundStyle(store.eqName == nil ? Palette.mist : Palette.on)
                if let ir = store.ir {
                    Text(s.t("enh.convolutionWith", ["name": ir.name]))
                        .font(BrandType.body)
                        .foregroundStyle(Palette.mist)
                }
            }
            .accessibilityElement(children: .combine)
            CardButton(s.t("enh.eqOpen")) {
                model.sheet = nil
                model.tab = .eq
            }
            HelpText(s.t("enh.eqHelp"))

            SubTitle(s.t("eq.ir"))
            if let ir = store.ir {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(ir.name).font(BrandType.labelLarge).foregroundStyle(Palette.on)
                        Text(s.list(
                            s.t(ir.channels == 1 ? "eq.mono" : "eq.stereo"),
                            s.t("eq.seconds", ["s": s.num(ir.seconds, maxFraction: 2)]),
                            "\(s.num(ir.rate / 1000)) \(s.t("unit.khz"))"
                        ))
                        .font(BrandType.figures)
                        .foregroundStyle(Palette.mist)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                    Button(s.t("eq.irRemove"), role: .destructive) { set { $0.convolution = nil } }
                        .font(BrandType.labelLarge)
                        .frame(minHeight: 44)
                }
            } else {
                CardButton(s.t("eq.irLoad")) { picking = true }
            }
            HelpText(s.t("eq.irHelp"))
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: Self.irTypes) { result in
            guard case .success(let url) = result else { return }
            use(url)
        }
        .modifier(FileDialogMessage(text: s.t("dialog.ir")))
    }

    /// WAV, FLAC, AIFF and CAF: what the core reads an impulse response from.
    static let irTypes: [UTType] = [.wav, .aiff] + ["flac", "caf"].compactMap { UTType(filenameExtension: $0) }

    /// Convolve with the file at `url`: on the iPhone a copy kept in the app's own folder (the
    /// picker's copy goes away), on the Mac the file where it is.
    private func use(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        var path = url.path(percentEncoded: false)
        var copy: URL?
        if let folder = model.irFolder {
            let fm = FileManager.default
            let kept = folder.appending(path: url.lastPathComponent)
            do {
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                if fm.fileExists(atPath: kept.path(percentEncoded: false)) { try fm.removeItem(at: kept) }
                try fm.copyItem(at: url, to: kept)
                path = kept.path(percentEncoded: false)
                copy = kept
            } catch {
                model.store.failedToApply(error.localizedDescription)
                return
            }
        }
        guard let copy else {
            set { $0.convolution = path }
            return
        }
        // A copy the core refused isn't kept.
        var next = settings
        next.convolution = path
        let store = model.store
        Task {
            await store.applyDsp(next)
            if store.dsp.convolution != path { try? FileManager.default.removeItem(at: copy) }
        }
    }
}

private struct LevellingCard: View {
    let settings: DspSettings
    let set: ((inout DspSettings) -> Void) -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @State private var loudness: LoudnessStatus?
    @State private var confirmTags = false

    var body: some View {
        SettingsCard(title: s.t("enh.level")) {
            ChoiceRow(label: s.t("enh.level"), choices: EnhancerOptions.levels, selection: settings.level, name: { $0.map { s.t("enh.level.\($0)") } ?? s.t("enh.offShort") }) { v in set { $0.level = v } }
            HelpText(s.t("enh.levelHelp"))
            if settings.level != nil, let l = loudness, l.tracks > 0 {
                measure(l)
            }
        }
        // How much of the library is measured: asked while the sheet is open and levelling is
        // on, more often while the analysis runs.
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
                HelpText(s.sentences(
                    s.t("enh.tagsDone", ["written": s.num(tagged[0])]),
                    tagged[1] > 0 ? s.t("enh.tagsFailed", ["failed": s.num(tagged[1])]) : nil
                ))
            }
            if l.untagged > 0 && l.running == nil {
                row(s.t("enh.tagsOffer", ["count": s.num(l.untagged)]), action: s.t("enh.tagsWrite")) { confirmTags = true }
            }
        }
    }

    private func row(_ text: String, progress: Double? = nil, action: String?, _ act: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(text)
                .font(BrandType.body)
                .monospacedDigit()
                .foregroundStyle(Palette.mist)
                .fixedSize(horizontal: false, vertical: true)
            if let progress {
                ProgressView(value: progress)
                    .tint(Palette.porcelain)
                    // A level of work done fills the way the numbers read: left to right everywhere.
                    .environment(\.layoutDirection, .leftToRight)
                    .accessibilityHidden(true)
            }
            if let action {
                CardButton(action, action: act)
            }
        }
        .padding(.top, 4)
    }

    private func analyze(_ start: Bool) {
        Task { loudness = await model.store.loudnessAnalyze(start) }
    }

    private func writeTags(_ start: Bool) {
        Task { loudness = await model.store.loudnessWriteTags(start) }
    }
}

/// What is left of bit-perfect: in brass when nothing breaks it, in violet naming what does.
private struct Footer: View {
    let settings: DspSettings
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let eq = model.store.eqName
        let active = activeProcessing(settings, eqName: eq)
        let key = footerKey(settings, eqName: eq)
        let text = active.isEmpty ? s.t(key) : s.t(key, ["what": s.enhancerList(active)])
        let color = LiveColors(active.isEmpty ? .bitPerfect : .processed)
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Circle()
                .fill(color.live)
                .frame(width: 8, height: 8)
                .accessibilityHidden(true)
            Text(text)
                .font(BrandType.labelLarge)
                .foregroundStyle(color.text)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 4)
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }
}

/// The open panel's message, where there is one (the Mac's names what to pick).
private struct FileDialogMessage: ViewModifier {
    let text: String

    func body(content: Content) -> some View {
        #if os(macOS)
        if #available(macOS 15, *) {
            content.fileDialogMessage(text)
        } else {
            content
        }
        #else
        content
        #endif
    }
}
