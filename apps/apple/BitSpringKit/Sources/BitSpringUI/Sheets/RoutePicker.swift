#if os(iOS)
import AVKit
import BitSpringModel
import SwiftUI

/// "Choose an output", under the iPhone's one output: the system's own picker (Control Center's
/// list: the speaker, Bluetooth, AirPlay). iOS has no other way to choose where an app's sound
/// goes; the route it then changes to comes back as any other (`PlayerStore`'s `outputs`).
struct RoutePickerRow: View {
    @Environment(\.strings) private var s
    @State private var taps = 0

    var body: some View {
        let title = s.t("dev.choose")
        HStack(spacing: 14) {
            Text(title)
                .font(BrandType.bodyLarge)
                .foregroundStyle(Palette.on)
                .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture { taps += 1 }
                // (The picker's button says it, and opens it by itself.)
                .accessibilityHidden(true)
            RoutePicker(label: title, taps: taps)
                .frame(width: 44, height: 44)
        }
    }
}

/// The system's button. A tap elsewhere in its row (`taps` moved) presses it too.
private struct RoutePicker: UIViewRepresentable {
    let label: String
    let taps: Int

    final class Coordinator {
        var taps = 0
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.prioritizesVideoDevices = false
        view.tintColor = UIColor(Palette.mist)
        // (Brass and violet are the signal's.)
        view.activeTintColor = UIColor(Palette.on)
        return view
    }

    func updateUIView(_ view: AVRoutePickerView, context: Context) {
        let button = view.subviews.lazy.compactMap { $0 as? UIButton }.first
        button?.accessibilityLabel = label
        guard context.coordinator.taps != taps else { return }
        context.coordinator.taps = taps
        button?.sendActions(for: .touchUpInside)
    }
}
#endif
