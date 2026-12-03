package dev.local.hifi.ui.components

import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.ime
import androidx.compose.foundation.layout.padding
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.layout.boundsInWindow
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalView

/**
 * The keyboard covers the bottom of a page drawn edge to edge: what is typed into must stay above
 * it. A page that ends above the player bar and the tabs shrinks only by the part of the keyboard
 * higher than that. For a scrolling page: a focused field then scrolls itself into the space left.
 */
@Composable
fun Modifier.aboveKeyboard(): Modifier {
    val density = LocalDensity.current
    val view = LocalView.current
    var gap by remember { mutableIntStateOf(0) }
    val keyboard = (WindowInsets.ime.getBottom(density) - gap).coerceAtLeast(0)
    return onGloballyPositioned { gap = view.height - it.boundsInWindow().bottom.toInt() }
        .padding(bottom = with(density) { keyboard.toDp() })
}
