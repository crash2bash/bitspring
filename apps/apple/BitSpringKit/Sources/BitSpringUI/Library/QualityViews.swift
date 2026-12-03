import BitSpringModel
import SwiftUI
import UniformTypeIdentifiers

// What the album page found out about its files (Library.svelte's quality check, rip check and
// dynamics): the two checks' keys with their progress, the strip of findings under the album's
// head, a track's verdict badge, and the quality report (QualityDialog.svelte) with its spectrum.

/// "Check quality" (until every track is checked and measured) and "Verify the rip" (an album
/// that looks like a CD rip, not checked yet or unknown to the database), each with its progress
/// while it runs.
struct AlbumCheckKeys: View {
    let album: Album
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let checks = model.checks
        let tracks = model.library.tracks(of: album)
        let rip = checks.rips[album.id]
        let offersRip = ripOffer(fit: ripFit(tracks), rip)
        let offersCheck = !checks.checked(album)
        if offersCheck || offersRip {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { keys(offersCheck, offersRip) }
                VStack(spacing: 8) { keys(offersCheck, offersRip) }
            }
            .frame(maxWidth: 440)
        }
    }

    @ViewBuilder private func keys(_ check: Bool, _ rip: Bool) -> some View {
        let checks = model.checks
        if check {
            let running = checks.checking?.album == album.id ? checks.checking : nil
            key(running.map { s.t("q.checking", ["done": s.num($0.done), "total": s.num($0.total)]) } ?? s.t("q.check"),
                symbol: "waveform.badge.magnifyingglass", progress: running) {
                checks.checkQuality(album)
            }
            .disabled(checks.checking != nil)
        }
        if rip {
            let running = checks.ripping?.album == album.id ? checks.ripping : nil
            key(running.map { s.t("rip.reading", ["done": s.num($0.done), "total": s.num($0.total)]) } ?? s.t("rip.check"),
                symbol: "opticaldisc", progress: running) {
                checks.ripAsking = album.id
            }
            .disabled(checks.ripping != nil || checks.ripAsking == album.id)
        }
    }

    private func key(_ title: String, symbol: String, progress: CheckProgress?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let progress {
                    ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1)))
                        .progressViewStyle(.circular)
                        .controlSize(.small)
                        .tint(Palette.porcelain)
                } else {
                    Image(systemName: symbol)
                }
                Text(title)
                    .monospacedDigit()
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
            }
            .font(BrandType.label)
            .frame(maxWidth: .infinity, minHeight: 36)
        }
        .glassButton()
        .foregroundStyle(Palette.on)
    }
}

/// The strip under the album's head: the rip check's question before it goes online, a check
/// that failed, the findings ("Rip: verified…", "Quality: Upsampled (5), …", "Dynamic range:
/// DR 9, loudness range 7 LU"), and the album's own folder with "Don't show this folder".
struct AlbumFileFacts: View {
    let album: Album
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @State private var hiding = false

