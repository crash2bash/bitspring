import os

/// Hands every event to every subscriber. The core calls ``send(_:)`` on its own threads,
/// several at once possible; subscribers come and go on any thread. (Public for the stand-in
/// core, which announces its own changes the same way.)
public final class EventHub: Sendable {
    /// How many events a subscriber that isn't reading may fall behind before the oldest are
    /// dropped. Events say "something changed, ask again", so the newest are the ones that
    /// matter, and a screen that stopped reading must not hold memory without end.
    static let backlog = 256

    private struct State {
        var subscribers: [Int: AsyncStream<CoreEvent>.Continuation] = [:]
        var next = 0
        var finished = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    /// A new subscriber: gets every event sent from now on.
    public func subscribe() -> AsyncStream<CoreEvent> {
        let (stream, continuation) = AsyncStream.makeStream(of: CoreEvent.self, bufferingPolicy: .bufferingNewest(Self.backlog))
        let id: Int? = state.withLock { state in
            guard !state.finished else { return nil }
            let id = state.next
            state.next += 1
            state.subscribers[id] = continuation
            return id
        }
        guard let id else {
            continuation.finish()
            return stream
        }
        // When the subscriber stops (its task cancelled, its loop left), forget it. (Not called
        // under our lock: `finish()` below runs outside it.)
        continuation.onTermination = { [weak self] _ in
            self?.state.withLock { _ = $0.subscribers.removeValue(forKey: id) }
        }
        return stream
    }

    /// One event to every subscriber. The continuations are yielded to outside the lock: a
    /// subscriber's own work never runs under it, and nothing waits on it for long.
    public func send(_ event: CoreEvent) {
        let subscribers = state.withLock { Array($0.subscribers.values) }
        for subscriber in subscribers {
            subscriber.yield(event)
        }
    }

    /// End every subscriber's stream, and every later one's at once.
    public func finish() {
        let subscribers = state.withLock { state in
            state.finished = true
            defer { state.subscribers.removeAll() }
            return Array(state.subscribers.values)
        }
        for subscriber in subscribers {
            subscriber.finish()
        }
    }
}
