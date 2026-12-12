package dev.local.hifi.core

import kotlinx.serialization.ExperimentalSerializationApi
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.decodeFromStream
import kotlinx.serialization.json.jsonObject
import java.io.File
import java.io.IOException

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

    /** Bigger than a backup is let be: the same bound on saving it and on reading it back. */
    const val MAX_BYTES = 16L shl 20

    /** Waits beside the settings for the next start ([applyStaged]). */
    const val STAGED = "settings-restore.json"

    /** Beside the library's index: the backup's folder lists, for the engine's next load to take
     *  in place of its own (library.rs `Restore`), the index of tracks left as it is. */
    const val LIBRARY_RESTORE = "library-restore.json"

    /** A file a backup holds whole: where it is kept, and what its reader needs of it ([fits]:
     *  a part that doesn't fit would be set aside by the engine, after the good file it replaced). */
    private class Store(val at: String, val fits: (JsonElement) -> Boolean)

    private fun JsonObject.has(key: String, kind: (JsonElement) -> Boolean) = get(key)?.let(kind) == true
    private val isString: (JsonElement) -> Boolean = { (it as? JsonPrimitive)?.isString == true }
    private val isList: (JsonElement) -> Boolean = { it is JsonArray }
    private val isNumber: (JsonElement) -> Boolean = { (it as? JsonPrimitive)?.let { p -> !p.isString && p.content.toLongOrNull() != null } == true }

    private val FILES = mapOf(
        UiSettings.FILE_NAME to Store("files/${UiSettings.FILE_NAME}") { it is JsonObject },
        // EqFile: its presets, each with an id and a name.
        "eq.json" to Store("eq.json") { e ->
            e is JsonObject && (e["presets"] ?: JsonArray(emptyList())).let { p ->
                p is JsonArray && p.all { it is JsonObject && it.has("id", isString) && it.has("name", isString) }
            }
        },
        // Playlists: a list of them, each with an id, a name, when made and changed, its entries.
        // (The whole is checked by the core's own reader too: PlayerState.backupReads.)
        "playlists.json" to Store("playlists.json") { e ->
            e is JsonArray && e.all {
                it is JsonObject && it.has("id", isString) && it.has("name", isString) &&
                    it.has("created", isNumber) && it.has("updated", isNumber) && it.has("entries", isList)
            }
        },
    )

    /** The files of a backup that the core reads itself (checked by its readers: PlayerState.backupReads). */
    val CORE_STORES = setOf("eq.json", "playlists.json")

    /** Of the library's index, only its folder lists (the tracks are skipped as they are read). */
    @Serializable
    private class Lists(val folders: List<String> = emptyList(), val skipped: List<String> = emptyList())
    private const val LIBRARY = "library.json"

    /**
     * What a backup file holds, read: [files] by name (null: there was none, so none after a
     * restore either), and the library's [folders] and [skipped] (null: the backup has none).
     */
    class Backup(val app: String, val files: Map<String, JsonElement?>, val folders: List<String>?, val skipped: List<String>) {
        /** Nothing in it (a file of this format with no settings). */
        val isEmpty: Boolean get() = files.values.all { it == null } && folders == null
    }

    /**
     * The backup of what is in [dataDir] (the app's data folder) now, by [version] of the app.
     * Throws when a file that is there can't be read, or the whole is too big to read back: a
     * backup that leaves something out mustn't be taken for a whole one.
     */
    fun pack(dataDir: File, version: String): String {
        // (Before any is read: a store far too big mustn't be held whole to find that out.)
        if (FILES.values.sumOf { File(dataDir, it.at).length() } > MAX_BYTES) throw IOException("the settings are too big for one file")
        val files = LinkedHashMap<String, JsonElement>()
        for ((name, store) in FILES) {
            val e = readJson(File(dataDir, store.at))
            if (e != null && !store.fits(e)) throw IOException("$name is not what it should be")
            files[name] = e ?: JsonNull
        }
        val library = readLists(File(dataDir, LIBRARY))
        val out = linkedMapOf<String, JsonElement>(
            "format" to JsonPrimitive(FORMAT),
            "version" to JsonPrimitive(VERSION),
            "app" to JsonPrimitive(version),
            "files" to JsonObject(files),
            "library" to JsonObject(
                mapOf(
                    "folders" to JsonArray(library?.folders.orEmpty().map(::JsonPrimitive)),
                    "skipped" to JsonArray(library?.skipped.orEmpty().map(::JsonPrimitive)),
                ),
            ),
        )
        val text = JsonObject(out).toString()
        if (text.toByteArray().size > MAX_BYTES) throw IOException("the settings are too big for one file")
        return text
    }

    /** [text] as a backup; null when it is not one (another file picked, a newer format, or a
     *  part of it not what it should be: nothing of such a file is put in place). */
    fun read(text: String): Backup? {
        val o = runCatching { PlayerApi.json.parseToJsonElement(text).jsonObject }.getOrNull() ?: return null
        if ((o["format"] as? JsonPrimitive)?.content != FORMAT) return null
        val version = (o["version"] as? JsonPrimitive)?.content?.toIntOrNull() ?: return null
        if (version > VERSION) return null
        val files = LinkedHashMap<String, JsonElement?>()
        // (Files it doesn't know are left out: a newer app's, or put in by hand.)
        for ((name, e) in (o["files"] as? JsonObject).orEmpty()) {
            val store = FILES[name] ?: continue
            files[name] = when {
                e is JsonNull -> null
                store.fits(e) -> e
                else -> return null
            }
        }
        val library = o["library"]?.let { it as? JsonObject ?: return null }
        return Backup(
            app = (o["app"] as? JsonPrimitive)?.content.orEmpty(),
            files = files,
            // (Only folders on the phone's storages: a hand-edited "/" would be walked at every start.)
            folders = library?.let { strings(it["folders"])?.filter(::onStorage) ?: return null },
            skipped = library?.let { strings(it["skipped"] ?: JsonArray(emptyList())) ?: return null }.orEmpty(),
        )
    }

    /** Leave [text] (a backup [read] took) in [dataDir] for the next start to put in place. */
    fun stage(dataDir: File, text: String) = writeAtomically(File(dataDir, STAGED), text)

    /**
     * At start, before anything reads the settings: the backup [stage] left, put in place (a file
     * it had none of goes). The library's folder lists wait for the engine ([LIBRARY_RESTORE]).
     * All of it or none: every file is written beside its place first, and only when all are
     * there do they take their places (a full storage leaves the settings as they were, not half
     * restored). The staged file goes either way: one that can't be read or put in place is let
     * go, not tried again over what the user changes after. True when settings were restored;
     * throws when they couldn't be.
     */
    fun applyStaged(dataDir: File): Boolean {
        val staged = File(dataDir, STAGED)
        if (!staged.exists()) return false
        try {
            val backup = runCatching { read(staged.readText()) }.getOrNull() ?: return false
            // Each file's place and what goes there (null: it goes).
            val writes = LinkedHashMap<File, String?>()
            for ((name, value) in backup.files) writes[File(dataDir, FILES.getValue(name).at)] = value?.toString()
            backup.folders?.let { folders ->
                val lists = mapOf("folders" to JsonArray(folders.map(::JsonPrimitive)), "skipped" to JsonArray(backup.skipped.map(::JsonPrimitive)))
                writes[File(dataDir, LIBRARY_RESTORE)] = JsonObject(lists).toString()
            }
            // The new files written beside their places; then each file there now moved aside
            // (kept until the end), then the new ones put in place. Anything failing on the way
            // puts back what was there.
            val ready = ArrayList<Pair<File, File>>()
            val aside = ArrayList<Pair<File, File>>()
            val placed = ArrayList<File>()
            try {
                for ((file, text) in writes) {
                    if (text == null) continue
                    file.parentFile?.mkdirs()
                    val tmp = File(file.parentFile, file.name + ".restore-tmp")
                    ready += tmp to file
                    tmp.writeText(text)
                }
                for (file in writes.keys) {
                    if (!file.exists()) continue
                    val old = File(file.parentFile, file.name + ".restore-old")
                    old.delete()
                    if (!file.renameTo(old)) throw IOException("can't move ${file.name} aside")
                    aside += old to file
                }
                for ((tmp, file) in ready) {
                    if (!tmp.renameTo(file)) throw IOException("can't put ${file.name} in place")
                    placed += file
                }
            } catch (e: Exception) {
                ready.forEach { it.first.delete() }
                placed.forEach { it.delete() }
                aside.forEach { (old, file) -> old.renameTo(file) }
                throw e
            }
            aside.forEach { it.first.delete() }
            return true
        } finally {
            staged.delete()
        }
    }

    /** A folder on one of Android's storages ("/storage/emulated/0/Music", a card's), not
     *  their parent nor anything elsewhere. */
    fun onStorage(path: String): Boolean = volumeOf(path) != null && ".." !in folderParts(path)

    /** The index's folder lists; null when there is no index. Read as a stream: the tracks of a
     *  large library are never held. Throws when it is there and can't be read. */
    @OptIn(ExperimentalSerializationApi::class)
    private fun readLists(file: File): Lists? {
        if (!file.exists()) return null
        return runCatching { file.inputStream().buffered().use { PlayerApi.json.decodeFromStream<Lists>(it) } }
            .getOrElse { throw IOException("${file.name} can't be read: ${it.message}") }
    }

    /** A file's JSON; null when there is no such file. Throws when it is there and can't be read. */
    private fun readJson(file: File): JsonElement? {
        if (!file.exists()) return null
        val text = file.readText()
        return runCatching { PlayerApi.json.parseToJsonElement(text) }.getOrElse { throw IOException("${file.name} can't be read: ${it.message}") }
    }

    /** A list of strings; null when [e] is anything else. */
    private fun strings(e: JsonElement?): List<String>? =
        (e as? JsonArray)?.map { (it as? JsonPrimitive)?.takeIf { p -> p.isString }?.content ?: return null }

    private fun writeAtomically(file: File, text: String) {
        file.parentFile?.mkdirs()
        val tmp = File(file.parentFile, file.name + ".restore-tmp")
        tmp.writeText(text)
        if (!tmp.renameTo(file)) {
            tmp.delete()
            throw IOException("can't write ${file.name}")
        }
    }
}
