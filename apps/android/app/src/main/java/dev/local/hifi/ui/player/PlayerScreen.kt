package dev.local.hifi.ui.player

import androidx.compose.ui.draw.clipToBounds
import dev.local.hifi.ui.components.marquee
import dev.local.hifi.ui.components.LocalMarqueeClock
import dev.local.hifi.ui.components.MarqueeText
import dev.local.hifi.ui.components.CountCompositions
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import kotlinx.coroutines.delay
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.local.hifi.R
import dev.local.hifi.core.LibraryGoto
import dev.local.hifi.core.PlayerState
import dev.local.hifi.core.artistLabel
import dev.local.hifi.core.UiSettings
import dev.local.hifi.core.errorLine
import dev.local.hifi.core.readout
import dev.local.hifi.core.SignalState
import dev.local.hifi.core.bitPerfectOffer
import dev.local.hifi.i18n.LocalStrings
import dev.local.hifi.ui.components.Ic
import dev.local.hifi.ui.components.Stars
import dev.local.hifi.ui.theme.LocalTokens
import dev.local.hifi.ui.theme.Look
import dev.local.hifi.ui.theme.Type
import dev.local.hifi.ui.theme.glass
import androidx.compose.foundation.ScrollState
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.graphics.BlendMode
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.CompositingStrategy
import androidx.compose.ui.graphics.graphicsLayer
import dev.local.hifi.ui.components.groupLabel
import androidx.compose.foundation.interaction.collectIsDraggedAsState
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.PagerState
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.snapshotFlow
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.layout.layout
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.offset
import kotlinx.coroutines.flow.drop
import kotlin.math.abs
import kotlin.math.min
import kotlin.math.roundToInt

/** What the player shows above the title. */
enum class Face(val id: String) { Cover("cover"), Signal("signal"), Lyrics("lyrics") }

/**
 * The face as the desktop keeps it: `npFace` (cover or signal) and the `lyrics` switch, which
 * takes the stage while a track plays.
 */
fun UiSettings.face(hasTrack: Boolean): Face = when {
    bool("lyrics", false) && hasTrack -> Face.Lyrics
    string("npFace", "cover") == "signal" -> Face.Signal
    else -> Face.Cover
}

fun UiSettings.pickFace(f: Face) {
    if (f == Face.Lyrics) {
        putBool("lyrics", true)
        return
    }
    putBool("lyrics", false)
    putString("npFace", f.id)
}

