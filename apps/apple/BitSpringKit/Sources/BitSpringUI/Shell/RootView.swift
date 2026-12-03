import BitSpringModel
import SwiftUI
#if os(iOS)
import AVFAudio
#endif

extension Strings {
    /// English from the app's dictionaries: what a view sees before the shell sets the language.
    static let fallback = Strings(locale: .english, dictionaries: Dictionaries.locate())
}

extension EnvironmentValues {
    /// The UI language the screens translate with (the shell's ``AppModel/strings``).
    @Entry public var strings: Strings = .fallback
}

/// The whole app in a window: the language and its direction, the signal's colours, the tabs,
/// the sheets, and the player kept current while the window can be seen. The same on the Mac
/// and the iPhone; the arrangement of each screen follows the space it is given.
public struct RootView: View {
    @Bindable private var model: AppModel
    @Environment(\.scenePhase) private var scenePhase

    public init(model: AppModel) {
        self.model = model
        BrandFonts.register()
    }

    public var body: some View {
        let strings = model.strings
        let store = model.store
        Shell()
            // The picker, the rule editor, the tag editor and the playlists' panels: from any tab.
            .modifier(LibrarySheets())
            // (A blind test asked for from the processing sheet starts once it has gone.)
            .sheet(item: $model.sheet, onDismiss: { model.startPendingAbx() }) { sheet in
                SheetContent(sheet: sheet)
                    .environment(model)
                    .environment(\.strings, strings)
                    .environment(\.live, LiveColors(store.signal))
                    .environment(\.layoutDirection, strings.locale.rtl ? .rightToLeft : .leftToRight)
                    .environment(\.locale, strings.systemLocale)
            }
            .environment(model)
            .environment(\.strings, strings)
            .environment(\.live, LiveColors(store.signal))
            .environment(\.layoutDirection, strings.locale.rtl ? .rightToLeft : .leftToRight)
            .environment(\.locale, strings.systemLocale)
            .tint(Palette.porcelain)
            .preferredColorScheme(.dark)
            // The core is asked for its state on a timer only while the window can be seen
            // (an inactive Mac window still can); its events come either way.
            .task(id: scenePhase == .background) {
                guard scenePhase != .background else { return }
                async let player: Void = store.whileVisible()
                async let library: Void = model.library.whileVisible()
                _ = await (player, library)
            }
            // The library's order of names and its untagged artist follow the UI language.
            .task(id: strings.locale.code) { model.library.setLanguage(strings) }
            .task(id: store.now?.cover) { await model.showCover(store.now?.cover) }
            // The headphone hint: asked of the core whenever the output it could be for changes.
            .task(id: store.eqHintFor?.key) { await store.askEqHint() }
            .modifier(FileOpening(model: model))
            #if os(iOS)
            // A call or another app took the audio during a blind test: the test holds where it
            // is, paused (its timer would otherwise start the music over into a silent output).
            .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { note in
                let began = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init) == .began
                if began, model.abx.request != nil { model.abx.setPaused(true) }
            }
            #endif
            #if os(macOS)
            .modifier(PlayerKeys(store: store))
            .task(id: model.settings.string("language", UiLocale.auto)) {
                // (Not in the stand-in's demo: its language is for the screens only.)
                if model.demo == nil { MenuLanguage.follow(model.settings.string("language", UiLocale.auto)) }
            }
            #endif
    }
}

/// The tabs: the system's tab view, a glass tab bar on the iPhone, a sidebar where there is room
/// for one (the Mac, and wherever the system offers it).
struct Shell: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        @Bindable var model = model
        if #available(iOS 18, macOS 15, *) {
            TabView(selection: $model.tab) {
                ForEach(AppTab.allCases, id: \.self) { tab in
                    Tab(s.t(tab.labelKey), systemImage: tab.symbol, value: tab) {
                        TabRoot(tab: tab)
                    }
                }
            }
            .tabViewStyle(.sidebarAdaptable)
            .modifier(MiniPlayerAccessory())
        } else {
            TabView(selection: $model.tab) {
                ForEach(AppTab.allCases, id: \.self) { tab in
                    TabRoot(tab: tab)
                        .tabItem { Label(s.t(tab.labelKey), systemImage: tab.symbol) }
                        .tag(tab)
                }
            }
        }
    }
}

