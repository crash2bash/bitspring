package dev.local.hifi

import dev.local.hifi.core.AbxFilter
import dev.local.hifi.core.AbxInfo
import dev.local.hifi.core.AbxPrepared
import dev.local.hifi.core.AbxProgress
import dev.local.hifi.core.AbxRequest
import dev.local.hifi.core.AbxResult
import dev.local.hifi.core.AbxSide
import dev.local.hifi.core.AbxTrial
import dev.local.hifi.core.AbxView
import dev.local.hifi.core.DSP_DEFAULTS
import dev.local.hifi.core.EngineError
import dev.local.hifi.core.Interrupted
import dev.local.hifi.core.PlayerApi
import dev.local.hifi.core.Signal
import dev.local.hifi.core.abxNotes
import dev.local.hifi.core.canTestFilter
import dev.local.hifi.core.canTestProcessing
import dev.local.hifi.core.chancePercent
import dev.local.hifi.core.pausedAfterAbx
import dev.local.hifi.core.resumeAfterAbx
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The blind test's state as answers come in (AbxDialog.svelte), its notes, when it is offered
 *  (Enhancers.svelte) and when what it interrupted plays on (+page.svelte endAbx). */
class AbxRulesTest {
    private val side = AbxSide(rate = 44_100)
    private fun prepared(identical: Boolean = false) = AbxPrepared(rate = 44_100, a = side, b = side, seconds = 30.0, identical = identical)

    @Test
    fun nothingWorksBeforeTheTwoArePrepared() {
        val v = AbxView()
        assertFalse(v.ready)
        assertNull(v.listen('x'))
        assertNull(v.answer())
    }

    @Test
    fun aTestFromKeysToResult() {
        var v = AbxView().prepared(AbxInfo(prepared(), trials = 16))
        assertTrue(v.ready)
        assertEquals(16, v.total)
        assertTrue(v.choosesTrials)
        // A key: busy until the player has switched; a second press meanwhile does nothing.
        v = v.listen('x')!!
        assertEquals('x', v.listening)
        assertTrue(v.busy)
        assertNull(v.listen('a'))
        assertNull(v.answer())
        v = v.listened()
        assertFalse(v.busy)
        // An answer, and the trial count can't change any more.
        v = v.answer()!!.answered(AbxProgress(done = 1, total = 16))
        assertEquals(1, v.done)
        assertFalse(v.choosesTrials)
        // The last answer brings the result; no answer after it.
        val result = AbxResult(correct = 12, total = 16, p = 0.038, trials = List(16) { AbxTrial(xIsA = true, saidA = it < 12) })
        v = v.answer()!!.answered(AbxProgress(done = 16, total = 16, result = result))
        assertEquals(result, v.result)
        assertNull(v.answer())
        // "Test again": the first trial, A, and the count can be chosen again.
        v = v.again()
        assertNull(v.result)
        assertEquals(0, v.done)
        assertEquals('a', v.listening)
        assertTrue(v.choosesTrials)
    }

    @Test
    fun identicalOrFailedStopsTheTest() {
        val same = AbxView().prepared(AbxInfo(prepared(identical = true), trials = 16))
        assertFalse(same.ready)
        assertNull(same.listen('a'))
        val failed = AbxView().listen('a')
        assertNull(failed)
        val f = AbxView().failed(EngineError("abxNothing"))
        assertEquals("abxNothing", f.error?.code)
    }

    @Test
    fun theNotesOfTheProcessingTest() {
        val p = AbxPrepared(
            rate = 48_000, a = AbxSide(44_100, resampled = true, gainDb = -2.1), b = AbxSide(48_000, gainDb = -2.1),
            seconds = 131.0, shortened = true,
        )
        val notes = abxNotes(AbxRequest.Kind.Processing, p)
        assertEquals(listOf("abx.n.processing", "abx.n.rate", "abx.n.both", "abx.n.short", "abx.n.fade"), notes.map { it.key })
        assertEquals(mapOf("rate" to 48.0, "which" to "A", "from" to 44.1), notes[1].params)
        assertEquals(2.1, notes[2].params["db"] as Double, 1e-9)
        // Nothing turned down: B was brought to A's loudness.
        val plain = abxNotes(AbxRequest.Kind.Processing, prepared())
        assertEquals(listOf("abx.n.processing", "abx.n.matched", "abx.n.fade"), plain.map { it.key })
    }

