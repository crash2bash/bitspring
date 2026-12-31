package dev.local.hifi.core

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.RadialGradient
import android.graphics.Shader
import android.os.SystemClock
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.boolean
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.double
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.contentOrNull
import java.io.File
import kotlin.math.PI
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin
import kotlin.random.Random

/**
 * A stand-in for the engine until the Rust core is connected: one album on a FiiO Q7, playing
 * from 1:14 of its first movement, with a clock that runs and meters that move. Tracks 1 and 4
 * reach the DAC bit-perfect, track 2 is upsampled and equalised (processed), track 3 is lossy.
 *
 * @param coverDir where the album's artwork is written (a picture made here, no file shipped).
 */
class FakeBackend(coverDir: File) : Backend {
    private val json = PlayerApi.json
    override val events: Flow<BackendEvent> = MutableSharedFlow()

    private val cover: String = writeCover(coverDir)

    /** The DAC's name as the screens get it (the debug build's `--es fakeDac …`: a long one, as
     *  Android names a USB DAC, "USB-Audio - FiiO Q7"). */
    var dacName = "FiiO Q7"

    private val q7 get() = Device(
        uid = "android:usb:1",
        key = "android:Usb:FiiO Q7",
        name = dacName,
        transport = "Usb",
        channels = 2,
        rates = listOf(44100.0, 48000.0, 88200.0, 96000.0, 176400.0, 192000.0, 352800.0, 384000.0, 705600.0, 768000.0),
        nominalRate = 192000.0,
        // A USB DAC plugged in becomes Android's default output.
        isDefault = true,
        bitPerfectCapable = true,
        maxDop = 256,
    )
    private val speaker = Device(
        uid = "android:speaker",
        key = "android:speaker",
        name = "Speaker",
        transport = "BuiltIn",
        channels = 2,
        rates = listOf(48000.0),
        nominalRate = 48000.0,
        isDefault = false,
        bitPerfectCapable = false,
    )

    private data class Track(val path: String, val title: String, val duration: Double, val signal: Signal)

    private val direct = Signal(
        sourceRate = 192000, sourceBits = 24, deviceRate = 192000.0, dacBits = 32, integerMode = true,
        exclusive = true, transport = "Usb", usbDriver = true, bitPerfect = true,
    )
    private val tracks = listOf(
        Track("/storage/emulated/0/Music/Halvorsen Quartet/Strings in Winter/01 I. Allegro.flac", "I. Allegro", 251.0, direct),
        Track(
            "/storage/emulated/0/Music/Halvorsen Quartet/Strings in Winter/02 II. Adagio.flac", "II. Adagio", 438.0,
            direct.copy(sourceRate = 44100, sourceBits = 16, resampled = true, upsampleFilter = "minimum", upsampleTaps = 65536, eq = "HD 650", bitPerfect = false),
        ),
        Track(
            "/storage/emulated/0/Music/Halvorsen Quartet/Strings in Winter/03 III. Scherzo.mp3", "III. Scherzo", 296.0,
            direct.copy(sourceRate = 44100, sourceBits = null, deviceRate = 44100.0, sourceLossy = true, bitPerfect = false),
        ),
        Track("/storage/emulated/0/Music/Halvorsen Quartet/Strings in Winter/04 IV. Finale.flac", "IV. Finale", 342.0, direct.copy(sourceRate = 96000, deviceRate = 96000.0)),
    )

    /** The queue the demo starts with: the whole album. */
    val sampleQueue: List<String> get() = tracks.map { it.path }

    private var queue: List<String> = sampleQueue
    private var index: Int? = 0
    private var now: NowPlaying? = nowFor(0, rev = 1)
    private var rev = 1L
    private var paused = false
    private var shuffle = false
    private var repeat = "off"
    /** Position at [since] (ms of uptime) while playing; the position itself while paused. */
    private var position = 74.0
    private var since = SystemClock.uptimeMillis()
    private var marks = Marks()
    private val random = Random(7)

    private fun nowFor(i: Int, rev: Long): NowPlaying {
        val t = tracks[i]
        return NowPlaying(
            path = t.path, title = t.title, artist = "Halvorsen Quartet", album = "Strings in Winter", year = "2019",
            cover = cover, channels = 2, duration = t.duration, deviceName = q7.name, signal = t.signal, rev = rev,
        )
    }

    private fun currentPosition(): Double =
        if (paused || now == null) position else position + (SystemClock.uptimeMillis() - since) / 1000.0

    private fun setPosition(p: Double) {
        position = p
        since = SystemClock.uptimeMillis()
    }

