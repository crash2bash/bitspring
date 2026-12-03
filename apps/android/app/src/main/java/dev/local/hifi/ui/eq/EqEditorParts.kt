package dev.local.hifi.ui.eq

import android.provider.Settings
import androidx.compose.foundation.background
import androidx.compose.foundation.basicMarquee
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.graphics.BlendMode
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.CompositingStrategy
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import dev.local.hifi.R
import dev.local.hifi.core.EQ_RANGES
import dev.local.hifi.core.EqFormat
import dev.local.hifi.core.IrInfo
import dev.local.hifi.core.PlayerState
import dev.local.hifi.core.SignalState
import dev.local.hifi.core.clips
import dev.local.hifi.core.deviceLabel
import dev.local.hifi.core.effectivePreamp
import dev.local.hifi.core.parseTyped
import dev.local.hifi.i18n.LocalStrings
import dev.local.hifi.i18n.Strings
import dev.local.hifi.ui.components.ChipText
import dev.local.hifi.ui.components.QuietLink
import dev.local.hifi.ui.components.Segment
import dev.local.hifi.ui.components.SegmentedRow
import dev.local.hifi.ui.components.TickBox
import dev.local.hifi.ui.components.ToolChip
import dev.local.hifi.ui.theme.LocalTokens
import dev.local.hifi.ui.theme.Look
import dev.local.hifi.ui.theme.Type
import dev.local.hifi.ui.theme.liveColors
import kotlin.math.abs
import kotlinx.coroutines.delay
import androidx.compose.foundation.LocalIndication
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.PressInteraction
import dev.local.hifi.ui.components.groupLabel

// The editor's parts above and below the curve (Equalizer.svelte's .head, .modes, .strip).

/** The name of the output whose EQ this is: the list's, as last seen, else its uid. */
fun PlayerState.eqDeviceName(): String =
    devices.find { it.uid == selected }?.name ?: dspByDevice[selectedKey]?.name ?: selected

/**
 * The switch that binds the shown preset to the picked output (violet while on: the sound is
 * processed), whose EQ this is, the preset's name, and the tools: undo, redo, export, duplicate,
 * delete.
 */
@Composable
fun EditorHead(state: EqualizerState, player: PlayerState, modifier: Modifier = Modifier) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    val context = LocalContext.current
    Column(modifier.fillMaxWidth().padding(top = 8.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            EqSwitch(state.heard, enabled = state.device.isNotEmpty(), label = s.t("eq.switch")) { state.toggleOn() }
            Text(
                s.t("enh.forDevice", "device" to s.deviceLabel(player.eqDeviceName())),
                style = Type.small,
                color = c.mist,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f).padding(start = 12.dp),
            )
        }
        PresetName(state, Modifier.padding(top = 6.dp))
        Row(Modifier.fillMaxWidth().padding(top = 2.dp), verticalAlignment = Alignment.CenterVertically) {
            IconKey(R.drawable.ic_undo, s.t("eq.undo"), enabled = state.past.isNotEmpty(), onClick = state::undo)
            IconKey(R.drawable.ic_redo, s.t("eq.redo"), enabled = state.future.isNotEmpty(), onClick = state::redo)
            Spacer(Modifier.weight(1f))
            MenuChip(s.t("eq.export")) { close ->
                EqFormat.entries.forEach { f ->
                    MenuItem(s.t("eq.fmt.${f.id}")) {
                        close()
                        state.exportAs(f, all = false, s)
                    }
                }
                MenuItem(s.t("eq.copy")) {
                    close()
                    state.copyText(s) { text ->
                        val clipboard = context.getSystemService(android.content.ClipboardManager::class.java)
                        clipboard?.setPrimaryClip(android.content.ClipData.newPlainText(s.t("eq.title"), text))
                    }
                }
            }
            Spacer(Modifier.width(4.dp))
            IconKey(R.drawable.ic_duplicate, s.t("eq.duplicate")) { state.duplicate(s) }
            DeleteKey(state)
        }
        ErrorLine(state)
    }
}

