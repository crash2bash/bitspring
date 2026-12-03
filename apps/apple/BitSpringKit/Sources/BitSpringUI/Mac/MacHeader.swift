#if os(macOS)
import BitSpringModel
import SwiftUI

/// The header (design/mock/mac-player.html `header`): 60 points; the traffic lights (12 points,
/// 20 apart, from 20 in), the wordmark 14 after them and 8 before the tab pills, and at the
/// trailing end (16 in) the Enhancers key with what is on in words, the output key and the
/// settings key, 14 apart. Only these and the signal card are glass. Where the row doesn't fit (a
/// narrow window, a long translation) the wordmark goes first, then the Enhancers' words (the web
/// UI's fitRow.ts); then the output's name gives way, ending in "…". Its empty space and the
/// wordmark drag the window.
struct MacHeader: View {
    var body: some View {
        ViewThatFits(in: .horizontal) {
            row(wordmark: true, state: true)
            row(wordmark: false, state: true)
            row(wordmark: false, state: false)
        }
        // (The lights: 20 + 52, and 6 more before the 14 of the row's gap.)
        .padding(.leading, 92)
        .padding(.trailing, 16)
        .frame(height: 60)
        .frame(maxWidth: .infinity)
        .background(WindowDragArea())
    }

    private func row(wordmark: Bool, state: Bool) -> some View {
        HStack(spacing: 14) {
            if wordmark {
                Text(verbatim: "BitSpring")
                    .font(Web.font(.displaySemibold, 19))
                    .tracking(0.02 * 19)
                    .foregroundStyle(Web.porcelain)
                    .frame(height: 23)
                    .fixedSize()
                    // (The window drags from it, as from the header's empty space.)
                    .allowsHitTesting(false)
                    .padding(.trailing, 8)
                    .accessibilityAddTraits(.isHeader)
            }
            GlassTogether {
                HeaderTabs()
                    .fixedSize()
            }
            Spacer(minLength: 0)
            GlassTogether {
                HStack(spacing: 14) {
                    EnhancersKey(showsState: state)
                    RemoteKey()
                    // (In the last of the rows the output's name gives way.)
                    OutputKey(squeezed: !state)
                    SettingsKey()
                }
            }
        }
    }
}

/// Now Playing, Library, Equalizer: a capsule of glass, the chosen pill lit (white 14 %, a line
/// of light along its top) and flowing to the next choice (the web UI's liquid.ts). A click on
/// the tab already open takes it to its start.
private struct HeaderTabs: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var pill

    private static let tabs: [(AppTab, String)] = [(.player, "nav.player"), (.library, "nav.library"), (.eq, "nav.eq")]

    var body: some View {
        let current = model.tab == .queue ? AppTab.player : model.tab
        HStack(spacing: 0) {
            ForEach(Self.tabs, id: \.0) { tab, key in
                let chosen = current == tab
                Button {
                    if tab == model.tab { model.tabAgain(tab) } else { model.tab = tab }
                } label: {
                    Hovering { over in
                        Text(s.t(key))
                            .font(Web.font(.medium, 14))
                            .foregroundStyle(chosen || over ? Web.porcelain : Web.mist)
                            .frame(height: 17)
                            .padding(.vertical, 6)
                            .padding(.horizontal, 15)
                            .background {
                                if chosen {
                                    Capsule()
                                        .fill(Color.white.opacity(0.14))
                                        .boxShadows(Capsule(), [.inset(0, 1, 0, 0, .white.opacity(0.16))])
                                        .matchedGeometryEffect(id: "pill", in: pill)
                                }
                            }
                            .contentShape(Capsule())
                            .animation(.easeInOut(duration: 0.2), value: over)
                    }
                }
                .buttonStyle(WebPressStyle())
                .accessibilityLabel(s.t(key))
                .accessibilityAddTraits(chosen ? .isSelected : [])
            }
        }
        .animation(reduceMotion ? nil : Web.pill, value: current)
        .padding(3)
        .padding(1)
        .glassSurface(Capsule())
        .accessibilityElement(children: .contain)
        .accessibilityLabel(s.t("nav.screens"))
    }
}

