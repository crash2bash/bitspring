package dev.local.hifi.core

import kotlinx.coroutines.flow.Flow

/**
 * The door to the engine: the same commands the desktop app invokes through Tauri
 * (apps/desktop/src/lib/api.ts), by name, with their arguments as one JSON object and their
 * answer as JSON. Screens never see this; they go through [PlayerApi].
 */
interface Backend {
    /**
     * Runs [command] with [argsJson] (a JSON object). Throws [BackendError] when it rejects.
     * Called off the main thread ([PlayerApi] moves to the IO dispatcher), from several
     * coroutines at once.
     */
    suspend fun invoke(command: String, argsJson: String = "{}"): String

    /** What the engine announces by itself (a new track, a device plugged in, …). */
    val events: Flow<BackendEvent>

    /**
     * Give back at once what an output keeps for a while after a playback, for the next one (a
     * USB DAC our own driver holds for 5 s): the session ended with no screen up, and the
     * process may be frozen or ended before that time is up. Nothing else changes; a later
     * playback opens the output anew. The stand-in holds nothing.
     */
    suspend fun releaseOutputs() {}
}

/** An event from the engine: its name and its payload as JSON. */
data class BackendEvent(val name: String, val payloadJson: String)

/** A command's rejection: usually an [EngineError] as JSON, else plain text in a JSON string. */
class BackendError(val json: String) : Exception(json)
