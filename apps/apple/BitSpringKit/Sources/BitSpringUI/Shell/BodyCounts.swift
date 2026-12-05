import Foundation

/// Debug builds started with `-countBodies YES`: how many times each counted view's body was
/// worked out, written to the log every five seconds ("BitSpring bodies: …") and started again
/// from zero, to see which rows are made as a list scrolls and which are drawn again while music
/// plays. Nothing in a release build.
@MainActor
enum BodyCounts {
    #if DEBUG
    private static let on = UserDefaults.standard.bool(forKey: "countBodies")
    private static var counts: [String: Int] = [:]
    private static var started = false

    static func tick(_ name: String) {
        guard on else { return }
        counts[name, default: 0] += 1
        guard !started else { return }
        started = true
        Task { @MainActor in
            while true {
                try? await Task.sleep(for: .seconds(5))
                let line = counts.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
                NSLog("BitSpring bodies: %@", line.isEmpty ? "none" : line)
                counts.removeAll()
            }
        }
    }
    #else
    @inline(__always) static func tick(_ name: String) {}
    #endif
}
