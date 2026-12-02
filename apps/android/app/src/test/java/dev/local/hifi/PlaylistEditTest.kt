package dev.local.hifi

import dev.local.hifi.core.DetailEntry
import dev.local.hifi.core.PlayerApi
import dev.local.hifi.core.PlaylistDetail
import dev.local.hifi.core.PlaylistEntry
import dev.local.hifi.core.Removed
import dev.local.hifi.core.byline
import dev.local.hifi.core.movedEntries
import dev.local.hifi.core.playableFrom
import dev.local.hifi.core.putBack
import kotlinx.serialization.builtins.ListSerializer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** Playlists.svelte's editing: playing what can play, moving, taking out and putting back. */
class PlaylistEditTest {
    private fun e(t: String, ok: Boolean = true, uri: String? = "/m/$t.flac") = DetailEntry(uri = uri, title = t, available = ok)

    @Test
    fun playsOnlyWhatCanPlayFromTheEntryTapped() {
        val list = listOf(e("a"), e("b", ok = false), e("c", uri = null, ok = false), e("d"), e("e"))
        val (ok, start) = playableFrom(list, 3)
        assertEquals(listOf("a", "d", "e"), ok.map { it.title })
        assertEquals(1, start)
        // Tapping one that can't play starts at the next that can.
        assertEquals(1, playableFrom(list, 1).second)
        assertEquals(0, playableFrom(emptyList(), 2).second)
    }

    @Test
    fun movesWithinTheList() {
        val list = listOf("a", "b", "c").map { PlaylistEntry(it, it) }
        assertEquals(listOf("b", "a", "c"), movedEntries(list, 1, -1)!!.map { it.title })
        assertNull(movedEntries(list, 0, -1))
        assertNull(movedEntries(list, 2, 1))
    }

    @Test
    fun undoPutsItBackWhereItWas() {
        val list = listOf("a", "c").map { PlaylistEntry(it, it) }
        assertEquals(listOf("a", "b", "c"), putBack(list, Removed("p", 1, PlaylistEntry("b", "b"))).map { it.title })
        assertEquals(listOf("a", "c", "z"), putBack(list, Removed("p", 9, PlaylistEntry("z", "z"))).map { it.title })
    }

    @Test
    fun savedEntriesKeepWhatTheyCameWith() {
        val d = PlayerApi.json.decodeFromString(
            PlaylistDetail.serializer(),
            """{"id":"1","name":"Road trip","entries":[{"uri":null,"title":"Gone","artist":"X","album":null,"duration":null,"available":false},
               {"uri":"tidal:track:5","title":"S","artist":"Y","album":"Z","duration":200.0,"isrc":"GB1","available":false}],"smart":null}""",
        )
        val out = PlayerApi.json.encodeToString(ListSerializer(PlaylistEntry.serializer()), d.entries.map { it.entry() })
        // (Nulls left out: the engine reads a missing one as none.)
        assertEquals("""[{"title":"Gone","artist":"X"},{"uri":"tidal:track:5","title":"S","artist":"Y","album":"Z","duration":200.0,"isrc":"GB1"}]""", out)
        assertEquals("Y — Z", d.entries[1].byline())
        assertEquals("X", d.entries[0].byline())
    }
}
