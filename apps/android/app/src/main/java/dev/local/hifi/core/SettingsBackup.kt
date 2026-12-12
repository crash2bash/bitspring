package dev.local.hifi.core

import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonObject
import java.io.File

/**
 * All of the user's settings as one file they keep where they like (4PDA: an update or a move to
 * a new phone took the EQ presets and the library's folders with it), and back.
 *
 * What it holds: the app's settings (`ui-settings.json`: the look, the language, the processing
 * of each output...), the EQ presets (`eq.json`), the playlists (`playlists.json`) and the
 * library's folders, added and skipped (from `library.json`, without its index of the tracks:
 * the library scans them again). Never the passwords and sign-ins (Secrets), nor what the app
 * only measured or found (loudness, quality, rip checks, the remembered DACs): those are made again.
 *
 * Restoring goes through the next start: [stage] leaves the file beside the settings, the app
 * starts again, and [applyStaged] puts it in place before the engine or the screens read
 * anything, so nothing still running can write its old settings over it.
 */
object SettingsBackup {
    const val FORMAT = "bitspring-settings"
    const val VERSION = 1

    /** Waits beside the settings for the next start ([applyStaged]). */
    const val STAGED = "settings-restore.json"

    /** The files a backup holds whole, by their name in the backup, and where each is kept. */
    private val FILES = mapOf(
        UiSettings.FILE_NAME to "files/${UiSettings.FILE_NAME}",
        "eq.json" to "eq.json",
        "playlists.json" to "playlists.json",
    )
    private const val LIBRARY = "library.json"

    /** What a backup file holds, read: [files] by name, the library's [folders] and [skipped]. */
    class Backup(val app: String, val files: Map<String, JsonElement>, val folders: List<String>, val skipped: List<String>) {
        /** Nothing in it (a file of this format with no settings). */
        val isEmpty: Boolean get() = files.isEmpty() && folders.isEmpty() && skipped.isEmpty()
    }

    /** The backup of what is in [dataDir] (the app's data folder) now, by [version] of the app. */
    fun pack(dataDir: File, version: String): String {
        val files = LinkedHashMap<String, JsonElement>()
        for ((name, at) in FILES) readJson(File(dataDir, at))?.let { files[name] = it }
        val library = readJson(File(dataDir, LIBRARY)) as? JsonObject
        val out = linkedMapOf<String, JsonElement>(
            "format" to JsonPrimitive(FORMAT),
            "version" to JsonPrimitive(VERSION),
            "app" to JsonPrimitive(version),
            "files" to JsonObject(files),
            "library" to JsonObject(
                mapOf(
                    "folders" to (library?.get("folders") as? JsonArray ?: JsonArray(emptyList())),
                    "skipped" to (library?.get("skipped") as? JsonArray ?: JsonArray(emptyList())),
                ),
            ),
        )
        return JsonObject(out).toString()
    }

    /** [text] as a backup; null when it is not one (another file picked, or a newer format). */
    fun read(text: String): Backup? {
        val o = runCatching { PlayerApi.json.parseToJsonElement(text).jsonObject }.getOrNull() ?: return null
        if ((o["format"] as? JsonPrimitive)?.content != FORMAT) return null
        val version = (o["version"] as? JsonPrimitive)?.content?.toIntOrNull() ?: return null
        if (version > VERSION) return null
        val files = (o["files"] as? JsonObject).orEmpty()
            .filterKeys { it in FILES }
            // (The playlists are a list, the others objects.)
            .filterValues { it is JsonObject || it is JsonArray }
            .toMap()
        val library = o["library"] as? JsonObject
        return Backup(
            app = (o["app"] as? JsonPrimitive)?.content.orEmpty(),
            files = files,
            folders = strings(library?.get("folders")),
            skipped = strings(library?.get("skipped")),
        )
    }

    /** Leave [text] (a backup [read] took) in [dataDir] for the next start to put in place. */
    fun stage(dataDir: File, text: String) = writeAtomically(File(dataDir, STAGED), text)

    /**
     * At start, before anything reads the settings: the backup [stage] left, put in place. The
     * library keeps its index of the tracks; its folders become the backup's. A staged file that
     * can't be read is let go: the settings stay as they were. True when settings were restored.
     */
    fun applyStaged(dataDir: File): Boolean {
        val staged = File(dataDir, STAGED)
        if (!staged.exists()) return false
        val backup = runCatching { read(staged.readText()) }.getOrNull()
        if (backup != null) {
            for ((name, value) in backup.files) writeAtomically(File(dataDir, FILES.getValue(name)), value.toString())
            val file = File(dataDir, LIBRARY)
            writeAtomically(file, library(readJson(file) as? JsonObject, backup.folders, backup.skipped).toString())
        }
        staged.delete()
        return backup != null
    }

    /** [current] (the saved library, null: none) with [folders] and [skipped] in place of its own. */
    fun library(current: JsonObject?, folders: List<String>, skipped: List<String>): JsonObject {
        val out = LinkedHashMap(current.orEmpty())
        out["folders"] = JsonArray(folders.map(::JsonPrimitive))
        out["skipped"] = JsonArray(skipped.map(::JsonPrimitive))
        // (The engine's index needs its list of tracks: none yet, the scan finds them.)
        if (out["tracks"] !is JsonArray) out["tracks"] = JsonArray(emptyList())
        return JsonObject(out)
    }

    /** A file's JSON: an object or a list (the playlists); null when it is missing or unreadable. */
    private fun readJson(file: File): JsonElement? =
        runCatching { PlayerApi.json.parseToJsonElement(file.readText()) }.getOrNull()?.takeIf { it is JsonObject || it is JsonArray }

    private fun strings(e: JsonElement?): List<String> =
        (e as? JsonArray)?.mapNotNull { (it as? JsonPrimitive)?.takeIf { p -> p.isString }?.content } ?: emptyList()

    private fun writeAtomically(file: File, text: String) {
        file.parentFile?.mkdirs()
        val tmp = File(file.parentFile, file.name + ".restore-tmp")
        tmp.writeText(text)
        if (!tmp.renameTo(file)) {
            tmp.delete()
            error("can't write ${file.name}")
        }
    }
}
