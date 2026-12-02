package dev.local.hifi.ui.eq

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.unit.dp
import dev.local.hifi.R
import dev.local.hifi.core.BandChannels
import dev.local.hifi.core.FilterKind
import dev.local.hifi.core.SignalState
import dev.local.hifi.core.hasGain
import dev.local.hifi.core.hasSlope
import dev.local.hifi.core.parseTyped
import dev.local.hifi.i18n.LocalStrings
import dev.local.hifi.ui.components.Ic
import dev.local.hifi.ui.components.TickBox
import dev.local.hifi.ui.theme.LocalTokens
import dev.local.hifi.ui.theme.Look
import dev.local.hifi.ui.theme.Type
import dev.local.hifi.ui.theme.liveColors

/** The slopes a low- or high-pass offers, dB per octave. */
val SLOPES = listOf(6, 12, 18, 24, 36, 48)

/**
 * One band, laid out for a phone (the web's phone grid): on/off, its number, kind and channels,
 * remove; then frequency, gain (or a pass filter's slope) and Q. A tap selects it, as its dot
 * does on the curve; the selected one is tinted with the processed signal's violet, as its dot is.
 */
@Composable
fun BandRow(state: EqualizerState, i: Int, modifier: Modifier = Modifier) {
    val s = LocalStrings.current
    val t = LocalTokens.current
    val c = t.colors
    val band by remember(i) { derivedStateOf { state.draft?.bands?.getOrNull(i) } }
    val b = band ?: return
    val selected = state.selectedBand == i
    val violet = liveColors(t.look, SignalState.Processed).live
    val shape = RoundedCornerShape(20.dp)
    val fill = if (t.look == Look.Glass) Color.White.copy(alpha = 0.06f) else t.colors.raised
    Column(
        modifier.fillMaxWidth().clip(shape).background(fill)
            .then(if (selected) Modifier.background(violet.copy(alpha = 0.12f)).border(1.dp, violet.copy(alpha = 0.55f), shape) else Modifier)
            .clickable(interactionSource = remember { MutableInteractionSource() }, indication = null) { state.selectedBand = i }
            .padding(start = 4.dp, end = 4.dp, top = 4.dp, bottom = 8.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Box(
                Modifier.size(44.dp).clip(CircleShape).clickable(role = Role.Checkbox, onClickLabel = s.t("eq.bandOn", "n" to (i + 1))) {
                    state.patchBand(i) { it.copy(enabled = !it.enabled) }
                },
                contentAlignment = Alignment.Center,
            ) { TickBox(b.enabled) }
            Text(s.num(i + 1), style = Type.figures.copy(fontSize = Type.body.fontSize), color = c.mist, modifier = Modifier.width(24.dp))
            Box(Modifier.weight(1f).dimIf(!b.enabled)) {
                MenuChip(s.t("eq.kind.${b.kind.id}"), label = s.t("eq.col.type")) { close ->
                    FilterKind.entries.forEach { k ->
                        MenuItem(s.t("eq.kind.${k.id}"), selected = k == b.kind) {
                            close()
                            state.patchBand(i) { it.copy(kind = k) }
                        }
                    }
                }
            }
            Box(Modifier.padding(start = 6.dp).dimIf(!b.enabled)) {
                MenuChip(s.t("eq.ch.${b.channels.id}"), label = s.t("eq.col.channels")) { close ->
                    BandChannels.entries.forEach { ch ->
                        MenuItem(s.t("eq.ch.${ch.id}"), selected = ch == b.channels) {
                            close()
                            state.patchBand(i) { it.copy(channels = ch) }
                        }
                    }
                }
            }
            Box(
                Modifier.size(44.dp).clip(CircleShape).clickable(role = Role.Button) { state.removeBand(i) },
                contentAlignment = Alignment.Center,
            ) { Ic(R.drawable.ic_close, c.mist, size = 18.dp, label = s.t("eq.removeBand", "n" to (i + 1))) }
        }
        Row(Modifier.padding(start = 12.dp, top = 4.dp).dimIf(!b.enabled), verticalAlignment = Alignment.CenterVertically) {
            Row(Modifier.weight(1.15f), verticalAlignment = Alignment.CenterVertically) {
                NumField(s.plainNum(b.freq, 1), label = s.t("eq.col.freq"), width = 74.dp) { raw ->
                    parseTyped(raw, k = true)?.let { v -> state.patchBand(i) { it.copy(freq = v.coerceIn(10.0, 40000.0)) } }
                }
                UnitText(s.t("unit.hz"))
            }
            Row(Modifier.weight(1f), verticalAlignment = Alignment.CenterVertically) {
                when {
                    hasGain(b.kind) -> {
                        NumField(s.signedPlain(b.gain), label = s.t("eq.col.gain"), width = 62.dp) { raw ->
                            parseTyped(raw)?.let { v -> state.patchBand(i) { it.copy(gain = v.coerceIn(-30.0, 30.0)) } }
                        }
                        UnitText(s.t("unit.db"))
                    }
                    hasSlope(b.kind) -> MenuChip(s.t("eq.slopeValue", "db" to b.slope), label = s.t("eq.col.slope")) { close ->
                        SLOPES.forEach { sl ->
                            MenuItem(s.t("eq.slopeValue", "db" to sl), selected = sl == b.slope) {
                                close()
                                state.patchBand(i) { it.copy(slope = sl) }
                            }
                        }
                    }
                    else -> Text("—", style = Type.body, color = c.mistDim, modifier = Modifier.padding(start = 24.dp))
                }
            }
            // A pass filter's Q shapes its corner only at 12 dB/oct (one section).
            Row(Modifier.weight(0.95f).heightIn(min = 40.dp), verticalAlignment = Alignment.CenterVertically) {
                if (!hasSlope(b.kind) || b.slope == 12) {
                    Text("Q", style = Type.caption, color = c.mist, modifier = Modifier.padding(end = 6.dp))
                    NumField(s.plainNum(b.q, 3), label = s.t("eq.col.q"), width = 60.dp) { raw ->
                        parseTyped(raw)?.let { v -> state.patchBand(i) { it.copy(q = v.coerceIn(0.05, 50.0)) } }
                    }
                }
            }
        }
    }
}
