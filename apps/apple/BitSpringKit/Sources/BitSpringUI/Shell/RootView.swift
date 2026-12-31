import BitSpringModel
import SwiftUI
#if os(iOS)
import AVFAudio
import UIKit
#elseif os(macOS)
import AppKit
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
        #if os(iOS)
        NavigationLook.apply()
        #endif
    }

    public var body: some View {
        let _ = BodyCounts.tick("RootView")
        let strings = model.strings
        let store = model.store
        #if os(macOS)
        // The Mac's own window (the design's), the iPhone's tab view below.
        let shell = MacShell()
        #else
        let shell = Shell()
        #endif
        shell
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
            // Out of sight the system may end the app without a word (swiped away on the
            // iPhone): where listening stopped is kept to the second first.
            .onChange(of: scenePhase) { _, phase in
                if phase == .background { store.keepGoingAway() }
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
            .modifier(PlayerKeys(model: model))
            #endif
            .task(id: model.settings.string("language", UiLocale.auto)) {
                // (Not in the stand-in's demo: its language is for the screens only.)
                if model.demo == nil { SystemLanguage.follow(model.settings.string("language", UiLocale.auto)) }
            }
    }
}

/// What the system words itself is in the language the system picked for the app
/// (CFBundleLocalizations lists the UI's 24): on the Mac the standard menus (the app menu, File,
/// Edit, View, Window, Help), on both the back buttons (what VoiceOver says of them), the search
/// fields' Cancel, the document pickers. That is the UI's own language unless another one was
/// chosen in Settings › Language. For that case the choice becomes the app's own system language
/// (`AppleLanguages` in its defaults, as the system's per-app language setting writes it), which
/// the system uses from the next launch on; the UI's own words follow at once. (Relabelling the
/// Mac's standard items with the `menu.*` keys, as the Tauri app does, doesn't hold: SwiftUI puts
/// its own words back whenever it updates the menus; a back button of the app's own would lose
/// the system's swipe back.)
@MainActor
enum SystemLanguage {
    /// Whether `AppleLanguages` in the app's defaults was written here (and not by the user in
    /// the system's settings, whose choice is left alone).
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

/// The tabs: the system's tab view, a glass tab bar on the iPhone, a sidebar where there is room
/// for one (the Mac, and wherever the system offers it).
struct Shell: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    /// Which way the playing track last moved, for the screens that show the change.
    @State private var turn = TrackTurn()

    var body: some View {
        // (A tap on the tab already open takes it back to its start.)
        let selection = Binding(get: { model.tab }, set: { tab in
            if tab == model.tab { model.tabAgain(tab) } else { model.tab = tab }
        })
        if #available(iOS 18, macOS 15, *) {
            TabView(selection: selection) {
                ForEach(AppTab.phoneTabs, id: \.self) { tab in
                    Tab(value: tab) {
                        TabRoot(tab: tab)
                    } label: {
                        Label { Text(s.t(tab.labelKey)) } icon: { TabIcon(tab: tab) }
                    }
                }
            }
            .tabViewStyle(.sidebarAdaptable)
            .modifier(MiniPlayerAccessory())
            .environment(\.trackTurn, turn)
            // A change seen: the next one comes forward unless a key says otherwise.
            .onChange(of: model.store.now?.rev) { turn.heading(1) }
        } else {
            TabView(selection: selection) {
                ForEach(AppTab.phoneTabs, id: \.self) { tab in
                    TabRoot(tab: tab)
                        .tabItem { Label(s.t(tab.labelKey), systemImage: tab.symbol) }
                        .tag(tab)
                }
            }
        }
    }
}

/// A tab's icon: the design's thin-stroke drawing as a template image (the tab bar takes
/// pictures), the system's symbol on the Mac.
private struct TabIcon: View {
    let tab: AppTab

    var body: some View {
        #if os(iOS)
        Image(uiImage: TabIcons.image(tab))
        #else
        Image(systemName: tab.symbol)
        #endif
    }
}

#if os(iOS)
/// The design's icons as template pictures, drawn once: the tab bar's, and the header's (bars
/// take pictures: a drawn view in a toolbar item kept the window's layout from following the Duo
/// unfolding).
@MainActor
enum TabIcons {
    private static var made: [String: UIImage] = [:]