    var body: some View {
        let checks = model.checks
        let tracks = model.library.tracks(of: album)
        let reports = checks.reports(album)
        let rip = checks.ripping?.album == album.id ? nil : checks.rips[album.id]
        let quality = checks.checking?.album == album.id || reports.isEmpty ? "" : s.qualitySummary(reports)
        let dynamics = s.dynamicsLine(model.library.albumDynamics[album.id])
        let asking = checks.ripAsking == album.id
        let ripError = checks.ripError?.album == album.id ? checks.ripError?.error : nil
        let qualityError = checks.qualityError?.album == album.id ? checks.qualityError : nil
        let folders = model.library.status?.folders ?? []
        let folder = FolderPlace.albumFolder(tracks.map(\.path), folders: folders)
        if asking || ripError != nil || qualityError != nil || rip != nil || !quality.isEmpty || !dynamics.isEmpty || folder != nil {
            VStack(alignment: .leading, spacing: 10) {
                if asking {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(s.t("rip.ask"))
                            .font(BrandType.body)
                            .foregroundStyle(Palette.on)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 10) {
                            Button(s.t("rip.go")) { checks.checkRip(album) }
                                .glassButton(prominent: true)
                                .tint(Palette.porcelain.opacity(0.35))
                            Button(s.t("pl.cancel")) { checks.ripAsking = nil }
                                .glassButton()
                        }
                        .font(BrandType.labelLarge)
                        .foregroundStyle(Palette.on)
                    }
                    .padding(12)
                    .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                if let ripError {
                    alarm(s.t("rip.error", ["error": s.errorText(ripError)]))
                }
                if let qualityError {
                    alarm(s.t("q.error", ["name": qualityError.title, "error": s.errorText(qualityError.error)]))
                }
                if let rip {
                    fact(s.t("rip.label"), s.ripText(rip, numbers: tracks.map(\.trackNumber)), bad: ripBad(rip))
                }
                if !quality.isEmpty {
                    fact(s.t("q.summary"), quality)
                }
                if !dynamics.isEmpty {
                    fact(s.t("dyn.label"), dynamics)
                        .help(s.t("dyn.help"))
                        .accessibilityHint(s.t("dyn.help"))
                }
                if let folder {
                    // Where the album is, and a way to leave that folder out of the library.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) { folderLine(folder, folders: folders) }
                        VStack(spacing: 2) { folderLine(folder, folders: folders) }
                    }
                    .frame(maxWidth: .infinity)
                    .confirmationDialog(s.t("lib.hideFolderAsk", ["name": FolderPlace.name(folder)]), isPresented: $hiding, titleVisibility: .visible) {
                        Button(s.t("lib.skip"), role: .destructive) {
                            let library = model.library
                            Task {
                                await library.skipFolder(folder)
                                library.openAlbum = nil
                            }
                        }
                        Button(s.t("pl.cancel"), role: .cancel) {}
                    }
                }
            }
            .frame(maxWidth: 520, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder private func folderLine(_ folder: String, folders: [String]) -> some View {
        Text(FolderPlace.label(folder, folders: folders, platform: model.platform))
            .font(BrandType.small)
            .foregroundStyle(Palette.mistDim)
            .lineLimit(1)
            .truncationMode(.middle)
            .help(folder)
        Button(s.t("lib.hideFolder")) { hiding = true }
            .buttonStyle(.plain)
            .font(BrandType.smallMedium)
            .foregroundStyle(Palette.mist)
            .frame(minHeight: 44)
            .fixedSize()
    }

    private func alarm(_ text: String) -> some View {
        Label {
            Text(text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
        }
        .font(BrandType.body)
        .foregroundStyle(Palette.alarm)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    /// A finding: its name, then what was found (the rip's sentences were written to follow it).
    private func fact(_ name: String, _ text: String, bad: Bool = false) -> some View {
        let head = Text(name).font(BrandType.smallMedium).foregroundStyle(bad ? Palette.alarm : Palette.on)
        let body = Text(text).font(BrandType.small).foregroundStyle(bad ? Palette.alarm : Palette.mist)
        // (Centred under the album's head, as its facts are.)
        return Text("\(head) \(body)")
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity)
    }
}

/// A track's verdict on the album's page: a tick for genuine, the verdict's name otherwise (in
/// alarm when the file is less than it claims); a tap opens the report. And the rip check's
/// "differs" where the database's rips disagree with the track.
struct TrackMarks: View {
    let track: LibTrack
    let place: Int
    let album: Album
    /// A key that opens the report; else only shown (under a narrow row's title, inside its play
    /// key: the report is in the row's menu).
    var interactive = true
    /// The badges one under the other (a narrow row at a large type size).
    var stacked = false
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let checks = model.checks
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 6))
        layout {
            if ripMiss(checks.rips[album.id], place) {
                Text(s.t("rip.track"))
                    .modifier(BadgeLook(tone: .suspect))
                    .help(s.t("rip.trackHelp"))
                    .accessibilityLabel(s.t("rip.trackHelp"))
            }
            if let r = checks.quality[track.path], !interactive {
                badge(r)
                    .accessibilityLabel(s.verdictLabel(r.verdict.kind))
            } else if let r = checks.quality[track.path] {
                Button { checks.shown = track } label: {
                    badge(r)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(s.verdictLabel(r.verdict.kind))
                .accessibilityLabel(s.verdictLabel(r.verdict.kind))
                .accessibilityHint(s.t("q.dialog"))
            }
        }
    }
}

extension TrackMarks {
    /// A tick for genuine, the verdict's name otherwise.
    private func badge(_ r: QualityReport) -> some View {
        let tone = BadgeTone(r.verdict.kind)
        return Group {
            if tone == .ok {
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .bold))
            } else {
                Text(s.verdictLabel(r.verdict.kind))
            }
        }
        .modifier(BadgeLook(tone: tone))
    }
}

