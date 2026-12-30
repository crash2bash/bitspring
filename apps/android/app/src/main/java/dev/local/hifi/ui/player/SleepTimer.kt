package dev.local.hifi.ui.player

import android.os.SystemClock
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.produceState
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.dp
import dev.local.hifi.R
import dev.local.hifi.core.PlayerState
import dev.local.hifi.core.SLEEP_MINUTES
import dev.local.hifi.core.SleepTimer
import dev.local.hifi.core.clock
import dev.local.hifi.i18n.LocalStrings
import dev.local.hifi.i18n.Strings
import dev.local.hifi.ui.components.Ic
import dev.local.hifi.ui.library.PillButton
import dev.local.hifi.ui.theme.LocalTokens
import dev.local.hifi.ui.theme.Type
import kotlinx.coroutines.delay

/** The time left on [timer] as the clock runs ("24:10"), read again each second; null for none
 *  and for the end of the track. */
@Composable
private fun sleepClock(timer: SleepTimer?): String? {
    val left by produceState(timer?.secondsLeft(SystemClock.elapsedRealtime()), timer) {
        value = timer?.secondsLeft(SystemClock.elapsedRealtime())
        while (timer?.endsAt != null) {
            // (To the next whole second of what is left, so none is skipped or shown twice.)
            delay((timer.endsAt - SystemClock.elapsedRealtime()).mod(1000L) + 1)
            value = timer.secondsLeft(SystemClock.elapsedRealtime())
        }
    }
    return left?.let { clock(it.toDouble()) }
}

private fun Strings.sleepState(timer: SleepTimer?, left: String?): String? = when {
    timer == null -> null
    left != null -> t("sleep.left", "time" to left)
    else -> t("sleep.leftTrack")
}

/**
 * The sleep timer's key, at the end of the row under the cover: a moon, dim while no timer is
 * set; lit, with the time left, while one runs (the moon alone for the end of the track, and
 * where the time doesn't fit).
 */
@Composable
fun SleepKey(timer: SleepTimer?, enabled: Boolean, onOpen: () -> Unit, modifier: Modifier = Modifier) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    val left = sleepClock(timer)
    val label = s.t("sleep.title")
    val state = s.sleepState(timer, left)
    Row(
        modifier.height(32.dp).widthIn(min = 48.dp).alpha(if (enabled) 1f else 0.38f).clip(RoundedCornerShape(16.dp))
            .clickable(enabled = enabled, role = Role.Button, onClick = onOpen)
            .semantics {
                contentDescription = label
                if (state != null) stateDescription = state
            }
            .padding(horizontal = 10.dp),
        horizontalArrangement = Arrangement.End,
        verticalAlignment = Alignment.CenterVertically,
    ) {
        if (left != null) {
            WholeOrNone(Modifier.weight(1f, fill = false).clearAndSetSemantics { }) {
                Text(left, style = Type.figures, color = c.on, maxLines = 1, softWrap = false, modifier = Modifier.padding(end = 6.dp))
            }
        }
        Ic(R.drawable.ic_bedtime, if (timer != null) c.on else c.mistDim, size = 18.dp)
    }
}

/** Its content where all of it fits, else nothing: a time cut short would read as another. */
@Composable
private fun WholeOrNone(modifier: Modifier = Modifier, content: @Composable () -> Unit) {
    Layout(content, modifier) { measurables, constraints ->
        val p = measurables.first().measure(Constraints())
        if (p.width > constraints.maxWidth) layout(0, 0) {} else layout(p.width, p.height) { p.placeRelative(0, 0) }
    }
}

/**
 * The sleep timer's sheet: what it does or how long it still has, the times to choose from, the
 * end of the track (while there is one), and off. A choice starts it over and closes the sheet.
 */
@Composable
fun SleepSheetContent(player: PlayerState, onPicked: () -> Unit) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    val timer = player.sleep
    Text(s.t("sleep.title"), style = Type.heading, color = c.on)
    Text(
        s.sleepState(timer, sleepClock(timer)) ?: s.t("sleep.help"),
        style = Type.body,
        color = c.mist,
        modifier = Modifier.padding(top = 4.dp, bottom = 16.dp),
    )
    FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        SLEEP_MINUTES.forEach { n ->
            PillButton(s.t("sleep.minutes", "n" to n), primary = false) {
                player.sleepIn(n)
                onPicked()
            }
        }
        PillButton(s.t("sleep.track"), primary = timer != null && timer.endsAt == null, enabled = player.canSleepAfterTrack) {
            player.sleepAfterTrack()
            onPicked()
        }
    }
    if (timer != null) {
        PillButton(s.t("sleep.off"), primary = true, modifier = Modifier.padding(top = 20.dp)) {
            player.sleepOff()
            onPicked()
        }
    }
}
