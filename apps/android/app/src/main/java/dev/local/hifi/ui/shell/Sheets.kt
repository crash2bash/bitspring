package dev.local.hifi.ui.shell

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.BottomSheetDefaults
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.RadioButton
import androidx.compose.material3.RadioButtonDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.unit.dp
import dev.local.hifi.core.Device
import dev.local.hifi.core.deviceLabel
import dev.local.hifi.core.transportLabel
import dev.local.hifi.i18n.LocalStrings
import dev.local.hifi.ui.components.Dot
import dev.local.hifi.ui.theme.LocalLive
import dev.local.hifi.ui.theme.LocalTokens
import dev.local.hifi.ui.theme.Look
import dev.local.hifi.ui.theme.Type

/** The header's sheets. */
enum class Sheet { Output, Enhancers }

/**
 * A sheet from the bottom. In the glass look it is opaque: blurring behind a sheet that covers
 * most of the screen stuttered on phones in the web app, and it reads better solid.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun AppSheet(onDismiss: () -> Unit, content: @Composable () -> Unit) {
    val t = LocalTokens.current
    val glass = t.look == Look.Glass
    val shape = RoundedCornerShape(topStart = 28.dp, topEnd = 28.dp)
    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        shape = shape,
        containerColor = if (glass) Color(0xFF111925) else t.colors.panel,
        contentColor = t.colors.on,
        scrimColor = Color.Black.copy(alpha = if (glass) 0.45f else 0.5f),
        dragHandle = { BottomSheetDefaults.DragHandle(color = t.colors.outline) },
    ) {
        Column(Modifier.fillMaxWidth().windowInsetsPadding(WindowInsets.navigationBars).padding(start = 24.dp, end = 24.dp, bottom = 24.dp)) {
            content()
        }
    }
}

/** The outputs to play to; the one picked carries the signal's dot. */
@Composable
fun OutputSheetContent(devices: List<Device>, selected: Device?, onPick: (Device) -> Unit) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    Text(s.t("dev.dialog"), style = Type.heading, color = c.on, modifier = Modifier.padding(bottom = 12.dp))
    Column(Modifier.selectableGroup()) {
        devices.forEach { d ->
            val on = d.uid == selected?.uid
            Row(
                Modifier.fillMaxWidth().heightIn(min = 56.dp).selectable(on, role = Role.RadioButton) { onPick(d) },
                verticalAlignment = Alignment.CenterVertically,
            ) {
                RadioButton(selected = on, onClick = null, colors = RadioButtonDefaults.colors(selectedColor = c.mark, unselectedColor = c.mist))
                Column(Modifier.weight(1f).padding(start = 16.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text(s.deviceLabel(d.name), style = Type.bodyLarge, color = c.on)
                        if (on) Dot(LocalLive.current.live, Modifier.padding(start = 8.dp))
                    }
                    val details = s.list(
                        s.transportLabel(d.transport),
                        d.rates.maxOrNull()?.let { s.t("dev.upTo", "rate" to s.num(it / 1000.0)) },
                        if (!d.bitPerfectCapable) s.t("dev.noBitPerfect") else null,
                    )
                    Text(details, style = Type.body, color = c.mist)
                }
            }
        }
    }
}

/** The sound processing of the output picked: what changes the signal, per output. */
@Composable
fun EnhancersSheetContent(deviceName: String) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    Text(s.t("enh.dialog"), style = Type.heading, color = c.on)
    if (deviceName.isNotEmpty()) Text(s.t("enh.forDevice", "device" to s.deviceLabel(deviceName)), style = Type.label, color = c.mist, modifier = Modifier.padding(top = 4.dp))
    Text(
        s.t("enh.perDevice"),
        style = Type.body,
        color = c.mist,
        modifier = Modifier.padding(top = 16.dp),
    )
}
