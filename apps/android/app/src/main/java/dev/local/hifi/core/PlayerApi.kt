package dev.local.hifi.core

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObjectBuilder
import kotlinx.serialization.json.add
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import kotlinx.serialization.json.putJsonArray

@Serializable
data class Mark(val fav: Boolean = false, val rating: Int = 0, val at: Long = 0)

@Serializable
data class AlbumMark(val at: Long = 0)

@Serializable
data class Marks(val rev: Long = 0, val tracks: Map<String, Mark> = emptyMap(), val albums: Map<String, AlbumMark> = emptyMap())

/**
 * The commands the screens use, typed. Command names and argument names are those of the
 * desktop app (api.ts's `api` object and the Rust commands behind it).
 */
class PlayerApi(private val backend: Backend) {
    val events get() = backend.events

    // Off the main thread: the engine's commands block (a DAC switching rates takes seconds)
    // and a library answer is megabytes of JSON to decode.
    private suspend inline fun <reified T> call(command: String, noinline args: JsonObjectBuilder.() -> Unit = {}): T =
        withContext(Dispatchers.IO) {
            json.decodeFromString(backend.invoke(command, buildJsonObject(args).toString()))
        }

    /** A command that answers nothing (`null`). */
    private suspend fun run(command: String, args: JsonObjectBuilder.() -> Unit = {}) {
        withContext(Dispatchers.IO) { backend.invoke(command, buildJsonObject(args).toString()) }
    }

    suspend fun status(): Status = call("status")
    suspend fun nowPlaying(): NowPlaying? = call("now_playing")
    suspend fun listDevices(search: Boolean = false): List<Device> = call("list_devices") { put("search", search) }
    suspend fun systemLocales(): List<String> = call("system_locales")

    /** The loudest peak per channel (dBFS) since the last call. */
    suspend fun meter(): List<Double> = call("meter")

    suspend fun setQueue(paths: List<String>, index: Int?, rev: Long): Unit = run("set_queue") {
        putJsonArray("paths") { paths.forEach { add(it) } }
        put("index", index)
        put("rev", rev)
    }

    suspend fun playFile(
        path: String,
        deviceUid: String,
        exclusive: Boolean,
        startAt: Double = 0.0,
        dop: Boolean = false,
        index: Int? = null,
        paused: Boolean = false,
    ): NowPlaying = call("play_file") {
        put("path", path)
        put("deviceUid", deviceUid)
        put("exclusive", exclusive)
        put("startAt", startAt)
        put("dop", dop)
        put("index", index)
        put("paused", paused)
    }

    suspend fun setPaused(paused: Boolean): Unit = run("set_paused") { put("paused", paused) }
    suspend fun seek(seconds: Double): Unit = run("seek") { put("seconds", seconds) }
    suspend fun stop(): Unit = run("stop")

    /** How shuffle and repeat stand ("off" | "all" | "one"): the backend goes by them when a track ends. */
    suspend fun setPlayModes(shuffle: Boolean, repeat: String): Unit = run("set_play_modes") {
        put("shuffle", shuffle)
        put("repeat", repeat)
    }

    suspend fun marks(): Marks = call("marks")

    /** Answers with the marks' new `rev`. */
    suspend fun markFavorite(path: String, on: Boolean): Long = call("mark_favorite") {
        put("path", path)
        put("on", on)
    }

    companion object {
        val json = Json {
            ignoreUnknownKeys = true
            explicitNulls = false
            encodeDefaults = true
        }
    }
}
