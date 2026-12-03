import SwiftUI

// MARK: - The design's switch

/// The row of segments' own space, where each segment's frame is measured for the pill.
private let segmentsSpace = "segments"

/// A row of choices on a capsule of the system's glass, the chosen one lit by a pill of glass
/// that flows to the next choice (design/mock `.tabs`: the faces' switch, the library's
/// sections). The pill is the system's own interactive glass: it answers a touch as glass does
/// and is drawn by the system all the way from one choice to the next. It can also be put
/// between two choices (`position`), while a drag pages through what the switch chooses.
/// A selection tick in the hand on each change. Under Reduce Motion the pill cross-fades.
struct GlassSegments<Value: Hashable>: View {
    let label: String
    let items: [(value: Value, title: String)]
    @Binding var selection: Value
    var disabled: Set<Value> = []
    var fontSize: CGFloat = 14.5
    var padV: CGFloat = 7
    var padH: CGFloat = 20
    /// The segments share the width they are given (the library's sections), rather than each
    /// keeping its words' width (the faces).
    var fill = false
    /// Where the pill stands, in segments from the first (1.5: halfway between the second and
    /// the third), while something else moves it (a drag on the faces); nil: on the choice.
    var position: CGFloat?
    /// Told of a choice once the pill has got there (the library's sections: the lists change
    /// after the pill, which they each carry, so it is seen to flow).
    var arrived: ((Value) -> Void)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Each segment's frame in the row, for the pill.
    @State private var frames: [Int: CGRect] = [:]

    var body: some View {
        glass
    }

    private var glass: some View {
        let chosen = items.firstIndex { $0.value == selection } ?? 0
        let at = position ?? CGFloat(chosen)
        return HStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.value) { i, item in
                let lit = position.map { abs($0 - CGFloat(i)) < 0.5 } ?? (i == chosen)
                let off = disabled.contains(item.value)
                Button {
                    guard !off, item.value != selection else { return }
                    let value = item.value
                    withAnimation(Motion.moving(Motion.control, reduceMotion), completionCriteria: .logicallyComplete) {
                        selection = value
                    } completion: {
                        arrived?(value)
                    }
                } label: {
                    Text(item.title)
                        .font(Look.font(.medium, fontSize, .subheadline))
                        .foregroundStyle(lit ? Look.porcelain : off ? Look.mistDim.opacity(0.6) : Look.mist)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.vertical, padV)
                        .padding(.horizontal, padH)
                        .frame(maxWidth: fill ? .infinity : nil)
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(segmentsSpace)) } action: { frames[i] = $0 }
                        // A touch target of 44 points, wider than the pill it draws.
                        .contentShape(.interaction, Rectangle().inset(by: -6))
                }
                .buttonStyle(.plain)
                .disabled(off)
                .accessibilityLabel(item.title)
                .accessibilityAddTraits(i == chosen ? .isSelected : [])
            }
        }
        .background(alignment: .topLeading) { pill(at) }
        .coordinateSpace(.named(segmentsSpace))
        .padding(3)
        .modifier(GlassCapsule())
        .sensoryFeedback(.selection, trigger: selection)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }

    /// The pill at `at` segments from the first: between two choices, as wide and as far along
    /// as the share of the way says.
    @ViewBuilder private func pill(_ at: CGFloat) -> some View {
        if reduceMotion {
            // No travel: the pill on each choice, the chosen one shown.
            ZStack(alignment: .topLeading) {
                ForEach(Array(frames.keys.sorted()), id: \.self) { i in
                    if let f = frames[i] {
                        PillGlass()
                            .frame(width: f.width, height: f.height)
                            .offset(x: f.minX, y: f.minY)
                            .opacity(abs(at - CGFloat(i)) < 0.5 ? 1 : 0)
                    }
                }
            }
            .animation(Motion.fade, value: at)
        } else if let f = frame(at) {
            PillGlass()
                .frame(width: f.width, height: f.height)
                .offset(x: f.minX, y: f.minY)
        }
    }

    private func frame(_ at: CGFloat) -> CGRect? {
        let last = items.count - 1
        guard last >= 0 else { return nil }
        let clamped = min(max(at, 0), CGFloat(last))
        let i = min(Int(clamped.rounded(.down)), last)
        guard let a = frames[i] else { return nil }
        let k = clamped - CGFloat(i)
        guard k > 0, let b = frames[min(i + 1, last)] else { return a }
        return CGRect(
            x: a.minX + (b.minX - a.minX) * k, y: a.minY + (b.minY - a.minY) * k,
            width: a.width + (b.width - a.width) * k, height: a.height + (b.height - a.height) * k
        )
    }
}

/// The chosen segment's pill: the system's glass, lit as the design's pill is (white 14 %, a
/// line of light along its top), answering a touch; before iOS 26 the design's pill as drawn.
struct PillGlass: View {
    var tint = Look.pill

    var body: some View {
        if #available(iOS 26, macOS 26, *) {
            Capsule()
                .fill(.clear)
                .glassEffect(Glass.regular.tint(tint).interactive(), in: Capsule())
        } else {
            Capsule()
                .fill(tint)
                .overlay(alignment: .top) {
                    Capsule().strokeBorder(LinearGradient(colors: [.white.opacity(0.16), .clear], startPoint: .top, endPoint: .center), lineWidth: 1)
                }
        }
    }
}
