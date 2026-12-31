#if os(macOS)
import AppKit
import BitSpringModel
import SwiftUI

/// The Mac's menus: File › Add files… (⌘O) and a Playback menu with the player's keys (Space,
/// ⌘→, ⌘←, shuffle, repeat, the heart) and the sleep timer, in the UI's language. The system's
/// media keys and Now Playing are the core's own (apple_media.rs): nothing here touches them.
public struct PlayerCommands: Commands {
    let model: AppModel

    public init(model: AppModel) {
        self.model = model
    }

    public var body: some Commands {
        let s = model.strings
        let store = model.store
        // (A blind test has the player and the keys: nothing here while it is open.)
        let test = store.inBlindTest
        CommandGroup(replacing: .newItem) {
            Button(s.t("common.addFiles") + "…") { model.openFiles() }
                .keyboardShortcut("o")
                .disabled(test)
        }
        CommandMenu(s.t("settings.playback")) {
            Button(s.t(store.playing ? "common.pause" : "common.play")) {
                // Space typed into a text field (the library's search) is a space, not the
                // play key: the menu's shortcut reaches the menu before the field.
                if !MacStreamingLogin.shared.forwardShortcut(), !TypingSpace.forward() { store.togglePause() }
            }
                .keyboardShortcut(.space, modifiers: [])
                .disabled(test || store.loading || (store.now == nil && store.queue.isEmpty))
            Button(s.t("common.next")) {
                if !MacStreamingLogin.shared.forwardShortcut() { store.next() }
            }
                .keyboardShortcut(.rightArrow, modifiers: .command)
                .disabled(test || store.testing || !store.canNext)
            Button(s.t("common.prev")) {
                if !MacStreamingLogin.shared.forwardShortcut() { store.previous() }
            }
                .keyboardShortcut(.leftArrow, modifiers: .command)
                .disabled(test || store.testing || store.now == nil)
            Divider()
            Toggle(s.t("common.shuffle"), isOn: Binding(get: { store.shuffle }, set: { _ in store.toggleShuffle() }))
                .disabled(test)
            // Says how it stands now; choosing it moves it on (off → whole queue → one track).
            Button(s.t("repeat.\(store.repeatMode)")) { store.cycleRepeat() }
                .disabled(test)
            Divider()
            Button(s.t(store.isFavorite ? "fav.remove" : "fav.add")) { store.toggleFavorite() }
                .disabled(!store.canMark)
            Divider()
            // (Its key's choices. No time left here: a menu isn't made again as it runs.)
            Menu(s.t("sleep.title")) {
                ForEach(SleepTimer.minutes, id: \.self) { n in
                    Button(s.t("sleep.minutes", ["n": s.num(n)])) { store.sleepIn(n) }
                }
                Divider()
                let atTrackEnd = store.sleep != nil && store.sleep?.endsAt == nil
                Toggle(s.t("sleep.track"), isOn: Binding(get: { atTrackEnd }, set: { on in
                    if on { store.sleepAfterTrack() } else { store.sleepOff() }
                }))
                .disabled(!store.canSleepAfterTrack && !atTrackEnd)
                Divider()
                Button(s.t("sleep.off")) { store.sleepOff() }
                    .disabled(store.sleep == nil)
            }
            .disabled(test || store.testing)
        }
    }
}

/// Space pressed while a text field is being typed in: handed to the field. A key equivalent
/// without modifiers goes to the menu first, so without this Space in the library's search
/// would pause the music and never reach the field.
@MainActor
enum TypingSpace {
    /// Whether this was Space typed into an editable text field (now typed there).
    static func forward() -> Bool {
        guard let event = NSApp.currentEvent, event.type == .keyDown, event.charactersIgnoringModifiers == " ",
              let editor = NSApp.keyWindow?.firstResponder as? NSTextView, editor.isEditable
        else { return false }
        editor.insertText(" ", replacementRange: editor.selectedRange())
        return true
    }
}
#endif
