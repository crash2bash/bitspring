package dev.local.hifi

import dev.local.hifi.core.CoverPlace
import dev.local.hifi.core.PlayedFrom
import dev.local.hifi.core.coverPlace
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class PlayedFromTest {
    private val music = "/storage/emulated/0/Music"

    @Test
    fun keptAndReadBack() {
        val f = PlayedFrom(PlayedFrom.Kind.Folder, "$music/БИ-2")
        assertEquals(f, PlayedFrom.decode(f.encode()))
        assertEquals(PlayedFrom(PlayedFrom.Kind.Tracks), PlayedFrom.decode(PlayedFrom(PlayedFrom.Kind.Tracks).encode()))
        assertNull(PlayedFrom.decode(""))
        assertNull(PlayedFrom.decode("radio\tx"))
    }

    @Test
    fun theCoverLeadsBackToWhereTheQueueWasStarted() {
        val folder = PlayedFrom(PlayedFrom.Kind.Folder, "$music/БИ-2")
        assertEquals(CoverPlace.Folder, coverPlace(folder, "$music/БИ-2/Аллилуйя/01.flac"))
        // A CUE track: its image's folder.
        assertEquals(CoverPlace.Folder, coverPlace(folder, "$music/БИ-2/2000/Image_CD.flac#cue:0-17266"))
        // A track added to the queue from elsewhere: its album.
        assertEquals(CoverPlace.Album, coverPlace(folder, "$music/Kaleo/01.flac"))
        assertEquals(CoverPlace.Album, coverPlace(PlayedFrom(PlayedFrom.Kind.Folder, "$music/БИ"), "$music/БИ-2/01.flac"))
        assertEquals(CoverPlace.Tracks, coverPlace(PlayedFrom(PlayedFrom.Kind.Tracks), "$music/x.flac"))
        assertEquals(CoverPlace.Playlist("p1"), coverPlace(PlayedFrom(PlayedFrom.Kind.Playlist, "p1"), "$music/x.flac"))
        assertEquals(CoverPlace.Album, coverPlace(PlayedFrom(PlayedFrom.Kind.Album, "a1"), "$music/x.flac"))
        // Started elsewhere (streaming, a link): the album.
        assertEquals(CoverPlace.Album, coverPlace(null, "$music/x.flac"))
    }
}