    /** At the end of a track the queue moves on, as the engine does. */
    private fun advanceIfDone() {
        val n = now ?: return
        if (currentPosition() < n.duration) return
        val i = index ?: return
        val next = when {
            repeat == "one" -> i
            i + 1 < queue.size -> i + 1
            repeat == "all" -> 0
            else -> null
        }
        if (next == null) {
            setPosition(n.duration)
            paused = true
            return
        }
        start(next, 0.0, paused = false)
    }

    private fun start(i: Int, at: Double, paused: Boolean) {
        val path = queue[i]
        // (A track of the made-up network plays as the album's track of its number.)
        val t = tracks.indexOfFirst { it.path == path }.takeIf { it >= 0 } ?: netTrackIndex(path)
        rev++
        index = i
        now = nowFor(t, rev).copy(path = path)
        this.paused = paused
        setPosition(at)
    }

    /** Shown, and no more: the stand-in's music plays on past it. */
    private var sleep: SleepTimer? = null

    private fun status(): Status {
        advanceIfDone()
        val n = now
        return Status(
            active = n != null,
            position = min(currentPosition(), n?.duration ?: 0.0),
            duration = n?.duration ?: 0.0,
            paused = paused,
            finished = n != null && paused && currentPosition() >= n.duration,
            peakDb = if (n != null && !paused) -6.0 else null,
            queueIndex = index,
            nowRev = rev,
            sleep = sleep,
        )
    }

    /** Something like a string quartet: a slow swell with quicker bow strokes on top. */
    private fun meter(): List<Double> {
        if (now == null || paused) return listOf(-200.0, -200.0)
        val t = currentPosition()
        val swell = -17.0 + 6.0 * sin(t * 2 * PI / 9.0)
        return listOf(0, 1).map { c ->
            val strokes = 3.5 * sin(t * 2 * PI * (0.9 + c * 0.13)) + random.nextDouble(-4.0, 2.5)
            min(-0.5, swell + strokes - c * 0.8)
        }
    }

    /** One command at a time, as the state here is plain fields. */
    private val lock = Mutex()

    override suspend fun invoke(command: String, argsJson: String): String {
        // A search of the network takes a while; the other commands go on meanwhile.
        if (command == "network_discover") delay(1500)
        return lock.withLock { answer(command, argsJson) }
    }

    private fun answer(command: String, argsJson: String): String {
        val args = json.parseToJsonElement(argsJson).jsonObject
        return when (command) {
            "status" -> json.encodeToString(status())
            "now_playing" -> json.encodeToString(now)
            "list_devices" -> json.encodeToString(listOf(q7, speaker))
            "system_locales" -> "[]"
            "output_log" -> "\"BitSpring output log\\nThe stand-in backend keeps none.\\n\""
            "meter" -> json.encodeToString(meter())
            "set_queue" -> {
                queue = args.getValue("paths").jsonArray.map { it.jsonPrimitive.content }
                index = args["index"]?.jsonPrimitive?.intOrNull
                "null"
            }
            "play_file" -> {
                val path = args.str("path")
                val i = args["index"]?.jsonPrimitive?.intOrNull ?: queue.indexOf(path).takeIf { it >= 0 }
                    ?: throw BackendError("""{"code":"other","message":"not in the queue: $path"}""")
                start(i, args["startAt"]?.jsonPrimitive?.doubleOrNull ?: 0.0, args["paused"]?.jsonPrimitive?.booleanOrNull ?: false)
                json.encodeToString(now)
            }
            "set_paused" -> {
                val p = args.getValue("paused").jsonPrimitive.boolean
                if (p != paused) {
                    setPosition(currentPosition())
                    paused = p
                }
                "null"
            }
            "seek" -> {
                val d = now?.duration ?: 0.0
                setPosition(max(0.0, min(d, args.getValue("seconds").jsonPrimitive.double)))
                "null"
            }
            "stop" -> {
                now = null
                index = null
                rev++
                setPosition(0.0)
                "null"
            }
            "set_play_modes" -> {
                shuffle = args.getValue("shuffle").jsonPrimitive.boolean
                repeat = args.str("repeat")
                "null"
            }
            "set_sleep_timer" -> {
                val minutes = args["minutes"]?.jsonPrimitive?.intOrNull
                sleep = when {
                    args["endOfTrack"]?.jsonPrimitive?.booleanOrNull == true -> SleepTimer()
                    minutes != null -> SleepTimer(SystemClock.elapsedRealtime() + minutes * 60_000L)
                    else -> null
                }
                "null"
            }
            "marks" -> json.encodeToString(marks)
            "mark_favorite" -> {
                val path = args.str("path")
                val on = args.getValue("on").jsonPrimitive.boolean
                val tracks = marks.tracks.toMutableMap()
                if (on) tracks[path] = Mark(fav = true, at = System.currentTimeMillis() / 1000) else tracks.remove(path)
                marks = marks.copy(rev = marks.rev + 1, tracks = tracks)
                marks.rev.toString()
            }
            // Taken and forgotten: the stand-in has no processing, no library, no output volume.
            "set_dsp" -> """{"signal":null,"convolution":null}"""
            "set_fades", "set_crossfade", "set_native_rate", "set_bit_perfect_outputs", "set_fixed_volume_outputs", "output_volume", "cover_path" -> "null"
            "store_reads" -> "true"
            "eq_state" -> json.encodeToString(EqState())
            "loudness_status" -> json.encodeToString(LoudnessStatus())
            "loudness_analyze", "loudness_write_tags" -> "null"
            "library_status" -> json.encodeToString(LibraryStatus())
            "library_albums", "library_tracks" -> "[]"
            "network_servers", "network_discover" -> json.encodeToString(netServers())
            "network_browse" -> json.encodeToString(netBrowse(args.str("server"), args["folder"]?.jsonPrimitive?.contentOrNull))
            "network_add_smb" -> json.encodeToString(netAddSmb(args.str("host"), args.str("user"), args.str("password"), args["name"]?.jsonPrimitive?.contentOrNull))
            "network_forget" -> {
                netForget(args.str("server"))
                "null"
            }
            "network_art" -> json.encodeToString(netArt)
            else -> throw BackendError("""{"code":"other","message":"$command: not in the stand-in backend"}""")
        }
    }

