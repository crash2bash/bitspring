package dev.local.hifi.core

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonObject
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

    /** The output's own volume (0…100), when it has one (a USB DAC our driver plays on). */
    suspend fun outputVolume(uid: String): OutputVolume? = call("output_volume") { put("uid", uid) }
    suspend fun setOutputVolume(uid: String, volume: Int): Unit = run("set_output_volume") {
        put("uid", uid)
        put("volume", volume)
    }
    /** Android: forget that our USB driver was refused output [uid]'s DAC: the next playback
     *  there asks for access again (native only). */
    suspend fun usbAskAgain(uid: String?): Unit = run("usb_ask_again") { put("uid", uid) }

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

    /** The processing of output [deviceUid]; what plays restarts with it only if it plays there. */
    suspend fun setDsp(deviceUid: String, settings: DspSettings): DspResult = withContext(Dispatchers.IO) {
        val args = json.encodeToJsonElement(DspSettings.serializer(), settings).jsonObject + ("deviceUid" to JsonPrimitive(deviceUid))
        json.decodeFromString(backend.invoke("set_dsp", JsonObject(args).toString()))
    }

    /** Fade over a few ms at pause, seek, stop and a change of track (applies at once). */
    suspend fun setFades(on: Boolean): Unit = run("set_fades") { put("on", on) }

    /** Crossfades between tracks of different albums, [secs] long; 0 = off. */
    suspend fun setCrossfade(secs: Double): Unit = run("set_crossfade") { put("secs", secs) }

    /** A low tone on the left, then a high one on the right, on output [deviceUid] (the processing
     *  bypassed); answers its signal path. What played is stopped. */
    suspend fun channelTest(deviceUid: String): Signal = call("channel_test") { put("deviceUid", deviceUid) }

    /** How much of the library has its loudness measured (for volume levelling). */
    suspend fun loudnessStatus(): LoudnessStatus = call("loudness_status")

    /** Measure every library track not measured yet, in the background, or stop doing so. */
    suspend fun loudnessAnalyze(start: Boolean): Unit = run("loudness_analyze") { put("start", start) }

    /** Write what was measured into the library files' ReplayGain tags, or stop doing so. */
    suspend fun loudnessWriteTags(start: Boolean): Unit = run("loudness_write_tags") { put("start", start) }

    suspend fun eqState(): EqState = call("eq_state")

    /** Take over the EQ of an earlier version, once (later calls do nothing): its one preset goes
     *  to output [deviceUid], and every other output starts without. */
    suspend fun eqAdopt(deviceUid: String): EqChanged = call("eq_adopt") { put("deviceUid", deviceUid) }

    /** Edit preset [id] ([persist] false while a gesture still goes: applied, not written); an
     *  unknown or null id makes a new one, which plays on output [deviceUid] only. */
    suspend fun eqSave(id: String?, preset: EqPreset, persist: Boolean, deviceUid: String?): EqChanged = call("eq_save") {
        put("id", id)
        put("preset", json.encodeToJsonElement(EqPreset.serializer(), preset))
        put("persist", persist)
        put("deviceUid", deviceUid)
    }

    suspend fun eqDelete(id: String): EqChanged = call("eq_delete") { put("id", id) }

    /** Level-matched compare: the music without the EQ, at its average loudness. */
    suspend fun eqSetBypass(bypass: Boolean): EqChanged = call("eq_set_bypass") { put("bypass", bypass) }

    /** What output [deviceUid] plays: off, or a preset (which then starts playing there). */
    suspend fun eqBindDevice(deviceUid: String, binding: DeviceEq): EqChanged = call("eq_bind_device") {
        put("deviceUid", deviceUid)
        put("binding", json.encodeToJsonElement(DeviceEq.serializer(), binding))
    }

    // New presets: the first plays on output `deviceUid` and only there (null: only added).
    suspend fun eqImportFile(path: String, deviceUid: String?): EqImported = call("eq_import_file") {
        put("path", path)
        put("deviceUid", deviceUid)
    }

    suspend fun eqImportText(text: String, name: String, deviceUid: String?): EqImported = call("eq_import_text") {
        put("text", text)
        put("name", name)
        put("deviceUid", deviceUid)
    }

    /** Built-in headphone profiles (AutoEQ): name and whose measurement. */
    suspend fun eqHeadphones(): List<HeadphoneProfile> = call("eq_headphones")

    suspend fun eqAddHeadphone(name: String, deviceUid: String?): EqImported = call("eq_add_headphone") {
        put("name", name)
        put("deviceUid", deviceUid)
    }

    /** AutoEQ's whole catalog, downloaded from the site once a month by the core ([refresh]: now). */
    suspend fun eqCatalog(refresh: Boolean): List<CatalogEntry> = call("eq_catalog") { put("refresh", refresh) }

    /** Catalog entry [index] as [eqCatalog] listed it; [name] and [source] check it's still that one. */
    suspend fun eqAddCatalog(index: Int, name: String, source: String, deviceUid: String?): EqImported = call("eq_add_catalog") {
        put("index", index)
        put("name", name)
        put("source", source)
        put("deviceUid", deviceUid)
    }

    /** The headphone model a Bluetooth output named [name] is, when there are correction profiles
     *  for it ("AirPods Pro"); null for other transports and when unsure. Never goes online. */
    suspend fun eqSuggest(name: String, transport: String): String? = call("eq_suggest") {
        put("name", name)
        put("transport", transport)
    }

    /** Writes the presets as [format]; with no [path] (phones) into the app's own folder. Answers where. */
    suspend fun eqExport(ids: List<String>, format: EqFormat, path: String?): String = call("eq_export") {
        putJsonArray("ids") { ids.forEach { add(it) } }
        put("format", format.id)
        put("path", path)
    }

    /** The presets as text in [format], for the clipboard. */
    suspend fun eqExportText(ids: List<String>, format: EqFormat): String = call("eq_export_text") {
        putJsonArray("ids") { ids.forEach { add(it) } }
        put("format", format.id)
    }

    /** Whether this build updates itself, its version, and a newer one if there is (a request to
     *  GitHub Releases, made by the core). */
    suspend fun updateCheck(): UpdateCheck = call("update_check")

    suspend fun setPaused(paused: Boolean): Unit = run("set_paused") { put("paused", paused) }
    suspend fun seek(seconds: Double): Unit = run("seek") { put("seconds", seconds) }
    suspend fun stop(): Unit = run("stop")

    /** How shuffle and repeat stand ("off" | "all" | "one"): the backend goes by them when a track ends. */
    suspend fun setPlayModes(shuffle: Boolean, repeat: String): Unit = run("set_play_modes") {
        put("shuffle", shuffle)
        put("repeat", repeat)
    }

    suspend fun marks(): Marks = call("marks")

    /** Each answers with the marks' new `rev`. */
    suspend fun markRating(path: String, rating: Int): Long = call("mark_rating") {
        put("path", path)
        put("rating", rating)
    }

    suspend fun markAlbum(id: String, on: Boolean): Long = call("mark_album") {
        put("id", id)
        put("on", on)
    }

    suspend fun libraryStatus(): LibraryStatus = call("library_status")
    suspend fun libraryAlbums(): List<Album> = call("library_albums")
    suspend fun libraryTracks(): List<LibTrack> = call("library_tracks")
    suspend fun libraryRescan(): LibraryStatus = call("library_rescan")

    suspend fun libraryRemoveFolder(path: String): LibraryStatus = call("library_remove_folder") { put("path", path) }
    suspend fun librarySkipFolder(path: String): LibraryStatus = call("library_skip_folder") { put("path", path) }
    suspend fun libraryUnskipFolder(path: String): LibraryStatus = call("library_unskip_folder") { put("path", path) }

    /** The folders holding library tracks right inside [path], or the library's own folders for null. */
    suspend fun librarySubfolders(path: String?): List<LibrarySubfolder> = call("library_subfolders") { put("path", path) }

    /** Android: give the app library folder [path] in the system's picker (opened at it), so the
     *  CUE sheets Android hides there can be read. Null: the picker was closed. Blocks until then. */
    suspend fun libraryAllowFolder(path: String): LibraryStatus? = call("library_allow_folder") { put("path", path) }

    suspend fun playlists(): List<PlaylistSummary> = call("playlists_list")

    /** Ids of the playlists that hold this file or stream (not smart ones). */
    suspend fun playlistsWith(uri: String): List<String> = call("playlists_with") { put("uri", uri) }

    /** Adds what the playlist doesn't hold yet (a track is in a playlist once). */
    suspend fun playlistAdd(id: String, entries: List<PlaylistEntry>): PlaylistSummary = call("playlist_add") {
        put("id", id)
        put("entries", json.encodeToJsonElement(ListSerializer(PlaylistEntry.serializer()), entries))
    }

    suspend fun playlistRemoveUri(id: String, uri: String): PlaylistSummary = call("playlist_remove_uri") {
        put("id", id)
        put("uri", uri)
    }

    suspend fun playlistCreate(name: String, entries: List<PlaylistEntry>, smart: SmartRules? = null): PlaylistSummary = call("playlist_create") {
        put("name", name)
        put("entries", json.encodeToJsonElement(ListSerializer(PlaylistEntry.serializer()), entries))
        putSmart(smart)
    }

    suspend fun playlist(id: String): PlaylistDetail = call("playlist_get") { put("id", id) }

    /** Changes what isn't null: the name, the entries (in their new order), a smart playlist's rules. */
    suspend fun playlistUpdate(id: String, name: String?, entries: List<PlaylistEntry>?, smart: SmartRules? = null): PlaylistSummary =
        call("playlist_update") {
            put("id", id)
            put("name", name)
            if (entries == null) put("entries", null as String?)
            else put("entries", json.encodeToJsonElement(ListSerializer(PlaylistEntry.serializer()), entries))
            putSmart(smart)
        }

    suspend fun playlistDelete(id: String): Unit = run("playlist_delete") { put("id", id) }

    /** A pasted list (one track a line, or a playlist file's text) made into a playlist named [name]. */
    suspend fun playlistImportText(text: String, name: String): List<Imported> = call("playlist_import_text") {
        put("text", text)
        put("name", name)
    }

    /** Writes the playlist as [format] (m3u8, xspf, pls, csv); with no [path] (phones) into the
     *  app's own folder. Answers where it went. */
    suspend fun playlistExport(id: String, path: String?, format: String?): String = call("playlist_export") {
        put("id", id)
        put("path", path)
        put("format", format)
    }

    suspend fun streamingStatus(): StreamingStatus = call("streaming_status")

    /** Looks for the playlist's missing tracks on [service]; answers how many it found. */
    suspend fun streamingFindMissing(playlistId: String, service: String): Int = call("streaming_find_missing") {
        put("playlistId", playlistId)
        put("service", service)
    }

    /** The track's own lyrics, else (with [online]) LRCLIB's; null when there are none. */
    suspend fun lyrics(now: NowPlaying, online: Boolean): Lyrics? = call("lyrics") {
        put("path", now.path)
        put("title", now.title)
        put("artist", now.artist)
        put("album", now.album)
        put("duration", now.duration)
        put("online", online)
    }

    private fun JsonObjectBuilder.putSmart(smart: SmartRules?) {
        if (smart == null) put("smart", null as String?)
        else put("smart", json.encodeToJsonElement(SmartRules.serializer(), smart))
    }

    /** Android: add a folder chosen in the system's picker. Null: nothing was chosen. Blocks
     *  (off the main thread, as every call here) until the picker closes. */
    suspend fun libraryPickFolder(): LibraryStatus? = call("library_pick_folder")

    /** The file of an album's artwork (native only: the web UI's cover:// address), or null.
     *  [small]: the grid's copy, at most 512 px a side, made now if it isn't yet. */
    suspend fun coverPath(id: String, small: Boolean): String? = call("cover_path") {
        put("id", id)
        put("small", small)
    }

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
