package dev.local.hifi.core

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.channels.BufferOverflow
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.asSharedFlow
import kotlinx.coroutines.withContext

/**
 * The engine itself: the Rust core in libbitspring.so, through [Native] (crates/android). Made
 * once per process, before [Native.start], so it hears the events start-up already sends.
 */
class RustBackend : Backend {
    // The core calls in on its own threads and must not be kept waiting (crates/android/README.md):
    // the event goes into the flow and the call returns. The events say "look again" (`player`,
    // `library`, `marks`) or carry a command (`remote`): if the screens fall far behind, the
    // oldest are the ones to lose.
    private val flow = MutableSharedFlow<BackendEvent>(extraBufferCapacity = 256, onBufferOverflow = BufferOverflow.DROP_OLDEST)
    override val events: SharedFlow<BackendEvent> = flow.asSharedFlow()

    init {
        Native.listener = Native.Listener { name, payload -> flow.tryEmit(BackendEvent(name, payload)) }
    }

    override suspend fun invoke(command: String, argsJson: String): String = withContext(Dispatchers.IO) {
        try {
            Native.invoke(command, argsJson).decodeToString()
        } catch (e: CoreException) {
            throw BackendError(e.json)
        }
    }

    // (The core's own exit step: it drops a player, there is none after `stop`, and gives the
    // held DAC back now. The core goes on working; nothing in it is ended.)
    override suspend fun releaseOutputs() = withContext(Dispatchers.IO) { Native.shutdown() }
}