/** Delete, asking once: the first press turns it into "Delete?" for 3 seconds. */
@Composable
private fun DeleteKey(state: EqualizerState) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    val name = state.draft?.name.orEmpty()
    if (state.confirmDelete) {
        val press = remember { MutableInteractionSource() }
        LaunchedEffect(press) {
            press.interactions.collect { i ->
                when (i) {
                    is PressInteraction.Press -> state.holdDelete(true)
                    is PressInteraction.Release, is PressInteraction.Cancel -> state.holdDelete(false)
                }
            }
        }
        Text(
            s.t("eq.deleteShort"),
            style = Type.label,
            color = dev.local.hifi.ui.theme.Palette.Ink,
            modifier = Modifier.padding(start = 4.dp).heightIn(min = 40.dp).clip(RoundedCornerShape(20.dp)).background(c.alarm)
                .clickable(press, LocalIndication.current, role = Role.Button, onClickLabel = s.t("eq.deleteConfirm", "name" to name), onClick = state::remove)
                .padding(horizontal = 14.dp, vertical = 10.dp)
                .semantics { liveRegion = LiveRegionMode.Polite },
        )
    } else {
        IconKey(R.drawable.ic_delete, s.t("eq.delete"), onClick = state::remove)
    }
}

/**
 * The preset's name, large. A name too long for its line runs by itself (names like "Audeze
 * LCD-2 (Fazor) (oratory1990)" carry the part that matters at the end), unless the phone asks
 * for no animations; a tap edits it, and the edit is kept when the keyboard is done or the
 * field is left.
 */
@Composable
private fun PresetName(state: EqualizerState, modifier: Modifier = Modifier) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    val name by remember { derivedStateOf { state.draft?.name.orEmpty() } }
    var editing by remember { mutableStateOf(false) }
    val style = Type.title.copy(color = c.on)
    if (editing) {
        val focus = remember { FocusRequester() }
        val focusManager = LocalFocusManager.current
        var field by remember { mutableStateOf(TextFieldValue(name, TextRange(0, name.length))) }
        var had by remember { mutableStateOf(false) }
        fun commit() {
            editing = false
            val typed = field.text.trim()
            if (typed.isNotEmpty() && typed != name) state.patch { it.copy(name = typed) }
        }
        BasicTextField(
            field,
            { field = it },
            singleLine = true,
            textStyle = style,
            cursorBrush = SolidColor(c.on),
            keyboardOptions = KeyboardOptions(imeAction = ImeAction.Done),
            keyboardActions = KeyboardActions(onDone = { focusManager.clearFocus() }),
            modifier = modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp)).background(c.control).padding(horizontal = 10.dp, vertical = 6.dp)
                .focusRequester(focus)
                .onFocusChanged {
                    if (it.isFocused) had = true else if (had) commit()
                }
                .semantics { contentDescription = s.t("eq.name") },
        )
        LaunchedEffect(Unit) { focus.requestFocus() }
    } else {
        val context = LocalContext.current
        val still = remember { Settings.Global.getFloat(context.contentResolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f) == 0f }
        val measurer = rememberTextMeasurer()
        BoxWithConstraints(modifier.fillMaxWidth()) {
            // Runs only when it doesn't fit (and the phone allows movement); else cut with an ellipsis.
            val runs = !still && remember(name, maxWidth) { measurer.measure(name, style).size.width > constraints.maxWidth }
            Text(
                name,
                style = style,
                maxLines = 1,
                overflow = if (runs) TextOverflow.Clip else TextOverflow.Ellipsis,
                modifier = Modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp))
                    .clickable(role = Role.Button, onClickLabel = s.t("eq.name")) { editing = true }
                    .padding(vertical = 6.dp)
                    .then(if (runs) Modifier.softEdges().basicMarquee(iterations = Int.MAX_VALUE, initialDelayMillis = 1800, repeatDelayMillis = 2400) else Modifier),
            )
        }
    }
}

/** The running name slides under soft ends instead of being cut (the web's mask). */
private fun Modifier.softEdges() = graphicsLayer(compositingStrategy = CompositingStrategy.Offscreen).drawWithContent {
    drawContent()
    val fade = 10.dp.toPx() / size.width
    drawRect(
        Brush.horizontalGradient(0f to Color.Transparent, fade to Color.Black, 1f - 2 * fade to Color.Black, 1f to Color.Transparent),
        blendMode = BlendMode.DstIn,
    )
}

