import Foundation

// The library's tabs as the listener sets them (Settings, Library tabs; Android's LibTabs.kt,
// rule for rule): in their order, each shown or hidden. Kept as `lib.tabs`, a list of the views'
// names in that order, a hidden one written "-name": ["albums", "folders", "-artists", …]. Part
// of `ui-settings.json`, so a settings backup carries it.

/// One of the library's tabs: its view, and whether the tab row shows it.
public struct LibTab: Sendable, Hashable, Identifiable {
    public let view: LibView
    public var shown: Bool

    public init(_ view: LibView, shown: Bool = true) {
        self.view = view
        self.shown = shown
    }

    public var id: LibView { view }
}

/// The tabs a stored list makes: every view once, in the stored order (names not known are left
/// out, a view stored twice counts where it is first), the views it doesn't name after it, shown
/// (a section added in a later version). At least one shows: a list hiding all shows the first.
public func libTabs(_ stored: [String]) -> [LibTab] {
    var tabs: [LibTab] = []
    for name in stored {
        let hidden = name.hasPrefix("-")
        guard let view = LibView(rawValue: hidden ? String(name.dropFirst()) : name), !tabs.contains(where: { $0.view == view }) else { continue }
        tabs.append(LibTab(view, shown: !hidden))
    }
    for view in LibView.allCases where !tabs.contains(where: { $0.view == view }) { tabs.append(LibTab(view)) }
    if !tabs.contains(where: \.shown) { tabs[0].shown = true }
    return tabs
}

extension [LibTab] {
    /// As they are stored (see ``libTabs(_:)``).
    public var stored: [String] { map { $0.shown ? $0.view.rawValue : "-\($0.view.rawValue)" } }

    public func shows(_ view: LibView) -> Bool { contains { $0.view == view && $0.shown } }

    /// The tabs the row shows, in order: those shown, and `current` where it stands among them
    /// when it is hidden (the library went there from elsewhere: an album's artist, "Show in
    /// Folders", the player's "go to"). It goes from the row once another tab is picked.
    public func row(current: LibView) -> [LibView] { filter { $0.shown || $0.view == current }.map(\.view) }

    /// With `view` shown or hidden; the last one shown stays.
    public func showing(_ view: LibView, _ shown: Bool) -> [LibTab] {
        if !shown && filter(\.shown).count <= 1 { return self }
        return map { $0.view == view ? LibTab(view, shown: shown) : $0 }
    }

    /// With `view` moved `by` places (-1: up), as far as the list goes.
    public func moving(_ view: LibView, by: Int) -> [LibTab] {
        guard let from = firstIndex(where: { $0.view == view }) else { return self }
        var out = self
        out.insert(out.remove(at: from), at: Swift.min(Swift.max(from + by, 0), count - 1))
        return out
    }

    /// The section the library opens on: the one `kept` from last time while its tab is shown,
    /// else the first tab shown.
    public func opening(_ kept: LibView?) -> LibView {
        if let kept, shows(kept) { return kept }
        return first { $0.shown }?.view ?? .albums
    }
}

extension UiSettings {
    /// The library's tabs, as set.
    public var libraryTabs: [LibTab] {
        get { libTabs(stringList("lib.tabs")) }
        set { put("lib.tabs", newValue.stored) }
    }
}
