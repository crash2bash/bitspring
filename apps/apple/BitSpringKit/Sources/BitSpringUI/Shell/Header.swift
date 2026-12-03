import BitSpringModel
import SwiftUI

/// The header over every tab, in the system's toolbar (glass on iOS 26 and macOS 26): the sound
/// processing ("Enhancers"), the output (a dot in the signal's colour, its name) and the
/// settings, as Android's glass header has them, at the trailing end.
struct HeaderItems: ToolbarContent {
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
                HStack(spacing: 8) {
                    Text(s.t("enh.button"))
                        .font(BrandType.labelLarge)
                        .foregroundStyle(on ? LiveColors(.processed).text : Palette.on)
                    // What is on, in words, where the window is a desktop's (the web UI's
                    // `.state`, which a phone's header has no room for).
                    if model.tabWidth > 700 {
                        Text(state)
                            .font(BrandType.label)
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
                OutputLabel(name: store.deviceName, rate: rate, warn: device.map { !$0.bitPerfectCapable } ?? false)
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
                Label(s.t("settings.label"), systemImage: "gearshape")
            }
        }
    }
}

/// The output's name with its dot (brass; violet where the output can't play bit-perfect, as
/// DevicePicker.svelte's), the rate it runs at, and a chevron: what the picker opens from.
private struct OutputLabel: View {
    let name: String
    let rate: String?
    let warn: Bool
    @Environment(\.strings) private var s

    var body: some View {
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
