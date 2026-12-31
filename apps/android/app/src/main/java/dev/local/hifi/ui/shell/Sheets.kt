package dev.local.hifi.ui.shell

import android.util.Log
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import dev.local.hifi.R
import dev.local.hifi.core.offersDop
import dev.local.hifi.core.bitPerfectOffer
import dev.local.hifi.core.asksBeforeBitPerfect
import dev.local.hifi.ui.components.Segment
import dev.local.hifi.ui.components.SegmentedRow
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
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import android.content.ClipData
import android.os.Build
import androidx.annotation.DrawableRes
import android.content.ClipboardManager
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.platform.LocalContext
import kotlinx.coroutines.CancellationException
import dev.local.hifi.core.Device
import dev.local.hifi.ui.library.PillButton
import kotlinx.coroutines.launch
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
enum class Sheet { Output, Enhancers, Sleep }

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
 * its volume when it has one of its own, Android's "Bit-perfect for USB DACs" switch, the
 * track's own rate on a built-in DAC, how DSD goes to a DAC (PCM, DoP or native) and its report,
 * the left/right channel check, and the output log to send us.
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
    if (current != null) BitPerfectRow(player, current)
    if (current != null) {
        OutputVolumeRow(player, current)
        FixedVolumeRow(player, current)
    }
    if (current?.network == true) {
        Text(s.t("dev.networkHelp"), style = Type.small, color = c.mist, modifier = Modifier.padding(top = 12.dp))
    } else {
        SwitchRow(s.t("dev.androidExclusive"), s.t("dev.androidExclusiveHelp"), null, player.exclusive, padded = false, onChange = player::pickExclusive)
        player.usbNoAccess?.let { UsbNoAccessNotice(it, player::askUsbAgain, Modifier.padding(top = 4.dp)) }
    }
    // By settings key: on Android the uid changes each time the DAC is plugged in, the key doesn't.
    if (current != null && (offersDop(current) || current.nativeDsd != null)) DsdModeRow(player, current)
    if (current != null && current.transport == "Usb" && player.exclusive) DacReportRow(player, current)
    // "Check left and right channels": a low tone on the left, then a high one on the right. The
    // sheet closes, and the player shows the test while it plays.
    ToolRow(R.drawable.ic_headphones, s.t("dev.test"), s.t("dev.testHelp"), enabled = current != null) {
        onPicked()
        player.channelTest(s.t("test.title"), s.t("test.subtitle"))
    }
    OutputLogRow(player)
}

/**
 * How DSD goes to the DAC: one choice of PCM, DoP and native (each where the DAC offers it), with
 * what the choice means for it. Native on a DAC it isn't confirmed for yet goes through the
 * one-time listening check first: its volume down, what plays starts again natively, and the
 * listener says what they hear. Never a brand or model name: the DAC's own name only.
 */
@Composable
private fun DsdModeRow(player: PlayerState, device: Device) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    val native = device.nativeDsd
    // Native goes only over our own driver ("Bit-perfect for USB DACs"): without it a Native
    // choice stays as it was (shown, and the reason it plays as PCM said), but none is made and
    // no listening check starts.
    val nativeOn = native != null && player.exclusive
    val mode = player.dsdModeOf(device.key).let { if (it == "native" && native == null) "pcm" else if (it == "dop" && !offersDop(device)) "pcm" else it }
    val check = player.listening?.takeIf { it.uid == device.uid }
    Text(s.t("dev.dsdMode"), style = Type.bodyLarge, color = c.on, modifier = Modifier.padding(top = 16.dp, bottom = 8.dp))
    SegmentedRow(
        listOf(
            Segment("pcm", s.t("dev.dsdPcm")),
            Segment("dop", "DoP", enabled = offersDop(device)),
            Segment("native", s.t("dev.dsdNative"), enabled = nativeOn),
        ),
        selected = if (check != null) "native" else mode,
        onSelect = { m ->
            when {
                check != null -> {}
                m == "native" && !nativeOn -> {}
                m == "native" && native?.confirmed == false -> player.startListeningCheck()
                else -> player.setDsdMode(m)
            }
        },
        modifier = Modifier.fillMaxWidth(),
        shrink = true,
    )
    val label = s.deviceLabel(device.name)
    val help = when {
        check != null -> null
        mode == "dop" -> s.t("dev.dopHelp", "device" to label, "max" to device.maxDop)
        native != null && !player.exclusive -> s.t("dev.nativeNeedsBitPerfect", "device" to label, "setting" to s.t("dev.androidExclusive"))
        mode == "native" && native?.confirmed == true -> s.t("dev.nativeConfirmed", "device" to label, "max" to dsdUpTo(native.rates))
        mode == "native" -> s.t("dev.nativeShouldWork", "device" to label)
        native != null -> s.t(if (native.confirmed) "dev.nativeOfferedConfirmed" else "dev.nativeOffered", "device" to label, "max" to dsdUpTo(native.rates))
        else -> s.t("dev.dsdPcmHelp")
    }
    if (help != null) Text(help, style = Type.small, color = c.mist, modifier = Modifier.padding(top = 6.dp))
    if (check != null) ListeningCheckCard(player, check)
}

