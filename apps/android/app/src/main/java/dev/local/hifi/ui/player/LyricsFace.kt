package dev.local.hifi.ui.player

import android.os.SystemClock
import androidx.compose.animation.core.CubicBezierEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.DragInteraction
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.graphics.BlendMode
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.CompositingStrategy
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.onPlaced
import androidx.compose.ui.layout.positionInParent
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDirection
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.em
import androidx.compose.ui.unit.sp
import dev.local.hifi.core.Lyrics
import dev.local.hifi.core.LyricsCache
import dev.local.hifi.core.LyricsLine
import dev.local.hifi.core.LyricsTiming
import dev.local.hifi.core.NowPlaying
import dev.local.hifi.core.PlayerState
import dev.local.hifi.core.Readout
import dev.local.hifi.core.UiSettings
import dev.local.hifi.i18n.LocalStrings
import dev.local.hifi.ui.components.ChipText
import dev.local.hifi.ui.components.ToolChip
import dev.local.hifi.ui.theme.BarlowSemiCondensed
import dev.local.hifi.ui.theme.Barlow
import dev.local.hifi.ui.theme.LocalTokens
import dev.local.hifi.ui.theme.Type
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlin.math.roundToInt
import dev.local.hifi.ui.components.groupLabel

/** Whether the app may ask LRCLIB for lyrics a track doesn't carry (the web's `lyricsOnline`): off until switched on. */
var UiSettings.lyricsOnline: Boolean
    get() = bool("lyricsOnline", false)
    set(v) = putBool("lyricsOnline", v)

private enum class Phase { Loading, Done, Failed }

private data class Lookup(val key: String, val state: Phase, val lyrics: Lyrics?)

/**
 * The Lyrics face (Lyrics.svelte): the track's own lyrics, else LRCLIB's when "Find lyrics
 * online" is on. Timed lyrics follow the music, the sung line kept a third of the way down; a
 * finger on them leaves them be for four seconds; a tap on a line plays from it. Untimed ones
 * scroll freely. Under them, where they came from and the signal's strip (as under the cover).
 */
@Composable
fun LyricsFace(player: PlayerState, settings: UiSettings, readout: Readout, onOpenSignal: () -> Unit, modifier: Modifier = Modifier) {
    // (The track waiting to resume has its words too: they wait at its place.)
    val now = player.shown
    Column(modifier) {
        Box(Modifier.weight(1f).fillMaxWidth().groupLabel(LocalStrings.current.t("lyrics.title"))) {
            if (now != null) TrackLyrics(now, player, settings)
        }
        SignalStrip(readout, onOpenSignal, Modifier.padding(top = 14.dp))
    }
}

@Composable
private fun TrackLyrics(now: NowPlaying, player: PlayerState, settings: UiSettings) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    val online = settings.lyricsOnline
    var attempt by remember { mutableIntStateOf(0) }
    var lookup by remember { mutableStateOf<Lookup?>(null) }
    // The track as the lookup needs it: a fresh `now` for the same track doesn't start it over.
    val track = listOf(now.path, now.title, now.artist, now.album, now.duration)
    LaunchedEffect(track, online, attempt) {
        val key = LyricsCache.key(now.path, online)
        if (LyricsCache.has(key)) {
            lookup = Lookup(key, Phase.Done, LyricsCache[key])
            return@LaunchedEffect
        }
        lookup = Lookup(key, Phase.Loading, null)
        lookup = try {
            val l = player.lyrics(now, online)
            LyricsCache[key] = l
            Lookup(key, Phase.Done, l)
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            Lookup(key, Phase.Failed, null)
        }
    }
    val l = lookup
    val lyrics = l?.lyrics
    when {
        l == null -> Unit
        l.state == Phase.Loading -> Loading()
        l.state == Phase.Failed -> State(s.t("lyrics.offline")) {
            Action(s.t("lyrics.retry")) { attempt++ }
        }
        lyrics == null || lyrics.lines.isEmpty() -> State(s.t("lyrics.none")) {
            if (online) Help(s.t("lyrics.noneOnline"))
            else {
                Help(s.t("lyrics.noneHelp"))
                Action(s.t("lyrics.searchOnline")) { settings.lyricsOnline = true }
                Text(s.t("lyrics.onlineHelp"), style = Type.caption, color = c.mistDim)
            }
        }
        else -> Column(Modifier.fillMaxSize()) {
            Box(Modifier.weight(1f).fillMaxWidth()) {
                if (lyrics.synced) Synced(l.key, lyrics, player) else Plain(l.key, lyrics)
            }
            val from = s.t(
                when (lyrics.source) {
                    "online" -> "lyrics.fromLrclib"
                    "sidecar" -> "lyrics.fromLrc"
                    else -> "lyrics.fromFile"
                },
            )
            Text(if (lyrics.synced) from else s.list(from, s.t("lyrics.untimed")), style = Type.caption, color = c.mistDim, modifier = Modifier.padding(top = 6.dp))
        }
    }
}

