package dev.local.hifi

import dev.local.hifi.core.FolderTree
import dev.local.hifi.core.LibTrack
import dev.local.hifi.core.SortKey
import dev.local.hifi.core.TextOrder
import dev.local.hifi.core.commonFolder
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

/** As LibraryQueryTest's: case doesn't count, runs of digits compare as numbers. */
private object Natural : TextOrder {
    override fun key(text: String): SortKey {
        val s = Regex("\\d+").replace(text.lowercase()) { it.value.padStart(12, '0') }
        return SortKey(s.toByteArray(Charsets.UTF_8))
    }

    override fun compare(a: String, b: String): Int = key(a).compareTo(key(b))
}

private const val MUSIC = "/storage/emulated/0/Music"

private fun t(path: String, title: String = path.substringAfterLast('/'), album: String = "a", n: Int? = null, secs: Double = 100.0, rate: Int = 44100, bits: Int? = 16, format: String = "FLAC", hiRes: Boolean = false, cover: Boolean = true) =
    LibTrack(path = path, title = title, album = album, trackNumber = n, duration = secs, sampleRate = rate, bits = bits, channels = 2, format = format, albumId = album, hasCover = cover, hiRes = hiRes)

private fun tree(tracks: List<LibTrack>, folders: List<String> = listOf(MUSIC), covers: Set<String>? = null) =
    FolderTree.build(tracks, folders, Natural) { covers?.contains(it) ?: true }

class FolderTreeTest {
    private val bi2 = "$MUSIC/БИ-2/1) Электрические альбомы"
    private val library = listOf(
        t("$MUSIC/Kaleo - A.B/10 Way Down We Go.flac", album = "kaleo", n = 10),
        t("$MUSIC/Kaleo - A.B/2 Broken Bones.flac", album = "kaleo", n = 2),
        t("$bi2/10.1) 2022 - Аллилуйя/01. Колыбельная.flac", album = "alleluia", n = 1),
        t("$bi2/10.1) 2022 - Аллилуйя/02. Пекло.flac", album = "alleluia", n = 2),
        t("$bi2/02.1) 2000 - БИ-2/Image_CD.flac#cue:17266-39553", album = "bi2", n = 2),
        t("$bi2/02.1) 2000 - БИ-2/Image_CD.flac#cue:0-17266", album = "bi2", n = 1),
        t("$bi2/07.2) 2011 - Spirit/2. Bonus CD/01.flac", album = "spirit"),
        t("$bi2/07.2) 2011 - Spirit/1. Main CD/01.flac", album = "spirit"),
        t("$MUSIC/Loose.mp3", album = "", format = "MP3", bits = null),
    )

    @Test
    fun foldersAndFilesInNameOrderNumbersAsNumbers() {
        val tr = tree(library)
        val top = tr.start!!
        assertEquals(MUSIC, top.path)
        assertEquals(listOf("Kaleo - A.B", "БИ-2"), top.folders.map { it.name })
        assertEquals(listOf("Loose.mp3"), top.tracks.map { it.title })
        val kaleo = top.folders[0]
        // "2 …" before "10 …": file names, numbers as numbers.
        assertEquals(listOf("2 Broken Bones.flac", "10 Way Down We Go.flac"), kaleo.tracks.map { it.title })
        val albums = tr.find(bi2)!!.folders.map { it.name }
        assertEquals(listOf("02.1) 2000 - БИ-2", "07.2) 2011 - Spirit", "10.1) 2022 - Аллилуйя"), albums)
    }

    @Test
    fun aCueImageIsItsTracksInSheetOrder() {
        val tr = tree(library)
        val image = tr.find("$bi2/02.1) 2000 - БИ-2")!!
        assertEquals(listOf(1, 2), image.tracks.map { it.trackNumber })
        assertTrue(image.cue)
        // The player's "go to folder" for a CUE track: the image's folder.
        assertSame(image, tr.folderOf("$bi2/02.1) 2000 - БИ-2/Image_CD.flac#cue:0-17266"))
    }