/** "DSD256": the highest DSD rate (Hz) by its usual name (multiples of 44.1 kHz; a 48 kHz family
 *  rate counts by its own multiple). */
private fun dsdUpTo(rates: List<Int>): String? = rates.maxOrNull()?.let { hz ->
    val base = if (hz % 44_100 == 0) 44_100 else 48_000
    "DSD${hz / base}"
}

/** The listening check while it runs: first the volume (nothing plays natively before the
 *  listener starts it), then the answers, once native DSD has played for a few seconds. */
@Composable
private fun ListeningCheckCard(player: PlayerState, check: PlayerState.ListeningCheck) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    val playing = check.started && player.now?.signal?.native != null && player.selected == check.uid && !player.status.paused
    // Seconds of native music heard, counted only while the place moves on: a paused start, a
    // stream still buffering (idle on the wire) or a finished track answers nothing.
    var heard by remember(check) { mutableIntStateOf(0) }
    LaunchedEffect(check, playing) {
        var at = player.status.position
        while (playing) {
            delay(1000)
            val now = player.status.position
            if (now > at + 0.5 && player.status.active) heard++
            at = now
        }
    }
    Column(Modifier.fillMaxWidth().padding(top = 10.dp).clip(RoundedCornerShape(16.dp)).background(c.control).padding(14.dp)) {
        Text(s.t("listen.title"), style = Type.bodyLarge, color = c.on)
        Text(
            // (Always: the cap is set on the stream as it starts, which the app doesn't see.)
            s.t("listen.turnDown"),
            style = Type.small, color = c.mist, modifier = Modifier.padding(top = 4.dp),
        )
        if (check.started) {
            Text(
                s.t(if (playing && heard >= LISTEN_SECONDS) "listen.question" else "listen.playDsd"),
                style = Type.body, color = c.on, modifier = Modifier.padding(top = 8.dp),
            )
        }
        FlowRow(Modifier.padding(top = 10.dp), horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            if (!check.started) PillButton(s.t("listen.start"), primary = true, onClick = player::beginListening)
            if (playing && heard >= LISTEN_SECONDS) {
                PillButton(s.t("listen.clean"), primary = true) { player.answerListeningCheck("clean") }
                PillButton(s.t("listen.noise"), primary = false) { player.answerListeningCheck("noise") }
                PillButton(s.t("listen.oneSide"), primary = false) { player.answerListeningCheck("oneSide") }
                PillButton(s.t("listen.silent"), primary = false) { player.answerListeningCheck("silent") }
            }
            PillButton(s.t("listen.cancel"), primary = false, onClick = player::cancelListeningCheck)
        }
    }
}

/** How long native DSD plays before the listening check takes an answer. */
private const val LISTEN_SECONDS = 3

/** "Copy DAC report": what our driver knows of the DAC and how it plays it, as plain text for the
 *  clipboard (nothing is sent anywhere). Before our driver has opened the DAC there is none yet. */