/** The Player tab: what plays, how it reaches the DAC, and the keys. */
@Composable
fun PlayerScreen(player: PlayerState, settings: UiSettings, landscape: Boolean, modifier: Modifier = Modifier, onGoto: (LibraryGoto.Kind) -> Unit = {}, onOutput: () -> Unit = {}, onSleep: () -> Unit = {}) {
    CountCompositions("PlayerScreen")
    val s = LocalStrings.current
    // What the engine plays, for the signal; what is shown, for the rest: the same track, or the
    // one waiting to resume (shown paused, nothing loaded: the signal face is at rest).
    val now = player.now
    val shown = player.shown
    val testing = player.testing
    // (No words to the channel test: the lyrics face waits for a track.)
    val face = settings.face(shown != null && !testing).let { if (it == Face.Lyrics && testing) Face.Cover else it }
    val error = player.error
    // Never the position here: what this composes changes with the track or the state, and the
    // position is read where it is shown (the seek bar and its times), not four times a second
    // for the whole screen.
    val status = player.steadyStatus
    val restoredTitle = if (now == null && !testing) shown?.title else null
    val bitPerfectMode = player.bitPerfectMode
    val readout = remember(now, status, player.deviceName, error, testing, restoredTitle, s, bitPerfectMode) {
        s.readout(now, status, player.deviceName, error?.let { s.errorLine(it) }, testing, restoredTitle, bitPerfectMode)
    }
    // The way to Bit-perfect mode, under the verdict: something plays, not bit-perfect, on an
    // output that can have the mode and isn't in it.
    val offerMode = now != null && !testing && !bitPerfectMode && player.signal != SignalState.BitPerfect &&
        bitPerfectOffer(player.picked).possible
    val lyricsOn = shown != null && !testing
    // The faces are the pager's pages, in Face's order: Lyrics only while there are words to wait for.
    val pages = if (lyricsOn) 3 else 2
    val pager = rememberPagerState(initialPage = face.ordinal) { pages }
    KeepFace(pager, face, pages, settings)
    // How much of the signal's strip shows: none on the Signal page (the readout is there in
    // full), all of it a page away, in between as the finger goes. Read in layout and drawing
    // only, so a swipe moves it every frame without composing the screen again.
    val strip = { min(abs(pager.currentPage + pager.currentPageOffsetFraction - Face.Signal.ordinal), 1f) }
    val stripGone by remember(pager) { derivedStateOf { strip() == 0f } }

    val faceContent = @Composable { m: Modifier ->
        HorizontalPager(pager, m.bleed(PAGE_GUTTER), contentPadding = PaddingValues(horizontal = PAGE_GUTTER), pageSpacing = PAGE_GUTTER) { page ->
            when (Face.entries[page]) {
                // Centred in its page, as the cover is: the strip's room is the page's here, and a
                // card at the top left a hole above the icons. Taller than the page (large text,
                // landscape), the column takes the page's height and scrolls, as before.
                // The card takes the cover's room: as tall as the page is wide, or the whole page
                // when that is shorter (landscape). Taller content scrolls. A margin above and below
                // keeps the glass pane's shadow inside the scrolling column, which clips it.
                Face.Signal -> BoxWithConstraints(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                    val room = minOf(maxWidth, maxHeight) - 1.dp // a pixel short: rounding must not make it scroll
                    Column(Modifier.fillMaxWidth().fadeWhereMore(rememberScrollState())) {
                        SignalCard(readout, player.playing, player::meter, Modifier.padding(vertical = SHADOW_ROOM).heightIn(min = room - SHADOW_ROOM * 2), notice = player.usbNoAccess?.let { name -> { UsbNoAccessNotice(name, player::askUsbAgain) } }
                            ?: if (offerMode) ({ BitPerfectModeLink(onOutput) }) else null)
                    }
                }
                // (The test's stand-in has no album: its initial on the slate square, no link.)
                Face.Cover -> CoverFace(shown, Modifier.fillMaxSize(), onGoto = onGoto, linked = !testing)
                Face.Lyrics -> LyricsFace(player, settings, Modifier.fillMaxSize())
            }
        }
    }
    val dots = @Composable { m: Modifier ->
        // (The timer's key has the room beside the icons, never over them.)
        Row(m.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Spacer(Modifier.weight(1f))
            FaceDots(pager, lyricsOn, settings::pickFace)
            Box(Modifier.weight(1f), contentAlignment = Alignment.CenterEnd) { SleepKey(player.sleep, enabled = !testing, onSleep) }
        }
    }
    val signalStrip = @Composable {
        SignalStrip(
            readout,
            onOpen = { settings.pickFace(Face.Signal) },
            modifier = Modifier.foldAway(strip).then(if (stripGone) Modifier.clearAndSetSemantics { } else Modifier).padding(top = 8.dp),
            enabled = !stripGone,
        )
    }
    val controls = @Composable {
        TitleRow(player, onGoto)
        Spacer(Modifier.height(14.dp))
        SeekBar(
            position = player::positionAt,
            duration = status.duration.takeIf { status.active } ?: (shown?.duration ?: 0.0),
            playing = player.playing,
            enabled = shown != null && !testing,
            onSeek = player::seek,
        )
        Transport(
            playing = player.playing,
            canPlay = (shown != null || player.queue.isNotEmpty()) && !loadingSeen(player.loading),
            canPrev = shown != null && !testing,
            canNext = player.canNext && !testing,
            modes = !testing,
            shuffle = player.shuffle,
            repeat = player.repeat,
            onShuffle = player::toggleShuffle,
            onPrev = player::prev,
            onPlayPause = player::togglePause,
            onNext = player::next,
            onRepeat = player::cycleRepeat,
            modifier = Modifier.padding(top = 14.dp, bottom = 18.dp),
        )
    }

    if (landscape) {
        Row(modifier.fillMaxSize().padding(horizontal = 16.dp), horizontalArrangement = Arrangement.spacedBy(24.dp)) {
            Column(Modifier.weight(1f).fillMaxHeight()) {
                faceContent(Modifier.weight(1f).fillMaxWidth().padding(top = 4.dp))
                dots(Modifier.padding(top = 6.dp))
                signalStrip()
                Spacer(Modifier.height(12.dp))
            }
            Column(Modifier.weight(1f).fillMaxHeight(), verticalArrangement = Arrangement.Center) { controls() }
        }
    } else {
        Column(modifier.fillMaxSize().padding(horizontal = 16.dp)) {
            faceContent(Modifier.weight(1f).fillMaxWidth().padding(top = 6.dp))
            dots(Modifier.padding(top = 6.dp))
            signalStrip()
            Spacer(Modifier.height(16.dp))
            controls()
        }
    }
}

