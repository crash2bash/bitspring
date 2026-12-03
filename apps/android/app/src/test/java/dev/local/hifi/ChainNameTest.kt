package dev.local.hifi

import dev.local.hifi.ui.player.wholeWords
import org.junit.Assert.assertEquals
import org.junit.Test

/** The signal chain's node names break between words only (SignalCard.Chain). */
class ChainNameTest {
    private val wj = '⁠'
    private val nbsp = ' '

    @Test
    fun androidsUsbDacNameKeepsItsWordsAndItsDash() {
        assertEquals("USB-${wj}Audio${nbsp}- FiiO Q7", wholeWords("USB-Audio - FiiO Q7"))
    }

    @Test
    fun aDashAtAWordsEdgeOrAloneIsLeftAsItIs() {
        assertEquals("Speaker", wholeWords("Speaker"))
        assertEquals("Q7 -", wholeWords("Q7 -"))
        assertEquals("-5 dB", wholeWords("-5 dB"))
    }

    @Test
    fun otherDashesBetweenWordsStayWithTheWordBefore() {
        assertEquals("Topping${nbsp}— E30", wholeWords("Topping — E30"))
        assertEquals("Дельта-${wj}сигма", wholeWords("Дельта-сигма"))
    }
}
