package dev.local.hifi.ui.player

import dev.local.hifi.ui.components.CountCompositions
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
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
import androidx.compose.ui.layout.IntrinsicMeasurable
import androidx.compose.ui.layout.IntrinsicMeasureScope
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
import dev.local.hifi.ui.components.groupLabel

/**
 * The Signal face: the lamp, the big rate and bit numbers, the file's own format, L/R meters,
 * the File → Engine → DAC → Headphones chain and the sentence that sums it up. Material: one
 * tonal card with the chain in a box. Glass: a pane with the numbers and meters set into a dark
 * instrument screen.
 */
@Composable
fun SignalCard(readout: Readout, playing: Boolean, meter: suspend () -> List<Double>, modifier: Modifier = Modifier, notice: (@Composable () -> Unit)? = null) {
    CountCompositions("SignalCard")
    val tokens = LocalTokens.current
    val glass = tokens.look == Look.Glass
    val shape = RoundedCornerShape(tokens.shapes.card)
    val surface = if (glass) Modifier.glass(shape) else Modifier.clip(shape).background(tokens.colors.panel)
    // Three groups: the lamp at the top, the instrument in the middle, the chain and the verdict at
    // the bottom. Given more height than they need (the Signal page sizes the card like the cover),
    // the room goes between them rather than below the last line.
    Column(
        modifier.fillMaxWidth().then(surface).groupLabel(LocalStrings.current.t("display.label")).padding(if (glass) PaddingValues(16.dp) else PaddingValues(start = 20.dp, end = 20.dp, top = 20.dp, bottom = 18.dp)),
        verticalArrangement = Arrangement.SpaceBetween,
    ) {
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
            Column {
                if (readout.chain != null) Chain(readout.chain, readout.links, Modifier.padding(horizontal = 6.dp).padding(bottom = 10.dp))
                Verdict(readout, Modifier.padding(horizontal = 6.dp))
                notice?.let { Box(Modifier.padding(horizontal = 6.dp).padding(top = 12.dp)) { it() } }
            }
        } else {
            Column(Modifier.padding(top = 16.dp)) {
                Numbers(readout)
                Meters(playing, meter)
            }
            Column {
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
    // The figures are what the DAC gets, the line under them the file: said, as the two differ
    // (a 24-bit file in a DAC's 32-bit words reads "32 bit").
    if (readout.rate != null || readout.dsd != null) {
        Text(s.t("signal.atDac"), style = Type.small, color = c.mist, maxLines = 1, modifier = Modifier.padding(bottom = 2.dp))
    }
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
 * the row allows it; otherwise its words wrap between words, the room going to the nodes that
 * need it most. When even that leaves a node narrower than its longest word (large text, a
 * narrow screen), the chain goes on in a second row (File → Engine →, then DAC → Headphones)
 * rather than breaking a word: a node is never cut inside a word, unless a single word is wider
 * than the whole row, and then it is hyphenated. Before a second row, the cables get shorter. A
 * name is never cut short either: the DAC's
 * ("USB-Audio - FiiO Q7", as Android names a USB DAC) ends in the part that tells which DAC it
 * is, so it takes the lines it needs.
 */
@Composable
private fun Chain(nodes: List<Pair<String, String>>, links: List<ChainLink>, modifier: Modifier = Modifier) {
    val c = LocalTokens.current.colors
    val style = Type.small.copy(hyphens = Hyphens.Auto, lineBreak = LineBreak.Paragraph)
    Layout(
        content = {
            nodes.forEach { (name, sub) ->
                Column {
                    Text(wholeWords(name), style = style.copy(fontWeight = Type.label.fontWeight), color = c.on)
                    Text(sub, style = style, color = c.mist, maxLines = 3, overflow = TextOverflow.Ellipsis)
                }
            }
            links.forEach { Cable(it.altered != null, Modifier) }
        },
        modifier = modifier.fillMaxWidth(),
    ) { measurables, constraints ->
        val n = nodes.size
        if (n == 0) return@Layout layout(constraints.maxWidth, 0) {}
        val rowGap = 10.dp.roundToPx()
        val full = constraints.maxWidth
        val nodeMeasurables = measurables.take(n)
        val most = nodeMeasurables.map { it.maxIntrinsicWidth(Constraints.Infinity) }
        val least = nodeMeasurables.map { it.minIntrinsicWidth(Constraints.Infinity) }
        val linkCount = measurables.size - n
        // The cables' length and the least room on each side of one: shorter ones when that keeps
        // the chain in one row (a long DAC name: "USB-Audio - FiiO Q7" over two lines).
        var cable = 16.dp.roundToPx()
        var minGap = 6.dp.roundToPx()
        /** The room the cable after node [i] takes, when there is one. */
        fun cableRoom(i: Int) = if (i < linkCount) cable + 2 * minGap else 0
        fun fits(row: List<Int>) = row.sumOf { least[it] + cableRoom(it) } <= full
        if (!fits((0 until n).toList())) {
            cable = 10.dp.roundToPx()
            minGap = 4.dp.roundToPx()
            if (!fits((0 until n).toList())) {
                cable = 16.dp.roundToPx()
                minGap = 6.dp.roundToPx()
            }
        }
        val cables = measurables.drop(n).map { it.measure(Constraints.fixedWidth(cable)) }
        // As few rows as keep every word whole, the nodes shared out evenly between them.
        val rows = (1..n).asSequence()
            .map { count -> (0 until n).toList().chunked((n + count - 1) / count) }
            .firstOrNull { rows -> rows.all(::fits) }
            ?: (0 until n).map { listOf(it) }
        val placedRows = rows.map { row ->
            val avail = (full - row.sumOf(::cableRoom)).coerceAtLeast(row.size)
            val widths = when {
                row.sumOf { most[it] } <= avail -> row.map { most[it] }
                row.sumOf { least[it] } <= avail -> {
                    val spare = avail - row.sumOf { least[it] }
                    val want = row.map { most[it] - least[it] }
                    val wantAll = want.sum().coerceAtLeast(1)
                    row.mapIndexed { k, i -> (least[i] + spare.toLong() * want[k] / wantAll).toInt() }
                }
                else -> List(row.size) { avail / row.size }
            }
            row.mapIndexed { k, i -> i to nodeMeasurables[i].measure(Constraints(maxWidth = balanced(nodeMeasurables[i], least[i], most[i], widths[k]))) }
        }
        val heights = placedRows.map { r -> r.maxOf { it.second.height } }
        layout(full, heights.sum() + rowGap * (rows.size - 1)) {
            var y = 0
            placedRows.forEachIndexed { r, row ->
                val height = heights[r]
                val rowCables = row.mapNotNull { (i, _) -> cables.getOrNull(i) }
                val free = full - row.sumOf { it.second.width } - rowCables.sumOf { it.width }
                val gap = free.toFloat() / (2 * rowCables.size).coerceAtLeast(1)
                var x = 0f
                row.forEach { (i, p) ->
                    p.placeRelative(x.toInt(), y + (height - p.height) / 2)
                    x += p.width
                    cables.getOrNull(i)?.let { cable ->
                        x += gap
                        cable.placeRelative(x.toInt(), y + (height - cable.height) / 2)
                        x += cable.width + gap
                    }
                }
                y += height + rowGap
            }
        }
    }
}

/**
 * The narrowest width up to [width] at which [node] (between [least] and [most] wide) takes no
 * more lines than at [width]: a name over two lines breaks in the middle, "USB-Audio -" over
 * "FiiO Q7", not "USB-Audio - FiiO" over "Q7" (Android's line breaker leaves the last line as
 * short as it falls), and the room it doesn't need goes to the space around the cables.
 */
private fun IntrinsicMeasureScope.balanced(node: IntrinsicMeasurable, least: Int, most: Int, width: Int): Int {
    if (most <= width || least >= width) return width
    val height = node.minIntrinsicHeight(width)
    var lo = least
    var hi = width
    while (lo < hi) {
        val mid = (lo + hi) / 2
        if (node.minIntrinsicHeight(mid) <= height) hi = mid else lo = mid + 1
    }
    return hi
}

/**
 * [name] with its words kept whole where a line breaks: a hyphenated word ("USB-Audio") stays
 * in one piece rather than leaving "USB-" alone on a line, and a dash between words stays with
 * the word before it rather than starting the next line ("USB-Audio -" / "FiiO Q7"). The
 * characters added are invisible: a word joiner after the hyphen, a no-break space before the
 * dash.
 */
internal fun wholeWords(name: String): String =
    name.replace(Regex("(?<=[\\p{L}\\p{N}])-(?=[\\p{L}\\p{N}])"), "-\u2060").replace(Regex(" ([-–—])(?= )"), "\u00A0$1")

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
