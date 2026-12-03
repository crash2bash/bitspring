package dev.local.hifi.ui.shell

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import dev.local.hifi.R
import dev.local.hifi.core.offersDop
import dev.local.hifi.ui.components.Ic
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
import android.os.SystemClock
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import dev.local.hifi.core.Device
import dev.local.hifi.core.OutputVolume
import dev.local.hifi.core.PlayerState
import dev.local.hifi.core.khz
import dev.local.hifi.ui.settings.SwitchRow
import dev.local.hifi.ui.player.UsbNoAccessNotice
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import kotlinx.coroutines.delay
import kotlin.math.roundToInt
import dev.local.hifi.core.deviceLabel
import dev.local.hifi.core.transportLabel
import dev.local.hifi.i18n.LocalStrings
import dev.local.hifi.ui.components.Dot
import dev.local.hifi.ui.theme.LocalLive
import dev.local.hifi.ui.theme.LocalTokens
import dev.local.hifi.ui.theme.Look
import dev.local.hifi.ui.theme.Type

/** The header's sheets (the processing one covers the whole screen: EnhancersSheet). */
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
        // (Scrolls: with network players found and every option shown it outgrows a small phone.)
        Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).windowInsetsPadding(WindowInsets.navigationBars).padding(start = 24.dp, end = 24.dp, bottom = 24.dp)) {
            content()
        }
    }
}

/**
 * The outputs to play to (DevicePicker.svelte): the list, read again while the sheet is open
 * (network players answer a few seconds after a search), the one picked with the signal's dot,
 * its volume when it has one of its own, Android's "Bit-perfect for USB DACs" switch, DSD over
 * DoP for a DAC that says how far it carries it, and the left/right channel check.
 */
@Composable
fun OutputSheetContent(player: PlayerState, onPicked: () -> Unit) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    // Only while the app is in sight: a phone locked with the sheet open stops searching the network.
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    LaunchedEffect(lifecycle) {
        lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) {
            while (true) {
                player.refreshDevices(search = true)
                delay(3000)
            }
        }
    }
    val selected = player.selected
    val current = player.devices.find { it.uid == selected }
    Text(s.t("dev.dialog"), style = Type.heading, color = c.on, modifier = Modifier.padding(bottom = 12.dp))
    Column(Modifier.selectableGroup()) {
        player.devices.filter { !it.network }.forEach { d -> DeviceRow(d, d.uid == selected) { player.pickDevice(d.uid); onPicked() } }
        Text(s.t("dev.network"), style = Type.label, color = c.mist, modifier = Modifier.padding(top = 12.dp, bottom = 4.dp))
        val network = player.devices.filter { it.network }
        if (network.isEmpty()) Text(s.t("dev.networkSearching"), style = Type.small, color = c.mistDim)
        network.forEach { d -> DeviceRow(d, d.uid == selected) { player.pickDevice(d.uid); onPicked() } }
    }
    if (current != null) OutputVolumeRow(player, current)
    if (current?.network == true) {
        Text(s.t("dev.networkHelp"), style = Type.small, color = c.mist, modifier = Modifier.padding(top = 12.dp))
    } else {
        SwitchRow(s.t("dev.androidExclusive"), s.t("dev.androidExclusiveHelp"), null, player.exclusive, padded = false, onChange = player::pickExclusive)
        player.usbNoAccess?.let { UsbNoAccessNotice(it, player::askUsbAgain, Modifier.padding(top = 4.dp)) }
    }
    // By settings key: on Android the uid changes each time the DAC is plugged in, the key doesn't.
    if (current != null && offersDop(current)) {
        SwitchRow(
            s.t("dev.dop"),
            s.t("dev.dopHelp", "device" to s.deviceLabel(current.name), "max" to current.maxDop),
            null,
            current.key in player.dopDevices,
            padded = false,
            onChange = player::setDop,
        )
    }
    ChannelTestRow(enabled = current != null) {
        onPicked()
        player.channelTest(s.t("test.title"), s.t("test.subtitle"))
    }
}

/** "Check left and right channels": a low tone on the left, then a high one on the right. The
 *  sheet closes, and the player shows the test while it plays. */
