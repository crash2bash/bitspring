package dev.local.hifi.ui.player

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.Hyphens
import androidx.compose.ui.text.style.LineBreak
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.dp
import dev.local.hifi.core.ChainLink
import dev.local.hifi.core.Readout
import dev.local.hifi.core.Tone
import dev.local.hifi.i18n.LocalStrings
import dev.local.hifi.ui.components.Dot
import dev.local.hifi.ui.theme.GlassTint
import dev.local.hifi.ui.theme.LocalTokens
import dev.local.hifi.ui.theme.Look
import dev.local.hifi.ui.theme.Palette
import dev.local.hifi.ui.theme.Type
import dev.local.hifi.ui.theme.glass
import dev.local.hifi.ui.theme.toneColor
import dev.local.hifi.ui.theme.toneDot

/**
 * The Signal face: the lamp, the big rate and bit numbers, the file's own format, L/R meters,
 * the File → Engine → DAC → Headphones chain and the sentence that sums it up. Material: one
 * tonal card with the chain in a box. Glass: a pane with the numbers and meters set into a dark
 * instrument screen.
 */
@Composable
fun SignalCard(readout: Readout, playing: Boolean, meter: suspend () -> List<Double>, modifier: Modifier = Modifier, notice: (@Composable () -> Unit)? = null) {
    val tokens = LocalTokens.current
    val glass = tokens.look == Look.Glass
    val shape = RoundedCornerShape(tokens.shapes.card)
    val surface = if (glass) Modifier.glass(shape) else Modifier.clip(shape).background(tokens.colors.panel)
    Column(modifier.fillMaxWidth().then(surface).padding(if (glass) PaddingValues(16.dp) else PaddingValues(start = 20.dp, end = 20.dp, top = 20.dp, bottom = 18.dp))) {
        CardHead(readout, Modifier.padding(horizontal = if (glass) 6.dp else 0.dp).padding(top = if (glass) 2.dp else 0.dp))
        if (glass) {
            Column(
                Modifier.padding(top = 12.dp, bottom = 14.dp).fillMaxWidth()
                    .glass(RoundedCornerShape(tokens.shapes.inset), GlassTint.Well)
                    .padding(start = 16.dp, end = 16.dp, top = 16.dp, bottom = 8.dp),
            ) {
                Numbers(readout)
                Meters(playing, meter)
            }
            if (readout.chain != null) Chain(readout.chain, readout.links, Modifier.padding(horizontal = 6.dp).padding(bottom = 10.dp))
            Verdict(readout, Modifier.padding(horizontal = 6.dp))
            notice?.let { Box(Modifier.padding(horizontal = 6.dp).padding(top = 12.dp)) { it() } }
        } else {
            Spacer(Modifier.height(16.dp))
            Numbers(readout)
            Meters(playing, meter)
            if (readout.chain != null) {
                Box(
                    Modifier.padding(top = 6.dp, bottom = 12.dp).fillMaxWidth()
                        .clip(RoundedCornerShape(16.dp)).background(tokens.colors.raised)
                        .padding(horizontal = 14.dp, vertical = 12.dp),
                ) { Chain(readout.chain, readout.links) }
            } else {
                Spacer(Modifier.height(6.dp))
            }
            Verdict(readout)
            notice?.let { Box(Modifier.padding(top = 12.dp)) { it() } }
        }
    }
}

@Composable
private fun CardHead(readout: Readout, modifier: Modifier) {
    val c = LocalTokens.current.colors
    Row(modifier.fillMaxWidth().semantics { liveRegion = LiveRegionMode.Polite }, verticalAlignment = Alignment.CenterVertically) {
        Dot(toneDot(readout.tone))
        Text(
            readout.lamp,
            style = Type.label,
            color = toneColor(readout.tone),
            modifier = Modifier.padding(start = 8.dp),
            maxLines = 1,
        )
        Spacer(Modifier.weight(1f).width(12.dp))
        if (readout.where != null) {
            Text(readout.where, style = Type.body, color = c.mist, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.padding(start = 12.dp))
        }
    }
}

