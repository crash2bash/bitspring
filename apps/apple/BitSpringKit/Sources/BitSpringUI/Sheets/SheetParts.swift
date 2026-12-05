import BitSpringModel
import SwiftUI

// The pieces the processing sheet and Settings are made of: a group's card, a row of choices,
// a list of choices with their descriptions, a switch with its help, the small print. System
// controls throughout, in the app's type.

/// A sheet section with a heading and controls.
struct SettingsCard<Content: View>: View {
    var title: String?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title {
                Text(title)
                    .font(BrandType.section)
                    .foregroundStyle(Palette.on)
                    .accessibilityAddTraits(.isHeader)
            }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        #if os(iOS)
        .padding(.horizontal, 4)
        .padding(.vertical, 10)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Look.rule).frame(height: 1).allowsHitTesting(false)
        }
        #else
        .padding(16)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        #endif
    }
}

/// A sentence that explains: the small print under a control.
struct HelpText: View {
    let text: String
    var color = Palette.mist

    init(_ text: String, color: Color = Palette.mist) {
        self.text = text
        self.color = color
    }

    var body: some View {
        Text(text)
            .font(BrandType.body)
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A sub-heading inside a card ("Filter", "Length", "Modulator").
struct SubTitle: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(BrandType.labelLarge)
            .foregroundStyle(Palette.on)
            .padding(.top, 6)
            .accessibilityAddTraits(.isHeader)
    }
}

/// One of a few choices, side by side in a row of pills (a name too long for its share wraps
/// to a second line, never cut); at the accessibility type sizes, a menu showing the one chosen.
/// `label` names the row for VoiceOver.
///
/// On the iPhone the chosen one's pill is the system's glass, flowing to the next choice in
/// `Motion.control` (a cross-fade under Reduce Motion), with a selection tick in the hand.
struct ChoiceRow<Value: Hashable>: View {
    let label: String
    let choices: [Value]
    let selection: Value
    let name: (Value) -> String
    let pick: (Value) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Each choice's frame in the row, for the pill.
    @State private var frames: [Int: CGRect] = [:]

    var body: some View {
        if typeSize.isAccessibilitySize {
            Picker(label, selection: Binding(get: { selection }, set: { if $0 != selection { pick($0) } })) {
                ForEach(choices, id: \.self) { value in
                    Text(name(value)).tag(value)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .tint(Palette.on)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .accessibilityLabel(label)
        } else {
            HStack(spacing: 3) {
                ForEach(Array(choices.enumerated()), id: \.element) { i, value in
                    let picked = value == selection
                    Button {
                        if !picked { pick(value) }
                    } label: {
                        Text(name(value))
                            .font(picked ? BrandType.label : BrandType.body)
                            .foregroundStyle(picked ? Palette.on : Palette.mist)
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                            .minimumScaleFactor(0.85)
                            .padding(.horizontal, 4)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            #if os(iOS)
                            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(ChoiceRowSpace.name)) } action: { frames[i] = $0 }
                            #else
                            .background(picked ? Color.white.opacity(0.16) : .clear, in: Capsule())
                            #endif
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(picked ? [.isSelected, .isButton] : .isButton)
                }
            }
            #if os(iOS)
            .background {
                GeometryReader { _ in
                    ZStack(alignment: .topLeading) { pill }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
                .environment(\.layoutDirection, .leftToRight)
                .allowsHitTesting(false)
            }
            .coordinateSpace(.named(ChoiceRowSpace.name))
            .animation(Motion.moving(Motion.control, reduceMotion), value: selection)
            .sensoryFeedback(.selection, trigger: selection)
            #endif
            .padding(3)
            #if os(iOS)
            .modifier(GlassCapsule(interactive: false))
            #else
            .background(Color.black.opacity(0.28), in: Capsule())
            .overlay(Capsule().stroke(Palette.outline, lineWidth: 0.5))
            #endif
            .accessibilityElement(children: .contain)
            .accessibilityLabel(label)
        }
    }
}

#if os(iOS)
private enum ChoiceRowSpace {
    static let name = "choiceRow"
}

extension ChoiceRow {
    /// The chosen one's pill of glass, where the chosen one is (each choice's under Reduce
    /// Motion, the chosen one shown: no travel).
    @ViewBuilder fileprivate var pill: some View {
        let chosen = choices.firstIndex(of: selection)
        if reduceMotion {
            ZStack(alignment: .topLeading) {
                ForEach(Array(frames.keys.sorted()), id: \.self) { i in
                    if let f = frames[i] {
                        SegmentSelectionGlass(tint: Color.white.opacity(0.16))
                            .frame(width: f.width, height: f.height)
                            .offset(x: f.minX, y: f.minY)
                            .opacity(i == chosen ? 1 : 0)
                    }
                }
            }
        } else if let chosen, let f = frames[chosen] {
            SegmentSelectionGlass(tint: Color.white.opacity(0.16))
                .frame(width: f.width, height: f.height)
                .offset(x: f.minX, y: f.minY)
        }
    }
}
#endif

/// One of a few choices that each need a sentence (the filters, the modulators): a list of
/// them, the one chosen marked. Picking the one chosen does nothing (each pick restarts what
/// plays).
struct DescribedChoices<Value: Hashable>: View {
    let choices: [Value]
    let selection: Value
    let name: (Value) -> String
    let detail: (Value) -> String
    let pick: (Value) -> Void

    var body: some View {
        VStack(spacing: 2) {
            ForEach(choices, id: \.self) { value in
                let picked = value == selection
                Button {
                    if !picked { pick(value) }
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Image(systemName: picked ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 19))
                            .foregroundStyle(picked ? Palette.on : Palette.mist)
                            .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 5 }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(name(value))
                                .font(picked ? BrandType.labelLarge : BrandType.bodyLarge)
                                .foregroundStyle(Palette.on)
                            Text(detail(value))
                                .font(BrandType.body)
                                .foregroundStyle(Palette.mist)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.vertical, 8)
                    .padding(.horizontal, 10)
                    .frame(minHeight: 44)
                    .background(picked ? Color.white.opacity(0.07) : .clear, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                #if os(iOS)
                .animation(Motion.control, value: picked)
                .sensoryFeedback(.selection, trigger: picked) { _, now in now }
                #endif
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(picked ? [.isSelected, .isButton] : .isButton)
            }
        }
    }
}

/// A switch with its name and what it does. Porcelain when on: brass and violet are the signal's.
struct SwitchRow: View {
    let title: String
    var help: String?
    let isOn: Bool
    let set: (Bool) -> Void