/// A badge's look: alarm for suspect, porcelain for genuine, quiet otherwise.
struct BadgeLook: ViewModifier {
    let tone: BadgeTone

    func body(content: Content) -> some View {
        let color: Color = switch tone {
        case .suspect: Palette.alarm
        case .ok: Palette.porcelain
        case .open: Palette.mist
        }
        content
            .font(BrandType.caption)
            .lineLimit(1)
            .foregroundStyle(color)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(color.opacity(0.14), in: Capsule())
            .overlay(Capsule().stroke(color.opacity(0.35), lineWidth: 0.5))
    }
}

// MARK: The report

/// A sheet's frame for the library's tools (the quality report, the blind test): a title, a
/// close key, the sheet's solid ground, a size of its own on the Mac.
struct ToolSheetFrame<Content: View>: View {
    let title: String
    let close: () -> Void
    @ViewBuilder let content: Content
    @Environment(\.strings) private var s

    var body: some View {
        NavigationStack {
            content
                .scrollContentBackground(.hidden)
                .navigationTitle(title)
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        if #available(iOS 26, macOS 26, *) {
                            Button(role: .close, action: close)
                                .accessibilityLabel(s.t("q.close"))
                        } else {
                            Button(s.t("q.close"), action: close)
                        }
                    }
                }
        }
        .background(Palette.sheet)
        .presentationBackground(Palette.sheet)
        #if os(macOS)
        .frame(minWidth: 520, idealWidth: 640, minHeight: 520, idealHeight: 700)
        #endif
    }
}

/// One track's quality report (QualityDialog.svelte): the verdict and what it means, the average
/// spectrum with the CD's limit and the cutoff, the figures (range, bits in use, peak, clipping,
/// the dynamics), the small print; on the Mac, a blind test against another file of the music.
struct QualitySheet: View {
    let track: LibTrack
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @State private var picking = false

    var body: some View {
        let checks = model.checks
        ToolSheetFrame(title: s.t("q.dialog"), close: { checks.shown = nil }) {
            ScrollView {
                if let report = checks.quality[track.path] {
                    VStack(alignment: .leading, spacing: 16) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(track.title)
                                .font(BrandType.title)
                                .foregroundStyle(Palette.on)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityAddTraits(.isHeader)
                            Text(s.trackFormat(track))
                                .font(BrandType.body)
                                .foregroundStyle(Palette.mist)
                        }
                        VerdictBox(report: report)
                        if !report.spectrum.isEmpty {
                            SpectrumView(report: report)
                        }
                        Facts(report: report, dynamics: model.library.dynamics[track.path])
                        Text(s.t("q.note"))
                            .font(BrandType.caption)
                            .foregroundStyle(Palette.mistDim)
                            .fixedSize(horizontal: false, vertical: true)
                        #if os(macOS)
                        Divider()
                        VStack(alignment: .leading, spacing: 6) {
                            Button(s.t("abx.compare")) { picking = true }
                                .glassButton()
                                .font(BrandType.label)
                                .foregroundStyle(Palette.on)
                            Text(s.t("abx.compareHelp"))
                                .font(BrandType.caption)
                                .foregroundStyle(Palette.mistDim)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        #endif
                    }
                    .padding(20)
                    .frame(maxWidth: 640)
                    .frame(maxWidth: .infinity)
                }
            }
        }
        #if os(macOS)
        .fileImporter(isPresented: $picking, allowedContentTypes: [.audio]) { result in
            guard case .success(let url) = result else { return }
            compare(with: url)
        }
        #endif
    }

    #if os(macOS)
    /// Blind test against `url`: asked for once the report has closed (one sheet at a time).
    private func compare(with url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        let file = url.path(percentEncoded: false)
        let name = { (p: String) in URL(filePath: Format.filePath(p)).lastPathComponent }
        model.pendingAbx = AbxRequest(
            kind: .files, a: track.path, b: file, title: track.title,
            aName: "\(name(track.path)) (\(s.trackFormat(track)))", bName: url.lastPathComponent
        )
        if scoped { model.abx.onEnd = { url.stopAccessingSecurityScopedResource() } }
        model.checks.shown = nil
    }
    #endif
}