@Composable
private fun Numbers(readout: Readout) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    val digits = if (readout.rate == null && readout.dsd == null) c.mistDim else c.on
    // Each figure and its unit is its own text: in one string, an Arabic unit next to a number
    // pulls the number into its right-to-left run and the line comes out scrambled.
    Row(verticalAlignment = Alignment.Bottom) {
        @Composable
        fun pair(value: String, unit: String, last: Boolean) {
            Text(value, style = Type.digits, color = digits, maxLines = 1, softWrap = false, modifier = Modifier.alignByBaseline())
            Text(
                unit, style = Type.unit, color = c.mist, maxLines = 1, softWrap = false,
                modifier = Modifier.alignByBaseline().padding(start = 6.dp, end = if (last) 0.dp else 18.dp),
            )
        }
        if (readout.dsd != null) pair(readout.dsd, "DoP", true)
        else {
            pair(readout.rate ?: "– –", s.t("unit.khz"), false)
            pair(readout.bits ?: "– –", s.t("unit.bit"), true)
        }
    }
    Text(readout.source, style = Type.body, color = c.mist, modifier = Modifier.padding(top = 6.dp, bottom = 12.dp))
}

@Composable
private fun Meters(playing: Boolean, meter: suspend () -> List<Double>) {
    LevelMeters(playing, meter, Modifier.padding(bottom = 8.dp))
}

/**
 * File → Engine → DAC → Headphones: brass cables where the signal goes through untouched,
 * violet dashes where it is changed. Each node gets the width its words need on one line when
 * the row allows it; otherwise its words wrap (never inside a word unless one is wider than its
 * share, and then hyphenated), the room going to the nodes that need it most.
 */
@Composable
private fun Chain(nodes: List<Pair<String, String>>, links: List<ChainLink>, modifier: Modifier = Modifier) {
    val c = LocalTokens.current.colors
    val style = Type.small.copy(hyphens = Hyphens.Auto, lineBreak = LineBreak.Paragraph)
    Layout(
        content = {
            nodes.forEach { (name, sub) ->
                Column {
                    Text(name, style = style.copy(fontWeight = Type.label.fontWeight), color = c.on, maxLines = 2, overflow = TextOverflow.Ellipsis)
                    Text(sub, style = style, color = c.mist, maxLines = 3, overflow = TextOverflow.Ellipsis)
                }
            }
            links.forEach { Cable(it.altered != null, Modifier) }
        },
        modifier = modifier.fillMaxWidth(),
    ) { measurables, constraints ->
        val n = nodes.size
        val cables = measurables.drop(n).map { it.measure(Constraints()) }
        val minGap = 6.dp.roundToPx()
        val avail = (constraints.maxWidth - cables.sumOf { it.width + 2 * minGap }).coerceAtLeast(n)
        val nodeMeasurables = measurables.take(n)
        val most = nodeMeasurables.map { it.maxIntrinsicWidth(Constraints.Infinity) }
        val least = nodeMeasurables.map { it.minIntrinsicWidth(Constraints.Infinity) }
        val widths = when {
            most.sum() <= avail -> most
            least.sum() <= avail -> {
                val spare = avail - least.sum()
                val want = most.zip(least).map { (a, b) -> a - b }
                val wantAll = want.sum().coerceAtLeast(1)
                least.mapIndexed { i, l -> (l + spare.toLong() * want[i] / wantAll).toInt() }
            }
            else -> List(n) { avail / n }
        }
        val placed = nodeMeasurables.mapIndexed { i, m -> m.measure(Constraints(maxWidth = widths[i])) }
        val height = placed.maxOf { it.height }
        val free = constraints.maxWidth - placed.sumOf { it.width } - cables.sumOf { it.width }
        val gap = free.toFloat() / (2 * cables.size).coerceAtLeast(1)
        layout(constraints.maxWidth, height) {
            var x = 0f
            placed.forEachIndexed { i, p ->
                p.placeRelative(x.toInt(), (height - p.height) / 2)
                x += p.width
                if (i < cables.size) {
                    x += gap
                    cables[i].placeRelative(x.toInt(), (height - cables[i].height) / 2)
                    x += cables[i].width + gap
                }
            }
        }
    }
}

@Composable
private fun Cable(altered: Boolean, modifier: Modifier) {
    Canvas(modifier.size(16.dp, 3.dp)) {
        val r = CornerRadius(size.height / 2)
        if (!altered) {
            drawRoundRect(Palette.Brass, cornerRadius = r)
        } else {
            val dash = 6.dp.toPx()
            val gap = 3.dp.toPx()
            var x = 0f
            while (x < size.width) {
                drawRoundRect(Palette.Violet, Offset(x, 0f), Size(minOf(dash, size.width - x), size.height), r)
                x += dash + gap
            }
        }
    }
}

@Composable
private fun Verdict(readout: Readout, modifier: Modifier = Modifier) {
    val color = when (readout.tone) {
        Tone.Off -> LocalTokens.current.colors.mist
        else -> toneColor(readout.tone)
    }
    Text(readout.verdict, style = Type.small, color = color, modifier = modifier)
}