/** The EQ's own switch: violet while the preset plays here, as the processed signal is. */
@Composable
fun EqSwitch(checked: Boolean, enabled: Boolean = true, label: String, onToggle: () -> Unit) {
    val t = LocalTokens.current
    val c = t.colors
    val live = liveColors(t.look, SignalState.Processed)
    Switch(
        checked = checked,
        onCheckedChange = { onToggle() },
        enabled = enabled,
        colors = SwitchDefaults.colors(
            checkedThumbColor = live.onLive,
            checkedTrackColor = live.live,
            checkedBorderColor = live.live,
            uncheckedThumbColor = c.mist,
            uncheckedTrackColor = c.control,
            uncheckedBorderColor = c.outline,
        ),
        modifier = Modifier.semantics { contentDescription = label },
    )
}

/** Compare (the level-matched bypass), the phase, and what is heard now. */
@Composable
fun Modes(state: EqualizerState, player: PlayerState, modifier: Modifier = Modifier) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    val phase by remember { derivedStateOf { state.draft?.phase ?: "minimum" } }
    val bypass = state.eqs?.bypass == true
    val heard = state.heard
    Column(modifier.fillMaxWidth().padding(top = 8.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            // On: the music plays without the EQ. Neutral, not brass: the rest of the chain may
            // still process it, so it doesn't claim bit-perfect.
            ToolChip(onClick = state::toggleCompare, on = bypass && heard, enabled = heard, label = s.t("eq.compareHelp"), role = Role.Switch) {
                ChipText(s.t("eq.compare"), bypass && heard)
            }
            SegmentedRow(
                listOf(Segment("minimum", s.t("eq.phase.minimum")), Segment("linear", s.t("eq.phase.linear"))),
                selected = phase,
                onSelect = { ph -> if (ph != phase) state.patch { it.copy(phase = ph) } },
                modifier = Modifier.weight(1f).padding(start = 10.dp).groupLabel(s.t("eq.phase")),
                height = 40.dp,
                shrink = true,
            )
        }
        val (text, color) = when {
            !heard -> s.t("eq.offForDevice", "device" to s.deviceLabel(player.eqDeviceName())) to c.mistDim
            bypass -> s.t("eq.comparing") to c.on
            else -> s.t(if (phase == "linear") "eq.phaseHelp.linear" else "eq.phaseHelp.minimum") to c.mist
        }
        Text(text, style = Type.small, color = color, modifier = Modifier.padding(top = 8.dp).semantics { liveRegion = LiveRegionMode.Polite })
    }
}

