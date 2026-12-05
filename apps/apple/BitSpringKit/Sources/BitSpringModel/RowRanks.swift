/// The rows of a long list ranked in its order (the top one in sight is the list's place, see
/// ``LibraryStore/places``), made again only when the list is made again: its `revision`
/// (``LibraryStore/albumListsRevision``, ``LibraryStore/trackListRevision``) moved. Looking a
/// row up stays cheap while the list scrolls, and a new order of the same rows is a new list.
public struct RowRanks {
    private var revision: AnyHashable?
    private var ranks: [String: Int] = [:]

    public init() {}

    /// The list of `revision`, whose ids in order `ids` gives (asked only when it is new).
    public mutating func update(revision: AnyHashable, _ ids: () -> [String]) {
        guard revision != self.revision else { return }
        self.revision = revision
        ranks = Dictionary(ids().enumerated().map { ($1, $0) }) { a, _ in a }
    }

    /// Where row `id` is in the list (unknown rows last).
    public func rank(_ id: String) -> Int {
        ranks[id] ?? .max
    }
}
