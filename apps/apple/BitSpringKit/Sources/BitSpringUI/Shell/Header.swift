import BitSpringModel
import SwiftUI

/// The header over every tab, in the system's toolbar (glass on iOS 26 and macOS 26): the sound
/// processing ("Enhancers"), the output (a dot in the signal's colour, its name) and the
/// settings, as Android's glass header has them, at the trailing end.
struct HeaderItems: ToolbarContent {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @Environment(\.live) private var live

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
            Button { model.sheet = .enhancers } label: {
                Text(s.t("enh.button"))
                    .font(BrandType.labelLarge)
                    .foregroundStyle(on ? LiveColors(.processed).text : Palette.on)
            }
            .accessibilityValue(s.enhancerList(triggerStateKeys(store.dsp, eqName: store.eqName)))
        }
    }

    private var output: some ToolbarContent {
        ToolbarItem(placement: Self.placement) {
            Button { model.sheet = .output } label: {
                OutputLabel(name: model.store.deviceName, dot: live.live)
            }
            .accessibilityLabel(s.t("dev.dialog"))
            .accessibilityValue(model.store.deviceName.isEmpty ? s.t("dev.choose") : s.deviceLabel(model.store.deviceName))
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

/// The output's name with the signal's dot and a chevron: what the picker opens from.
private struct OutputLabel: View {
    let name: String
    let dot: Color
    @Environment(\.strings) private var s

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(dot).frame(width: 8, height: 8)
            Text(name.isEmpty ? s.t("dev.choose") : s.deviceLabel(name))
                .font(BrandType.labelLarge)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: 180, alignment: .leading)
                .fixedSize(horizontal: true, vertical: false)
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