/** The lines come out of and go into the dark at the box's edges. */
private fun Modifier.fadedEdges() = graphicsLayer { compositingStrategy = CompositingStrategy.Offscreen }
    .drawWithContent {
        drawContent()
        drawRect(
            Brush.verticalGradient(0f to Color.Transparent, 0.14f to Color.Black, 0.78f to Color.Black, 1f to Color.Transparent),
            blendMode = BlendMode.DstIn,
        )
    }

/** Timed lyrics, following the music. */
@Composable
private fun Synced(key: String, lyrics: Lyrics, player: PlayerState) {
    val rows = remember(lyrics) { LyricsTiming.rows(lyrics) }
    val scroll = rememberScrollState()
    val scope = rememberCoroutineScope()
    // Where each line is in the column, as last laid out (read when following, never drawn from).
    val tops = remember(rows) { IntArray(rows.size) }
    val heights = remember(rows) { IntArray(rows.size) }
    var active by remember(rows) { mutableIntStateOf(-1) }
    // A seek moves the line at once, not at the next look.
    var seeks by remember { mutableIntStateOf(0) }
    val handsOffUntil = remember { longArrayOf(0L) }
    val handsOffJob = remember { arrayOfNulls<Job>(1) }

    // ---- following the music ----
    // The status comes four times a second; between those the position runs on from the last
    // one, so a line changes when it is sung rather than up to a quarter second late. Looked at
    // again when the next line is due (at most every quarter second), not every frame.
    LaunchedEffect(rows, seeks) {
        while (true) {
            val st = player.status
            val running = st.active && !st.paused && !st.buffering
            val pos = if (player.waiting != null) player.positionAt(SystemClock.uptimeMillis()) else LyricsTiming.position(st.position, player.statusAt, SystemClock.uptimeMillis(), running)
            val i = LyricsTiming.lineAt(rows, pos)
            if (i != active) active = i
            val next = rows.getOrNull(i + 1)?.time
            val wait = if (running && next != null) ((next - LyricsTiming.LEAD - pos) * 1000).toLong().coerceIn(16L, 250L) else 250L
            delay(wait)
        }
    }

    BoxWithConstraints(Modifier.fillMaxSize().fadedEdges()) {
        val boxHeight = constraints.maxHeight
        val widthDp = maxWidth.value
        val boxDp = maxHeight

        /** Brings the sung line to a third of the way down. */
        fun follow(smooth: Boolean) {
            val i = maxOf(active, 0)
            if (i >= rows.size) return
            val target = (tops[i] + heights[i] / 2f - boxHeight * LyricsTiming.REST).roundToInt().coerceIn(0, scroll.maxValue)
            scope.launch {
                if (smooth) scroll.animateScrollTo(target, tween(450, easing = CubicBezierEasing(0.2f, 0.7f, 0.2f, 1f)))
                else scroll.scrollTo(target)
            }
        }

        LaunchedEffect(active) {
            if (SystemClock.uptimeMillis() >= handsOffUntil[0]) follow(true)
        }
        // New lyrics, or the box changed size (the lines wrap anew): from where they belong, at once.
        LaunchedEffect(key, boxHeight, widthDp) {
            handsOffUntil[0] = 0
            withFrameNanos { }
            follow(false)
        }
        // A finger on the lyrics: leave them be for a while, then go back to the music.
        LaunchedEffect(scroll) {
            scroll.interactionSource.interactions.collect { ia ->
                if (ia is DragInteraction.Start || ia is DragInteraction.Stop || ia is DragInteraction.Cancel) {
                    handsOffUntil[0] = SystemClock.uptimeMillis() + LyricsTiming.HANDS_OFF_MS
                    handsOffJob[0]?.cancel()
                    handsOffJob[0] = scope.launch {
                        delay(LyricsTiming.HANDS_OFF_MS)
                        follow(true)
                    }
                }
            }
        }

        // By the room the words have: a narrow column gets smaller lines (the web's clamp()).
        val size = (8.8f + 0.036f * widthDp).coerceIn(20.8f, 33.6f)
        val style = TextStyle(fontFamily = BarlowSemiCondensed, fontWeight = FontWeight.SemiBold, fontSize = size.sp, lineHeight = 1.18.em, letterSpacing = (-0.01).em, textDirection = TextDirection.Content)
        Column(Modifier.fillMaxSize().verticalScroll(scroll)) {
            Spacer(Modifier.height(boxDp * 0.30f))
            rows.forEachIndexed { i, row ->
                val place = Modifier.onPlaced {
                    tops[i] = it.positionInParent().y.roundToInt()
                    heights[i] = it.size.height
                }
                if (row.text.isNotEmpty()) {
                    Line(row, style, on = i == active, place) {
                        val t = row.time ?: return@Line
                        handsOffUntil[0] = 0
                        handsOffJob[0]?.cancel()
                        player.seek(t)
                        seeks++
                    }
                } else {
                    Break(on = i == active, place)
                }
            }
            Spacer(Modifier.height(boxDp * 0.60f))
        }
    }
}