    @Test
    fun anArchiveIsAFolderOfItsTracks() {
        val zip = "$MUSIC/Kaleo - Surface Sounds.zip"
        val tr = tree(library + listOf(
            t("$zip/CD 1/02 Break My Baby.flac", album = "surface", n = 2),
            t("$zip/CD 1/01 Brother Run Fast.flac", album = "surface", n = 1),
            t("$zip/Bonus.rar/Image.flac#cue:0-100", album = "bonus", n = 1),
        ))
        // Among the folders beside it, by its name with the extension (it is what the file is called).
        assertEquals(listOf("Kaleo - A.B", "Kaleo - Surface Sounds.zip", "БИ-2"), tr.start!!.folders.map { it.name })
        val archive = tr.find(zip)!!
        assertEquals(listOf("Bonus.rar", "CD 1"), archive.folders.map { it.name })
        assertEquals(listOf("01 Brother Run Fast.flac", "02 Break My Baby.flac"), archive.folders[1].tracks.map { it.title })
        assertEquals(3, archive.trackCount)
        assertSame(archive.folders[1], tr.folderOf("$zip/CD 1/01 Brother Run Fast.flac"))
        assertSame(archive.folders[0], tr.folderOf("$zip/Bonus.rar/Image.flac#cue:0-100"))
        assertEquals("$zip/CD 1", commonFolder(listOf("$zip/CD 1/01 Brother Run Fast.flac", "$zip/CD 1/02 Break My Baby.flac")))
    }

    @Test
    fun playAllGoesThroughTheSubfoldersInTheOrderShown() {
        val spirit = tree(library).find("$bi2/07.2) 2011 - Spirit")!!
        assertEquals(listOf("1. Main CD", "2. Bonus CD"), spirit.folders.map { it.name })
        assertEquals(listOf("$bi2/07.2) 2011 - Spirit/1. Main CD/01.flac", "$bi2/07.2) 2011 - Spirit/2. Bonus CD/01.flac"), spirit.allTracks().map { it.path })
        val top = tree(library).start!!
        // The folders first, then the files right in the folder.
        assertEquals("$MUSIC/Loose.mp3", top.allTracks().last().path)
        assertEquals(library.size, top.trackCount)
        assertEquals(library.size, top.allTracks().size)
    }

    @Test
    fun sums() {
        val tr = tree(listOf(
            t("$MUSIC/A/1.flac", album = "x", rate = 96000, bits = 24, hiRes = true, secs = 60.0),
            t("$MUSIC/A/2.flac", album = "x", rate = 44100, bits = 16, secs = 30.0),
            t("$MUSIC/B/1.mp3", album = "y", format = "MP3", bits = null, rate = 44100),
        ))
        val a = tr.find("$MUSIC/A")!!
        assertEquals(2, a.trackCount)
        assertEquals(90.0, a.duration, 0.0)
        assertEquals(24, a.maxBits)
        assertEquals(96000, a.maxRate)
        assertTrue(a.hiRes)
        assertEquals("FLAC", a.format)
        assertEquals("x", a.albumId)
        val top = tr.start!!
        assertNull(top.format)
        assertNull(top.albumId)
        // A lossy track has no resolution to show.
        assertEquals(null, tr.find("$MUSIC/B")!!.maxBits)
    }

    @Test
    fun theResolutionShownIsOneTracksNotAMixOfTwo() {
        val tr = tree(listOf(
            t("$MUSIC/Mixed/a.flac", rate = 48000, bits = 24),
            t("$MUSIC/Mixed/b.flac", rate = 96000, bits = 16),
            t("$MUSIC/Mixed/Sub/c.dsf", rate = 2822400, bits = 1, format = "DSF"),
        ))
        val mixed = tr.find("$MUSIC/Mixed")!!
        assertEquals(24, mixed.maxBits)
        assertEquals(48000, mixed.maxRate)
        // DSD alone shows as DSD.
        assertEquals(1, tr.find("$MUSIC/Mixed/Sub")!!.maxBits)
        assertEquals(2822400, tr.find("$MUSIC/Mixed/Sub")!!.maxRate)
    }