/// The verdict and what it means, on a panel edged in porcelain (alarm when suspect, mist when
/// it can't be told).
private struct VerdictBox: View {
    let report: QualityReport
    @Environment(\.strings) private var s

    var body: some View {
        let tone = BadgeTone(report.verdict.kind)
        let edge: Color = tone == .suspect ? Palette.alarm : report.verdict.kind == "inconclusive" ? Palette.mist : Palette.porcelain
        VStack(alignment: .leading, spacing: 4) {
            Text(s.verdictLabel(report.verdict.kind))
                .font(BrandType.section)
                .foregroundStyle(tone == .suspect ? Palette.alarm : Palette.on)
            Text(s.verdictText(report))
                .font(BrandType.body)
                .foregroundStyle(Palette.mist)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 10)
        .padding(.horizontal, 14)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(alignment: .leading) {
            UnevenRoundedRectangle(topLeadingRadius: 14, bottomLeadingRadius: 14, style: .continuous)
                .fill(edge)
                .frame(width: 3)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The figures under the chart, as many to a row as fit.
private struct Facts: View {
    let report: QualityReport
    let dynamics: Dynamics?
    @Environment(\.strings) private var s

    private struct Fact: Identifiable {
        let name: String
        let value: String
        var bad = false
        var id: String { name }
    }

    private var facts: [Fact] {
        let dsd = report.verdict.kind == "dsd"
        var out: [Fact] = []
        if !dsd {
            out.append(Fact(name: s.t("q.range"), value: report.cutoffHz.map { s.t("q.upTo", ["khz": s.kiloHertz($0 / 1000)]) } ?? s.t("q.full")))
        }
        if let used = report.effectiveBits, let bits = report.bits {
            out.append(Fact(name: s.t("q.bitsUsed"), value: s.t("q.bitsOf", ["n": s.num(used), "of": s.num(bits)]), bad: used < bits))
        }
        if !dsd {
            out.append(Fact(name: s.t("q.peak"), value: "\(s.num(report.peakDb, maxFraction: 1)) dBFS"))
            out.append(Fact(name: s.t("q.clipping"), value: report.clipped > 0 ? s.num(report.clipped) : s.t("q.none"), bad: report.clipped > 0))
        }
        if let dr = dynamics?.dr {
            out.append(Fact(name: s.t("dyn.label"), value: s.t("dyn.dr", ["n": s.num(Int(dr.rounded()))])))
        }
        if let lra = dynamics?.lra {
            out.append(Fact(name: s.t("dyn.range"), value: "\(s.num(lra, maxFraction: 1)) LU"))
        }
        if let lufs = dynamics?.lufs {
            out.append(Fact(name: s.t("dyn.loudness"), value: "\(s.num(lufs, maxFraction: 1)) LUFS"))
        }
        return out
    }

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 16, alignment: .topLeading)], alignment: .leading, spacing: 12) {
            ForEach(facts) { fact in
                VStack(alignment: .leading, spacing: 2) {
                    Text(fact.name)
                        .font(BrandType.caption)
                        .foregroundStyle(Palette.mist)
                    Text(fact.value)
                        .font(BrandType.label)
                        .monospacedDigit()
                        .foregroundStyle(fact.bad ? Palette.alarm : Palette.on)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
            }
        }
    }
}

/// The average spectrum (QualityDialog.svelte's chart): 120 dB under the loudest point on 30 dB
/// labels, kHz along the bottom, the trace filled to the floor, the CD's limit dashed where the
/// file claims to go beyond it, and the cutoff in alarm when suspect. Drawn at the width it gets
/// (its labels stay readable on a phone); frequencies run left to right in every language.
struct SpectrumView: View {
    let report: QualityReport
    @Environment(\.strings) private var s
    @State private var width: CGFloat = 560

    var body: some View {
        let chart = SpectrumChart(width: Double(width), report: report)
        Canvas { context, _ in
            draw(chart, in: &context)
        }
        .frame(height: chart.height)
        .frame(maxWidth: .infinity)
        .onGeometry({ $0.size.width }) { width = $0 }
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityElement()
        .accessibilityLabel(s.t("q.chart"))
        .accessibilityValue(s.list(
            report.cutoffHz.map { s.t("q.upTo", ["khz": s.kiloHertz($0 / 1000)]) } ?? s.t("q.full"),
            chart.showsCd ? s.t("q.cd") + " " + s.kiloHertz(SpectrumChart.cdHz / 1000) + " " + s.t("unit.khz") : nil
        ))
    }

