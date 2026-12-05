import BitSpringFFI
import Foundation

/// The Rust core, through the C door of crates/apple (bitspring.h): the command layer the web UI
/// used to reach through Tauri, with the same commands, arguments, answers and events.
///
/// One per process: ``start(folders:version:)`` once at launch, on the main thread; then
/// ``invoke(_:argsJSON:)`` from anywhere, as often and as many at once as needed, and
/// ``shutdown()`` when the app is about to quit.
public final class RustBackend: Backend {
    private let hub: EventHub

    /// Where the blocking C calls run: off the main thread, and off Swift's cooperative pool
    /// (a command may block for seconds, and a pool thread held that long starves every other
    /// task). Concurrent: calls don't wait for each other. Dispatch adds threads while calls
    /// block, up to a limit of its own (dozens), far more than the screens ever have going at
    /// once.
    private static let calls = DispatchQueue(label: "app.bitspring.core.calls", qos: .userInitiated, attributes: .concurrent)

    private init(hub: EventHub) {
        self.hub = hub
    }

    /// Start the core with its folders (``CoreFolders/standard(bundleIdentifier:home:)``) and
    /// the app's version ("0.26.1"). Once per process: a second start throws (``CoreError``,
    /// code `"other"`) and changes nothing. On the main thread, as Tauri's setup ran: the system
    /// media controls hook up there. Events sent while starting reach nobody: subscribe, then
    /// ask for the state.
    @MainActor
    public static func start(folders: CoreFolders, version: String) throws -> RustBackend {
        let hub = EventHub()
        // The core keeps this pointer, and calls back with it from its threads, for the rest of
        // the process: the hub is retained here and never released, not even when the start
        // fails (threads started before the failure may still send). EventHub is Sendable.
        let context = Unmanaged.passRetained(hub).toOpaque()
        let onEvent: bitspring_event_fn = { name, payload, context in
            guard let context else { return }
            // The strings are valid only during this call: CoreEvent copies them.
            let event = CoreEvent(name: String(cString: name), payloadJSON: String(cString: payload))
            Unmanaged<EventHub>.fromOpaque(context).takeUnretainedValue().send(event)
        }
        let error = bitspring_start(
            folders.data.path(percentEncoded: false),
            folders.cache.path(percentEncoded: false),
            folders.localData.path(percentEncoded: false),
            folders.documents?.path(percentEncoded: false),
            folders.downloads?.path(percentEncoded: false),
            version,
            onEvent,
            context
        )
        if let error {
            throw CoreError(json: take(error))
        }
        return RustBackend(hub: hub)
    }

    public func invoke(_ command: String, argsJSON: String) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            Self.calls.async {
                var ok = false
                let answer = take(bitspring_invoke(command, argsJSON, &ok))
                if ok {
                    continuation.resume(returning: answer)
                } else {
                    continuation.resume(throwing: CoreError(json: answer))
                }
            }
        }
    }

    public var events: AsyncStream<CoreEvent> {
        hub.subscribe()
    }

    /// The app is about to quit: playback stops and the DAC goes back to the system, and every
    /// ``events`` stream ends. The core still answers afterwards, but nothing should play.
    public func shutdown() {
        bitspring_shutdown()
        hub.finish()
    }
}

/// The bytes of a string the core returned, which goes back to it.
private func take(_ json: UnsafeMutablePointer<CChar>) -> Data {
    defer { bitspring_free(json) }
    return Data(bytes: json, count: strlen(json))
}
