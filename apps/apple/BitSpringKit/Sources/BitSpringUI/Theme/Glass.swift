import SwiftUI

// The system's own Liquid Glass (iOS 26, macOS 26) wherever the app shows glass, and a plain
// system material before it: nothing here imitates glass with blurs and gradients of its own.
// The glass reads Reduce Transparency and Increase Contrast by itself; the fallback material
// does too.

extension View {
    /// A pane of glass in `shape`: the signal card, the strip under the cover, the mini player.
    /// `interactive`: it answers a touch (a control made of the pane itself).
    @ViewBuilder
    public func glassPane(in shape: some Shape, interactive: Bool = false, tint: Color? = nil) -> some View {
        if #available(iOS 26, macOS 26, *) {
            glassEffect(Glass.regular.tint(tint).interactive(interactive), in: shape)
        } else {
            background(.ultraThinMaterial, in: shape)
                .overlay(shape.stroke(Palette.outline, lineWidth: 0.5))
        }
    }

    /// A button of glass (or, `prominent`, of glass tinted with the button's tint): the transport
    /// keys, the heart, the header's buttons outside a toolbar.
    @ViewBuilder
    public func glassButton(prominent: Bool = false) -> some View {
        if #available(iOS 26, macOS 26, *) {
            if prominent {
                buttonStyle(.glassProminent)
            } else {
                buttonStyle(.glass)
            }
        } else if prominent {
            buttonStyle(.borderedProminent)
        } else {
            buttonStyle(.bordered)
        }
    }
}

/// Glass shapes near each other, drawn as one: they blend into each other where they meet and
/// share one sampling of what's behind them (the transport row, the header's capsules).
public struct GlassGroup<Content: View>: View {
    private let spacing: CGFloat?
    private let content: Content

    public init(spacing: CGFloat? = nil, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    public var body: some View {
        if #available(iOS 26, macOS 26, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
    }
}