    /**
     * Puts the stand-in in a known state, for looking at the screens (the debug build's
     * `--es signal …`): "bitperfect", "processed", "lossy" or "none".
     */
    fun demo(signal: String) = runBlocking { lock.withLock { demoNow(signal) } }

    private fun demoNow(signal: String) {
        queue = sampleQueue
        when (signal) {
            "processed" -> start(1, 95.0, paused = false)
            "lossy" -> start(2, 40.0, paused = false)
            "none" -> {
                now = null
                index = null
                rev++
                setPosition(0.0)
            }
            else -> start(0, 74.0, paused = false)
        }
    }

    private fun JsonObject.str(key: String) = getValue(key).jsonPrimitive.content

    // ---- a made-up network: a media server with the album, a NAS that wants a sign-in, a
    // saved media server that is off ----

    /** The NAS's user once an account was given (any user name with a password is taken). */
    private var nasUser: String? = null
    private var nasName = "NAS"
    private var jellyfinSaved = true

    private fun netServers(): List<NetServer> = listOfNotNull(
        NetServer(MINIM, "dlna", "MinimServer", "Synology DS220+", saved = true),
        NAS.copy(name = nasName, saved = nasUser != null),
        NetServer(JELLYFIN, "dlna", "Jellyfin", "", saved = true, online = false).takeIf { jellyfinSaved },
    )

    private fun netForget(server: String) {
        if (server == NAS.id) {
            nasUser = null
            nasName = "NAS"
        }
        if (server == JELLYFIN) jellyfinSaved = false
    }

    /** Every entry's picture: a small one of the album's cover. */
    private val netArt: String by lazy {
        val size = 96
        val bitmap = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
        val shader = RadialGradient(
            size * 0.5f, size * 0.62f, size * 0.73f,
            intArrayOf(0xFFE6EEFF.toInt(), 0xFF8AA6DC.toInt(), 0xFF2F4D90.toInt(), 0xFF172850.toInt()),
            floatArrayOf(0f, 0.16f, 0.52f, 1f),
            Shader.TileMode.CLAMP,
        )
        Canvas(bitmap).drawRect(0f, 0f, size.toFloat(), size.toFloat(), Paint().apply { this.shader = shader })
        val out = java.io.ByteArrayOutputStream()
        bitmap.compress(Bitmap.CompressFormat.PNG, 100, out)
        bitmap.recycle()
        "data:image/png;base64," + android.util.Base64.encodeToString(out.toByteArray(), android.util.Base64.NO_WRAP)
    }

