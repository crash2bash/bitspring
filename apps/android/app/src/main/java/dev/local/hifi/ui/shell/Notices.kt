package dev.local.hifi.ui.shell

import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.ui.Alignment
import dev.local.hifi.core.CrashReports
import dev.local.hifi.core.Updates
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import dev.local.hifi.ui.eq.EqHintNotice
import dev.local.hifi.ui.eq.EqualizerState

/**
 * The floating notices above the player bar, one at a time, by importance: a crash report to
 * send, then an update, then the headphone hint (the web's page decides it the same way: the
 * hint waits for the other two, so they never cover each other).
 */
enum class FloatingNotice { Crash, Update, EqHint }

/** Which notice shows, given which want to. */
fun pickNotice(crash: Boolean, update: Boolean, eqHint: Boolean): FloatingNotice? = when {
    crash -> FloatingNotice.Crash
    update -> FloatingNotice.Update
    eqHint -> FloatingNotice.EqHint
    else -> null
}

/**
 * The one place a floating notice is shown from, over the open tab: the crash report under the
 * header (it may be long, and the web's phone layout puts it there), the update and the headphone
 * hint above the player bar.
 */
@Composable
fun NoticeHost(
    eq: EqualizerState,
    crashes: CrashReports,
    updates: Updates,
    onPickHeadphones: (String) -> Unit,
    modifier: Modifier = Modifier,
) {
    val hint = eq.hint
    val which = pickNotice(crashes.report != null, updates.noticeShown, hint != null)
    Box(modifier.fillMaxSize()) {
        AnimatedContent(
            which to hint,
            modifier = Modifier.align(if (which == FloatingNotice.Crash) Alignment.TopCenter else Alignment.BottomCenter),
            transitionSpec = { (fadeIn(tween(180)) + slideInVertically(tween(220)) { it / 4 }) togetherWith fadeOut(tween(140)) },
            label = "notice",
        ) { (shown, model) ->
            val side = Modifier.padding(horizontal = 12.dp)
            when (shown) {
                FloatingNotice.EqHint -> if (model != null) EqHintNotice(
                    model,
                    onPick = { onPickHeadphones(model) },
                    onDismiss = { eq.dismissHint() },
                    modifier = side,
                )
                FloatingNotice.Crash -> CrashNotice(crashes, side.padding(top = 4.dp).heightIn(max = 560.dp).verticalScroll(rememberScrollState()))
                FloatingNotice.Update -> UpdateNotice(updates, side)
                null -> {}
            }
        }
    }
}
