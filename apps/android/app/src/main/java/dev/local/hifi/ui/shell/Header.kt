package dev.local.hifi.ui.shell

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.local.hifi.R
import dev.local.hifi.i18n.LocalStrings
import dev.local.hifi.ui.components.Dot
import dev.local.hifi.ui.components.Ic
import dev.local.hifi.ui.theme.LocalLive
import dev.local.hifi.ui.theme.LocalTokens
import dev.local.hifi.ui.theme.Look
import dev.local.hifi.ui.theme.Type
import dev.local.hifi.ui.theme.glass

/**
 * The row over every tab: the output (a dot in the signal's colour, its name), the sound
 * processing ("Enhancers") and the settings. Material puts the output first, as the thing
 * you check most; glass keeps all three as capsules at the end, over the cover's colours.
 */
@Composable
fun Header(deviceName: String, onDevice: () -> Unit, onEnhancers: () -> Unit, onSettings: () -> Unit, modifier: Modifier = Modifier) {
    val t = LocalTokens.current
    val s = LocalStrings.current
    val c = t.colors
    val glass = t.look == Look.Glass
    val pill = RoundedCornerShape(20.dp)
    Row(modifier.fillMaxWidth().height(56.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        val output = @Composable {
            Row(
                Modifier.height(40.dp).widthIn(max = 200.dp)
                    .then(if (glass) Modifier.glass(pill) else Modifier.clip(pill).background(c.raised))
                    .clickable(role = Role.Button, onClickLabel = s.t("dev.choose"), onClick = onDevice)
                    .padding(start = 14.dp, end = if (glass) 12.dp else 8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Dot(LocalLive.current.live)
                Text(
                    deviceName.ifEmpty { s.t("dev.choose") },
                    style = Type.label,
                    color = c.on,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.padding(start = 8.dp, end = 4.dp).weight(1f, fill = false),
                )
                Ic(if (glass) R.drawable.ic_keyboard_arrow_down else R.drawable.ic_arrow_drop_down, c.on, size = if (glass) 20.dp else 24.dp)
            }
        }
        val enhancers = @Composable {
            Row(
                Modifier.height(40.dp)
                    .then(if (glass) Modifier.glass(pill) else Modifier.clip(pill).border(1.dp, c.outline, pill))
                    .clickable(role = Role.Button, onClick = onEnhancers)
                    .padding(start = if (glass) 14.dp else 12.dp, end = if (glass) 14.dp else 16.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                if (!glass) Ic(R.drawable.ic_tune, c.on, Modifier.padding(end = 6.dp), size = 18.dp)
                Text(s.t("enh.button"), style = Type.label, color = c.on, maxLines = 1)
            }
        }
        val settings = @Composable {
            Box(
                Modifier.size(40.dp)
                    .then(if (glass) Modifier.glass(CircleShape) else Modifier.clip(CircleShape))
                    .clickable(role = Role.Button, onClick = onSettings),
                contentAlignment = Alignment.Center,
            ) {
                Ic(R.drawable.ic_settings, if (glass) c.on else c.mist, size = if (glass) 20.dp else 24.dp, label = s.t("settings.label"))
            }
        }
        if (glass) {
            Spacer(Modifier.weight(1f))
            enhancers()
            output()
            settings()
        } else {
            output()
            Spacer(Modifier.weight(1f))
            enhancers()
            settings()
        }
    }
}