/** Preamp with "Auto", balance, the curve's scale, and the clip warning. */
@Composable
fun Strip(state: EqualizerState, modifier: Modifier = Modifier) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    val pre by remember { derivedStateOf { state.draft?.let { effectivePreamp(it) } ?: 0.0 } }
    val auto by remember { derivedStateOf { state.draft?.autoPreamp == true } }
    val balance by remember { derivedStateOf { state.draft?.balance ?: 0.0 } }
    val clipping by remember { derivedStateOf { state.draft?.let(::clips) == true } }
    Column(modifier.fillMaxWidth().padding(top = 4.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.heightIn(min = 48.dp)) {
            FieldLabel(s.t("eq.preamp"))
            NumField(
                s.signedPlain(pre),
                label = s.t("eq.preamp"),
                enabled = !auto,
            ) { raw -> parseTyped(raw)?.let { v -> state.patch { it.copy(preamp = v.coerceIn(-60.0, 30.0)) } } }
            UnitText(s.t("unit.db"))
            Spacer(Modifier.weight(1f))
            ToolChip(
                onClick = {
                    val on = !auto
                    // Switching it off keeps the level it had, to the tenth.
                    state.patch { it.copy(autoPreamp = on, preamp = if (on) it.preamp else Math.round(pre * 10) / 10.0) }
                },
                on = auto,
                label = s.t("eq.autoHelp"),
                role = Role.Checkbox,
            ) {
                TickBox(auto)
                ChipText(s.t("eq.auto"), auto)
            }
        }
        Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.heightIn(min = 48.dp)) {
            FieldLabel(s.t("eq.balance"))
            Text("L", style = Type.caption, color = c.mistDim)
            // Towards R plays the right side louder (the left turned down: balance > 0).
            val bal = { v: Float -> if (abs(v) < 0.15f) 0.0 else Math.round(v * 10.0) / 10.0 }
            Slider(
                value = balance.toFloat(),
                onValueChange = { v -> state.draft?.let { d -> bal(v).takeIf { it != d.balance }?.let { state.edit(d.copy(balance = it), false) } } },
                onValueChangeFinished = { state.draft?.let { state.edit(it, true) } },
                valueRange = -6f..6f,
                colors = SliderDefaults.colors(thumbColor = c.on, activeTrackColor = c.on.copy(alpha = 0.55f), inactiveTrackColor = c.track),
                modifier = Modifier.weight(1f).padding(horizontal = 8.dp).semantics {
                    contentDescription = s.t("eq.balance")
                    stateDescription = if (balance == 0.0) s.t("eq.centre") else s.t(if (balance > 0) "eq.towardsRight" else "eq.towardsLeft", "db" to s.num(abs(balance)))
                },
            )
            Text("R", style = Type.caption, color = c.mistDim)
            Text(
                if (balance == 0.0) "0" else "${if (balance > 0) "R" else "L"} ${s.num(abs(balance))}",
                style = Type.figures.copy(fontSize = Type.body.fontSize),
                color = c.mist,
                textAlign = TextAlign.End,
                modifier = Modifier.width(48.dp),
            )
        }
        Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.heightIn(min = 48.dp)) {
            FieldLabel(s.t("eq.range"))
            SegmentedRow(
                EQ_RANGES.map { Segment(it, "±$it") },
                selected = state.range,
                onSelect = { state.range = it },
                modifier = Modifier.width(210.dp),
                height = 36.dp,
            )
        }
        if (clipping) {
            Text(s.t("eq.clipWarn"), style = Type.small, color = c.alarm, modifier = Modifier.padding(top = 4.dp).semantics { liveRegion = LiveRegionMode.Polite })
        }
    }
}

@Composable
private fun FieldLabel(text: String) {
    Text(text, style = Type.body, color = LocalTokens.current.colors.mist, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.widthIn(min = 72.dp, max = 110.dp).padding(end = 10.dp))
}

/** A unit after a number ("dB", "Hz"). */
@Composable
fun UnitText(text: String) {
    Text(text, style = Type.caption, color = LocalTokens.current.colors.mist, modifier = Modifier.padding(start = 4.dp))
}

/**
 * A number to type (the web's `.numf`): written as given until it is done (the keyboard's Done,
 * or the field left), then handed to [onCommit]; what it can't read puts the number back.
 */
@Composable
fun NumField(value: String, label: String, modifier: Modifier = Modifier, enabled: Boolean = true, width: Dp = 68.dp, onCommit: (String) -> Unit) {
    val t = LocalTokens.current
    val c = t.colors
    val focusManager = LocalFocusManager.current
    var text by remember(value) { mutableStateOf(TextFieldValue(value)) }
    var had by remember { mutableStateOf(false) }
    val shape = RoundedCornerShape(10.dp)
    BasicTextField(
        text,
        { text = it },
        enabled = enabled,
        singleLine = true,
        textStyle = Type.bodyLarge.copy(color = if (enabled) c.on else c.mist, textAlign = TextAlign.End, fontFeatureSettings = "tnum"),
        cursorBrush = SolidColor(c.on),
        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal, imeAction = ImeAction.Done),
        keyboardActions = KeyboardActions(onDone = { focusManager.clearFocus() }),
        modifier = modifier.width(width).height(40.dp)
            .then(if (enabled) Modifier.clip(shape).background(if (t.look == Look.Glass) c.raised else c.control) else Modifier)
            .padding(horizontal = 8.dp, vertical = 9.dp)
            .onFocusChanged {
                if (it.isFocused) {
                    had = true
                } else if (had) {
                    had = false
                    if (text.text != value) onCommit(text.text)
                    text = TextFieldValue(value)
                }
            }
            .semantics { contentDescription = label },
    )
    // The whole number selected once the tap that focused it has placed its cursor: what is
    // typed replaces it.
    LaunchedEffect(had) {
        if (had) {
            delay(80)
            text = text.copy(selection = TextRange(0, text.text.length))
        }
    }
}

