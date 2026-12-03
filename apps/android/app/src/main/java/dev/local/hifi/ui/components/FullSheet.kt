package dev.local.hifi.ui.components

import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.ime
import androidx.compose.foundation.layout.union
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.local.hifi.R
import dev.local.hifi.i18n.LocalStrings
import dev.local.hifi.ui.theme.LocalTokens
import dev.local.hifi.ui.theme.Look
import dev.local.hifi.ui.theme.Type

/** What a full-screen sheet is filled with: opaque in both looks (blur behind a sheet that
 *  covers the screen stuttered on phones, and it reads better solid). */
@Composable
fun sheetColor(): Color {
    val t = LocalTokens.current
    return if (t.look == Look.Glass) Color(0xFF111925) else t.colors.panel
}

/**
 * A sheet over the whole screen (the web's phone sheet with its SheetBar): a bar with the close
 * key and the title, and the content under it. It rises from the bottom; Back closes it.
 */
@Composable
fun FullSheet(visible: Boolean, title: String, onClose: () -> Unit, content: @Composable ColumnScope.() -> Unit) {
    AnimatedVisibility(
        visible,
        enter = slideInVertically(tween(260)) { it / 8 } + fadeIn(tween(200)),
        exit = slideOutVertically(tween(200)) { it / 8 } + fadeOut(tween(160)),
    ) {
        // Registered as the sheet appears, so it is the newest Back handler: one held from the
        // start lost to a page's (an album's) registered later, and Back left the page under it.
        BackHandler(enabled = visible, onBack = onClose)
        val c = LocalTokens.current.colors
        val s = LocalStrings.current
        Column(
            Modifier.fillMaxSize().background(sheetColor())
                // (Touches stop here: nothing under the sheet is reached through it.)
                .pointerInput(Unit) { detectTapGestures { } }
                .windowInsetsPadding(WindowInsets.statusBars)
                // (The keyboard's height counts the navigation bar under it: the larger of the two.)
                .windowInsetsPadding(WindowInsets.navigationBars.union(WindowInsets.ime)),
        ) {
            Row(Modifier.fillMaxWidth().height(56.dp).padding(horizontal = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                Box(Modifier.size(48.dp).clip(CircleShape).clickable(role = Role.Button, onClick = onClose), contentAlignment = Alignment.Center) {
                    Ic(R.drawable.ic_close, c.on, label = s.t("q.close"))
                }
                Text(title, style = Type.section, color = c.on, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.padding(start = 4.dp).weight(1f))
            }
            content()
        }
    }
}