@Composable
private fun DacReportRow(player: PlayerState, device: Device) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var said by remember(device.uid) { mutableStateOf<String?>(null) }
    Row(Modifier.fillMaxWidth().padding(top = 12.dp), verticalAlignment = Alignment.CenterVertically) {
        PillButton(s.t("dev.copyReport"), primary = false) {
            scope.launch {
                val mode = when (player.dsdModeOf(device.key)) {
                    "native" -> "Native"
                    "dop" -> "DoP"
                    else -> "PCM"
                }
                val report = runCatching { player.dacReport(device.uid, mode) }.getOrNull()
                val clipboard = context.getSystemService(ClipboardManager::class.java)
                said = when {
                    report == null -> s.t("dev.reportNone")
                    clipboard == null -> s.t("dev.reportNoClipboard")
                    else -> {
                        clipboard.setPrimaryClip(ClipData.newPlainText(s.t("dev.copyReport"), report))
                        s.t("dev.reportCopied")
                    }
                }
            }
        }
        said?.let { Text(it, style = Type.small, color = c.mist, modifier = Modifier.padding(start = 12.dp).weight(1f)) }
    }
}

/**
 * Bit-perfect mode for the picked output, one switch: no processing (EQ, upsampling and the rest
 * passed by, kept for when it is off again), on a USB DAC our own driver, on the headphone jack
 * or a line out the file's own rate. Where it can't be had, why, and what can. Turned on for a
 * wired output on Android before 14 it asks first whether this is a hi-fi player: only such a
 * player's firmware passes the file's rate to its DAC, and that Android can't tell the app.
 */
@Composable
private fun BitPerfectRow(player: PlayerState, device: Device) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    val offer = bitPerfectOffer(device)
    val on = player.bitPerfectMode
    var asking by remember(device.key) { mutableStateOf(false) }
    Column(Modifier.fillMaxWidth().padding(top = 8.dp)) {
        if (offer.possible) {
            SwitchRow(s.t("bp.title"), s.t("bp.help.${offer.name.lowercase()}"), null, on || asking, padded = false) { want ->
                when {
                    !want -> {
                        asking = false
                        player.setBitPerfectMode(false)
                    }
                    asksBeforeBitPerfect(offer, Build.VERSION.SDK_INT) -> asking = true
                    else -> player.setBitPerfectMode(true)
                }
            }
        } else {
            Text(s.t("bp.title"), style = Type.bodyLarge, color = c.mist)
            Text(s.t("bp.no.${offer.name.lowercase()}"), style = Type.body, color = c.mist, modifier = Modifier.padding(top = 2.dp, bottom = 8.dp))
        }
        if (asking && !on) {
            Column(Modifier.fillMaxWidth().padding(top = 4.dp).clip(RoundedCornerShape(16.dp)).background(c.control).padding(14.dp)) {
                Text(s.t("bp.askTitle"), style = Type.bodyLarge, color = c.on)
                Text(s.t("bp.ask", "version" to Build.VERSION.RELEASE), style = Type.small, color = c.mist, modifier = Modifier.padding(top = 4.dp))
                FlowRow(Modifier.padding(top = 10.dp), horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    PillButton(s.t("bp.askYes"), primary = true) {
                        asking = false
                        player.setBitPerfectMode(true)
                    }
                    PillButton(s.t("pl.cancel"), primary = false) { asking = false }
                }
            }
        }
    }
}

/** "Output log": what the app asked Android for and what it got, to the share sheet, for a
 *  tester without adb to send us. The sheet stays open behind it. */
@Composable
private fun OutputLogRow(player: PlayerState) {
    val s = LocalStrings.current
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var busy by remember { mutableStateOf(false) }
    // A send that failed says so in the row (the app's toasts show under the sheet) till the next tap.
    var failed by remember { mutableStateOf(false) }
    ToolRow(R.drawable.ic_lyrics, s.t("dev.log"), s.t(if (failed) "dev.logFailed" else "dev.logHelp"), enabled = !busy) {
        busy = true
        failed = false
        scope.launch {
            try {
                val text = player.outputLog()
                // (Empty: the core couldn't answer.)
                if (text.isNotEmpty()) shareOutputLog(context, text, s.t("dev.log")) else failed = true
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                // (No room in the cache, no app to share to…)
                Log.w("BitSpring", "output log: couldn't send it", e)
                failed = true
            } finally {
                busy = false
            }
        }
    }
}

