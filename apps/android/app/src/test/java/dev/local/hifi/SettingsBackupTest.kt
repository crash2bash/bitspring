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
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.io.IOException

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
        val index = """{"folders":["/storage/emulated/0"],"tracks":[{"path":"/y.flac"}],"bookmarks":{}}"""
        File(fresh, "library.json").writeText(index)
        SettingsBackup.stage(fresh, text)
        assertFalse(File(fresh, "eq.json").exists())

        assertTrue(SettingsBackup.applyStaged(fresh))
        assertFalse(File(fresh, SettingsBackup.STAGED).exists())
        assertTrue("HD 600" in File(fresh, "eq.json").readText())
        assertTrue("\"glass\"" in File(fresh, "files/ui-settings.json").readText())
        // (The playlists are a list, not an object.)
        assertTrue("\"Road\"" in File(fresh, "playlists.json").readText())
        // The folder lists wait for the engine; the phone's own index isn't touched.
        assertEquals(index, File(fresh, "library.json").readText())
        val lists = PlayerApi.json.parseToJsonElement(File(fresh, SettingsBackup.LIBRARY_RESTORE).readText()).jsonObject
        assertEquals(2, lists["folders"]!!.jsonArray.size)
        assertEquals("/storage/emulated/0/Podcasts", lists["skipped"]!!.jsonArray[0].jsonPrimitive.content)
        // Once only.
        assertFalse(SettingsBackup.applyStaged(fresh))
    }

    @Test
    fun whatTheBackedUpPhoneHadNoneOfGoes() {
        // Saved on a phone that never made a playlist, restored on one with playlists.
        val src = phone().also { File(it, "playlists.json").delete() }
        val text = SettingsBackup.pack(src, "0.30.2")
        val dest = phone()
        SettingsBackup.stage(dest, text)
        SettingsBackup.applyStaged(dest)
        assertFalse(File(dest, "playlists.json").exists())
    }

    @Test
    fun aStoreThatCantBeReadFailsTheBackup() {
        val d = phone().also { File(it, "eq.json").writeText("{broken") }
        assertThrows(IOException::class.java) { SettingsBackup.pack(d, "0.30.2") }
    }

    @Test
    fun otherFilesAreNotBackups() {
        assertNull(SettingsBackup.read("""{"format":"hifi-eq","presets":[]}"""))
        assertNull(SettingsBackup.read("not json"))
        assertNull(SettingsBackup.read("""{"format":"bitspring-settings","version":99,"files":{}}"""))
        // A part of the wrong shape: nothing of it is taken.
        assertNull(SettingsBackup.read("""{"format":"bitspring-settings","version":1,"files":{"playlists.json":{"lists":[]}}}"""))
        assertNull(SettingsBackup.read("""{"format":"bitspring-settings","version":1,"files":{"ui-settings.json":[]}}"""))
        assertNull(SettingsBackup.read("""{"format":"bitspring-settings","version":1,"library":{"folders":[1]}}"""))
        // A playlist or a preset its reader can't take.
        assertNull(SettingsBackup.read("""{"format":"bitspring-settings","version":1,"files":{"playlists.json":[{}]}}"""))
        assertNull(SettingsBackup.read("""{"format":"bitspring-settings","version":1,"files":{"eq.json":{"presets":[{"id":"a"}]}}}"""))
        // Only folders on the phone's storages are taken.
        val lists = SettingsBackup.read("""{"format":"bitspring-settings","version":1,"library":{"folders":["/","Music","/storage/emulated/0/Music","/storage/emulated/0/../.."]}}""")!!
        assertEquals(listOf("/storage/emulated/0/Music"), lists.folders)
        // Files it doesn't know are left out (a newer app's, or put in by hand).
        val b = SettingsBackup.read("""{"format":"bitspring-settings","version":1,"files":{"network.json":{"smb":[]},"eq.json":{"presets":[]}}}""")
        assertNotNull(b)
        assertEquals(setOf("eq.json"), b!!.files.keys)
        assertNull(b.folders)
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
        assertFalse(File(d, SettingsBackup.LIBRARY_RESTORE).exists())
    }
}
