import BitSpringModel
import SwiftUI

/// The header over every tab, in the system's toolbar, whose keys are the system's own Liquid
/// Glass (iOS 26, macOS 26): on the iPhone the wordmark at the leading end (design/mock
/// iphone-signal.html `.ph`: Barlow Semi Condensed 21, on no glass), and at the trailing end the
/// sound processing ("Enhancers"), the output (a dot in the signal's colour, its name, a
/// chevron) and the settings (the design's gear), each a key of glass.
struct HeaderItems: ToolbarContent {
    /// The wordmark at the leading end (a tab's own page; a pushed page has its back key there).
    var wordmark = true
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    /// At the trailing end: on the iPhone the primary action's place, on the Mac the toolbar's
    /// own (a primary action sits at its leading end there).
    private static var placement: ToolbarItemPlacement {
        #if os(macOS)
        .automatic
        #else
        .primaryAction
        #endif
    }

    var body: some ToolbarContent {
        #if os(iOS)
        if wordmark {
            if #available(iOS 26, *) {
                ToolbarItem(placement: .topBarLeading) { Wordmark() }
                    .sharedBackgroundVisibility(.hidden)
            } else {
                ToolbarItem(placement: .topBarLeading) { Wordmark() }
            }
        }
        #endif
        #if os(macOS)
        if #available(macOS 26, *) {
            // The detail's toolbar fills from its leading end: room first, so the header sits
            // at the trailing end as on the iPhone.
            ToolbarSpacer(.flexible, placement: Self.placement)
        }
        #endif
        if #available(iOS 27, macOS 27, *) {
            // Where the bar is short of room (the folded iPhone Duo), the output stays in it and
            // the processing goes to the overflow menu first.
            enhancers.visibilityPriority(.low)
            ToolbarSpacer(.fixed, placement: Self.placement)
            remote
            output.visibilityPriority(.high)
            ToolbarSpacer(.fixed, placement: Self.placement)
            settings
        } else if #available(iOS 26, macOS 26, *) {
            enhancers
            ToolbarSpacer(.fixed, placement: Self.placement)
            remote
            output
            ToolbarSpacer(.fixed, placement: Self.placement)
            settings
        } else {
            enhancers
            remote
            output
            settings
        }
    }

    /// "Enhancers", in violet while something processes the signal (as the web UI's trigger);
    /// VoiceOver hears what is on.
    private var enhancers: some ToolbarContent {
        ToolbarItem(placement: Self.placement) {
            let store = model.store
            let on = !activeProcessing(store.dsp, eqName: store.eqName).isEmpty
            let state = s.enhancerList(triggerStateKeys(store.dsp, eqName: store.eqName))
            Button { model.sheet = .enhancers } label: {
                HStack(alignment: .firstTextBaseline, spacing: 9) {
                    Text(s.t("enh.button"))
                        .font(Self.keyFont)
                        .foregroundStyle(Self.keyColour(on))
                    // What is on, in words, where the window is a desktop's or the unfolded
                    // Duo's (the web UI's `.state`, which a phone's header has no room for).
                    if model.tabWidth > 700 {
                        Text(state)
                            .font(Self.stateFont)
                            .foregroundStyle(Palette.mist)
                            .lineLimit(1)
                            .frame(maxWidth: 220, alignment: .leading)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
            }
            .help(s.t("enh.dialog"))
            .accessibilityValue(state)
        }
    }

    private var output: some ToolbarContent {
        ToolbarItem(placement: Self.placement) {
            let store = model.store
            let device = store.device
            // What the output runs at for the track loaded, else the list's rate; left out on the
            // narrowest screens (the folded Duo's outer one, an iPhone), as the web UI's header.
            let rate = model.tabWidth > 420 ? s.liveRate(store.now, testing: store.testing) ?? device.flatMap { $0.nominalRate > 0 ? "\(s.khz($0.nominalRate)) \(s.t("unit.khz"))" : nil } : nil
            Button { model.sheet = .output } label: {
                #if os(iOS)
                OutputLabel(name: store.deviceName, rate: model.tabWidth > 700 ? rate : nil, warn: device.map { !$0.bitPerfectCapable } ?? false, signal: store.signal)
                #else
                OutputLabel(name: store.deviceName, rate: rate, warn: device.map { !$0.bitPerfectCapable } ?? false, signal: store.signal)
                #endif
            }
            .help(s.t("dev.dialog"))
            .accessibilityLabel(s.t("dev.dialog"))
            .accessibilityValue(s.list(store.deviceName.isEmpty ? s.t("dev.choose") : s.deviceLabel(store.deviceName), rate))
        }
    }

    /// The phone remote's code at hand while it is on (the Mac's), and a standing sign that the
    /// player can be controlled from the network.
    private var remote: some ToolbarContent {
        ToolbarItem(placement: Self.placement) {
            if let address = model.settingsStore.remoteAddress {
                RemoteButton(url: address.url, qr: address.qr)
            }
        }
    }

    private var settings: some ToolbarContent {
        ToolbarItem(placement: Self.placement) {
            Button { model.sheet = .settings } label: {
                #if os(iOS)
                // (A picture of the design's gear, not a drawn view: a Canvas in a toolbar item
                // stopped the window's layout following the Duo unfolding.)
                Image(uiImage: TabIcons.image(DesignIcon.gear, key: "gear", side: 19))
                #else
                Label(s.t("settings.label"), systemImage: "gearshape")
                #endif
            }
            .accessibilityLabel(s.t("settings.label"))
        }
    }
}

extension HeaderItems {
    #if os(iOS)
    /// The keys' words (design/mock `.ph .key`: Barlow 500, 14.5).
    static let keyFont = Look.font(.medium, 14.5, .subheadline)
    static let stateFont = Look.font(.regular, 13, .footnote)
    static func keyColour(_ processing: Bool) -> Color { Palette.on }
    #else
    static let keyFont = BrandType.labelLarge
    static let stateFont = BrandType.label
    static func keyColour(_ processing: Bool) -> Color { processing ? LiveColors(.processed).text : Palette.on }
    #endif
}

#if os(iOS)
/// "BitSpring" at the header's leading end: the design's wordmark, words on no glass.
private struct Wordmark: View {
    var body: some View {
        Text(verbatim: "BitSpring")
            .font(Look.font(.displaySemibold, 21, .title3))
            .tracking(0.42)
            .foregroundStyle(Palette.on)
            .lineLimit(1)
            .fixedSize()
            .accessibilityAddTraits(.isHeader)
    }
}
#endif

/// The output's name with its dot (in the signal's colour while something plays; with nothing,
/// brass, or violet where the output can't play bit-perfect, as DevicePicker.svelte's), the rate
/// it runs at, and a chevron: what the picker opens from.
private struct OutputLabel: View {
    let name: String
    let rate: String?
    let warn: Bool
    var signal: SignalState = .none
    @Environment(\.strings) private var s

    var body: some View {
        #if os(iOS)
        let dot = signal != .none ? Look.live(signal) : warn ? Palette.violet : Palette.brass
        HStack(alignment: .center, spacing: 9) {
            Circle()
                .fill(dot)
                .frame(width: 7, height: 7)
                .shadow(color: dot.opacity(0.7), radius: 4)
            Text(name.isEmpty ? s.t("dev.choose") : s.deviceLabel(name))
                .font(HeaderItems.keyFont)
                .foregroundStyle(Palette.on)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: 180, alignment: .leading)
                .fixedSize(horizontal: true, vertical: false)
            if let rate {
                Text(rate)
                    .font(HeaderItems.stateFont.monospacedDigit())
                    .foregroundStyle(Palette.mist)
                    .lineLimit(1)
                    .fixedSize()
            }
            Image(uiImage: TabIcons.image(DesignIcon.chevron, key: "chevron", side: 12, box: 16))
        }
        .animation(.easeInOut(duration: 1.6), value: signal)
        #else
        HStack(spacing: 6) {
            Circle()
                .fill(warn ? Palette.violet : Palette.brass)
                .frame(width: 8, height: 8)
                .shadow(color: warn ? .clear : Palette.brass.opacity(0.6), radius: 3)
            Text(name.isEmpty ? s.t("dev.choose") : s.deviceLabel(name))
                .font(BrandType.labelLarge)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: 180, alignment: .leading)
                .fixedSize(horizontal: true, vertical: false)
            if let rate {
                Text(rate)
                    .font(BrandType.figures)
                    .foregroundStyle(Palette.mist)
                    .lineLimit(1)
                    .fixedSize()
            }
            Image(systemName: "chevron.down")
                .font(.caption.weight(.semibold))
        }
        #endif
    }
}

/// The phone in the header while the remote is on: its code and address in a popover.
private struct RemoteButton: View {
    let url: String
    let qr: QrCode?
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @State private var open = false

    var body: some View {
        Button { open = true } label: {
            Label(s.t("remote.setting"), systemImage: "iphone")
        }
        .help(s.t("remote.setting"))
        .popover(isPresented: $open) {
            VStack(alignment: .leading, spacing: 12) {
                Text(s.t("remote.setting")).font(BrandType.section).foregroundStyle(Palette.on)
                RemotePairing(url: url, qr: qr)
            }
            .padding(20)
            .frame(width: 300)
            .environment(model)
            .presentationCompactAdaptation(.popover)
        }
    }
}