/** A row that does something when tapped: an icon, a title and a line of help. */
@Composable
private fun ToolRow(@DrawableRes icon: Int, title: String, help: String, enabled: Boolean, onClick: () -> Unit) {
    val c = LocalTokens.current.colors
    Row(
        Modifier.fillMaxWidth().padding(top = 4.dp).clip(RoundedCornerShape(16.dp))
            .clickable(enabled = enabled, role = Role.Button, onClick = onClick)
            .alpha(if (enabled) 1f else 0.45f)
            .padding(vertical = 14.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Ic(icon, c.on, size = 24.dp)
        Column(Modifier.weight(1f).padding(start = 16.dp)) {
            Text(title, style = Type.bodyLarge, color = c.on)
            Text(help, style = Type.body, color = c.mist, modifier = Modifier.padding(top = 2.dp))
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
 * moved; a move goes out 120 ms after the finger stops. Not there while the DAC is held at full
 * volume ([FixedVolumeRow]).
 */
@Composable
private fun OutputVolumeRow(player: PlayerState, device: Device) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    // (Read anew when the switch below moves: a slider still being moved then ends there.)
    val fixed = player.fixedVolume
    var volume by remember(device.uid, fixed) { mutableStateOf<OutputVolume?>(null) }
    var lastInput by remember(device.uid, fixed) { mutableLongStateOf(0L) }
    // (In sight only, as the device search above.)
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    LaunchedEffect(device.uid, fixed, lifecycle) {
        lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) {
            while (true) {
                if (SystemClock.uptimeMillis() - lastInput >= 1500) volume = runCatching { player.outputVolume(device.uid) }.getOrNull()
                if (device.network) break
                delay(1000)
            }
        }
    }
    // (Still there when the engine doesn't hold the DAC at full level now: during a listening
    // check, which caps it, or when the DAC refused.)
    val v = volume?.takeUnless { fixed && it.kind == "fixed" } ?: return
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
            // Android has no DoP switch: the "DSD to the DAC" choice below, where PCM gives a volume.
            else s.t("dev.volumeFixedMode", "pcm" to s.t("dev.dsdPcm"), "section" to s.t("dev.dsdMode"))
            else -> null
        }
        if (note != null) Text(note, style = Type.small, color = c.mist)
    }
}

/**
 * "Fixed volume" for a USB DAC our driver plays on: held at 100 %, for one with a volume control
 * of its own. It asks first (a DAC without one is at its loudest there), and the answer is for
 * the DAC asked about only: the question goes when another output is picked, or this one unplugged.
 */
@Composable
private fun FixedVolumeRow(player: PlayerState, device: Device) {
    if (!player.canFixVolume) return
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    val on = player.fixedVolume
    val label = s.deviceLabel(device.name)
    var asking by remember(device.uid, device.key) { mutableStateOf(false) }
    Column(Modifier.fillMaxWidth().padding(top = 8.dp)) {
        SwitchRow(s.t("dev.fixedVolume"), s.t("dev.fixedVolumeHelp", "device" to label), null, on || asking, padded = false) { want ->
            asking = want && !on
            if (!want) player.setFixedVolume(device, false)
        }
        if (asking && !on) {
            Column(Modifier.fillMaxWidth().padding(top = 4.dp).clip(RoundedCornerShape(16.dp)).background(c.control).padding(14.dp)) {
                Text(s.t("dev.fixedVolumeAsk", "device" to label), style = Type.bodyLarge, color = c.on)
                Text(s.t("dev.fixedVolumeConfirm"), style = Type.small, color = c.mist, modifier = Modifier.padding(top = 4.dp))
                FlowRow(Modifier.padding(top = 10.dp), horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    PillButton(s.t("dev.fixedVolumeYes"), primary = true) {
                        asking = false
                        player.setFixedVolume(device, true)
                    }
                    PillButton(s.t("pl.cancel"), primary = false) { asking = false }
                }
            }
        }
    }
}
