package dev.local.hifi.ui.player

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import dev.local.hifi.i18n.LocalStrings
import dev.local.hifi.ui.library.PillButton
import dev.local.hifi.ui.theme.LocalTokens
import dev.local.hifi.ui.theme.Type

/**
 * Under the Signal face's verdict, where the signal isn't bit-perfect and the output can have
 * Bit-perfect mode: the way to it, in the output sheet (where the mode is turned on, with the
 * question older Android needs first).
 */
@Composable
fun BitPerfectModeLink(onOpen: () -> Unit, modifier: Modifier = Modifier) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    Column(modifier) {
        Text(s.t("bp.signalHint"), style = Type.small, color = c.mist, modifier = Modifier.padding(bottom = 10.dp))
        PillButton(s.t("bp.title"), primary = false, onClick = onOpen)
    }
}