@Composable
private fun ChannelTestRow(enabled: Boolean, onTest: () -> Unit) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    Row(
        Modifier.fillMaxWidth().padding(top = 4.dp).clip(RoundedCornerShape(16.dp))
            .clickable(enabled = enabled, role = Role.Button, onClick = onTest)
            .alpha(if (enabled) 1f else 0.45f)
            .padding(vertical = 14.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Ic(R.drawable.ic_headphones, c.on, size = 24.dp)
        Column(Modifier.weight(1f).padding(start = 16.dp)) {
            Text(s.t("dev.test"), style = Type.bodyLarge, color = c.on)
            Text(s.t("dev.testHelp"), style = Type.body, color = c.mist, modifier = Modifier.padding(top = 2.dp))
        }
    }
}

@Composable
private fun DeviceRow(d: Device, on: Boolean, onPick: () -> Unit) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    Row(
        Modifier.fillMaxWidth().heightIn(min = 56.dp).selectable(on, role = Role.RadioButton, onClick = onPick),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        RadioButton(selected = on, onClick = null, colors = RadioButtonDefaults.colors(selectedColor = c.mark, unselectedColor = c.mist))
        Column(Modifier.weight(1f).padding(start = 16.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(if (d.isDefault) s.t("dev.default", "name" to s.deviceLabel(d.name)) else s.deviceLabel(d.name), style = Type.bodyLarge, color = c.on)
                if (on) Dot(LocalLive.current.live, Modifier.padding(start = 8.dp))
            }
            val upTo = d.rates.maxOrNull()?.let { s.t("dev.upTo", "rate" to s.khz(it)) }
            val details = s.list(
                *(if (d.network) arrayOf(d.model, d.protocol, upTo) else arrayOf(s.transportLabel(d.transport), upTo)),
                if (!d.bitPerfectCapable) s.t("dev.noBitPerfect") else null,
            )
            Text(details, style = Type.body, color = c.mist)
        }
    }
}

/**
 * The output's own volume, when it has one: a network player's, or a USB DAC's while our driver
 * plays on it (the DAC's own, or the player's where the DAC has none). Read again every second
 * (the volume keys move it too, and it comes and goes with playback), not while it is being
 * moved; a move goes out 120 ms after the finger stops.
 */
@Composable
private fun OutputVolumeRow(player: PlayerState, device: Device) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    var volume by remember(device.uid) { mutableStateOf<OutputVolume?>(null) }
    var lastInput by remember { mutableLongStateOf(0L) }
    // (In sight only, as the device search above.)
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    LaunchedEffect(device.uid, lifecycle) {
        lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) {
            while (true) {
                if (SystemClock.uptimeMillis() - lastInput >= 1500) volume = runCatching { player.outputVolume(device.uid) }.getOrNull()
                if (device.network) break
                delay(1000)
            }
        }
    }
    val v = volume ?: return
    LaunchedEffect(v.level, lastInput) {
        if (lastInput == 0L) return@LaunchedEffect
        delay(120)
        player.setOutputVolume(device.uid, v.level)
    }
    Column(Modifier.fillMaxWidth().padding(top = 12.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(s.t("dev.volume"), style = Type.bodyLarge, color = c.on, modifier = Modifier.weight(1f))
            Text(s.num(v.level), style = Type.figures, color = c.mist)
        }
        Slider(
            value = v.level.toFloat(),
            onValueChange = {
                volume = v.copy(level = it.roundToInt())
                lastInput = SystemClock.uptimeMillis()
            },
            valueRange = 0f..100f,
            enabled = v.kind != "fixed",
            colors = SliderDefaults.colors(thumbColor = c.mark, activeTrackColor = c.played, inactiveTrackColor = c.track),
        )
        val note = when (v.kind) {
            "software" -> s.t("dev.volumeSoftware")
            "fixed" -> if (player.now?.signal?.dsdOut != null) s.t("dev.volumeFixedEncoded", "option" to s.t("enh.dsd"), "panel" to s.t("enh.button"))
            else s.t("dev.volumeFixed", "option" to s.t("dev.dop"))
            else -> null
        }
        if (note != null) Text(note, style = Type.small, color = c.mist)
    }
}
