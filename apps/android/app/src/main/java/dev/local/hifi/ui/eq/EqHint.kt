package dev.local.hifi.ui.eq

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.dropShadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.shadow.Shadow
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.paneTitle
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.DpOffset
import androidx.compose.ui.unit.dp
import dev.local.hifi.i18n.LocalStrings
import dev.local.hifi.ui.components.Dot
import dev.local.hifi.ui.components.QuietLink
import dev.local.hifi.ui.library.PillButton
import dev.local.hifi.ui.theme.LocalTokens
import dev.local.hifi.ui.theme.Look
import dev.local.hifi.ui.theme.Type
import dev.local.hifi.ui.theme.glass

/**
 * The headphone hint (EqHint.svelte): the picked Bluetooth output looks like headphones there
 * are correction profiles for, and its EQ was never set up. An offer, never more: nothing is
 * switched on from here; "Choose" opens the headphone picker with the model typed in. Its dot is
 * porcelain, not violet: nothing is processed yet.
 */
@Composable
fun EqHintNotice(model: String, onPick: () -> Unit, onDismiss: () -> Unit, modifier: Modifier = Modifier) {
    val s = LocalStrings.current
    val t = LocalTokens.current
    val c = t.colors
    val shape = RoundedCornerShape(24.dp)
    val surface = if (t.look == Look.Glass) {
        Modifier.glass(shape)
    } else {
        Modifier.dropShadow(shape, Shadow(radius = 30.dp, color = Color(0x8C050C0F), offset = DpOffset(0.dp, 12.dp)))
            .clip(shape).background(c.raised).border(1.dp, c.outline, shape)
    }
    Column(
        modifier.widthIn(max = 520.dp).fillMaxWidth().then(surface)
            .semantics {
                paneTitle = s.t("eq.hpTitle")
                liveRegion = LiveRegionMode.Polite
            }
            .padding(start = 18.dp, end = 18.dp, top = 16.dp, bottom = 12.dp),
    ) {
        Row(verticalAlignment = Alignment.Top) {
            Dot(c.on, Modifier.padding(top = 7.dp), size = 7.dp)
            Text(s.t("eqHint.text", "model" to model), style = Type.label, color = c.on, modifier = Modifier.padding(start = 10.dp))
        }
        Row(Modifier.padding(top = 12.dp), horizontalArrangement = Arrangement.spacedBy(16.dp), verticalAlignment = Alignment.CenterVertically) {
            PillButton(s.t("eqHint.pick"), primary = true, onClick = onPick)
            QuietLink(s.t("eqHint.dismiss"), onDismiss)
        }
    }
}
