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
            output.visibilityPriority(.high)
            ToolbarSpacer(.fixed, placement: Self.placement)
            settings
        } else if #available(iOS 26, macOS 26, *) {
            enhancers
            ToolbarSpacer(.fixed, placement: Self.placement)
            output
            ToolbarSpacer(.fixed, placement: Self.placement)
            settings
        } else {
            enhancers
            output
            settings
        }
    }

    private var enhancers: some ToolbarContent {
        ToolbarItem(placement: Self.placement) {
            Button(s.t("enh.button")) { model.sheet = .enhancers }
                .font(BrandType.labelLarge)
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
