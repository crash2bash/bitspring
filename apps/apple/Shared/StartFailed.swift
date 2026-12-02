import SwiftUI

/// The core didn't start: what it said, instead of a player that can't play.
struct StartFailed: View {
    let message: String

    var body: some View {
        ContentUnavailableView("BitSpring", systemImage: "exclamationmark.triangle", description: Text(message))
            .preferredColorScheme(.dark)
    }
}
