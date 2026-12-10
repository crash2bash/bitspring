package dev.local.hifi

import dev.local.hifi.core.Backend
import dev.local.hifi.core.BackendError
import dev.local.hifi.core.BackendEvent
import dev.local.hifi.core.DSP_DEFAULTS
import dev.local.hifi.core.NetEntry
import dev.local.hifi.core.PlayerApi
import dev.local.hifi.core.abxFile
import dev.local.hifi.core.canTestProcessing
import dev.local.hifi.core.engineError
import dev.local.hifi.core.foldersFirst
import dev.local.hifi.core.isNetworkPath
import dev.local.hifi.core.label
import dev.local.hifi.core.markable
import dev.local.hifi.core.stillThere
import dev.local.hifi.i18n.LOCALES
import kotlinx.coroutines.flow.emptyFlow
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/** The Network tab's rules (docs/network-sources.md) and its words in every language. */
class NetworkRulesTest {
    private val server = "http://192.168.1.10:9790/minimserver/*/music/a/01.flac"
    private val share = "smb://nas.local/Music/Some%20Album/01%20One.flac"

    @Test
    fun networkTracksAreNotFiles() {
        assertTrue(isNetworkPath(server))
        assertTrue(isNetworkPath(share))
        assertFalse(isNetworkPath("/storage/emulated/0/Music/a.flac"))
        assertFalse(isNetworkPath("qobuz:track:1"))
        assertFalse(isNetworkPath(null))
        // No heart, no blind test: as for a streamed track.
        assertFalse(markable(server))
        assertFalse(markable(share))
        assertFalse(abxFile(share))
        assertFalse(canTestProcessing(server, "HD 650", DSP_DEFAULTS))
        assertTrue(abxFile("/storage/emulated/0/Music/a.flac"))
    }

    @Test
    fun aRememberedQueueKeepsItsNetworkTracks() {
        val asked = mutableListOf<String>()
        val disk = { p: String -> asked += p; false }
        assertTrue(stillThere(server, emptySet(), emptySet(), disk))
        assertTrue(stillThere(share, emptySet(), emptySet(), disk))
        // (Never looked for on this phone's disk.)
        assertTrue(asked.isEmpty())
    }

    @Test
    fun theCommandsAnswersAreRead() = runBlocking {
        val sent = mutableMapOf<String, String>()
        val api = PlayerApi(object : Backend {
            override suspend fun invoke(command: String, argsJson: String): String {
                sent[command] = argsJson
                return when (command) {
                    "network_servers" -> """[{"id":"dlna:uuid:1","kind":"dlna","name":"MinimServer","detail":"Synology DS220+","saved":false,"online":true},
                        {"id":"smb://nas.local","kind":"smb","name":"NAS","detail":"nas.local","saved":true,"online":true}]"""
                    "network_browse" -> """[{"kind":"track","id":"$server","title":"One","artist":"A","album":"B","year":2019,"trackNumber":1,"duration":251.5,"format":"FLAC 24/96","art":"http://x/art.jpg"},
                        {"kind":"folder","id":"12","title":"Sub"}]"""
                    "network_add_smb" -> throw BackendError("""{"code":"networkLogin","server":"nas.local"}""")
                    "network_art" -> "null"
                    else -> "null"
                }
            }
            override val events = emptyFlow<BackendEvent>()
        })
        val servers = api.networkServers()
        assertEquals("MinimServer", servers[0].name)
        assertFalse(servers[0].smb)
        assertTrue(servers[1].smb)
        assertEquals("nas.local", servers[1].host)

        val entries = foldersFirst(api.networkBrowse("dlna:uuid:1", null))
        assertEquals(listOf("folder", "track"), entries.map { it.kind })
        val track = entries[1]
        assertEquals(251.5, track.duration!!, 0.0)
        assertEquals("FLAC 24/96", track.format)
        // The top of a server: no folder (null), as the core takes it.
        val args = Json.parseToJsonElement(sent.getValue("network_browse")).jsonObject
        assertEquals("dlna:uuid:1", args.getValue("server").jsonPrimitive.content)
        assertNull(args.getValue("folder").jsonPrimitive.let { if (it.isString) it.content else null })

        // What the queue calls it until it plays.
        val label = track.label()
        assertEquals(server, label.path)
        assertEquals("One", label.title)
        assertEquals("A", label.artist)
        assertEquals("2019", label.year)

        val refused = runCatching { api.networkAddSmb("nas.local", "me", "wrong", null, null) }.exceptionOrNull()!!
        val err = engineError(refused)
        assertEquals("networkLogin", err.code)
        assertEquals("nas.local", err.server)
        assertNull(api.networkArt("http://x/art.jpg"))
    }

    @Test
    fun foldersComeFirstInTheServersOrder() {
        val e = listOf(
            NetEntry("track", "t1", "B"), NetEntry("folder", "f1", "Z"), NetEntry("track", "t2", "A"), NetEntry("folder", "f2", "Y"),
        )
        assertEquals(listOf("f1", "f2", "t1", "t2"), foldersFirst(e).map { it.id })
    }

    /** The app's own words (assets/locales-android): every language has every English key, with
     *  the same {placeholders}, and nothing else. */
    @Test
    fun everyLanguageHasTheNetworkWords() {
        val dir = File("src/main/assets/locales-android")
        val english = read(File(dir, "en.json"))
        val files = dir.listFiles { f -> f.extension == "json" }!!.sortedBy { it.name }
        assertEquals(LOCALES.map { it.code }.toSet(), files.map { it.nameWithoutExtension }.toSet())
        for (f in files) {
            val words = read(f)
            assertEquals("keys of ${f.name}", english.keys, words.keys)
            for ((key, text) in english) {
                assertEquals("placeholders of $key in ${f.name}", placeholders(text), placeholders(words.getValue(key)))
                assertTrue("$key in ${f.name} is empty", words.getValue(key).isNotBlank())
            }
        }
    }

    private fun read(f: File): Map<String, String> =
        Json.parseToJsonElement(f.readText()).jsonObject.mapValues { it.value.jsonPrimitive.content }

    private fun placeholders(s: String): Set<String> = Regex("""\{(\w+)\}""").findAll(s).map { it.groupValues[1] }.toSet()
}