/** The screen's side margin: the pager reaches into it (see [bleed]). */
private val PAGE_GUTTER = 16.dp
/** Room above and below the Signal card for the glass pane's shadow. */
private val SHADOW_ROOM = 8.dp

/**
 * Lays the pager out [gutter] past each side of its place, with as much content padding, so a
 * page at rest is where it would be anyway. A pager clips sideways: at its own width it cut the
 * cover's shadow off at the sides, and the next page came in at the margin, not the screen's edge.
 */
private fun Modifier.bleed(gutter: Dp): Modifier = layout { measurable, constraints ->
    val g = gutter.roundToPx()
    val p = measurable.measure(constraints.offset(horizontal = 2 * g))
    layout(p.width - 2 * g, p.height) { p.place(-g, 0) }
}

/**
 * Keeps the pager and the kept face ([UiSettings.face]) together. Wherever the pager stops
 * scrolling (a swipe, a screen reader's page action, a turn cut short by a finger), that page's
 * face is kept; a face picked otherwise (a dot, the strip, the local API) turns the pager to it,
 * unless a finger holds the pager.
 */
@Composable
private fun KeepFace(pager: PagerState, face: Face, pages: Int, settings: UiSettings) {
    val kept by rememberUpdatedState(face)
    val dragged = pager.interactionSource.collectIsDraggedAsState()
    LaunchedEffect(pager, settings) {
        // On each stop (the first value is none), not on a drag: a screen reader's page action
        // turns it with no finger, and a turn cut short by one may settle back where it started.
        // Looked at again a frame on: a turn cancelled by a newer one (two quick taps) stops and
        // starts again in between. A page that goes away (the lyrics' at the track's end) is let
        // go in layout, not by a scroll, so nothing is kept for it: the face falls back on its
        // own and the lyrics switch stays on for the next track.
        snapshotFlow { pager.isScrollInProgress }.drop(1).collect { moving ->
            if (moving) return@collect
            withFrameNanos { }
            if (pager.isScrollInProgress || dragged.value) return@collect
            val page = pager.currentPage
            if (page < pager.pageCount) Face.entries.getOrNull(page)?.takeIf { it != kept }?.let(settings::pickFace)
        }
    }
    val lastPages = remember { intArrayOf(pages) }
    LaunchedEffect(face, pages) {
        // A page that came or went (a track started, the queue ended): straight to the face, as
        // the faces changed before they were pages. Otherwise the pager turns to it.
        val counted = pages != lastPages[0]
        lastPages[0] = pages
        val target = face.ordinal
        if (target >= pages || dragged.value) return@LaunchedEffect
        if (pager.currentPage == target && pager.currentPageOffsetFraction == 0f) return@LaunchedEffect
        if (counted || pager.currentPage >= pages) pager.scrollToPage(target) else pager.animateScrollToPage(target)
    }
}

