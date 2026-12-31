import BitSpringModel
import SwiftUI

// Where each of the library's lists was left (``LibraryStore/places``), as Android keeps a list
// state per list: a list built again (another section and back; on the Mac a page closed over
// the section) opens at the row it showed at its top. A new search, filter or order starts the
// lists at their top (``LibraryStore/listsFromTop``).

extension View {
    /// A scroll view of the library that keeps its place under `key` (a ``ListPlace``): the
    /// system's own scroll position, by the id of the row at its top. Its lazy stack or grid is
    /// the scroll target layout (``View/scrollTargetLayout()``).
    func keepsPlace(_ key: String, in library: LibraryStore) -> some View {
        scrollPosition(id: Binding(get: { library.places[key] }, set: { library.places[key] = $0 }), anchor: .top)
    }

    /// The same for a list of the Network section (``NetworkStore/places``).
    func keepsPlace(_ key: String, in network: NetworkStore) -> some View {
        scrollPosition(id: Binding(get: { network.places[key] }, set: { network.places[key] = $0 }), anchor: .top)
    }
}

/// A `List`'s place (the system's scroll position doesn't follow a list): its rows say when they
/// come into sight and go, the top one is kept as the list's place, and a list built again is
/// scrolled back to it.
@MainActor
final class RowsInSight {
    private var shown: Set<String> = []
    private var order = RowRanks()
    private var pending = false
    /// The list is being brought back to its place: what comes into sight meanwhile isn't it.
    var restoring = false

    /// The rows' ids in the list's order, made again only when the list is made again (its
    /// `revision` moved: a new order of the same rows is another list).
    func order(_ ids: @autoclosure () -> [String], revision: AnyHashable) {
        order.update(revision: revision, ids)
    }

    func appeared(_ id: String, key: String, library: LibraryStore) {
        shown.insert(id)
        keep(key, library)
    }

    func gone(_ id: String, key: String, library: LibraryStore) {
        shown.remove(id)
        keep(key, library)
    }

    /// The top row kept, a moment later: rows come and go one at a time as the list scrolls, but
    /// all at once when the list itself goes, and then nothing is left in sight to keep (the
    /// place it had stays).
    private func keep(_ key: String, _ library: LibraryStore) {
        guard !pending else { return }
        pending = true
        Task { @MainActor in
            pending = false
            guard !restoring, let top = shown.min(by: { order.rank($0) < order.rank($1) }) else { return }
            library.places[key] = top
        }
    }
}

extension View {
    /// A list's row, seen by the list's ``RowsInSight``.
    func inSight(_ id: String, _ sight: RowsInSight, key: String, library: LibraryStore) -> some View {
        onAppear { sight.appeared(id, key: key, library: library) }
            .onDisappear { sight.gone(id, key: key, library: library) }
    }

    /// A list (in a ``ScrollViewReader``) brought back to the place kept under `key` when it is
    /// built. (A new search, filter or order takes it to its top: ``LibraryLists``.)
    func returnsToPlace(_ key: String, _ sight: RowsInSight, library: LibraryStore, proxy: ScrollViewProxy) -> some View {
        onAppear {
            guard let id = library.places[key] else { return }
            sight.restoring = true
            Task { @MainActor in
                proxy.scrollTo(id, anchor: .top)
                // (The rows the scroll brings into sight settle first.)
                try? await Task.sleep(for: .milliseconds(150))
                sight.restoring = false
            }
        }
    }
}