    private func draw(_ c: SpectrumChart, in context: inout GraphicsContext) {
        // (Fixed sizes: the chart is drawn to its geometry; it is read out as a whole.)
        let tick = Font.custom("Barlow-Regular", fixedSize: 10).monospacedDigit()
        let pt = { (x: Double, y: Double) in CGPoint(x: x, y: y) }
        // The dB lines, labelled.
        for d in c.yTicks {
            var line = Path()
            line.move(to: pt(c.padL, c.y(d)))
            line.addLine(to: pt(c.width - c.padR, c.y(d)))
            context.stroke(line, with: .color(Color.white.opacity(0.12)), lineWidth: 1)
            context.draw(Text(s.num(Int(d))).font(tick).foregroundStyle(Palette.mistDim), at: pt(c.padL - 6, c.y(d)), anchor: .trailing)
        }
        // kHz along the bottom.
        for hz in c.xTicks {
            context.draw(Text(s.num(Int(hz / 1000))).font(tick).foregroundStyle(Palette.mistDim), at: pt(c.x(hz), c.height - 6), anchor: hz == 0 ? .bottomLeading : .bottom)
        }
        context.draw(Text(s.t("unit.khz")).font(tick).foregroundStyle(Palette.mistDim), at: pt(c.width - c.padR, c.height - 6), anchor: .bottomTrailing)
        // The trace, filled to the floor.
        let points = c.points
        if let first = points.first, let last = points.last {
            var trace = Path()
            trace.move(to: pt(first.x, first.y))
            for p in points.dropFirst() { trace.addLine(to: pt(p.x, p.y)) }
            var area = trace
            area.addLine(to: pt(last.x, c.y(c.bottom)))
            area.addLine(to: pt(first.x, c.y(c.bottom)))
            area.closeSubpath()
            context.fill(area, with: .linearGradient(
                Gradient(colors: [Palette.porcelain.opacity(0.45), Palette.porcelain.opacity(0.02)]),
                startPoint: pt(0, c.padT), endPoint: pt(0, c.padT + c.plotHeight)
            ))
            context.stroke(trace, with: .color(Palette.porcelain), style: StrokeStyle(lineWidth: 1.3, lineJoin: .round))
        }
        let label = Font.custom("Barlow-Regular", fixedSize: 10)
        if c.showsCd {
            let x = c.x(SpectrumChart.cdHz)
            var cd = Path()
            cd.move(to: pt(x, c.padT))
            cd.addLine(to: pt(x, c.padT + c.plotHeight))
            context.stroke(cd, with: .color(Palette.mist), style: StrokeStyle(lineWidth: 1, dash: [3, 4]))
            context.draw(Text(s.t("q.cd")).font(label).foregroundStyle(Palette.mist), at: pt(x + 4, c.padT + 4), anchor: .topLeading)
        }
        if let cut = c.cutoff {
            let x = c.x(cut)
            let color = c.suspect ? Palette.alarm : Palette.mist
            var line = Path()
            line.move(to: pt(x, c.padT))
            line.addLine(to: pt(x, c.padT + c.plotHeight))
            context.stroke(line, with: .color(color), lineWidth: 1.5)
            let text = Text("\(s.kiloHertz(cut / 1000)) \(s.t("unit.khz"))").font(Font.custom("Barlow-SemiBold", fixedSize: 11)).foregroundStyle(color)
            // (Near the right edge the label goes on the line's other side; on a plate of the
            // sheet's ground, so the noise floor under it doesn't run through it.)
            let resolved = context.resolve(text)
            let size = resolved.measure(in: CGSize(width: 200, height: 40))
            let right = x + size.width + 12 < c.width - c.padR
            let origin = pt(right ? x + 4 : x - 4 - size.width, c.padT + c.plotHeight - 8 - size.height)
            let plate = CGRect(origin: origin, size: size).insetBy(dx: -3, dy: -1)
            context.fill(Path(roundedRect: plate, cornerRadius: 3), with: .color(Palette.sheet.opacity(0.9)))
            context.draw(resolved, at: origin, anchor: .topLeading)
        }
    }
}
