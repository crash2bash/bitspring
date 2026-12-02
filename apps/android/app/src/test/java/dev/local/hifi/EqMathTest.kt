package dev.local.hifi

import dev.local.hifi.core.CurveScale
import dev.local.hifi.core.EqBand
import dev.local.hifi.core.EqPreset
import dev.local.hifi.core.PlayerApi
import dev.local.hifi.core.TEMPLATES
import dev.local.hifi.core.bandDb
import dev.local.hifi.core.channelGainDb
import dev.local.hifi.core.curveDb
import dev.local.hifi.core.curvePoints
import dev.local.hifi.core.dbLines
import dev.local.hifi.core.effectivePreamp
import dev.local.hifi.core.freqLabel
import dev.local.hifi.core.isSplit
import dev.local.hifi.core.logspace
import dev.local.hifi.core.maxBoostDb
import dev.local.hifi.core.response
import dev.local.hifi.core.roundF
import dev.local.hifi.core.roundG
import dev.local.hifi.core.sections
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.double
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Test

/**
 * The Kotlin port of eqmath.ts against numbers the TypeScript itself produced
 * (src/test/resources/eq/gen.ts → reference.json): every filter kind at several frequencies,
 * gains, Qs, slopes and rates, presets' auto preamp, balance and whole response, the frequency
 * labels, the templates, and EqCurve.svelte's scale. The drawn curve must be the one that plays.
 */
class EqMathTest {
    private val json = PlayerApi.json
    private val ref: JsonObject = json.parseToJsonElement(
        javaClass.classLoader!!.getResourceAsStream("eq/reference.json")!!.bufferedReader().readText(),
    ).jsonObject

    private fun JsonElement.doubles(): DoubleArray = jsonArray.map { it.jsonPrimitive.double }.toDoubleArray()

    /** The largest difference seen, printed at the end of each test (the report quotes it). */
    private var worst = 0.0

    /** Within 1e-6 dB (the reference is written to 13 significant digits). */
    private fun near(expected: Double, actual: Double, what: String) {
        worst = maxOf(worst, kotlin.math.abs(expected - actual))
        assertEquals(what, expected, actual, 1e-6)
    }

    @org.junit.After
    fun sayWorst() = println("largest difference from the TypeScript: $worst dB")

    @Test
    fun everyFilterKindRespondsAsOnTheWeb() {
        val probes = ref.getValue("probes").doubles()
        val cases = ref.getValue("bands").jsonArray
        var checked = 0
        for (c in cases) {
            val o = c.jsonObject
            val band = json.decodeFromJsonElement(EqBand.serializer(), o.getValue("band"))
            val fs = o.getValue("fs").jsonPrimitive.double
            assertEquals("$band at $fs: sections", o.getValue("sections").jsonPrimitive.int, sections(band, fs).size)
            val db = o.getValue("db").doubles()
            probes.forEachIndexed { i, f -> near(db[i], bandDb(band, f, fs), "$band at $fs, $f Hz"); checked++ }
        }
        // (All 8 kinds, 3 rates, every slope: the case count guards against a thinned reference.)
        assertEquals(1981, cases.size)
        assertEquals(1981 * probes.size, checked)
    }

    @Test
    fun presetsPreampBalanceAndResponseAreTheWebs() {
        for (c in ref.getValue("presets").jsonArray) {
            val o = c.jsonObject
            val p = json.decodeFromJsonElement(EqPreset.serializer(), o.getValue("preset"))
            val freqs = o.getValue("freqs").doubles().toList()
            assertEquals(p.name, o.getValue("split").jsonPrimitive.content.toBoolean(), isSplit(p))
            for (fs in listOf(44100.0, 48000.0, 96000.0)) {
                val r = o.getValue("fs${fs.toInt()}").jsonObject
                near(r.getValue("maxBoost").jsonPrimitive.double, maxBoostDb(p, fs), "${p.name} max boost at $fs")
                near(r.getValue("preamp").jsonPrimitive.double, effectivePreamp(p, fs), "${p.name} preamp at $fs")
                val gain = r.getValue("gain").doubles()
                near(gain[0], channelGainDb(p, 0, fs), "${p.name} left gain")
                near(gain[1], channelGainDb(p, 1, fs), "${p.name} right gain")
                val (left, right) = response(p, freqs, fs)
                val expected = r.getValue("response").jsonArray
                val el = expected[0].doubles()
                val er = expected[1].doubles()
                freqs.indices.forEach {
                    near(el[it], left[it], "${p.name} left at ${freqs[it]} Hz, $fs")
                    near(er[it], right[it], "${p.name} right at ${freqs[it]} Hz, $fs")
                }
            }
            val curve = o.getValue("curveDb").doubles()
            listOf(5.0, 20.0, 31.0, 100.0, 990.0, 1000.0, 1500.0, 15000.0, 30000.0).forEachIndexed { i, f -> near(curve[i], curveDb(p.curve, f), "${p.name} curve at $f") }
        }
    }

