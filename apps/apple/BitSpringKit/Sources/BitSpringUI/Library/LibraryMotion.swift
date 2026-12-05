import BitSpringModel
import SwiftUI

// How the library moves on the phone: the album's page zooming out of its tile (and back into
// it, by the back key or the system's back swipe, which the system drives), the playing row's
// level moving while music plays.

extension EnvironmentValues {
    /// The library's space for the zoom from a tile to its album (none on the Mac).
    @Entry var zoomSpace: Namespace.ID?
}

/// Gives the library's pages the space the zoom from a tile to its album happens in.
struct ZoomSpace: ViewModifier {
    @Namespace private var space

    func body(content: Content) -> some View {
        content.environment(\.zoomSpace, space)
    }
}

/// An album's tile: where its page zooms out of (iOS 18 and later; elsewhere the push).
struct ZoomSource: ViewModifier {
    let id: String
    @Environment(\.zoomSpace) private var space

    func body(content: Content) -> some View {
        #if os(iOS)
        if #available(iOS 18, *), let space {
            content.matchedTransitionSource(id: id, in: space) { source in
                source.clipShape(RoundedRectangle(cornerRadius: TileLook.corner, style: .continuous))
            }
        } else {
            content
        }
        #else
        content
        #endif
    }
}

/// An album's page pushed over the lists: it zooms out of its tile and, going back, into it
/// (the system's own transition, its back swipe reversing it under the finger).
struct ZoomDestination: ViewModifier {
    let id: String
    @Environment(\.zoomSpace) private var space

    func body(content: Content) -> some View {
        #if os(iOS)
        if #available(iOS 18, *), let space {
            content.navigationTransition(.zoom(sourceID: id, in: space))
        } else {
            content
        }
        #else
        content
        #endif
    }
}

/// The library's own lists pulled down from their top: the folders scanned again, with the
/// system's own control (an artist's or a genre's page has nothing of its own to scan).
struct PullToRescan: ViewModifier {
    let on: Bool
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        if on {
            content.refreshable { await model.library.rescan() }
        } else {
            content
        }
    }
}
