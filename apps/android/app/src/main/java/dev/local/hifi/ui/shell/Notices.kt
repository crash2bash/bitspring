package dev.local.hifi.ui.shell

import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.layout.padding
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
 * The one place a floating notice is shown from. [crash] and [update] say whether those notices
 * want the place; the native app has neither yet, so they come in as false and the hint shows
 * whenever it has something to offer.
 */
@Composable
fun NoticeHost(eq: EqualizerState, onPickHeadphones: (String) -> Unit, modifier: Modifier = Modifier, crash: Boolean = false, update: Boolean = false) {
    val hint = eq.hint
    val which = pickNotice(crash, update, hint != null)
    AnimatedContent(
        which to hint,
        modifier = modifier,
        transitionSpec = { (fadeIn(tween(180)) + slideInVertically(tween(220)) { it / 4 }) togetherWith fadeOut(tween(140)) },
        label = "notice",
    ) { (shown, model) ->
        when (shown) {
            FloatingNotice.EqHint -> if (model != null) EqHintNotice(
                model,
                onPick = { onPickHeadphones(model) },
                onDismiss = { eq.dismissHint() },
                modifier = Modifier.padding(horizontal = 12.dp),
            )
            // (Drawn by their own tasks' code when the native app has them.)
            FloatingNotice.Crash, FloatingNotice.Update, null -> {}
        }
    }
}
