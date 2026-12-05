import BitSpringModel
import SwiftUI
#if os(macOS)
import AppKit
#endif

/// The blind test (AbxDialog.svelte): what A and B are, the preparation, the three keys of which
/// X is the unknown, the music's position, the trial and the two answers (the trial count to
/// choose before the first), the result with what guessing would have done and each trial's
/// answer, "Test again", and what was done to make the two comparable. Closing it ends the test
/// and gives the player back (``AbxStore/close(resume:)``). Keys, on the Mac and with a keyboard:
/// A, B, X to listen, 1 and 2 to answer, Space to pause, Esc to close.
struct AbxSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let abx = model.abx
        ToolSheetFrame(title: s.t("abx.title"), close: { abx.close() }) {
            ScrollView {
                if let request = abx.request {
                    AbxBody(request: request)
                        .padding(20)
                        .frame(maxWidth: 560)
                        .frame(maxWidth: .infinity)
                }
            }
        }
        .modifier(AbxKeys(abx: abx))
        #if os(iOS)
        .presentationDetents([.large])
        #endif
    }
}

private struct AbxBody: View {
    let request: AbxRequest
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let abx = model.abx
        let view = abx.view
        VStack(alignment: .leading, spacing: 18) {
            Text(request.title)
                .font(BrandType.labelLarge)
                .foregroundStyle(Palette.mist)
                .fixedSize(horizontal: false, vertical: true)
            Sides(request: request, prepared: view.prepared)
            if let error = view.error {
                state(s.t("abx.failed", ["error": s.errorText(error)]), alarm: true)
            } else if let prepared = view.prepared {
                if !view.ready {
                    state(s.t("abx.identical"))
                } else {
                    if prepared.likeness < 0.3 {
                        state(s.t("abx.unlike"), alarm: true)
                    }
                    ListenKeys()
                    AbxTransport()
                    if let result = view.result {
                        ResultPanel(result: result)
                    } else {
                        Ask()
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(abxNotes(request.kind, prepared), id: \.self) { note in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("•").accessibilityHidden(true)
                            Text(s.abxNoteText(note)).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .font(BrandType.small)
                .foregroundStyle(Palette.mistDim)
            } else {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small).tint(Palette.porcelain)
                    state(s.t(request.kind == .filters ? "abx.preparingFilters" : "abx.preparing"))
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func state(_ text: String, alarm: Bool = false) -> some View {
        Text(text)
            .font(BrandType.body)
            .foregroundStyle(alarm ? Palette.alarm : Palette.mist)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// What A and B are: the two files, the file as it is and with the processing, or (filter
/// against filter, known from the start: the test is about X) the two filters.
private struct Sides: View {
    let request: AbxRequest
    let prepared: AbxPrepared?
    @Environment(\.strings) private var s

    var body: some View {
        let (a, b): (String, String) = switch request.kind {
        case .filters:
            (s.t("abx.filter", ["filter": s.abxFilterName(nil)]), prepared.map { s.t("abx.filter", ["filter": s.abxFilterName($0.b.filter)]) } ?? s.t("abx.longFilter"))
        case .processing:
            (s.t("abx.asIs"), s.t("abx.processed"))
        case .files:
            (request.aName ?? request.a, request.bName ?? request.b ?? "")
        }
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 4) {
            row("A", a)
            row("B", b)
        }
    }

    private func row(_ letter: String, _ text: String) -> some View {
        GridRow {
            Text(letter)
                .font(BrandType.section)
                .foregroundStyle(Palette.on)
            Text(text)
                .font(BrandType.body)
                .foregroundStyle(Palette.mist)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The three keys: A, X (set apart as the one nobody knows), B. The one listened to is lit; for
/// VoiceOver each is "Listen to A" and so on, the one playing selected: nothing says what X is.
private struct ListenKeys: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let abx = model.abx
        WeightedRow(weights: [1, 1.25, 1], spacing: 10) {
            ForEach([AbxWhich.a, .x, .b], id: \.self) { which in
                let on = abx.view.listening == which
                Button { abx.listen(which) } label: {
                    keyFace(which, on: on)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(s.t("abx.listen", ["which": which.letter]))
                .accessibilityAddTraits(on ? .isSelected : [])
                .help(s.t("abx.listen", ["which": which.letter]) + " (\(which.letter))")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(s.t("abx.listenTo"))
    }

    private func keyFace(_ which: AbxWhich, on: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        let caption = Text(which.letter)
            .font(Look.font(.displaySemibold, 40, .largeTitle))
            .foregroundStyle(on ? Palette.ink : which == .x ? Palette.on : Palette.mist)
            .frame(maxWidth: .infinity, minHeight: model.platform == .mac ? 92 : 82)
        return Group {
            #if os(iOS)
            if on {
                caption.background(Palette.porcelain, in: shape)
            } else {
                caption.glassPane(in: shape, interactive: true)
                    .overlay {
                        if which == .x {
                            shape.strokeBorder(Palette.porcelain.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                        }
                    }
            }
            #else
            caption
                .background(on ? Palette.porcelain : Color.white.opacity(which == .x ? 0.12 : 0.06), in: shape)
                .overlay {
                    shape.stroke(
                        which == .x ? Palette.porcelain.opacity(0.6) : Palette.outline,
                        style: StrokeStyle(lineWidth: 1, dash: which == .x && !on ? [5, 4] : [])
                    )
                }
            #endif
        }
        .contentShape(shape)
    }
}

/// Pause and the music's position: drag to move in it (the test plays the same stretch of music
/// whichever key is pressed).
private struct AbxTransport: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @State private var dragging: Double?

    var body: some View {
        let abx = model.abx
        HStack(spacing: 10) {
            Button { abx.togglePause() } label: {
                Image(systemName: abx.view.paused ? "play.fill" : "pause.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(Palette.on)
            .background(Color.white.opacity(0.08), in: Circle())
            .accessibilityLabel(s.t(abx.view.paused ? "common.play" : "common.pause"))
            .help(s.t(abx.view.paused ? "common.play" : "common.pause") + " (\(s.t("keys.space")))")
            TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                let at = dragging ?? abx.position(at: .now)
                HStack(spacing: 10) {
                    Text(Format.clock(at))
                    Slider(value: Binding(get: { at }, set: { dragging = $0 }), in: 0...max(abx.duration, 1)) { editing in
                        if !editing, let to = dragging {
                            abx.seek(to)
                            dragging = nil
                        }
                    }
                    .tint(Palette.porcelain)
                    .accessibilityLabel(s.t("remote.position"))
                    .accessibilityValue(Format.clock(at))
                    Text(Format.clock(abx.duration))
                }
                .font(BrandType.figures)
                .foregroundStyle(Palette.mist)
                .environment(\.layoutDirection, .leftToRight)
            }
        }
    }
}

/// The trial: which of how many, the two answers, and before the first answer how many trials
/// and how the test goes. Whether an answer was right is told only at the end.
private struct Ask: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let abx = model.abx
        let view = abx.view
        VStack(alignment: .leading, spacing: 14) {
            Text(s.t("abx.trial", ["n": s.num(view.done + 1), "total": s.num(view.total)]))
                .font(BrandType.section)
                .foregroundStyle(Palette.on)
                .monospacedDigit()
                .accessibilityAddTraits(.updatesFrequently)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { answers }
                VStack(spacing: 10) { answers }
            }
            if view.choosesTrials {
                VStack(alignment: .leading, spacing: 6) {
                    Text(s.t("abx.trials"))
                        .font(BrandType.label)
                        .foregroundStyle(Palette.mist)
                    ChoiceRow(label: s.t("abx.trials"), choices: abxTrialCounts, selection: view.total, name: { s.num($0) }) { abx.setTrials($0) }
                }
                Text(s.t("abx.how"))
                    .font(BrandType.body)
                    .foregroundStyle(Palette.mist)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private var answers: some View {
        let abx = model.abx
        ForEach([true, false], id: \.self) { isA in
            Button { abx.answer(isA: isA) } label: {
                Text(s.t(isA ? "abx.isA" : "abx.isB"))
                    .font(BrandType.labelLarge)
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .glassButton(prominent: true)
            .tint(Palette.porcelain.opacity(0.3))
            .foregroundStyle(Palette.on)
            .disabled(abx.view.busy)
            .help(s.t(isA ? "abx.isA" : "abx.isB") + (isA ? " (1)" : " (2)"))
        }
    }
}

/// The result: how many right, what it means, how often guessing does as well, each trial (what
/// X was, and whether the answer was right), and "Test again".
private struct ResultPanel: View {
    let result: AbxResult
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(s.t("abx.result", ["correct": s.num(result.correct), "total": s.num(result.total)]))
                .font(BrandType.title)
                .foregroundStyle(Palette.on)
                .monospacedDigit()
            Text(s.t(result.heard ? "abx.heard" : "abx.notHeard"))
                .font(BrandType.labelLarge)
                .foregroundStyle(result.heard ? Palette.porcelain : Palette.on)
                .fixedSize(horizontal: false, vertical: true)
            Text(s.abxChance(result.p))
                .font(BrandType.body)
                .foregroundStyle(Palette.mist)
                .fixedSize(horizontal: false, vertical: true)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 44), spacing: 6)], alignment: .leading, spacing: 6) {
                ForEach(Array(result.trials.enumerated()), id: \.offset) { i, trial in
                    HStack(spacing: 3) {
                        Text(trial.xIsA ? "A" : "B")
                        Image(systemName: trial.right ? "checkmark" : "xmark")
                            .font(.system(size: 9, weight: .bold))
                    }
                    .font(BrandType.label)
                    .foregroundStyle(trial.right ? Palette.on : Palette.alarm)
                    .frame(minWidth: 40, minHeight: 28)
                    .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .accessibilityElement()
                    .accessibilityLabel(s.t("abx.mark", ["n": s.num(i + 1), "x": trial.xIsA ? "A" : "B", "said": trial.saidA ? "A" : "B"]))
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(s.t("abx.answers"))
            Button(s.t("abx.again")) { model.abx.again() }
                .glassButton()
                .font(BrandType.labelLarge)
                .foregroundStyle(Palette.on)
                .padding(.top, 4)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .contain)
    }
}

/// Children side by side, each as wide as its weight's share (the keys: X a little wider).
private struct WeightedRow: Layout {
    let weights: [CGFloat]
    var spacing: CGFloat = 10

    private func widths(_ total: CGFloat, _ n: Int) -> [CGFloat] {
        let w = (0..<n).map { $0 < weights.count ? weights[$0] : 1 }
        let sum = w.reduce(0, +)
        let room = max(0, total - spacing * CGFloat(max(0, n - 1)))
        return w.map { room * $0 / sum }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 320
        let ws = widths(width, subviews.count)
        let height = zip(subviews, ws).map { $0.sizeThatFits(ProposedViewSize(width: $1, height: nil)).height }.max() ?? 0
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let ws = widths(bounds.width, subviews.count)
        var x = bounds.minX
        for (view, w) in zip(subviews, ws) {
            view.place(at: CGPoint(x: x, y: bounds.minY), proposal: ProposedViewSize(width: w, height: bounds.height))
            x += w + spacing
        }
    }
}

/// The test's keys from a keyboard (AbxDialog.svelte's `onKey`): A, B and X by the letter or by
/// the key's place (any keyboard layout), 1 and 2 to answer, Space (held: once) to pause.
private struct AbxKeys: ViewModifier {
    let abx: AbxStore

    func body(content: Content) -> some View {
        #if os(macOS)
        content.background(KeyMonitor(abx: abx))
        #else
        content
            .focusable()
            .focusEffectDisabled()
            .onKeyPress(phases: .down) { press in
                guard press.modifiers.isDisjoint(with: [.command, .control, .option]) else { return .ignored }
                return AbxKeys.handle(press.characters.lowercased(), place: nil, repeated: press.phase == .repeat, abx: abx) ? .handled : .ignored
            }
        #endif
    }

    /// Whether the key was the test's. `place`: the Mac's key code (A 0, B 11, X 7).
    @MainActor
    static func handle(_ chars: String, place: UInt16?, repeated: Bool, abx: AbxStore) -> Bool {
        if chars == " " {
            if !repeated { abx.togglePause() }
            return true
        }
        guard abx.view.ready else { return false }
        if chars == "a" || place == 0 { abx.listen(.a) } else if chars == "b" || place == 11 { abx.listen(.b) } else if chars == "x" || place == 7 { abx.listen(.x) } else if chars == "1" { abx.answer(isA: true) } else if chars == "2" { abx.answer(isA: false) } else { return false }
        return true
    }
}

#if os(macOS)
/// The keys from the window's events while the test is open (before the menus' shortcuts, so
/// Space pauses the test and not the player). Typing in a field is left alone.
private struct KeyMonitor: NSViewRepresentable {
    let abx: AbxStore

    final class Coordinator {
        var monitor: Any?
        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let abx = abx
        context.coordinator.monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak view] event in
            guard let window = view?.window, event.window === window,
                  event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
                  !(window.firstResponder is NSTextView)
            else { return event }
            let chars = (event.charactersIgnoringModifiers ?? "").lowercased()
            let handled = MainActor.assumeIsolated {
                abx.request != nil && AbxKeys.handle(chars, place: event.keyCode, repeated: event.isARepeat, abx: abx)
            }
            return handled ? nil : event
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}
#endif