/** The faces' icons, in the pager's order, with what a screen reader calls them. */
private val FACE_ICONS = listOf(
    Triple(Face.Cover, R.drawable.ic_album, "np.face.cover"),
    Triple(Face.Signal, R.drawable.ic_wave, "np.face.signal"),
    Triple(Face.Lyrics, R.drawable.ic_lyrics, "np.face.lyrics"),
)

/**
 * Under the pager, where the face tabs were: an icon for each page, the shown one lit, a tap
 * turns to it. Lyrics is dimmed while there is no page for it (nothing to play, the channel test).
 */
@Composable
private fun FaceDots(pager: PagerState, lyrics: Boolean, onPick: (Face) -> Unit, modifier: Modifier = Modifier) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    Row(
        modifier.height(32.dp).groupLabel(s.t("np.faces")).selectableGroup(),
        horizontalArrangement = Arrangement.Center,
        verticalAlignment = Alignment.CenterVertically,
    ) {
        FACE_ICONS.forEach { (f, icon, key) ->
            val on = pager.currentPage == f.ordinal
            val enabled = f != Face.Lyrics || lyrics
            val label = s.t(key)
            Box(
                Modifier.size(36.dp, 32.dp).alpha(if (enabled) 1f else 0.38f).clip(RoundedCornerShape(16.dp))
                    .selectable(selected = on, enabled = enabled, role = Role.Tab) { onPick(f) }
                    .semantics { contentDescription = label },
                contentAlignment = Alignment.Center,
            ) {
                Ic(icon, if (on) c.on else c.mistDim, size = 18.dp)
            }
        }
    }
}

/**
 * Shows [shown] (0 to 1) of what it wraps: that share of its height, as faded, the rest cut off
 * at its top. What shows stays where it is; the room above it closes, as if the pager's edge
 * came down over it.
 */
private fun Modifier.foldAway(shown: () -> Float): Modifier =
    graphicsLayer {
        val v = shown()
        alpha = v
        clip = v < 1f
    }.layout { measurable, constraints ->
        val p = measurable.measure(constraints)
        val h = (p.height * shown()).roundToInt()
        layout(p.width, h) { p.place(0, h - p.height) }
    }