/// A key of the header: a 36-point capsule of glass, 14 in, its parts 9 apart.
private struct KeyChrome: ViewModifier {
    func body(content: Content) -> some View {
        content
            .frame(height: 34)
            .padding(.horizontal, 14)
            .padding(1)
            .contentShape(Capsule())
            .glassSurface(Capsule(), interactive: true)
    }
}

/// "Enhancers" and what is on in words; opens the processing in a popover under the key
/// (design/mock/mac-enhancers.html). A blind test asked for from it starts once it has gone.
private struct EnhancersKey: View {
    let showsState: Bool
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @Environment(\.macPopovers) private var popovers
    @Environment(\.webViewport) private var viewport

    var body: some View {
        let store = model.store
        let state = s.enhancerList(triggerStateKeys(store.dsp, eqName: store.eqName))
        Button { popovers?.open = popovers?.open == .enhancers ? nil : .enhancers } label: {
            Hovering { over in
                HStack(alignment: .firstTextBaseline, spacing: 9) {
                    Text(s.t("enh.button"))
                        .font(Web.font(.medium, 14))
                        .foregroundStyle(Web.porcelain)
                        .fixedSize()
                    if showsState {
                        Text(state)
                            .font(Web.font(.regular, 13))
                            .foregroundStyle(over ? Web.porcelain : Web.mist)
                            .truncationMode(.tail)
                    }
                }
                .lineLimit(1)
                .modifier(KeyChrome())
                .frame(maxWidth: 320)
                .fixedSize()
            }
        }
        .buttonStyle(.plain)
        .help(s.t("enh.dialog"))
        .accessibilityLabel(s.t("enh.button"))
        .accessibilityValue(state)
        .popover(isPresented: Binding(get: { popovers?.open == .enhancers }, set: { if !$0, popovers?.open == .enhancers { popovers?.open = nil } }), arrowEdge: .bottom) {
            MacEnhancersPopover(tallest: max(300, viewport.height - 90))
                .popoverEnvironment(model, s, popovers)
                .onDisappear { model.startPendingAbx() }
        }
    }
}

extension View {
    /// What a popover's content needs from the window (a popover is a window of its own).
    func popoverEnvironment(_ model: AppModel, _ s: Strings, _ popovers: MacPopovers?) -> some View {
        environment(model)
            .environment(\.strings, s)
            .environment(\.macPopovers, popovers)
            .environment(\.live, LiveColors(model.store.signal))
            .environment(\.layoutDirection, s.locale.rtl ? .rightToLeft : .leftToRight)
            .environment(\.locale, s.systemLocale)
            .tint(Web.porcelain)
    }
}

/// The output: a dot in the signal's colour (with nothing playing, brass where it can play
/// bit-perfect and violet where it can't, as DevicePicker.svelte's), its name, the rate it runs
/// at and a chevron. The name gives way first.
private struct OutputKey: View {
    let squeezed: Bool
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @Environment(\.macPopovers) private var popovers
    @Environment(\.webViewport) private var viewport

    private static let chevron: [WebIcon.Layer] = [WebIcon.Layer(d: "M4 6l4 4 4-4", stroke: 1.5, cap: .round, join: .round)]

