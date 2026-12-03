package dev.local.hifi

import dev.local.hifi.core.PlayerApi
import dev.local.hifi.core.SearchResult
import dev.local.hifi.core.STrack
import dev.local.hifi.core.StreamingStatus
import dev.local.hifi.core.entry
import dev.local.hifi.core.isSignInRedirect
import dev.local.hifi.core.plainNotes
import dev.local.hifi.core.toLib
import dev.local.hifi.ui.shell.FloatingNotice
import dev.local.hifi.ui.shell.pickNotice
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** The update notice's notes (updates.svelte.ts plainNotes), which notice shows, and the
 *  streaming pieces: the sign-in redirect, the services' answers, their tracks as the lists show them. */
class NoticesAndStreamingTest {
    @Test
    fun releaseNotesAsPlainLines() {
        assertEquals(emptyList<String>(), plainNotes(null))
        assertEquals(
            listOf("## What's new", "• Quality check on the phone", "• Blind test (ABX)", "Fixes:", "• A fix"),
            plainNotes("## What's new\n\n- **Quality check** on the phone\n  * Blind test (`ABX`)\n\nFixes:\n- A fix\n"),
        )
        // At most twelve lines.
        assertEquals(12, plainNotes((1..20).joinToString("\n") { "- line $it" }).size)
        // A star inside a line stays; only a list's mark at the start becomes a bullet.
        assertEquals(listOf("5 * 3 = 15"), plainNotes("5 * 3 = 15"))
    }

    @Test
    fun oneNoticeAtATimeByImportance() {
        assertEquals(FloatingNotice.Crash, pickNotice(crash = true, update = true, eqHint = true))
        assertEquals(FloatingNotice.Update, pickNotice(crash = false, update = true, eqHint = true))
        assertEquals(FloatingNotice.EqHint, pickNotice(crash = false, update = false, eqHint = true))
        assertEquals(null, pickNotice(crash = false, update = false, eqHint = false))
    }

    @Test
    fun theRedirectIsCaughtOnlyWhereTheSignInWaits() {
        val qobuz = "http://localhost:44893/d99eab5d7e1c32dfe7a25ae1417a40d8"
        assertTrue(isSignInRedirect("$qobuz?code_autorisation=abc", qobuz))
        assertFalse(isSignInRedirect("https://www.qobuz.com/signin/oauth?redirect_url=http%3A%2F%2Flocalhost%3A44893", qobuz))
        // Another port or another nonce: not ours.
        assertFalse(isSignInRedirect("http://localhost:44894/d99eab5d7e1c32dfe7a25ae1417a40d8?code_autorisation=abc", qobuz))
        val tidal = "https://tidal.com/android/login/auth"
        assertTrue(isSignInRedirect("https://tidal.com/android/login/auth?code=x&state=y", tidal))
        assertFalse(isSignInRedirect("https://login.tidal.com/authorize?redirect_uri=https://tidal.com/android/login/auth", tidal))
        // Nothing to wait for, no address, or a prefix that isn't a web address: never.
        assertFalse(isSignInRedirect("https://tidal.com/x", ""))
        assertFalse(isSignInRedirect(null, tidal))
        assertFalse(isSignInRedirect("javascript:alert(1)", "javascript:"))
    }

    @Test
    fun theServicesAnswersRead() {
        val status = PlayerApi.json.decodeFromString(
            StreamingStatus.serializer(),
            """{"available":true,"accounts":[{"service":"qobuz","signedIn":true,"user":"anna","note":"noLossless"},{"service":"tidal","signedIn":false,"user":null,"note":null}],"quality":"hires96"}""",
        )
        assertEquals("hires96", status.quality)
        assertEquals("noLossless", status.accounts[0].note)
        val found = PlayerApi.json.decodeFromString(
            SearchResult.serializer(),
            """{"albums":[{"id":"1","service":"qobuz","title":"A","artist":"B","year":"2020","genre":null,"cover":"https://x/y.jpg","trackCount":9,"duration":2400,"bits":24,"rate":96000,"hiRes":true}],
              |"tracks":[{"uri":"qobuz:track:5","service":"qobuz","id":"5","title":"T","artist":"B","album":"A","albumId":"1","albumArtist":"B","year":"2020","duration":200,"trackNumber":3,"discNumber":1,"cover":null,"isrc":"USX","bits":null,"rate":null,"hiRes":true,"streamable":true}]}""".trimMargin(),
        )
        assertEquals(96_000, found.albums[0].rate)
        val t = found.tracks[0]
        // As the track table shows it (api.ts streamToLib), and as a playlist keeps it (with its code).
        val lib = t.toLib()
        assertEquals("qobuz:track:5", lib.path)
        assertEquals("FLAC hi-res", lib.format)
        assertEquals(0, lib.sampleRate)
        assertEquals("USX", t.entry().isrc)
        assertEquals("FLAC", STrack(uri = "u", title = "t", rate = 44_100).toLib().format)
    }
}