/** The GraphicEQ curve a preset carries besides its bands, and the way to drop it. */
@Composable
fun CurveLayer(state: EqualizerState, points: Int, modifier: Modifier = Modifier) {
    val s = LocalStrings.current
    Row(modifier.fillMaxWidth().padding(top = 8.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(s.tn("eq.curveLayer", points), style = Type.body, color = LocalTokens.current.colors.mist, modifier = Modifier.weight(1f))
        QuietLink(s.t("eq.curveRemove"), { state.patch { it.copy(curve = emptyList()) } })
    }
}

/** "Add band", in the widest gap: a dashed outline, as on the web. */
@Composable
fun AddBand(state: EqualizerState, modifier: Modifier = Modifier) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    Box(
        modifier.heightIn(min = 44.dp).clip(RoundedCornerShape(22.dp))
            .drawBehind {
                val w = 1.dp.toPx()
                drawRoundRect(
                    c.outline,
                    topLeft = androidx.compose.ui.geometry.Offset(w / 2, w / 2),
                    size = androidx.compose.ui.geometry.Size(size.width - w, size.height - w),
                    cornerRadius = CornerRadius(size.height / 2),
                    style = Stroke(w, pathEffect = PathEffect.dashPathEffect(floatArrayOf(5.dp.toPx(), 4.dp.toPx()))),
                )
            }
            .clickable(role = Role.Button, onClick = state::addBand)
            .padding(horizontal = 20.dp, vertical = 12.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(s.t("eq.addBand"), style = Type.label, color = c.on)
    }
}

/**
 * The impulse response convolved with, and "Remove". Loading one needs a file picker, which the
 * web doesn't offer on Android either; one loaded by an earlier version still shows here, so it
 * can be taken off.
 */
@Composable
fun IrRow(player: PlayerState, ir: IrInfo, modifier: Modifier = Modifier) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    Column(modifier.fillMaxWidth().padding(top = 16.dp)) {
        Text(s.t("eq.ir"), style = Type.section, color = c.on)
        Text(ir.name, style = Type.label, color = c.on, modifier = Modifier.padding(top = 8.dp))
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(
                s.list(s.t(if (ir.channels == 1) "eq.mono" else "eq.stereo"), s.t("eq.seconds", "s" to s.num(ir.seconds, 2)), "${s.num(ir.rate / 1000.0)} ${s.t("unit.khz")}"),
                style = Type.small.copy(fontFeatureSettings = "tnum"),
                color = c.mist,
                modifier = Modifier.weight(1f),
            )
            QuietLink(s.t("eq.irRemove"), { player.changeDsp(player.dsp.copy(convolution = null)) })
        }
    }
}

/**
 * A number for a field to type over: the UI language's decimal sign but no grouping ("9428",
 * not "9,428", which the field would read back as 9.428 with a decimal comma).
 */
fun Strings.plainNum(n: Double, digits: Int): String =
    java.text.NumberFormat.getInstance(java.util.Locale.forLanguageTag(locale.numbers)).apply {
        isGroupingUsed = false
        maximumFractionDigits = digits
    }.format(n)

/** [plainNum] with the sign the editor writes gains with. */
fun Strings.signedPlain(v: Double, digits: Int = 1): String {
    val shown = Math.round(v * Math.pow(10.0, digits.toDouble())) / Math.pow(10.0, digits.toDouble())
    return (if (shown > 0) "+" else if (shown < 0) "−" else "") + plainNum(abs(v), digits)
}

/** Dimmed while not in use (a band switched off). */
fun Modifier.dimIf(dim: Boolean) = if (dim) alpha(0.5f) else this
