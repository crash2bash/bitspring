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
        #if DEBUG
        if let prefix = UserDefaults.standard.string(forKey: "snapshot") { WindowSnapshot.start(to: prefix) }
        #endif
        if case .ready(let model, let backend) = started {
            // Files Finder hands the app (Open With, a drop on the Dock icon, `open -a`).
            AppDelegate.receive { model.handOver($0) }
            // Playback stops and the DAC goes back to the system when the app ends.
            if let backend {
                NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
                    backend.shutdown()
                }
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
        }
        .defaultSize(width: 1120, height: 740)
        // (860 × 600 at least: set on the window itself, which its header covers whole.)
        // The content under a see-through title bar, the traffic lights over its own header (as
        // the Tauri app's `titleBarStyle: Overlay`): no toolbar.
        .windowStyle(.hiddenTitleBar)
        .commands {
            if case .ready(let model, _) = started { PlayerCommands(model: model) }
        }
    }
}

/// One window: closing it quits the app, as the Tauri app does. Files Finder hands over go to
/// the player (kept until it is there: they may come before the app has finished starting).
final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor private static var handler: (([URL]) -> Void)?
    @MainActor private static var waiting: [URL] = []

    @MainActor static func receive(_ handler: @escaping ([URL]) -> Void) {
        self.handler = handler
        if !waiting.isEmpty {
            handler(waiting)
            waiting = []
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated {
            if let handler = Self.handler {
                handler(urls)
            } else {
                Self.waiting += urls
            }
        }
    }
}
