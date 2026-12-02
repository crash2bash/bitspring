import BitSpringCore
import BitSpringUI
import SwiftUI
import UIKit

/// The iPhone app: starts the core (or the stand-in) and shows the shared root view. The audio
/// session and the system's Now Playing controls are the core's own (crates/engine/src/ios_out.rs,
/// apple_media.rs): nothing here touches them.
@main
struct BitSpringApp: App {
    private let started: AppStart.Started

    init() {
        started = AppStart.start()
        if case .ready(_, let backend?) = started {
            // Playback stops and the DAC goes back to the system when the app ends.
            NotificationCenter.default.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { _ in
                backend.shutdown()
            }
        }
    }

    var body: some Scene {
        WindowGroup {
            switch started {
            case .ready(let model, _): RootView(model: model)
            case .failed(let message): StartFailed(message: message)
            }
        }
    }
}