    var body: some View {
        Toggle(isOn: Binding(get: { isOn }, set: { set($0) })) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(BrandType.labelLarge).foregroundStyle(Palette.on)
                if let help {
                    Text(help)
                        .font(BrandType.body)
                        .foregroundStyle(Palette.mist)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .toggleStyle(.switch)
        .tint(Palette.porcelain)
        .frame(minHeight: 44)
    }
}

/// A notice in a card: something the core did by itself, or why something doesn't run.
struct NoticeText: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Label {
            Text(text)
                .font(BrandType.label)
                .foregroundStyle(Palette.on)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "info.circle")
                .foregroundStyle(Palette.mist)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// A button that does something in a card ("Open the equalizer", "Measure the whole library").
struct CardButton: View {
    let title: String
    var role: ButtonRole?
    let action: () -> Void

    init(_ title: String, role: ButtonRole? = nil, action: @escaping () -> Void) {
        self.title = title
        self.role = role
        self.action = action
    }

    var body: some View {
        Button(role: role, action: action) {
            Text(title)
                .font(BrandType.labelLarge)
                .frame(maxWidth: .infinity, minHeight: 32)
        }
        .glassButton()
        .tint(Palette.porcelain)
    }
}

/// Cards in one column, or two side by side where there is room: the first `split` in the
/// leading column, the rest in the trailing one, each column read top to bottom. One layout
/// whose column count changes, so the cards stay the same views (their state, the sheet's
/// scroll) when the sheet is resized.
struct CardColumns: Layout {
    var columns: Int
    var split: Int
    var spacing: CGFloat = 14

    private func widths(_ width: CGFloat) -> CGFloat {
        columns == 2 ? (width - spacing) / 2 : width
    }

    private func stacks(_ subviews: Subviews) -> [[LayoutSubview]] {
        columns == 2 ? [Array(subviews.prefix(split)), Array(subviews.dropFirst(split))] : [Array(subviews)]
    }

    private func height(_ column: [LayoutSubview], width: CGFloat) -> CGFloat {
        let heights = column.map { $0.sizeThatFits(ProposedViewSize(width: width, height: nil)).height }
        return heights.reduce(0, +) + spacing * CGFloat(max(0, heights.count - 1))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 400
        let w = widths(width)
        let tallest = stacks(subviews).map { height($0, width: w) }.max() ?? 0
        return CGSize(width: width, height: tallest)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let w = widths(bounds.width)
        for (i, column) in stacks(subviews).enumerated() {
            var y = bounds.minY
            let x = bounds.minX + CGFloat(i) * (w + spacing)
            for subview in column {
                let size = subview.sizeThatFits(ProposedViewSize(width: w, height: nil))
                subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(width: w, height: size.height))
                y += size.height + spacing
            }
        }
    }
}
