package dev.local.hifi

import dev.local.hifi.core.BadgeTone
import dev.local.hifi.core.LibTrack
import dev.local.hifi.core.PlayerApi
import dev.local.hifi.core.QualityReport
import dev.local.hifi.core.QualityVerdict
import dev.local.hifi.core.RipResult
import dev.local.hifi.core.SpectrumChart
import dev.local.hifi.core.Words
import dev.local.hifi.core.albumChecked
import dev.local.hifi.core.badgeTone
import dev.local.hifi.core.ripBad
import dev.local.hifi.core.ripBadTracks
import dev.local.hifi.core.ripFit
import dev.local.hifi.core.ripMiss
import dev.local.hifi.core.ripOffer
import dev.local.hifi.core.verdictCounts
import dev.local.hifi.core.verdictDetail
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The quality check's words (quality.ts verdictDetail), its chart (QualityDialog.svelte) and the
 *  album page's rip check rules (Library.svelte). */
class QualityRulesTest {
    private fun report(kind: String, cutoff: Double? = null, wall: Boolean = false, rate: Int = 96_000, secs: Double = 60.0, spectrum: List<Double> = emptyList()) =
        QualityReport(QualityVerdict(kind), sampleRate = rate, cutoffHz = cutoff, wall = wall, analysedSecs = secs, spectrum = spectrum)

    @Test
    fun genuineSaysHowFarTheMusicGoes() {
        assertEquals(Words("q.d.genuineFull"), verdictDetail(report("genuine")))
        assertEquals(Words("q.d.genuineHigh", mapOf("khz" to 30.0)), verdictDetail(report("genuine", 30_000.0)))
        // At 22.5 kHz exactly it is still a fade, not beyond a CD.
        assertEquals(Words("q.d.genuineFade", mapOf("khz" to 22.5)), verdictDetail(report("genuine", 22_500.0)))
    }

    @Test
    fun upsampledByAWallOrByItsMirrorImage() {
        assertEquals(Words("q.d.upsampled", mapOf("khz" to 22.0, "rate" to 96.0)), verdictDetail(report("upsampled", 22_000.0, wall = true)))
        // No wall: the mirror image above the old file's limit gave it away, from twice the cutoff.
        assertEquals(Words("q.d.mirror", mapOf("khz" to 24.0, "rate" to 96.0, "from" to 48.0)), verdictDetail(report("upsampled", 24_000.0)))
        // No cutoff at all: the plain sentence, without a kHz figure.
        assertEquals(Words("q.d.upsampled", mapOf("rate" to 96.0)), verdictDetail(report("upsampled")))
    }

    @Test
    fun theOtherVerdicts() {
        assertEquals(Words("q.d.fromLossy", mapOf("khz" to 15.8)), verdictDetail(report("fromLossy", 15_800.0, wall = true)))
        assertEquals("q.d.padded", verdictDetail(report("padded")).key)
        assertEquals("q.d.lossy", verdictDetail(report("lossy")).key)
        assertEquals("q.d.dsd", verdictDetail(report("dsd")).key)
    }

    @Test
    fun inconclusiveSaysWhy() {
        assertEquals("q.d.short", verdictDetail(report("inconclusive", 1_000.0, secs = 2.9)).key)
        assertEquals(Words("q.d.wallAmbiguous", mapOf("khz" to 20.0)), verdictDetail(report("inconclusive", 20_000.0, wall = true)))
        assertEquals(Words("q.d.gradualLow", mapOf("khz" to 1.0)), verdictDetail(report("inconclusive", 1_000.0)))
    }

    @Test
    fun badgesAndTheAlbumSummary() {
        assertEquals(BadgeTone.Suspect, badgeTone("fromLossy"))
        assertEquals(BadgeTone.Suspect, badgeTone("padded"))
        assertEquals(BadgeTone.Ok, badgeTone("genuine"))
        assertEquals(BadgeTone.Open, badgeTone("inconclusive"))
        val counts = verdictCounts(listOf(report("genuine"), report("fromLossy"), report("genuine")))
        assertEquals(listOf("genuine" to 2, "fromLossy" to 1), counts)
    }

    @Test
    fun theReportReadsAsTheCoreWritesIt() {
        val json = """{"verdict":{"kind":"padded","bits":16},"sampleRate":96000,"bits":24,"effectiveBits":16,"cutoffHz":null,"wall":false,
            |"spectrum":[-60.5,-70.0],"peakDb":-0.3,"clipped":2,"analysedSecs":42.5}""".trimMargin()
        val r = PlayerApi.json.decodeFromString(QualityReport.serializer(), json)
        assertEquals(16, r.verdict.bits)
        assertNull(r.cutoffHz)
        assertEquals(2L, r.clipped)
        val rip = PlayerApi.json.decodeFromString(
            RipResult.serializer(),
            """{"kind":"checked","status":"partly","matching":3,"known":5,"offset":0,"tracks":[true,false,null],"checkedAt":1}""",
        )
        assertEquals(listOf(true, false, null), rip.tracks)
        assertEquals("frames", PlayerApi.json.decodeFromString(RipResult.serializer(), """{"kind":"unfit","why":"frames"}""").why)
    }

