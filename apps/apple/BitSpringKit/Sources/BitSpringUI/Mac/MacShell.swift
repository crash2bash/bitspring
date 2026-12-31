#if os(macOS)
import AppKit
import BitSpringModel
import SwiftUI

/// The Mac's window (design/mock/mac-player.html over the web UI's glass look): the header
/// across the top (its own tab pills switch the screen: no system tab view, sidebar or
/// toolbar), the screen under it, the mini player floating over the foot of the Library and the
/// Equalizer (with the queue in a popover), all over the backdrop made from the playing cover.
/// In the Queue beside layout (``MacLayout``) the queue's pane stands at the leading side under
/// the header on every tab, the screen and the mini player beside it.
struct MacShell: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The backdrop picture, made for the window's size from the playing cover.
    @State private var ambient: CGImage?
    /// Where the glow under the record's keys stands (the player says).
    @State private var glow: CGPoint?
    /// The popovers (Enhancers and the output under the header, the sleep timer).
    @State private var popovers = MacPopovers()
    /// The tab the last update showed: the mini player rises into place where playback starts,
    /// and only fades where a tab changes.
    @State private var shownTab: AppTab?
    /// The table row under the pointer (``MacRowHover``), for the pages' tables.
    @State private var rowHover = MacRowHover()

    var body: some View {
        GeometryReader { geo in
            let viewport = WebViewport(width: geo.size.width, height: geo.size.height)
            let side = beside(viewport)
            ZStack(alignment: .topLeading) {
                WebBackdropLayers(picture: ambient, signal: model.store.signal, glow: onPlayer ? glow : nil)
                VStack(spacing: 0) {
                    MacHeader()
                    HStack(spacing: 0) {
                        if side {
                            MacQueueSide()
                                .frame(width: sideWidth(viewport))
                                .padding(.leading, 10)
                                .padding(.bottom, 10)
                                .transition(.opacity.combined(with: .offset(x: reduceMotion ? 0 : -24)))
                        }
                        // (Beside the pane the screen lays itself out for the width it has, as the
                        // web UI's media queries would in a window that wide.)
                        screen(side: side)
                            .environment(\.macRowHover, rowHover)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            // The page fades out under the mini player into the backdrop, whatever
                            // its colours (a ground laid over it stood out as a dark band).
                            .mask { MiniFade(on: mini) }
                            .environment(\.webViewport, side ? WebViewport(width: max(0, viewport.width - 10 - sideWidth(viewport)), height: viewport.height) : viewport)
                    }
                }
                // The mini player floats over the foot of the Library and the Equalizer, the page
                // fading out under it (mac-library.html `.mini`, `.fade`).
                if mini {
                    ZStack(alignment: .bottom) {
                        MacMiniPlayer()
                            .frame(maxWidth: 1500)
                            .padding(.leading, 44 + (side ? 10 + sideWidth(viewport) : 0))
                            .padding(.trailing, 36)
                            .padding(.bottom, 18)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .transition(shownTab == model.tab && !reduceMotion ? .opacity.combined(with: .offset(y: 24)) : .opacity)
                }
                // Over the screen's bottom (over the mini player where it floats), as the web
                // UI's notices float.
                Notices()
                    .padding(.horizontal, 12)
                    .padding(.bottom, mini ? 18 + 62 + 10 : 8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            }
            .animation(MacMotion.or(Motion.content, reduceMotion), value: mini)
            .animation(MacMotion.or(Motion.content, reduceMotion), value: side)
            .environment(\.webViewport, viewport)
            .environment(\.macPopovers, popovers)
            .onPreferenceChange(RecordGlowKey.self) { at in glow = at }
            .task(id: AmbientKey(cover: model.cover.map(ObjectIdentifier.init), width: (geo.size.width / 40).rounded(), height: (geo.size.height / 40).rounded())) {
                await makeAmbient(for: geo.size)
            }
        }
        .coordinateSpace(.named(MacShell.space))
        .onChange(of: model.tab, initial: true) { _, tab in shownTab = tab }
        // The launch's moment is played once; what comes later is simply there.
        .task {
            try? await Task.sleep(for: .seconds(MacMotion.launchSpan + 0.2))
            MacLaunch.played = true
        }
        // The processing, the output and the sleep timer are popovers at their keys on the Mac:
        // asked for as a sheet (`-sheet enhancers`, a debug path), they open there instead.
        .onChange(of: model.sheet, initial: true) { _, sheet in
            switch sheet {
            case .enhancers?:
                model.sheet = nil
                popovers.open = .enhancers
            case .output?:
                model.sheet = nil
                popovers.open = .output
            case .sleep?:
                model.sheet = nil
                // (Its key is on the player.)
                model.tab = .player
                popovers.open = .sleep
            case .settings?:
                model.sheet = nil
                popovers.settings = true
            default:
                break
            }
        }
        .ignoresSafeArea()
        .background(WindowSetup())
        .macStreamingLogin(model.streaming)
        .sheet(isPresented: $popovers.settings) {
            MacSettingsSheet()
                .popoverEnvironment(model, model.strings, popovers)
        }
    }

    /// The window's own coordinates (the backdrop's glow is placed in them).
    static let space = "bitspring.window"

    private var onPlayer: Bool { [.player, .queue].contains(model.tab) }

    /// The Queue beside layout is chosen and the window is wide enough for it: under
    /// ``besideFrom`` the pages beside the pane would be cramped (an album's titles squeezed to
    /// nothing, the equalizer's band rows over the presets), so the window is laid out as Large
    /// cover, the queue in the mini player's popover, until it is wider again.
    private func beside(_ viewport: WebViewport) -> Bool {
        MacLayout.current(model.settings) == .side && viewport.width >= Self.besideFrom
    }

    /// The narrowest window with the queue's pane beside the page.
    static let besideFrom: CGFloat = 1100

    /// The queue's pane: 250 wide, 220 in a narrow window (the Tauri app's sidebar).
    private func sideWidth(_ viewport: WebViewport) -> CGFloat { viewport.narrow ? 220 : 250 }

    /// The mini player shows: something plays, and the screen isn't Now Playing.
    private var mini: Bool { model.store.now != nil && !onPlayer }

    @ViewBuilder private func screen(side: Bool) -> some View {
        Group {
            switch model.tab {
            case .player, .queue:
                if side { MacNowPlayingSide() } else { MacNowPlaying() }
            case .library: MacLibrary()
            case .streaming:
                if model.streaming.available { MacStreaming() } else { MacLibrary() }
            case .network: MacNetwork()
            case .eq: MacEqualizer()
            }
        }
        // A new screen fades in as the last fades out blurring a little, never sliding
        // (``MacScreenChange``).
        .id(onPlayer ? AppTab.player : model.tab)
        .transition(MacScreenChange(reduceMotion: reduceMotion))
        .animation(MacMotion.or(Motion.content, reduceMotion), value: onPlayer ? AppTab.player : model.tab)
    }

    private struct AmbientKey: Hashable {
        let cover: ObjectIdentifier?
        let width: CGFloat
        let height: CGFloat
    }

    private func makeAmbient(for size: CGSize) async {
        guard let cover = model.cover else {
            ambient = nil
            return
        }
        // (A window being dragged larger: wait for it to rest.)
        if ambient != nil { try? await Task.sleep(for: .milliseconds(250)) }
        guard !Task.isCancelled else { return }
        let made = await Task.detached(priority: .userInitiated) { SendableImage(image: WebAmbient.picture(from: cover, window: size)) }.value
        guard !Task.isCancelled else { return }
        ambient = made.image
    }
}

/// How the Mac's window is laid out (Settings › Layout, `macLayout` in the UI's settings: kept on
/// this Mac only, as the web UI kept its look).
/// - `cover`: the large cover beside the signal card, the queue under the card (the default).
/// - `side`: the queue in a pane at the side on every tab, the cover small over the card and the
///   keys under it (the Tauri app's glass look).
enum MacLayout: String, CaseIterable {
    case cover, side

    static let key = "macLayout"

    @MainActor
    static func current(_ settings: UiSettings) -> MacLayout {
        MacLayout(rawValue: settings.string(key, MacLayout.cover.rawValue)) ?? .cover
    }
}

/// Where the player wants the backdrop's glow (in the window's coordinates).
struct RecordGlowKey: PreferenceKey {
    static let defaultValue: CGPoint? = nil
    static func reduce(value: inout CGPoint?, nextValue: () -> CGPoint?) {
        value = nextValue() ?? value
    }
}

private struct SendableImage: @unchecked Sendable {
    let image: CGImage?
}



// MARK: - The window

/// The window as the Tauri app's (`titleBarStyle: Overlay`, `hiddenTitle`): the content under a
/// see-through title bar, the traffic lights over the header, no toolbar. `-windowSize 1440x900`
/// (debug builds) sets its size at the start, for screenshots.
private struct WindowSetup: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            guard let window = view.window else { return }
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.styleMask.insert(.fullSizeContentView)
            // 860 × 600 at least, as the Tauri window (the whole window: its title bar is the header's).
            window.contentMinSize = NSSize(width: 860, height: 600)
            window.isMovableByWindowBackground = false
            window.backgroundColor = NSColor(srgbRed: 11 / 255, green: 18 / 255, blue: 23 / 255, alpha: 1)
            TrafficLights.follow(window)
            #if DEBUG
            if let size = UserDefaults.standard.string(forKey: "windowSize")?.split(separator: "x").compactMap({ Double($0) }), size.count == 2 {
                window.setContentSize(NSSize(width: size[0], height: size[1]))
                window.center()
            }
            #endif
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

/// The traffic lights in the header's middle (the design: 12-point lights 20 apart from 20 in,
/// centred on the 60-point header), as Tauri's `trafficLightPosition` places them: the title
/// bar's container made as tall as that, the buttons moved in it, again after every resize and
/// after full screen.
@MainActor
enum TrafficLights {
    static let centreX: CGFloat = 26
    static let centreY: CGFloat = 30
    private static var watched: Set<ObjectIdentifier> = []

    static func follow(_ window: NSWindow) {
        place(window)
        guard watched.insert(ObjectIdentifier(window)).inserted else { return }
        for name in [NSWindow.didResizeNotification, NSWindow.didEndLiveResizeNotification, NSWindow.didExitFullScreenNotification, NSWindow.didBecomeKeyNotification] {
            NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak window] _ in
                MainActor.assumeIsolated {
                    if let window { place(window) }
                }
            }
        }
    }

    static func place(_ window: NSWindow) {
        guard !window.styleMask.contains(.fullScreen),
              let close = window.standardWindowButton(.closeButton),
              let mini = window.standardWindowButton(.miniaturizeButton),
              let zoom = window.standardWindowButton(.zoomButton),
              let container = close.superview?.superview
        else { return }
        let h = close.frame.height
        let bar = centreY + h / 2
        var frame = container.frame
        frame.size.height = bar
        frame.origin.y = window.frame.height - bar
        container.frame = frame
        for (i, button) in [close, mini, zoom].enumerated() {
            button.setFrameOrigin(NSPoint(x: centreX + 20 * CGFloat(i) - button.frame.width / 2, y: 0))
        }
    }
}

/// Where the window can be dragged from (the web UI's `data-tauri-drag-region`: the header's
/// empty space and the wordmark); a double click there zooms or minimises it, as the system's
/// setting says for a title bar.
struct WindowDragArea: NSViewRepresentable {
    final class DragView: NSView {
        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            if event.clickCount == 2 {
                let action = UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") ?? "Maximize"
                if action == "Minimize" {
                    window.performMiniaturize(nil)
                } else if action != "None" {
                    window.performZoom(nil)
                }
                return
            }
            window.performDrag(with: event)
        }

        override var mouseDownCanMoveWindow: Bool { true }
    }

    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ nsView: DragView, context: Context) {}
}

// MARK: - The pointer

/// A view that knows whether the pointer is over it (the web UI's `:hover`).
struct Hovering<Content: View>: View {
    @ViewBuilder let content: (Bool) -> Content
    @State private var over = false

    var body: some View {
        content(over).onHover { over = $0 }
    }
}
#endif
