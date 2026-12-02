#if os(macOS)
import AppKit
import BitSpringModel
import SwiftUI

/// The Mac's menus: File › Add files… (⌘O) and a Playback menu with the player's keys (Space,
/// ⌘→, ⌘←, shuffle, repeat, the heart), in the UI's language. The system's media keys and Now
/// Playing are the core's own (apple_media.rs): nothing here touches them.
public struct PlayerCommands: Commands {
    let model: AppModel

    public init(model: AppModel) {
        self.model = model
    }

    public var body: some Commands {
        let s = model.strings
        let store = model.store
        CommandGroup(replacing: .newItem) {
            Button(s.t("common.addFiles") + "…") { model.openFiles() }
                .keyboardShortcut("o")
        }
        CommandMenu(s.t("settings.playback")) {
            Button(s.t(store.playing ? "common.pause" : "common.play")) { store.togglePause() }
                .keyboardShortcut(.space, modifiers: [])
                .disabled(store.now == nil && store.queue.isEmpty)
            Button(s.t("common.next")) { store.next() }
                .keyboardShortcut(.rightArrow, modifiers: .command)
                .disabled(!store.canNext)
            Button(s.t("common.prev")) { store.previous() }
                .keyboardShortcut(.leftArrow, modifiers: .command)
                .disabled(store.now == nil)
            Divider()
            Toggle(s.t("common.shuffle"), isOn: Binding(get: { store.shuffle }, set: { _ in store.toggleShuffle() }))
            // Says how it stands now; choosing it moves it on (off → whole queue → one track).
            Button(s.t("repeat.\(store.repeatMode)")) { store.cycleRepeat() }
            Divider()
            Button(s.t(store.isFavorite ? "fav.remove" : "fav.add")) { store.toggleFavorite() }
                .disabled(!store.canMark)
        }
    }
}

/// The standard menus' items (the app menu, Edit, View, Window) in the UI's language, from the
/// shared translations' `menu.*` keys, as the Tauri app's menu has them (`set_menu_labels`).
/// The system words them in the system's language for the app; the UI's own language may be
/// another one (Settings › Language). Items are found by what they do, not by their words.
@MainActor
final class MenuRelabel {
    static let shared = MenuRelabel()
    private var strings: Strings?
    private var observer: (any NSObjectProtocol)?

    /// Relabel now, and again whenever the system rebuilds the menu bar.
    func apply(_ strings: Strings) {
        self.strings = strings
        if observer == nil {
            observer = NotificationCenter.default.addObserver(forName: NSMenu.didAddItemNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { MenuRelabel.shared.scheduleRelabel() }
            }
        }
        scheduleRelabel()
    }

    private var scheduled = false

    private func scheduleRelabel() {
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                self.scheduled = false
                self.relabel()
            }
        }
    }

    private func relabel() {
        guard let s = strings, let bar = NSApp.mainMenu else { return }
        let app = "BitSpring"
        let items: [String: String] = [
            "orderFrontStandardAboutPanel:": s.t("menu.about", ["app": app]),
            "hide:": s.t("menu.hide", ["app": app]),
            "hideOtherApplications:": s.t("menu.hideOthers"),
            "unhideAllApplications:": s.t("menu.showAll"),
            "terminate:": s.t("menu.quit", ["app": app]),
            "undo:": s.t("menu.undo"),
            "redo:": s.t("menu.redo"),
            "cut:": s.t("menu.cut"),
            "copy:": s.t("menu.copy"),
            "paste:": s.t("menu.paste"),
            "selectAll:": s.t("menu.selectAll"),
            "toggleFullScreen:": s.t("menu.fullscreen"),
            "performMiniaturize:": s.t("menu.minimize"),
            "performZoom:": s.t("menu.zoom"),
            "performClose:": s.t("menu.close"),
        ]
        for top in bar.items {
            guard let menu = top.submenu else { continue }
            var actions: Set<String> = []
            for item in menu.items {
                guard let action = item.action else { continue }
                let name = NSStringFromSelector(action)
                actions.insert(name)
                if let label = items[name], item.title != label { item.title = label }
            }
            // The menus themselves, known by what is in them.
            let title: String? =
                if menu == NSApp.windowsMenu || actions.contains("performMiniaturize:") { s.t("menu.window") }
                else if actions.contains("copy:") || actions.contains("paste:") { s.t("menu.edit") }
                else if actions.contains("toggleFullScreen:") || actions.contains("toggleSidebar:") { s.t("menu.view") }
                else { nil }
            if let title, menu.title != title {
                menu.title = title
                top.title = title
            }
        }
    }
}
#endif
