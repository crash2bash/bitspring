#if os(macOS)
import SwiftUI

/// A sheet on the Mac as the app draws its own (the Settings sheet, the headphone profiles): its
/// name (24, display semibold) with its keys at the right of it, Close or Cancel a key of glass
/// and what the sheet is for a porcelain one; a back key before the name while a page is pushed
/// inside it; the window's ground under all of it. It stands in for the system's title and key
/// bars, which the shared sheets have on the iPhone.
struct MacSheetChrome<Content: View>: View {
    let title: String
    var back: (() -> Void)?
    let keys: [SheetKey]
    @ViewBuilder let content: Content
    @Environment(\.strings) private var s

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 10) {
                if let back {
                    GlassKey(height: 30, padding: 10, action: back) {
                        Image(systemName: "chevron.backward")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Web.porcelain)
                    }
                    .accessibilityLabel(s.t("lib.back"))
                    .transition(.opacity)
                }
                Text(title)
                    .font(Web.font(.displaySemibold, 24))
                    .foregroundStyle(Web.porcelain)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 12)
                ForEach(Array(keys.enumerated()), id: \.offset) { _, key in
                    if key.role == .confirm {
                        MacPrimaryKey(label: key.label, height: 30, action: key.action)
                            .keyboardShortcut(.defaultAction)
                            .disabled(key.disabled)
                    } else {
                        GlassKey(height: 30, padding: 12, action: key.action) {
                            Text(key.label).font(Web.font(.medium, 13)).foregroundStyle(Web.porcelain)
                        }
                        .keyboardShortcut(.cancelAction)
                        .disabled(key.disabled)
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 20)
            .padding(.bottom, 6)
            .animation(Motion.content, value: back == nil)
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .background(Web.ground)
        .presentationBackground(Web.ground)
        .environment(\.colorScheme, .dark)
    }
}

/// The key that does what a sheet or a page is for: porcelain, its words in ink (the empty
/// equalizer's "Headphone profiles…", a sheet's Save).
struct MacPrimaryKey: View {
    let label: String
    var height: CGFloat = 32
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(Web.font(.semibold, height < 32 ? 13 : 14))
                .foregroundStyle(Web.ink)
                .lineLimit(1)
                .frame(height: height)
                .padding(.horizontal, height < 32 ? 14 : 16)
                .background(Capsule().fill(Web.porcelain))
                .contentShape(Capsule())
                .opacity(enabled ? 1 : 0.4)
        }
        .buttonStyle(MacKeyStyle())
        .fixedSize()
    }
}

/// The shared views' buttons (`glassButton()`) on the Mac: the app's keys of glass, as the
/// pages' own are drawn, rather than the system's, which stand out among them. `prominent`: the
/// porcelain key. Pressed, a key sinks and dims as the pages' keys do.
struct MacGlassButtonStyle: ButtonStyle {
    var prominent = false

    func makeBody(configuration: Configuration) -> some View {
        Key(configuration: configuration, prominent: prominent)
    }

    private struct Key: View {
        let configuration: Configuration
        let prominent: Bool
        @Environment(\.isEnabled) private var enabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            let down = configuration.isPressed
            let key = configuration.label
                .lineLimit(1)
                .foregroundStyle(prominent ? Web.ink : Web.porcelain)
                .frame(minHeight: 30)
                .padding(.horizontal, 14)
                .background { if prominent { Capsule().fill(Web.porcelain) } }
                .padding(1)
                .contentShape(Capsule())
            Group {
                if prominent {
                    key
                } else {
                    key.glassSurface(Capsule(), interactive: true)
                }
            }
            .opacity(enabled ? (down ? Motion.pressedOpacity : 1) : 0.45)
            .scaleEffect(down && !reduceMotion ? Motion.pressedScale : 1)
            .animation(MacMotion.or(Motion.press, reduceMotion), value: down)
        }
    }
}

/// A text field in a sheet on the Mac: no system bezel; a well a little lighter than the ground,
/// edged with a hairline, as the app's search field.
struct MacFieldLook: ViewModifier {
    func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .foregroundStyle(Web.porcelain)
            .padding(.horizontal, 10)
            .frame(minHeight: 30)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.white.opacity(0.06)))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
    }
}
#endif