    static func image(_ tab: AppTab) -> UIImage {
        image(DesignIcon.tab(tab), key: "tab.\(tab.rawValue)", side: 22)
    }

    static func image(_ layers: [DesignIcon.Layer], key: String, side: CGFloat, box: CGFloat = 20) -> UIImage {
        if let done = made[key] { return done }
        let image = DesignIcon.image(layers, side: side, box: box)
        made[key] = image
        return image
    }
}

/// The navigation bars' titles in the design's type: the large title in Barlow Semi Condensed
/// 32 (design/mock iphone-library.html `.ltitle`), the inline one in Barlow 600, both growing
/// with Dynamic Type.
@MainActor
enum NavigationLook {
    static func apply() {
        let bar = UINavigationBar.appearance()
        let colour = UIColor(red: 0xE8 / 255, green: 0xED / 255, blue: 0xEA / 255, alpha: 1)
        if let large = UIFont(name: "BarlowSemiCondensed-SemiBold", size: 32) {
            bar.largeTitleTextAttributes = [.font: UIFontMetrics(forTextStyle: .largeTitle).scaledFont(for: large), .foregroundColor: colour]
        }
        if let inline = UIFont(name: "Barlow-SemiBold", size: 17) {
            bar.titleTextAttributes = [.font: UIFontMetrics(forTextStyle: .headline).scaledFont(for: inline), .foregroundColor: colour]
        }
    }
}
#endif

