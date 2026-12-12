package dev.local.hifi

import dev.local.hifi.core.PlayerApi
import dev.local.hifi.core.SettingsBackup
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

/** 4PDA (vinitsa): every setting in one file, and back on another phone or after a reinstall. */
class SettingsBackupTest {
    @get:Rule val tmp = TemporaryFolder()

    private fun phone(): File = tmp.newFolder().also { d ->
        File(d, "files").mkdirs()
        File(d, "files/ui-settings.json").writeText("""{"look":"glass","language":"ru","dspByDevice":{"usb:1":{"settings":{"headroom":true}}}}""")
        File(d, "eq.json").writeText("""{"presets":[{"id":"a","name":"HD 600"}]}""")
        File(d, "playlists.json").writeText("""[{"id":"p1","name":"Road","entries":[]}]""")
        File(d, "library.json").writeText("""{"folders":["/storage/emulated/0","/storage/1234-ABCD/Hi-Res"],"tracks":[{"path":"/x.flac"}],"skipped":["/storage/emulated/0/Podcasts"]}""")
        // Not in a backup: what holds sign-ins, and what the app measured.
        File(d, "network.json").writeText("""{"smb":[{"host":"nas"}]}""")
        File(d, "loudness.json").writeText("{}")
    }

    @Test
    fun aBackupHoldsTheSettingsNotTheSecretsNorTheIndex() {
        val text = SettingsBackup.pack(phone(), "0.30.2")
        val o = PlayerApi.json.parseToJsonElement(text).jsonObject
        assertEquals(setOf("ui-settings.json", "eq.json", "playlists.json"), o["files"]!!.jsonObject.keys)
        assertFalse("network.json" in text)
        assertFalse("/x.flac" in text)
        val back = SettingsBackup.read(text)!!
        assertEquals("0.30.2", back.app)
        assertEquals(listOf("/storage/emulated/0", "/storage/1234-ABCD/Hi-Res"), back.folders)
        assertEquals(listOf("/storage/emulated/0/Podcasts"), back.skipped)
    }

    @Test
    fun restoringWaitsForTheNextStartThenPutsItAllInPlace() {
        val text = SettingsBackup.pack(phone(), "0.30.2")
        // A new phone: its own library index, no EQ yet.
        val fresh = tmp.newFolder()
        File(fresh, "library.json").writeText("""{"folders":["/storage/emulated/0"],"tracks":[{"path":"/y.flac"}],"bookmarks":{}}""")
        SettingsBackup.stage(fresh, text)
        assertFalse(File(fresh, "eq.json").exists())

        assertTrue(SettingsBackup.applyStaged(fresh))
        assertFalse(File(fresh, SettingsBackup.STAGED).exists())
        assertTrue("HD 600" in File(fresh, "eq.json").readText())
        assertTrue("\"glass\"" in File(fresh, "files/ui-settings.json").readText())
        // (The playlists are a list, not an object.)
        assertTrue("\"Road\"" in File(fresh, "playlists.json").readText())
        val lib = PlayerApi.json.parseToJsonElement(File(fresh, "library.json").readText()).jsonObject
        assertEquals(2, lib["folders"]!!.jsonArray.size)
        assertEquals("/storage/emulated/0/Podcasts", lib["skipped"]!!.jsonArray[0].jsonPrimitive.content)
        // The phone's own index stays: the scan brings it up to date.
        assertEquals("/y.flac", lib["tracks"]!!.jsonArray[0].jsonObject["path"]!!.jsonPrimitive.content)
        // Once only.
        assertFalse(SettingsBackup.applyStaged(fresh))
    }

    @Test
    fun aLibraryWithNoIndexGetsAnEmptyOne() {
        val lib = SettingsBackup.library(null, listOf("/m"), emptyList())
        assertEquals(0, lib["tracks"]!!.jsonArray.size)
    }

    @Test
    fun otherFilesAreNotBackups() {
        assertNull(SettingsBackup.read("""{"format":"hifi-eq","presets":[]}"""))
        assertNull(SettingsBackup.read("not json"))
        assertNull(SettingsBackup.read("""{"format":"bitspring-settings","version":99,"files":{}}"""))
        // Files it doesn't know are left out (a newer app's, or put in by hand).
        val b = SettingsBackup.read("""{"format":"bitspring-settings","version":1,"files":{"network.json":{"smb":[]},"eq.json":{"presets":[]}}}""")
        assertNotNull(b)
        assertEquals(setOf("eq.json"), b!!.files.keys)
        assertTrue(SettingsBackup.read("""{"format":"bitspring-settings","version":1}""")!!.isEmpty)
    }

    @Test
    fun aDamagedStagedFileChangesNothing() {
        val d = phone()
        val before = File(d, "eq.json").readText()
        File(d, SettingsBackup.STAGED).writeText("{broken")
        assertFalse(SettingsBackup.applyStaged(d))
        assertEquals(before, File(d, "eq.json").readText())
        assertFalse(File(d, SettingsBackup.STAGED).exists())
    }
}