    @Test
    fun theChartAsTheWebDrawsIt() {
        // 120 dB under the loudest point, on 10 dB lines, labelled every 30 dB.
        val c = SpectrumChart(360f, report("genuine", rate = 44_100, spectrum = listOf(-23.0, -60.0, -140.0)))
        assertEquals(-20.0, c.top, 0.0)
        assertEquals(-140.0, c.bottom, 0.0)
        assertEquals(listOf(-20, -50, -80, -110, -140), c.yTicks)
        assertEquals(160f, c.h) // max(160, min(210, 360 * 0.4 = 144))
        // About one label per 60: 22 kHz over 312 wide is 5 kHz apart.
        assertEquals(5_000, c.xStep)
        assertEquals(listOf(0, 5_000, 10_000, 15_000, 20_000), c.xTicks)
        // A CD-rate file gets no CD line; a hi-res one does.
        assertFalse(c.showCd)
        assertTrue(SpectrumChart(360f, report("genuine", rate = 96_000)).showCd)
        // Never narrower than 280, never taller than 210.
        assertEquals(280f, SpectrumChart(100f, report("genuine")).w)
        assertEquals(210f, SpectrumChart(900f, report("genuine")).h)
        // The axes' ends: 0 Hz at the left of the plot, the floor at its bottom.
        assertEquals(c.padL, c.x(0.0))
        assertEquals(c.padT + c.ph, c.y(-500.0))
    }

    @Test
    fun theCutoffLineOnlyAtAWallOrAnUpsampledFile() {
        assertEquals(15_800.0, SpectrumChart(400f, report("fromLossy", 15_800.0, wall = true)).cutoff)
        assertEquals(24_000.0, SpectrumChart(400f, report("upsampled", 24_000.0)).cutoff)
        assertNull(SpectrumChart(400f, report("genuine", 18_000.0)).cutoff)
    }

    private fun track(bits: Int? = 16, rate: Int = 44_100, channels: Int = 2, lossless: Boolean = true, n: Int? = null) =
        LibTrack(path = "/m/$n.flac", title = "t", duration = 1.0, sampleRate = rate, bits = bits, channels = channels, format = "FLAC", lossless = lossless, trackNumber = n)

    @Test
    fun aRipCheckOnlyForWhatACdHolds() {
        assertTrue(ripFit(listOf(track(), track())))
        assertFalse(ripFit(emptyList()))
        assertFalse(ripFit(listOf(track(), track(bits = 24))))
        assertFalse(ripFit(listOf(track(rate = 48_000))))
        assertFalse(ripFit(listOf(track(channels = 1))))
        assertFalse(ripFit(listOf(track(lossless = false))))
    }

    @Test
    fun whenTheRipCheckIsOfferedAndWhatItSays() {
        val unknown = RipResult("checked", "unknown")
        val partly = RipResult("checked", "partly", tracks = listOf(true, false, null, false))
        assertTrue(ripOffer(true, null))
        assertTrue(ripOffer(true, unknown)) // the database may know the disc by now
        assertFalse(ripOffer(true, RipResult("checked", "verified")))
        assertFalse(ripOffer(true, RipResult("unfit", why = "frames")))
        assertFalse(ripOffer(false, null))
        assertTrue(ripMiss(partly, 1))
        assertFalse(ripMiss(partly, 2))
        assertFalse(ripMiss(RipResult("checked", "different", tracks = listOf(false)), 0))
        assertTrue(ripBad(partly))
        assertTrue(ripBad(RipResult("checked", "different")))
        assertFalse(ripBad(unknown))
        // The tracks that differ by their numbers, by their places where they have none.
        assertEquals(listOf(2, 4), ripBadTracks(partly, listOf(1, 2, 3, null)))
    }

    @Test
    fun anAlbumIsCheckedWhenEveryTrackIsCheckedAndMeasured() {
        val r = report("genuine")
        val d = dev.local.hifi.core.Dynamics(dr = 9.0)
        assertTrue(albumChecked(listOf("a", "b"), mapOf("a" to r, "b" to r), mapOf("a" to d, "b" to d)))
        // Checked before the dynamics were measured: it still owes those.
        assertFalse(albumChecked(listOf("a", "b"), mapOf("a" to r, "b" to r), mapOf("a" to d)))
        assertFalse(albumChecked(emptyList(), emptyMap(), emptyMap()))
    }
}