/// One tab: its screen in a navigation stack (for the toolbar and the title), over the backdrop.
/// The library's stack holds its pages (an artist's, an album where there is no room beside the
/// lists); it learns here how much room it has.
struct TabRoot: View {
    let tab: AppTab
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        stack
        // (The library's album pages zoom out of their tiles: the space for it, round the stack.)
        .modifier(ZoomSpace())
        .onGeometry({ LibraryLayout.isWide($0.size) }) { wide in
            if tab == .library { model.libraryWide = wide }
        }
        .onGeometry({ $0.size.width.rounded() }) { width in
            if width > 0 { model.tabWidth = width }
        }
    }

    /// The tab's navigation: the library's pages, the network's folders, or none.
    @ViewBuilder private var stack: some View {
        if tab == .network {
            NavigationStack(path: model.networkPath) { root }
        } else {
            NavigationStack(path: tab == .library ? model.libraryPath : .constant([])) { root }
        }
    }

    private var root: some View {
        screen
            .navigationTitle(tab == .player ? "" : s.t(tab.labelKey))
            #if os(iOS)
            .navigationBarTitleDisplayMode(tab == .player ? .inline : .large)
            #endif
            .modifier(TabChrome(tab: tab))
    }

    @ViewBuilder private var screen: some View {
        switch tab {
        case .player: PlayerScreen()
        case .library, .streaming: LibraryScreen()
        case .network: NetworkScreen()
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
    /// The wordmark in the header (a tab's own page; a pushed one has its back key there).
    var wordmark = true
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// Where the screen wants the backdrop's glow (the play key's middle, in the window).
    @State private var glow: CGPoint?

    func body(content: Content) -> some View {
        #if os(macOS)
        // (The Mac's window draws the header, the mini player, the notices and the backdrop
        // once, round every page: MacShell.)
        content
        #else
        chrome(content)
        #endif
    }

    #if os(iOS)
    private func chrome(_ content: Content) -> some View {
        content
            .toolbar { HeaderItems(wordmark: wordmark) }
            // The content fading out under the mini player and the tab bar (design/mock
            // iphone-library.html `.pfade`: to the ground at 94 % by 55 % of 210 points).
            .overlay(alignment: .bottom) {
                if tab != .player, model.store.now != nil {
                    LinearGradient(stops: [.init(color: Palette.ground.opacity(0), location: 0), .init(color: Palette.ground.opacity(0.94), location: 0.55), .init(color: Palette.ground.opacity(0.94), location: 1)], startPoint: .top, endPoint: .bottom)
                        .frame(height: 210)
                        .ignoresSafeArea(edges: .bottom)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if tab != .player, !MiniPlayerAccessory.inTabBar(at: dynamicTypeSize), model.store.now != nil {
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
            // The signal's glow under the play key where a screen has one (the player), else low
            // on the screen, behind the mini player (design/mock `.ambient::after`).
            .onPreferenceChange(GlowAnchorKey.self) { glow = $0 }
            .background {
                Backdrop(picture: model.ambient, signal: model.store.signal, glow: glow)
                    .arrivesAtLaunch(0, .fade)
            }
            // After the first screen of a launch, nothing arrives that way again; the first
            // screen's parts arrive when the core has said what plays (or a moment has passed).
            .onAppear { Task { @MainActor in LaunchMoment.done = true } }
            .onChange(of: model.store.now != nil, initial: true) { _, playing in
                if playing { LaunchMoment.shared.go() }
            }
            .task {
                try? await Task.sleep(for: .milliseconds(600))
                LaunchMoment.shared.go()
            }
    }
    #endif
}

/// On the tabs other than the player, the playing track in the tab bar's own accessory slot
/// (iOS 26.1 and later); elsewhere ``TabRoot`` sets it above its screen's bottom edge.
struct MiniPlayerAccessory: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// The accessory slot is bounded by the tab bar. Larger text needs the flexible inset.
    static func inTabBar(at size: DynamicTypeSize) -> Bool {
        #if os(iOS)
        if #available(iOS 26.1, *) { return !size.isAccessibilitySize }
        #endif
        return false
    }

    func body(content: Content) -> some View {
        #if os(iOS)
        if #available(iOS 26.1, *) {
            content.tabViewBottomAccessory(isEnabled: Self.inTabBar(at: dynamicTypeSize) && model.tab != .player && model.store.now != nil) {
                AccessoryPlacementReader { MiniPlayer(placement: .accessory) }
            }
            // Playback's first start: the mini player rises into the tab bar.
            .animation(Motion.content, value: model.store.now == nil)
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
        case .sleep: SleepSheet()
        }
    }
}

#if os(macOS)
/// The web UI's keys (+page.svelte's onKey) that aren't in the menus: → and ← move 10 seconds;
/// L the lyrics (and the player), F the heart, S shuffle, R repeat, by the letter or by the key's
/// place (any keyboard layout), never while typing, with a modifier, held down, or while a sheet
/// or a blind test has the keys. (Space, ⌘→ and ⌘← are the Playback menu's own: see
/// ``PlayerCommands``.)
struct PlayerKeys: ViewModifier {
    let model: AppModel
    private var store: PlayerStore { model.store }

    func body(content: Content) -> some View {
        content
            .background(LetterKeys(model: model))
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

#if os(macOS)
/// The letter keys, from the window's events (a focused list or grid would take them first).
private struct LetterKeys: NSViewRepresentable {
    let model: AppModel

    final class Coordinator {
        var monitor: Any?
        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let model = model
        let view = NSView()
        context.coordinator.monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak view] event in
            guard let window = view?.window, event.window === window,
                  event.modifierFlags.intersection([.command, .control, .option]).isEmpty, !event.isARepeat,
                  !(window.firstResponder is NSTextView), window.attachedSheet == nil
            else { return event }
            let chars = (event.charactersIgnoringModifiers ?? "").lowercased()
            // A Latin letter as typed; any other by the key's place (L 37, F 3, S 1, R 15).
            let latin = chars.count == 1 && chars.unicodeScalars.allSatisfy { ("a"..."z").contains($0) }
            let letter: Character? = latin ? chars.first : [37: "l", 3: "f", 1: "s", 15: "r"][event.keyCode]
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let letter, model.abx.request == nil, model.sheet == nil else { return false }
                return LetterKeys.press(letter, model)
            }
            return handled ? nil : event
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    @MainActor
    static func press(_ letter: Character, _ model: AppModel) -> Bool {
        let store = model.store
        switch letter {
        case "l":
            guard store.now != nil, !store.testing else { return false }
            model.settings.put("lyrics", !model.settings.bool("lyrics", false))
            model.tab = .player
        case "f":
            guard store.canMark else { return false }
            store.toggleFavorite()
        case "s":
            store.toggleShuffle()
        case "r":
            store.cycleRepeat()
        default:
            return false
        }
        return true
    }
}
#endif