/** A timed line: faint until it is sung, then full and a touch larger. A tap plays from it. */
@Composable
private fun Line(row: LyricsLine, style: TextStyle, on: Boolean, modifier: Modifier, onTap: () -> Unit) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    val rtl = LocalLayoutDirection.current == LayoutDirection.Rtl
    val ease = CubicBezierEasing(0.2f, 0.7f, 0.2f, 1f)
    val alpha by animateFloatAsState(if (on) 1f else 0.3f, tween(450), label = "lineAlpha")
    val scale by animateFloatAsState(if (on) 1f else 0.97f, tween(450, easing = ease), label = "lineScale")
    Text(
        row.text,
        style = style,
        color = c.on,
        modifier = modifier.fillMaxWidth().clip(RoundedCornerShape(8.dp))
            .clickable(role = Role.Button, onClickLabel = s.t("lyrics.seek"), onClick = onTap)
            .padding(vertical = 7.dp)
            .graphicsLayer {
                this.alpha = alpha
                scaleX = scale
                scaleY = scale
                transformOrigin = TransformOrigin(if (rtl) 1f else 0f, 0.5f)
            },
    )
}

/** An instrumental break: three dots that breathe while it lasts, and fold away after. */
@Composable
private fun Break(on: Boolean, modifier: Modifier) {
    val c = LocalTokens.current.colors
    val height by animateDpAsState(if (on) 44.dp else 0.dp, tween(400), label = "breakHeight")
    val shown by animateFloatAsState(if (on) 1f else 0f, tween(400), label = "breakAlpha")
    Row(modifier.height(height).alpha(shown).padding(top = if (height > 14.dp) 14.dp else 0.dp), horizontalArrangement = Arrangement.spacedBy(7.dp)) {
        if (on) {
            val breath = rememberInfiniteTransition(label = "breath")
            repeat(3) { k ->
                val a by breath.animateFloat(
                    0.35f, 1f,
                    infiniteRepeatable(tween(900, delayMillis = 0), RepeatMode.Reverse, initialStartOffset = androidx.compose.animation.core.StartOffset(k * 300)),
                    label = "dot$k",
                )
                Box(Modifier.size(9.dp).graphicsLayer { alpha = a; scaleX = 1f + (a - 0.35f) * 0.23f; scaleY = scaleX }.clip(CircleShape).background(c.on))
            }
        }
    }
}

/** Untimed lyrics: as text, scrolled by hand. */
@Composable
private fun Plain(key: String, lyrics: Lyrics) {
    val c = LocalTokens.current.colors
    val scroll = remember(key) { androidx.compose.foundation.ScrollState(0) }
    BoxWithConstraints(Modifier.fillMaxSize().fadedEdges()) {
        val boxDp = maxHeight
        Column(Modifier.fillMaxSize().verticalScroll(scroll)) {
            Spacer(Modifier.height(boxDp * 0.10f))
            lyrics.lines.forEach { line ->
                if (line.text.isNotEmpty()) {
                    Text(
                        line.text,
                        style = TextStyle(fontFamily = Barlow, fontWeight = FontWeight.Medium, fontSize = 18.sp, lineHeight = 1.4.em, textDirection = TextDirection.Content),
                        color = c.on,
                        modifier = Modifier.padding(vertical = 3.dp),
                    )
                } else {
                    Spacer(Modifier.height(18.dp))
                }
            }
            Spacer(Modifier.height(boxDp * 0.60f))
        }
    }
}

/** Looking: said only when the wait is noticeable (a file's own lyrics come back before this shows). */
@Composable
private fun Loading() {
    val c = LocalTokens.current.colors
    var shown by remember { mutableStateOf(false) }
    LaunchedEffect(Unit) {
        delay(350)
        shown = true
    }
    val a by animateFloatAsState(if (shown) 1f else 0f, tween(300), label = "loading")
    Box(Modifier.fillMaxSize(), contentAlignment = Alignment.CenterStart) {
        Text(LocalStrings.current.t("lyrics.loading"), style = Type.bodyLarge, color = c.mist, modifier = Modifier.alpha(a))
    }
}

/** A state with nothing to show (none, LRCLIB unreachable): what it is, then what can be done. */
@Composable
private fun State(head: String, content: @Composable () -> Unit) {
    val c = LocalTokens.current.colors
    Box(Modifier.fillMaxSize(), contentAlignment = Alignment.CenterStart) {
        Column(Modifier.widthIn(max = 420.dp).padding(vertical = 24.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Text(head, style = Type.section, color = c.on)
            content()
        }
    }
}

@Composable
private fun Help(text: String) {
    Text(text, style = Type.body, color = LocalTokens.current.colors.mist)
}

@Composable
private fun Action(label: String, onClick: () -> Unit) {
    ToolChip(onClick = onClick, modifier = Modifier.padding(top = 8.dp, bottom = 4.dp)) { ChipText(label, true) }
}