    @Test
    fun logspaceAndLabels() {
        val ls = ref.getValue("logspace").jsonArray
        assertArrayEquals(ls[0].doubles(), logspace(20.0, 20000.0, 5), 1e-6)
        assertArrayEquals(ls[1].doubles(), logspace(10.0, 22000.0, 481).filterIndexed { i, _ -> i % 40 == 0 }.toDoubleArray(), 1e-6)
        for (l in ref.getValue("labels").jsonArray) {
            val f = l.jsonArray[0].jsonPrimitive.double
            assertEquals("label of $f", l.jsonArray[1].jsonPrimitive.content, freqLabel(f))
        }
    }

    @Test
    fun templatesAreTheWebs() {
        val expected = ref.getValue("templates").jsonArray
        assertEquals(expected.map { it.jsonObject.getValue("key").jsonPrimitive.content }, TEMPLATES.map { it.first })
        expected.forEachIndexed { i, t ->
            val p = json.decodeFromJsonElement(EqPreset.serializer(), t.jsonObject.getValue("preset"))
            assertEquals(p, TEMPLATES[i].second("X"))
        }
    }

    @Test
    fun theCurvesScaleIsEqCurves() {
        for (c in ref.getValue("curve").jsonArray) {
            val o = c.jsonObject
            val w = o.getValue("width").jsonPrimitive.double.toFloat()
            val h = o.getValue("height").jsonPrimitive.double.toFloat()
            val range = o.getValue("range").jsonPrimitive.int
            val s = CurveScale(w, h, range, 10f, 22f)
            val xs = o.getValue("x").doubles()
            listOf(20.0, 31.5, 1000.0, 20000.0, 25000.0).forEachIndexed { i, f -> assertEquals("x($f)", xs[i], s.x(f).toDouble(), 1e-3) }
            val fxs = o.getValue("fx").doubles()
            listOf(-5f, 0f, w / 3, w, w + 9).forEachIndexed { i, px -> assertEquals("fx($px)", fxs[i], s.fx(px), fxs[i] * 1e-6) }
            val ys = o.getValue("y").doubles()
            listOf(-40.0, -range.toDouble(), -1.5, 0.0, 3.2, range.toDouble(), 40.0).forEachIndexed { i, db -> assertEquals("y($db)", ys[i], s.y(db).toDouble(), 1e-3) }
            val dbys = o.getValue("dby").doubles()
            listOf(0f, 10f, h / 2, h - 22, h).forEachIndexed { i, py -> assertEquals("dby($py)", dbys[i], s.dby(py), 1e-4) }
            assertEquals(o.getValue("dbLines").jsonArray.map { it.jsonPrimitive.int }, dbLines(range).toList())
            assertEquals(o.getValue("points").jsonPrimitive.int, curvePoints(w))
        }
        for (r in ref.getValue("roundF").jsonArray) assertEquals(r.jsonArray[1].jsonPrimitive.double, roundF(r.jsonArray[0].jsonPrimitive.double), 0.0)
        for (r in ref.getValue("roundG").jsonArray) assertEquals(r.jsonArray[1].jsonPrimitive.double, roundG(r.jsonArray[0].jsonPrimitive.double), 0.0)
    }
}
