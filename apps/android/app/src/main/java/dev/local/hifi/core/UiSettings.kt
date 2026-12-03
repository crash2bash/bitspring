package dev.local.hifi.core

import androidx.compose.runtime.mutableStateMapOf
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.launch
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.jsonObject
import android.util.Log
import java.io.File
import java.io.FileNotFoundException
import java.io.IOException

/**
 * The UI's own settings, kept in one JSON object in `ui-settings.json`. The keys and values are
 * those the web UI keeps in localStorage (`look`, `language`, `npFace`, `lyrics`, `shuffle`,
 * `repeat`, `device`, `exclusive`, `dspByDevice`, `screen`, …), so the other apps can read the
 * same file. Reads are Compose state: a change recomposes whatever read the key.
 */
class UiSettings(private val file: File) {
    private val values = mutableStateMapOf<String, JsonElement>()
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val writes = Channel<JsonObject>(Channel.CONFLATED)

    init {
        load(file) { Log.w(TAG, it) }?.let { values.putAll(it) }
        scope.launch {
            for (snapshot in writes) {
                try {
                    // A whole new file, then a rename: a crash mid-write leaves the old one whole.
                    val tmp = File(file.parentFile, file.name + ".tmp")
                    tmp.writeText(snapshot.toString())
                    if (!tmp.renameTo(file)) throw IOException("can't rename ${tmp.name} to ${file.name}")
                } catch (e: Exception) {
                    // (Storage full, say.) The settings stay as they are in memory, and every
                    // change sends them whole: the next one tries the file again.
                    Log.w(TAG, "settings not saved: $e")
                }
            }
        }
    }

    operator fun get(key: String): JsonElement? = values[key]

    operator fun set(key: String, value: JsonElement) {
        if (values[key] == value) return
        values[key] = value
        writes.trySend(JsonObject(values.toMap()))
    }

    fun remove(key: String) {
        if (values.remove(key) != null) writes.trySend(JsonObject(values.toMap()))
    }

    fun string(key: String, fallback: String): String =
        (values[key] as? JsonPrimitive)?.takeIf { it.isString }?.contentOrNull ?: fallback

    fun bool(key: String, fallback: Boolean): Boolean = (values[key] as? JsonPrimitive)?.booleanOrNull ?: fallback

    fun double(key: String, fallback: Double): Double = (values[key] as? JsonPrimitive)?.doubleOrNull ?: fallback

    /** A list of strings (`dopDevices`); anything else in it is left out, as the web's loaders do. */
    fun stringList(key: String): List<String> =
        (values[key] as? JsonArray)?.mapNotNull { (it as? JsonPrimitive)?.takeIf { p -> p.isString }?.content } ?: emptyList()

    fun putString(key: String, value: String) = set(key, JsonPrimitive(value))
    fun putBool(key: String, value: Boolean) = set(key, JsonPrimitive(value))
    fun putDouble(key: String, value: Double) = set(key, JsonPrimitive(value))
    fun putStringList(key: String, value: List<String>) = set(key, JsonArray(value.map(::JsonPrimitive)))

    companion object {
        const val FILE_NAME = "ui-settings.json"
        private const val TAG = "BitSpring"

        /**
         * The settings [file] holds; null when there is none yet. A file that can't be read as a
         * JSON object (damaged, or written by a newer version before a downgrade) is moved aside
         * to `<name>.bad-<unix time>` first, as the Rust stores do (crates/engine/src/store.rs):
         * started on empty, the next save would otherwise overwrite every setting the user had.
         */
        fun load(file: File, nowSecs: Long = System.currentTimeMillis() / 1000, warn: (String) -> Unit = {}): JsonObject? {
            val text = try {
                file.readText()
            } catch (_: FileNotFoundException) {
                if (!file.exists()) return null
                setAside(file, nowSecs, "can't read", warn)
                return null
            } catch (e: IOException) {
                setAside(file, nowSecs, "can't read ($e)", warn)
                return null
            }
            return runCatching { PlayerApi.json.parseToJsonElement(text).jsonObject }.getOrElse {
                setAside(file, nowSecs, "can't parse ($it)", warn)
                null
            }
        }

        /** [file] moved aside as `<name>.bad-<unix time>`, saying [why] (ResumeStore's files too). */
        internal fun setAside(file: File, nowSecs: Long, why: String, warn: (String) -> Unit) {
            val to = File(file.parentFile, "${file.name}.bad-$nowSecs")
            warn(if (file.renameTo(to)) "${file.name}: $why, kept as ${to.name}" else "${file.name}: $why, and can't move it aside")
        }
    }
}

/** A string setting limited to [allowed] values, else [fallback] (as the web's loaders do). */
fun UiSettings.choice(key: String, allowed: Collection<String>, fallback: String): String =
    string(key, fallback).takeIf { it in allowed } ?: fallback
