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

/// The standard menus (the app menu, File, Edit, View, Window, Help) are the system's, worded in
/// the language the system picked for the app (CFBundleLocalizations lists the UI's 24), which
/// is the UI's own unless another one was chosen in Settings › Language. For that case the
/// choice becomes the app's own system language (`AppleLanguages` in its defaults, as System
/// Settings › Language & Region › Applications sets it), which the system uses from the next
/// launch on; the Playback menu and Add files follow the UI's language at once. (Relabelling the
/// standard items with the `menu.*` keys, as the Tauri app does, doesn't hold: SwiftUI puts its
/// own words back whenever it updates the menus.)
@MainActor
enum MenuLanguage {
    /// Whether `AppleLanguages` in the app's defaults was written here (and not by the user in
    /// System Settings, whose choice is left alone).
    private static let written = "bitspring.appleLanguagesWritten"

    static func follow(_ preference: String) {
        let defaults = UserDefaults.standard
        if preference == UiLocale.auto {
            guard defaults.bool(forKey: written) else { return }
            defaults.removeObject(forKey: "AppleLanguages")
            defaults.removeObject(forKey: written)
        } else if let locale = UiLocale.all.first(where: { $0.code == preference }) {
            defaults.set([locale.tag], forKey: "AppleLanguages")
            defaults.set(true, forKey: written)
        }
    }
}
#endif