/** Title, "artist · album" and the heart; with nothing playing, what to do. */
@Composable
private fun TitleRow(player: PlayerState, onGoto: (LibraryGoto.Kind) -> Unit) {
    CountCompositions("TitleRow")
    val s = LocalStrings.current
    val t = LocalTokens.current
    val c = t.colors
    val now = player.shown
    // The channel test's names are words, not links.
    val links = now != null && !player.testing
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        // The album's name opens the album, the artist's the artist (the big cover goes back to
        // where the queue was started).
        Column(Modifier.weight(1f).padding(end = 10.dp)) {
            if (now != null) {
                MarqueeText(now.title, Type.title, color = c.on)
                if (now.artist != null || now.album != null) {
                    val link = { kind: LibraryGoto.Kind, label: String ->
                        Modifier.clip(RoundedCornerShape(6.dp)).clickable(enabled = links, role = Role.Button, onClickLabel = label) { onGoto(kind) }
                    }
                    // Too long for the line: the two links move as one line (MarqueeText's way),
                    // clipped to it so what is hidden past its ends takes no tap. With the
                    // system's animations off, each is cut with an ellipsis as before.
                    val moving = LocalMarqueeClock.current?.still == false
                    Row(Modifier.padding(top = 2.dp).then(if (moving) Modifier.fillMaxWidth().clipToBounds().marquee() else Modifier)) {
                        val fit = { m: Modifier -> if (moving) m else Modifier.weight(1f, fill = false).then(m) }
                        now.artist?.let {
                            Text(s.artistLabel(it), style = Type.body, color = c.mist, maxLines = 1, softWrap = !moving, overflow = TextOverflow.Ellipsis, modifier = fit(link(LibraryGoto.Kind.Artist, s.t("np.openArtist"))))
                        }
                        if (now.artist != null && now.album != null) Text(" · ", style = Type.body, color = c.mist, maxLines = 1)
                        now.album?.let {
                            Text(it, style = Type.body, color = c.mist, maxLines = 1, softWrap = !moving, overflow = TextOverflow.Ellipsis, modifier = fit(link(LibraryGoto.Kind.Album, s.t("np.openAlbum"))))
                        }
                    }
                }
                // The stars of what plays, where they are switched on: the one place a phone has for them.
                if (player.marks.ratings && player.canMark) {
                    Stars(
                        value = player.marks.rating(now.path),
                        label = s.t("rate.of", "title" to now.title),
                        onChange = player::setRating,
                        modifier = Modifier.padding(top = 2.dp),
                    )
                }
            } else {
                Text(s.t("np.idle"), style = Type.title, color = c.on, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text(s.sentences(s.t("np.hintAndroid"), s.t("np.promise")), style = Type.body, color = c.mist, maxLines = 2, modifier = Modifier.padding(top = 2.dp))
            }
        }
        if (now != null) {
            val fav = player.isFavorite
            val size = if (t.look == Look.Glass) 46.dp else 48.dp
            val surface = if (t.look == Look.Glass) Modifier.glass(CircleShape, blur = false) else Modifier.clip(CircleShape).background(c.raised)
            Box(
                Modifier.size(size).alpha(if (player.canMark) 1f else 0.38f).then(surface).clip(CircleShape)
                    .clickable(enabled = player.canMark, role = Role.Button, onClickLabel = s.t(if (fav) "fav.remove" else "fav.add"), onClick = player::toggleFavorite),
                contentAlignment = Alignment.Center,
            ) {
                Ic(if (fav) R.drawable.ic_favorite_fill else R.drawable.ic_favorite, c.on, label = s.t(if (fav) "fav.remove" else "fav.add"))
            }
        }
    }
}

/**
 * Scrolls, and where more of it is hidden below (or above) its edge fades out: with large text
 * the signal card is taller than its place, and a line cut in half by the title under it looked
 * broken rather than like more to scroll to.
 *
 * The fade needs an offscreen layer (it cuts into what is drawn), and an offscreen layer is
 * composited anew at every change inside it: the level meters' 25 ticks a second redrew the
 * card's blur and shadow with it. So the layer is offscreen only while there is something to
 * scroll (and so a fade to draw); otherwise the card draws as it would without it.
 */
private fun Modifier.fadeWhereMore(scroll: ScrollState): Modifier =
    graphicsLayer {
        compositingStrategy = if (scroll.maxValue > 0) CompositingStrategy.Offscreen else CompositingStrategy.Auto
        // (An offscreen layer ends at its bounds, the card's shadow with it: so does this one,
        // so the card looks the same either way.)
        clip = true
    }
        .drawWithContent {
            drawContent()
            val fade = 40.dp.toPx()
            if (scroll.canScrollForward) {
                drawRect(Brush.verticalGradient(listOf(Color.Black, Color.Transparent), startY = size.height - fade, endY = size.height), blendMode = BlendMode.DstIn)
            }
            if (scroll.canScrollBackward) {
                drawRect(Brush.verticalGradient(listOf(Color.Transparent, Color.Black), startY = 0f, endY = fade), blendMode = BlendMode.DstIn)
            }
        }
        .verticalScroll(scroll)

/** How long a track must take to start before the play key shows it waits: a load shorter
 *  than a blink doesn't flash the key (it waits all the same: PlayerState.togglePause). */
private const val LOADING_SEEN_AFTER_MS = 150L

/** [loading], once it has lasted [LOADING_SEEN_AFTER_MS]. */
@Composable
private fun loadingSeen(loading: Boolean): Boolean {
    val seen by produceState(false, loading) {
        value = false
        if (loading) {
            delay(LOADING_SEEN_AFTER_MS)
            value = true
        }
    }
    return seen && loading
}
