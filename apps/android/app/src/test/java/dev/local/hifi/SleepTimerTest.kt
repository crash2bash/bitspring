package dev.local.hifi

import dev.local.hifi.core.Backend
import dev.local.hifi.core.BackendEvent
import dev.local.hifi.core.PlayerApi
import dev.local.hifi.core.SleepTimer
import dev.local.hifi.core.Status
import dev.local.hifi.core.steady
import kotlinx.coroutines.flow.emptyFlow
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The sleep timer as the core tells of it and as the player shows it. */
class SleepTimerTest {
    private val json = Json { ignoreUnknownKeys = true }

    @Test
    fun theStatusSaysNoneATimeOrTheEndOfTheTrack() {
        assertNull(json.decodeFromString<Status>("""{"sleep":null}""").sleep)
        assertNull(json.decodeFromString<Status>("{}").sleep)
        assertEquals(SleepTimer(1_800_000L), json.decodeFromString<Status>("""{"sleep":{"endsAt":1800000}}""").sleep)
        assertEquals(SleepTimer(), json.decodeFromString<Status>("""{"sleep":{"endsAt":null}}""").sleep)
    }

    @Test
    fun theTimeLeftReachesZeroOnlyAtTheEnd() {
        val t = SleepTimer(endsAt = 100_000)
        assertEquals(60L, t.secondsLeft(40_000))
        assertEquals(60L, t.secondsLeft(40_001))
        assertEquals(59L, t.secondsLeft(41_000))
        assertEquals(1L, t.secondsLeft(99_999))
        assertEquals(0L, t.secondsLeft(100_000))
        assertEquals(0L, t.secondsLeft(500_000))
        assertNull(SleepTimer().secondsLeft(0))
    }

    /** The player's screen isn't composed again while a timer runs, only when it is set or over. */
    @Test
    fun aRunningTimerKeepsTheStatusSteady() {
        val s = Status(active = true, position = 1.0, sleep = SleepTimer(5))
        assertEquals(s.steady(), s.copy(position = 2.0).steady())
        assertTrue(s.steady() != s.copy(sleep = null).steady())
    }

    /** What the core's `set_sleep_timer` is sent for each of the three. */
    @Test
    fun theCommandSaysMinutesTheEndOfTheTrackOrNeither() = runBlocking {
        val sent = mutableListOf<String>()
        val api = PlayerApi(object : Backend {
            override val events = emptyFlow<BackendEvent>()
            override suspend fun invoke(command: String, argsJson: String): String {
                sent += "$command $argsJson"
                return "null"
            }
        })
        api.setSleepTimer(minutes = 30)
        api.setSleepTimer(endOfTrack = true)
        api.setSleepTimer()
        assertEquals(
            listOf(
                """set_sleep_timer {"minutes":30,"endOfTrack":false}""",
                """set_sleep_timer {"minutes":null,"endOfTrack":true}""",
                """set_sleep_timer {"minutes":null,"endOfTrack":false}""",
            ),
            sent,
        )
    }
}
