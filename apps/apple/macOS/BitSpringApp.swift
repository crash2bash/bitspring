import AppKit
import BitSpringCore
import BitSpringUI
import SwiftUI

/// The Mac app: starts the core (or the stand-in) and shows the shared root view in one window,
/// its title bar merged with the content. The system's Now Playing controls are the core's own
/// (apple_media.rs): nothing here touches them.
@main
struct BitSpringApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    private let started: AppStart.Started

    init() {
        started = AppStart.start()
        if case .ready(_, let backend?) = started {
            // Playback stops and the DAC goes back to the system when the app ends.
            NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
                backend.shutdown()
            }
        }
    }

    var body: some Scene {
        Window("BitSpring", id: "main") {
            Group {
                switch started {
                case .ready(let model, _): RootView(model: model)
                case .failed(let message): StartFailed(message: message)
                }
            }
            .frame(minWidth: 860, minHeight: 600)
        }
        .defaultSize(width: 1120, height: 740)
        .windowResizability(.contentMinSize)
        .windowToolbarStyle(.unified(showsTitle: false))
    }
}

/// One window: closing it quits the app, as the Tauri app does.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}