    @Test
    fun theNotesOfTheFilterTest() {
        val long = AbxFilter("linear", 65536)
        val p = AbxPrepared(rate = 48_000, a = AbxSide(24_000, gainDb = -0.5), b = AbxSide(24_000, gainDb = -0.5, filter = long), seconds = 70.0)
        val notes = abxNotes(AbxRequest.Kind.Filters, p)
        assertEquals(listOf("abx.n.filters", "abx.n.filtersGain", "abx.n.fade"), notes.map { it.key })
        assertEquals(mapOf("from" to 24.0, "to" to 48.0), notes[0].params)
        assertEquals(long, notes[0].filter)
    }

    @Test
    fun theChanceAtTwoSignificantDigits() {
        assertEquals(86.0 to 0, chancePercent(219.0 / 256))
        assertEquals(3.8 to 1, chancePercent(0.038))
        assertEquals(0.39 to 2, chancePercent(0.0039))
        assertEquals(50.0 to 0, chancePercent(0.5))
        assertEquals(100.0 to 0, chancePercent(1.0))
        assertEquals(0.0 to 0, chancePercent(0.0))
    }

    @Test
    fun whenTheTestsAreOffered() {
        val signal = Signal(sourceRate = 24_000, deviceRate = 48_000.0, transport = "BuiltIn", upsampleFilter = "linear", bitPerfect = false)
        assertFalse(canTestProcessing("/m/a.flac", null, DSP_DEFAULTS))
        assertTrue(canTestProcessing("/m/a.flac", null, DSP_DEFAULTS.copy(crossfeed = "medium")))
        assertTrue(canTestProcessing("/m/a.flac", "Preset", DSP_DEFAULTS))
        // Streamed tracks: only files can be compared.
        assertFalse(canTestProcessing("qobuz:track:123", "Preset", DSP_DEFAULTS))
        assertFalse(canTestProcessing(null, "Preset", DSP_DEFAULTS))
        assertTrue(canTestFilter("/m/a.flac", signal))
        assertFalse(canTestFilter("/m/a.flac", signal.copy(upsampleFilter = null)))
        // DSD output plays: the test plays PCM, which isn't what is heard.
        assertFalse(canTestFilter("/m/a.flac", signal.copy(dsdOut = 128)))
        assertFalse(canTestFilter("tidal:track:9", signal))
    }

    @Test
    fun whatTheTestInterruptedPlaysOn() {
        val was = Interrupted("/m/b.flac", 1, 75.0, false)
        assertTrue(resumeAfterAbx(was, listOf("/m/a.flac", "/m/b.flac"), active = false))
        // Nothing was playing; the queue changed meanwhile; something else plays already.
        assertFalse(resumeAfterAbx(null, listOf("/m/a.flac"), active = false))
        assertFalse(resumeAfterAbx(was, listOf("/m/b.flac", "/m/a.flac"), active = false))
        assertFalse(resumeAfterAbx(was, listOf("/m/a.flac", "/m/b.flac"), active = true))
    }

    @Test
    fun theSleepTimerHoldsAfterATest() {
        val was = Interrupted("/m/b.flac", 1, 75.0, false)
        assertFalse(pausedAfterAbx(was, sleepsAt = null, now = 9_000))
        assertFalse(pausedAfterAbx(was, sleepsAt = 10_000, now = 9_000))
        assertTrue(pausedAfterAbx(was, sleepsAt = 10_000, now = 10_000))
        assertTrue(pausedAfterAbx(was.copy(paused = true), sleepsAt = null, now = 9_000))
    }

    @Test
    fun theCoresAnswersRead() {
        val info = PlayerApi.json.decodeFromString(
            AbxInfo.serializer(),
            """{"prepared":{"rate":48000,"a":{"rate":24000,"bits":24,"resampled":false,"gainDb":0.0,"filter":null},
              |"b":{"rate":24000,"bits":24,"resampled":false,"gainDb":0.0,"filter":{"kind":"linear","taps":65536}},
              |"offsetMs":0.0,"likeness":1.0,"seconds":70.0,"shortened":false,"identical":false},"trials":16}""".trimMargin(),
        )
        assertEquals(65536, info.prepared.b.filter?.taps)
        assertNull(info.prepared.a.filter)
        val p = PlayerApi.json.decodeFromString(AbxProgress.serializer(), """{"done":3,"total":8,"result":null}""")
        assertNull(p.result)
        val done = PlayerApi.json.decodeFromString(
            AbxProgress.serializer(),
            """{"done":8,"total":8,"result":{"correct":3,"total":8,"p":0.855,"trials":[{"xIsA":true,"saidA":false}]}}""",
        )
        assertNotNull(done.result)
        assertFalse(done.result!!.trials[0].saidA)
    }
}