    var body: some View {
        let store = model.store
        let device = store.device
        let rate = s.liveRate(store.now, testing: store.testing) ?? device.flatMap { $0.nominalRate > 0 ? "\(s.khz($0.nominalRate)) \(s.t("unit.khz"))" : nil }
        let dot = store.signal != .none ? Web.live(store.signal) : device.map { $0.bitPerfectCapable ? Web.brass : Web.violet } ?? Web.brass
        let name = store.deviceName.isEmpty ? s.t("dev.choose") : s.deviceLabel(store.deviceName)
        Button { popovers?.open = popovers?.open == .output ? nil : .output } label: {
            HStack(spacing: 9) {
                Circle()
                    .fill(dot)
                    .frame(width: 7, height: 7)
                    .boxShadows(Circle(), [.outer(0, 0, 8, 0, dot.opacity(0.7))])
                Text(name)
                    .font(Web.font(.medium, 14))
                    .foregroundStyle(Web.porcelain)
                    .truncationMode(.tail)
                    .layoutPriority(-1)
                if let rate {
                    Text(rate)
                        .font(Web.font(.regular, 13, num: true))
                        .foregroundStyle(Web.mist)
                        .fixedSize()
                }
                SVGIcon(layers: Self.chevron, box: CGSize(width: 16, height: 16), width: 13)
                    .foregroundStyle(Web.porcelain)
            }
            .lineLimit(1)
            .modifier(KeyChrome())
            .fixedSize(horizontal: !squeezed, vertical: false)
            .animation(.easeInOut(duration: 1.6), value: store.signal)
        }
        .buttonStyle(.plain)
        .help(s.t("dev.dialog"))
        .accessibilityLabel(s.t("dev.dialog"))
        .accessibilityValue(s.list(name, rate))
        // (Pointing at the key's leading part: the popover stays inside the window, as the
        // design's.)
        .popover(isPresented: Binding(get: { popovers?.open == .output }, set: { if !$0, popovers?.open == .output { popovers?.open = nil } }), attachmentAnchor: .point(UnitPoint(x: 0, y: 1)), arrowEdge: .bottom) {
            MacOutputPopover(tallest: max(300, viewport.height - 90))
                .popoverEnvironment(model, s, popovers)
        }
    }
}

/// A round key of the header (36 points, glass): settings, the phone remote.
private struct RoundHeaderKey: View {
    let icon: [WebIcon.Layer]
    var box: CGFloat = 20
    let label: String
    var open = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Hovering { over in
                SVGIcon(layers: icon, box: CGSize(width: box, height: box), width: 17)
                    .foregroundStyle(over || open ? Web.porcelain : Web.porcelain.opacity(0.92))
                    .frame(width: 34, height: 34)
                    .padding(1)
                    .contentShape(Circle())
                    .glassSurface(Circle(), interactive: true)
            }
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}

private struct SettingsKey: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @Environment(\.macPopovers) private var popovers

    /// The design's gear: a hub, a ring, and the teeth as a dashed ring.
    private static let gear: [WebIcon.Layer] = [
        WebIcon.Layer(d: "M12.4 10A2.4 2.4 0 1 1 7.6 10A2.4 2.4 0 1 1 12.4 10z", stroke: 1.5, cap: .round, join: .round),
        WebIcon.Layer(d: "M15.4 10A5.4 5.4 0 1 1 4.6 10A5.4 5.4 0 1 1 15.4 10z", stroke: 1.5, cap: .round, join: .round),
        // The teeth: a ring of r 7.1, 2.2 wide, in dashes of 2.6 and 2.975 (starting at the
        // circle's rightmost point, as an SVG circle's dashes do).
        WebIcon.Layer(d: "M17.1 10A7.1 7.1 0 1 1 2.9 10A7.1 7.1 0 1 1 17.1 10z", stroke: 2.2, dash: [2.6, 2.975]),
    ]

    var body: some View {
        RoundHeaderKey(icon: Self.gear, label: s.t("settings.label"), open: popovers?.settings == true) {
            popovers?.settings = true
        }
        .keyboardShortcut(",", modifiers: .command)
    }
}

/// The phone remote, while it is on (RemoteButton.svelte): its code and address in a popover.
private struct RemoteKey: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @State private var open = false

    private static let phone: [WebIcon.Layer] = [
        WebIcon.Layer(d: "M5.9 1.4h4.2a1.7 1.7 0 0 1 1.7 1.7v9.8a1.7 1.7 0 0 1-1.7 1.7H5.9a1.7 1.7 0 0 1-1.7-1.7V3.1a1.7 1.7 0 0 1 1.7-1.7z", stroke: 1.3),
        WebIcon.Layer(d: "M7 12.3h2", stroke: 1.3, cap: .round),
    ]

    var body: some View {
        if let address = model.settingsStore.remoteAddress {
            RoundHeaderKey(icon: Self.phone, box: 16, label: s.t("remote.setting"), open: open) { open = true }
                .popover(isPresented: $open) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(s.t("remote.setting")).font(BrandType.section).foregroundStyle(Palette.on)
                        RemotePairing(url: address.url, qr: address.qr)
                    }
                    .padding(20)
                    .frame(width: 300)
                    .environment(model)
                }
        }
    }
}
#endif
