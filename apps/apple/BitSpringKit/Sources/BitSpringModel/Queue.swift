import Foundation

/// The play queue as the web UI keeps it (+page.svelte's `queue`, `index`, `straight`,
/// `nextPlace`; Android's QueueState): the paths in the order they play, the entry playing
/// (-1: none), and each entry's place in the order the tracks were added in, which shuffle
/// comes back to. A value: each change is a new state, which the player shows and mirrors to
/// the core.
public struct QueueState: Sendable, Hashable {
    public var paths: [String] = []
    public var index = -1
    public var straight: [Int] = []
    public var nextPlace = 0

    public init() {}

    /// Add to the end of the queue (of a shuffled one too: what was just added plays last).
    public func appending(_ more: [String]) -> QueueState {
        var q = self
        q.paths += more
        q.straight += Array(nextPlace..<nextPlace + more.count)
        q.nextPlace += more.count
        return q
    }

    /// The queue is `list` now, in this order (the entry playing is left as it was).
    public func replacing(with list: [String]) -> QueueState {
        var q = self
        q.paths = list
        q.straight = Array(list.indices)
        q.nextPlace = list.count
        return q
    }

    /// The queue in `order` (indices into the present one); the playing track stays the playing track.
    public func reordered(_ order: [Int]) -> QueueState {
        var q = self
        q.paths = order.map { paths[$0] }
        q.straight = order.map { straight[$0] }
        if index >= 0 { q.index = order.firstIndex(of: index) ?? -1 }
        return q
    }

    /// Entry `i` taken out. `current`: it was the one playing, which then stops (the queue
    /// plays nothing: index -1).
    public func removing(at i: Int) -> (queue: QueueState, current: Bool) {
        var q = self
        q.paths.remove(at: i)
        q.straight.remove(at: i)
        if i < index {
            q.index = index - 1
            return (q, false)
        }
        if i == index {
            q.index = -1
            return (q, true)
        }
        return (q, false)
    }

    /// The entries at `from` moved to before `to` (a drag in the queue's list, List.onMove's
    /// terms); the playing track stays the playing track.
    public func moving(from: IndexSet, to: Int) -> QueueState {
        let moved = from.filter { paths.indices.contains($0) }
        var order = paths.indices.filter { !moved.contains($0) }
        let at = to - moved.filter { $0 < to }.count
        order.insert(contentsOf: moved, at: max(0, min(at, order.count)))
        return reordered(order)
    }
}

/// What happens at the end of a track: the queue stops after its last one ("off"), starts over
/// ("all"), or the track plays again ("one").
public let repeatModes = ["off", "all", "one"]

/// The repeat mode the key switches to next: off → all → one → off, as the desktop's key.
public func nextRepeat(_ mode: String) -> String {
    switch mode {
    case "off": "all"
    case "all": "one"
    default: "off"
    }
}

// The order a shuffled queue plays in, and the way back to the order it was added in
// (apps/desktop/src/lib/playOrder.ts). Shuffling reorders the queue itself, once: what the
// queue shows is what plays, and the track after the current one is known ahead (the core opens
// it early to join it on without a gap). Each entry remembers its place in the straight order,
// so switching shuffle off puts the queue back, also after tracks were added or removed.

/// A random order for `length` entries, as indices into the present order. Entry `first` (the
/// one playing, or the one asked for) leads it; pass -1 to shuffle them all.
public func shuffledOrder(_ length: Int, first: Int, using random: inout some RandomNumberGenerator) -> [Int] {
    var order = (0..<length).filter { $0 != first }
    // Fisher–Yates: every order is equally likely.
    order.shuffle(using: &random)
    if (0..<length).contains(first) { order.insert(first, at: 0) }
    return order
}

public func shuffledOrder(_ length: Int, first: Int) -> [Int] {
    var random = SystemRandomNumberGenerator()
    return shuffledOrder(length, first: first, using: &random)
}

/// The order that puts entries back by their `places` in the straight order (indices into the
/// present order).
public func straightOrder(_ places: [Int]) -> [Int] {
    places.indices.sorted { places[$0] < places[$1] }
}
