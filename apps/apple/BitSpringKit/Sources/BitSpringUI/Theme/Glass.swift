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
        #if os(macOS)
        // The app's own keys on the Mac, as its pages have them (the system's stand out there).
        buttonStyle(MacGlassButtonStyle(prominent: prominent))
        #else
        if #available(iOS 26, *) {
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
        #endif
    }
}

extension View {
    /// A sheet's ground. On the iPhone (iOS 26 and later) the system's own sheet, of glass at
    /// its partial heights; elsewhere (the Mac, before iOS 26) the solid ground, as on Android.
    /// `presentation`: the sheet itself (not a page pushed inside it).
    @ViewBuilder
    func sheetGround(presentation: Bool = true) -> some View {
        #if os(iOS)
        if #available(iOS 26, *) {
            self
        } else if presentation {
            background(Palette.sheet).presentationBackground(Palette.sheet)
        } else {
            background(Palette.sheet)
        }
        #else
        if presentation {
            background(Palette.sheet).presentationBackground(Palette.sheet)
        } else {
            background(Palette.sheet)
        }
        #endif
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
