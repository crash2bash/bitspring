#if os(macOS)
import BitSpringModel
import SwiftUI

/// The sleep timer's key among the player's quiet keys (the iPhone's ``SleepKey``): a moon in a
/// round key of glass its neighbours' size; while a timer is set it is on, with the time left
/// under it. That line takes no room of its own, so nothing beside the key moves when a timer
/// starts or its time gets shorter. A click opens its popover: under the key at the title's
/// corner, over it (`above`) at the window's foot.
struct MacSleepKey: View {
    let size: CGFloat
    let iconSize: CGFloat
    var above = false
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @Environment(\.macPopovers) private var popovers
    @Environment(\.webViewport) private var viewport

    var body: some View {
        let store = model.store
        let timer = store.sleep
        SleepCountdown(timer: timer) { left in
            QuietKey(icon: WebIcon.Design.moon, size: size, iconSize: iconSize, colour: Web.mist, on: timer != nil, enabled: !store.testing, glass: true, label: s.t("sleep.title")) {
                popovers?.open = popovers?.open == .sleep ? nil : .sleep
            }
            .accessibilityValue(s.sleepState(timer, left: left) ?? "")
            .overlay(alignment: .bottom) {
                if let left {
                    Text(Format.clock(Double(left)))
                        .font(Web.font(.medium, 11.5, num: true))
                        .foregroundStyle(Web.porcelain)
                        .fixedSize()
                        // (Hung from the key's foot, 2 under it.)
                        .frame(height: 0, alignment: .top)
                        .offset(y: 2)
                        .environment(\.layoutDirection, .leftToRight)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                        .transition(.opacity)
                }
            }
        }
        .animation(Motion.control, value: timer)
        // (Not the time left: a tag made anew each second would never come up.)
        .help(s.t(timer != nil && timer?.endsAt == nil ? "sleep.leftTrack" : "sleep.title"))
        .popover(isPresented: Binding(get: { popovers?.open == .sleep }, set: { if !$0, popovers?.open == .sleep { popovers?.open = nil } }), arrowEdge: above ? .top : .bottom) {
            MacSleepPopover(tallest: max(300, viewport.height - 90))
                .popoverEnvironment(model, s, popovers)
        }
        // (The key gone with its screen: its popover doesn't come up by itself with the next one.)
        .onDisappear { if popovers?.open == .sleep { popovers?.open = nil } }
    }
}

/// The sleep timer, as a popover at its key, in the terms of the output's: what it does or how
/// long it still has, the times to choose from, the end of the track (while there is one), and
/// off. A choice starts it over and closes the popover.
struct MacSleepPopover: View {
    let tallest: CGFloat
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @Environment(\.macPopovers) private var popovers

    private static let across = 4
    private static let gap: CGFloat = 8

    var body: some View {
        let store = model.store
        let timer = store.sleep
        let atTrackEnd = timer != nil && timer?.endsAt == nil
        PopFrame(width: 340, tallest: tallest) {
            VStack(alignment: .leading, spacing: 0) {
                PopHeading(s.t("sleep.title"))
                SleepCountdown(timer: timer) { left in
                    PopHint(s.sleepState(timer, left: left) ?? s.t("sleep.helpComputer"))
                        .monospacedDigit()
                }
                .padding(.top, 3)
                VStack(spacing: Self.gap) {
                    Grid(horizontalSpacing: Self.gap, verticalSpacing: Self.gap) {
                        ForEach(Array(stride(from: 0, to: SleepTimer.minutes.count, by: Self.across)), id: \.self) { row in
                            GridRow {
                                ForEach(SleepTimer.minutes[row..<min(row + Self.across, SleepTimer.minutes.count)], id: \.self) { n in
                                    key(s.t("sleep.minutes", ["n": s.num(n)])) { store.sleepIn(n) }
                                }
                            }
                        }
                    }
                    key(s.t("sleep.track"), on: atTrackEnd) { store.sleepAfterTrack() }
                        .disabled(!store.canSleepAfterTrack)
                    if timer != nil {
                        key(s.t("sleep.off")) { store.sleepOff() }
                            .transition(.popPart)
                    }
                }
                .padding(.top, 14)
                .accessibilityElement(children: .contain)
                .accessibilityLabel(s.t("sleep.title"))
            }
        }
        // (A timer that runs out while the popover is open takes its way off with it.)
        .animation(Motion.content, value: timer != nil)
    }

    /// A choice: ``PopKey``'s look, as wide as its place.
    private func key(_ title: String, on: Bool = false, set: @escaping () -> Void) -> some View {
        GlassKey(padding: 4, on: on, grows: true) {
            set()
            popovers?.open = nil
        } label: {
            Text(title)
                .font(Web.font(.medium, 13.5))
                .foregroundStyle(Web.porcelain)
                .minimumScaleFactor(0.8)
        }
    }
}
#endif
