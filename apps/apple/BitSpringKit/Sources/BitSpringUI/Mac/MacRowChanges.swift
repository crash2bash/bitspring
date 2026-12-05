#if os(macOS)
import SwiftUI

/// Keep the stack's identity for ordinary moves, including a single row dragged
/// a long way. Replace it as a whole when the order changes across many rows.
struct MacRowChanges<ID: Hashable>: ViewModifier {
    let ids: [ID]
    var animate = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var history = History()

    func body(content: Content) -> some View {
        let revision = history.revision(for: ids)
        content
            .id(revision)
            .transition(.opacity)
            .animation(animate && !reduceMotion ? Motion.content : nil, value: ids)
            .animation(animate ? Motion.fade : nil, value: revision)
    }

    /// Remembers only the most recently rendered order and changes identity once
    /// per bulk reorder. This is layout bookkeeping and doesn't schedule updates.
    private final class History {
        private var previous: [ID] = []
        private var generation = 0

        func revision(for ids: [ID]) -> Int {
            guard ids != previous else { return generation }
            if !previous.isEmpty, !ids.isEmpty, isBulkChange(previous, ids) {
                generation += 1
            }
            previous = ids
            return generation
        }

        private func isBulkChange(_ before: [ID], _ after: [ID]) -> Bool {
            var a = before[...], b = after[...]
            while let first = a.first, first == b.first { a = a.dropFirst(); b = b.dropFirst() }
            while let last = a.last, last == b.last { a = a.dropLast(); b = b.dropLast() }
            guard max(a.count, b.count) > 4 else { return false }
            if a.count == b.count {
                // Moving either end to the other shifts every intervening row by one.
                if a.dropFirst().elementsEqual(b.dropLast()) || a.dropLast().elementsEqual(b.dropFirst()) { return false }
            }
            return true
        }
    }
}
#endif
