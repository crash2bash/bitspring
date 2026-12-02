package dev.local.hifi.ui.enhancers

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.RadioButton
import androidx.compose.material3.RadioButtonDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import dev.local.hifi.ui.components.Segment
import dev.local.hifi.ui.components.SegmentedRow
import dev.local.hifi.ui.theme.LocalTokens
import dev.local.hifi.ui.theme.Look
import dev.local.hifi.ui.theme.Type

// The pieces the processing sheet is built of: a block per kind of processing (the web's
// fieldsets), a row of choices, a list of choices with what each does, help, notices.

/** A block's fill: a step up from the sheet in both looks (the sheet itself is opaque). */
@Composable
private fun blockFill(): Color {
    val t = LocalTokens.current
    return if (t.look == Look.Glass) Color.White.copy(alpha = 0.06f) else t.colors.raised
}

/** One kind of processing: its name ([title], none for a block that is one switch) over its controls. */
@Composable
fun Block(title: String?, modifier: Modifier = Modifier, content: @Composable ColumnScope.() -> Unit) {
    val c = LocalTokens.current.colors
    Column(
        modifier.fillMaxWidth().padding(top = 12.dp).clip(RoundedCornerShape(24.dp)).background(blockFill())
            .padding(start = 16.dp, end = 16.dp, top = if (title != null) 16.dp else 2.dp, bottom = 16.dp),
    ) {
        if (title != null) Text(title, style = Type.section, color = c.on, modifier = Modifier.padding(bottom = 12.dp))
        content()
    }
}

/** A sub-block's name inside a block (Filter, Modulator). */
@Composable
fun SubTitle(text: String) {
    Text(text, style = Type.label, color = LocalTokens.current.colors.on, modifier = Modifier.padding(top = 18.dp, bottom = 6.dp))
}

/** What a setting does, in the quiet colour. */
@Composable
fun Help(text: String, modifier: Modifier = Modifier) {
    Text(text, style = Type.body, color = LocalTokens.current.colors.mist, modifier = modifier.padding(top = 10.dp))
}

/** A figure under a setting (the processor load): tabular digits, so it doesn't shuffle as it changes. */
@Composable
fun Figure(text: String) {
    Text(text, style = Type.body.copy(fontFeatureSettings = "tnum"), color = LocalTokens.current.colors.mist, modifier = Modifier.padding(top = 10.dp))
}

/**
 * Something the engine did by itself, or why a setting doesn't run: porcelain, in a hairline
 * frame, read out when it appears.
 */
@Composable
fun Notice(text: String) {
    val c = LocalTokens.current.colors
    val shape = RoundedCornerShape(14.dp)
    Text(
        text,
        style = Type.body,
        color = c.on,
        modifier = Modifier.padding(top = 12.dp).fillMaxWidth().border(1.dp, c.outline, shape)
            .padding(horizontal = 12.dp, vertical = 10.dp)
            .semantics { liveRegion = LiveRegionMode.Polite },
    )
}

/** A row of mutually exclusive choices, the full width of the block. */
@Composable
fun <T> Choices(choices: List<Pair<T, String>>, selected: T, onSelect: (T) -> Unit) {
    SegmentedRow(
        segments = choices.map { (v, label) -> Segment(v, label) },
        selected = selected,
        onSelect = { if (it != selected) onSelect(it) },
        modifier = Modifier.fillMaxWidth(),
        height = 44.dp,
        shrink = true,
    )
}

/**
 * Choices with a sentence each (the filters, the modulators): a list rather than a row, since
 * four names don't fit side by side in most languages. A tap on the chosen one does nothing
 * (each pick restarts playback).
 */
@Composable
fun <T> DescribedChoices(choices: List<Triple<T, String, String>>, selected: T, onSelect: (T) -> Unit) {
    val c = LocalTokens.current.colors
    Column(Modifier.selectableGroup()) {
        choices.forEach { (v, name, desc) ->
            val on = v == selected
            Row(
                Modifier.fillMaxWidth().heightIn(min = 56.dp).clip(RoundedCornerShape(14.dp))
                    .selectable(on, role = Role.RadioButton) { if (!on) onSelect(v) }
                    .padding(vertical = 8.dp),
                verticalAlignment = Alignment.Top,
            ) {
                RadioButton(selected = on, onClick = null, colors = RadioButtonDefaults.colors(selectedColor = c.mark, unselectedColor = c.mist))
                Column(Modifier.weight(1f).padding(start = 12.dp, top = 1.dp)) {
                    Text(name, style = if (on) Type.label else Type.body, color = if (on) c.on else c.mist)
                    Text(desc, style = Type.small, color = c.mist, modifier = Modifier.padding(top = 2.dp))
                }
            }
        }
    }
}