/// One tab: its screen in a navigation stack (for the toolbar and the title), over the backdrop.
/// The library's stack holds its pages (an artist's, an album where there is no room beside the
/// lists); it learns here how much room it has.
struct TabRoot: View {
    let tab: AppTab
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        NavigationStack(path: tab == .library ? model.libraryPath : .constant([])) {
            screen
                .navigationTitle(tab == .player ? "" : s.t(tab.labelKey))
                #if os(iOS)
                .navigationBarTitleDisplayMode(tab == .player ? .inline : .large)
                #endif
                .modifier(TabChrome(tab: tab))
        }
        .onGeometry({ LibraryLayout.isWide($0.size) }) { wide in
            if tab == .library { model.libraryWide = wide }
        }
    }

    @ViewBuilder private var screen: some View {
        switch tab {
        case .player: PlayerScreen()
        case .library: LibraryScreen()
        case .eq: EqualizerScreen()
        case .queue: QueueScreen()
        }
    }
}

/// What every page of a tab has (its root, and the library's pushed pages): the header in the
/// toolbar, the mini player over the bottom edge where the tab bar has no slot for it, and the
/// backdrop.
struct TabChrome: ViewModifier {
    let tab: AppTab
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content
            .toolbar { HeaderItems() }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if tab != .player, !MiniPlayerAccessory.inTabBar, model.store.now != nil {
                    MiniPlayer(placement: .inset)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 8)
                }
            }
            // Over the screen's bottom, as the web UI's notices float: the screen keeps its
            // arrangement (a notice taking room from the player would make it wide and short).
            .overlay(alignment: .bottom) {
                Notices()
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
            }
            .background { Backdrop(picture: model.ambient, signal: model.store.signal) }
    }
}

/// On the tabs other than the player, the playing track in the tab bar's own accessory slot
/// (iOS 26.1 and later); elsewhere ``TabRoot`` sets it above its screen's bottom edge.
struct MiniPlayerAccessory: ViewModifier {
    @Environment(AppModel.self) private var model

    /// The tab bar has the accessory slot to put it in.
    static var inTabBar: Bool {
        #if os(iOS)
        if #available(iOS 26.1, *) { return true }
        #endif
        return false
    }

    func body(content: Content) -> some View {
        #if os(iOS)
        if #available(iOS 26.1, *) {
            content.tabViewBottomAccessory(isEnabled: model.tab != .player && model.store.now != nil) {
                AccessoryPlacementReader { MiniPlayer(placement: .accessory) }
            }
        } else {
            content
        }
        #else
        content
        #endif
    }
}

/// The header's sheets, each with its own navigation for its title and close button.
struct SheetContent: View {
    let sheet: AppSheet

    var body: some View {
        switch sheet {
        case .output: OutputSheet()
        case .enhancers: EnhancersSheet()
        case .settings: SettingsSheet()
        case .folders: FoldersSheet()
        }
    }
}

#if os(macOS)
/// The web UI's keys (+page.svelte's onKey) that aren't in the menus: → and ← move 10 seconds.
/// (Space, ⌘→ and ⌘← are the Playback menu's own: see ``PlayerCommands``.)
struct PlayerKeys: ViewModifier {
    let store: PlayerStore

    func body(content: Content) -> some View {
        content
            .focusable()
            .focusEffectDisabled()
            .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
                guard press.modifiers.isEmpty, store.status.active, !store.inBlindTest else { return .ignored }
                let forward = press.key == .rightArrow
                let at = store.position()
                store.seek(forward ? min(at + 10, store.status.duration) : max(at - 10, 0))
                return .handled
            }
    }
}
#endif