    /** The album as the media server lists it: its own addresses, its tags, its art. */
    private val serverAlbum: List<NetEntry> by lazy {
        tracks.mapIndexed { i, t ->
            NetEntry(
                kind = "track", id = "http://192.168.1.10:9790/minimserver/*/music/strings-in-winter/0${i + 1}.flac",
                title = t.title, artist = "Halvorsen Quartet", album = "Strings in Winter", year = 2019, trackNumber = i + 1,
                duration = t.duration, format = if (i == 2) "MP3" else "FLAC 24/192", art = ART_URL,
            )
        }
    }

    /** The album as the NAS's share has it: files, their names, the folder's cover. */
    private val shareAlbum: List<NetEntry> by lazy {
        tracks.map { t ->
            val file = t.path.substringAfterLast('/')
            NetEntry(
                kind = "track", id = "smb://192.168.1.20/Music/Halvorsen%20Quartet/Strings%20in%20Winter/" + file.replace(" ", "%20"),
                title = file.substringBeforeLast('.'), format = file.substringAfterLast('.').uppercase(), art = ART_URL,
            )
        }
    }

    private fun netTrackIndex(path: String): Int =
        serverAlbum.indexOfFirst { it.id == path }.takeIf { it >= 0 } ?: shareAlbum.indexOfFirst { it.id == path }.coerceAtLeast(0)

    private fun netBrowse(server: String, folder: String?): List<NetEntry> = when (server) {
        MINIM -> when (folder ?: "0") {
            "0" -> listOf(NetEntry("folder", "music", "Music"), NetEntry("folder", "video", "Video"))
            "music" -> listOf(NetEntry("folder", "albums", "Albums"), NetEntry("folder", "artists", "Artists"))
            "albums" -> listOf(NetEntry("folder", "album-1", "Strings in Winter", artist = "Halvorsen Quartet", art = ART_URL))
            "album-1" -> serverAlbum
            else -> emptyList()
        }
        NAS.id -> {
            if (nasUser == null) throw BackendError("""{"code":"networkLogin","server":"${NAS.host}"}""")
            when (folder.orEmpty()) {
                "" -> listOf(NetEntry("folder", "Music", "Music"), NetEntry("folder", "Backups", "Backups"))
                "Music" -> listOf(NetEntry("folder", "Music/Halvorsen Quartet", "Halvorsen Quartet"))
                "Music/Halvorsen Quartet" -> listOf(NetEntry("folder", "Music/Halvorsen Quartet/Strings in Winter", "Strings in Winter", art = ART_URL))
                "Music/Halvorsen Quartet/Strings in Winter" -> shareAlbum
                else -> emptyList()
            }
        }
        else -> throw BackendError("""{"code":"networkUnreachable","server":"Jellyfin","detail":"no answer in 5 s"}""")
    }

    private fun netAddSmb(host: String, user: String, password: String, name: String?): NetServer {
        val h = host.trim().removePrefix("smb://")
        if (!h.equals(NAS.host, ignoreCase = true)) throw BackendError("""{"code":"networkUnreachable","server":"$h","detail":"no answer"}""")
        if (user.isBlank() || password.isEmpty()) throw BackendError("""{"code":"networkLogin","server":"${NAS.host}"}""")
        nasUser = user.trim()
        name?.takeIf { it.isNotBlank() }?.let { nasName = it.trim() }
        return NAS.copy(name = nasName, saved = true)
    }

    private companion object {
        const val MINIM = "dlna:uuid:fake-minimserver"
        const val JELLYFIN = "dlna:uuid:fake-jellyfin"
        val NAS = NetServer("smb://192.168.1.20", "smb", "NAS", "192.168.1.20")
        const val ART_URL = "http://192.168.1.10:9790/minimserver/*/art/strings-in-winter.jpg"
    }

    /** The mock's cover: a pale light low in a deep blue square (radial-gradient in player-looks.html). */
    private fun writeCover(dir: File): String {
        val file = File(dir, "fake-cover-strings-in-winter.png")
        if (!file.exists()) {
            dir.mkdirs()
            val size = 600
            val bitmap = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
            val shader = RadialGradient(
                size * 0.5f, size * 0.62f, size * 0.62f * 1.18f,
                intArrayOf(0xFFE6EEFF.toInt(), 0xFF8AA6DC.toInt(), 0xFF2F4D90.toInt(), 0xFF172850.toInt()),
                floatArrayOf(0f, 0.16f, 0.52f, 1f),
                Shader.TileMode.CLAMP,
            )
            Canvas(bitmap).drawRect(0f, 0f, size.toFloat(), size.toFloat(), Paint().apply { this.shader = shader })
            file.outputStream().use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
            bitmap.recycle()
        }
        return file.toURI().toString()
    }
}