    @Test
    fun theAlbumsCoverCountsEvenWhenNoFileEmbedsIt() {
        // (cover.jpg beside the files: the album has a cover, no track does.)
        val tr = tree(listOf(t("$MUSIC/Kaleo/1.flac", album = "kaleo", cover = false)), covers = setOf("kaleo"))
        assertEquals("kaleo", tr.find("$MUSIC/Kaleo")!!.coverAlbum)
    }

    @Test
    fun theCoverIsTheFirstAlbumWithOneItsOwnFilesFirst() {
        val tr = tree(
            listOf(t("$MUSIC/Artist/One/1.flac", album = "one"), t("$MUSIC/Artist/Two/1.flac", album = "two"), t("$MUSIC/Artist/x.flac", album = "own")),
            covers = setOf("two", "own"),
        )
        assertEquals("own", tr.find("$MUSIC/Artist")!!.coverAlbum)
        assertNull(tr.find("$MUSIC/Artist/One")!!.coverAlbum)
    }

    @Test
    fun severalLibraryFoldersAreTheTopList() {
        val card = "/storage/1234-ABCD/Music"
        val tr = tree(listOf(t("$MUSIC/A/1.flac"), t("$card/B/1.flac")), folders = listOf(card, "$MUSIC/"))
        assertNull(tr.start)
        assertEquals(setOf(MUSIC, card), tr.roots.map { it.path }.toSet())
        val a = tr.find("$MUSIC/A")!!
        assertSame(tr.find(MUSIC), tr.up(a))
        assertNull(tr.up(tr.find(MUSIC)!!))
        assertEquals(listOf(MUSIC, "$MUSIC/A"), a.chain().map { it.path })
    }

    @Test
    fun oneLibraryFolderOpensStraightIn() {
        val tr = tree(library)
        val top = tr.start!!
        assertNull(tr.up(top))
        assertSame(top, tr.up(top.folders[0]))
    }

    @Test
    fun aTrackOutsideTheLibraryFoldersHasItsOwnTop() {
        val own = "/storage/emulated/0/Android/media/dev.local.hifi"
        val tr = tree(listOf(t("$MUSIC/A/1.flac"), t("$own/x.dsf", format = "DSF", bits = 1)))
        assertEquals(2, tr.roots.size)
        assertEquals(own, tr.folderOf("$own/x.dsf")!!.path)
    }

    @Test
    fun aFolderGoneShowsTheNearestOneAbove() {
        val tr = tree(library)
        assertEquals(bi2, tr.nearest("$bi2/99) gone/deeper")!!.path)
        assertSame(tr.start, tr.nearest(null))
        assertSame(tr.start, tr.nearest("/elsewhere/x"))
    }

    @Test
    fun anAlbumsFolderIsWhereAllItsFilesAre() {
        assertEquals("$bi2/02.1) 2000 - БИ-2", commonFolder(listOf("$bi2/02.1) 2000 - БИ-2/Image_CD.flac#cue:0-17266", "$bi2/02.1) 2000 - БИ-2/Image_CD.flac#cue:17266-39553")))
        assertEquals("$MUSIC/Spirit", commonFolder(listOf("$MUSIC/Spirit/1. Main CD/01.flac", "$MUSIC/Spirit/2. Bonus CD/01.flac")))
        assertEquals(MUSIC, commonFolder(listOf("$MUSIC/Loose.mp3")))
        assertNull(commonFolder(emptyList()))
    }

    @Test
    fun searchFindsFoldersAndTracksBelow() {
        val tr = tree(library)
        val (folders, tracks) = tr.search(tr.find(bi2), "аллилуйя")
        assertEquals(listOf("10.1) 2022 - Аллилуйя"), folders.map { it.name })
        assertTrue(tracks.isEmpty())
        val (_, byTitle) = tr.search(tr.start, "пекло")
        assertEquals(listOf("02. Пекло.flac"), byTitle.map { it.title })
        // Not outside the folder searched.
        assertTrue(tr.search(tr.find("$MUSIC/Kaleo - A.B"), "пекло").second.isEmpty())
    }
}
