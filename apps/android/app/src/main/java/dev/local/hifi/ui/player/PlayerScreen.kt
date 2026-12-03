package dev.local.hifi.ui.player

import androidx.compose.ui.draw.clipToBounds
import dev.local.hifi.ui.components.marquee
import dev.local.hifi.ui.components.LocalMarqueeClock
import dev.local.hifi.ui.components.MarqueeText
import dev.local.hifi.ui.components.CountCompositions
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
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
import dev.local.hifi.i18n.LocalStrings
import dev.local.hifi.ui.components.Ic
import dev.local.hifi.ui.components.Stars
import dev.local.hifi.ui.components.Segment
import dev.local.hifi.ui.components.SegmentedRow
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
fun PlayerScreen(player: PlayerState, settings: UiSettings, landscape: Boolean, modifier: Modifier = Modifier, onGoto: (LibraryGoto.Kind) -> Unit = {}) {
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
    val readout = remember(now, status, player.deviceName, error, testing, restoredTitle, s) {
        s.readout(now, status, player.deviceName, error?.let { s.errorLine(it) }, testing, restoredTitle)
    }
    val lyricsOn = shown != null && !testing
    val segments = remember(s, lyricsOn) {
        listOf(
            Segment(Face.Cover, s.t("np.face.cover")),
            Segment(Face.Signal, s.t("np.face.signal")),
            Segment(Face.Lyrics, s.t("np.face.lyrics"), enabled = lyricsOn),
        )
    }

    val faces = @Composable { m: Modifier ->
        SegmentedRow(
            segments = segments,
            selected = face,
            onSelect = settings::pickFace,
            modifier = m.groupLabel(s.t("np.faces")),
        )
    }
    val faceContent = @Composable { m: Modifier ->
        AnimatedContent(face, transitionSpec = { fadeIn(tween(180)) togetherWith fadeOut(tween(120)) }, modifier = m, label = "face") { f ->
            when (f) {
                Face.Signal -> Column(Modifier.fillMaxSize().fadeWhereMore(rememberScrollState())) {
                    SignalCard(readout, player.playing, player::meter, notice = player.usbNoAccess?.let { name -> { UsbNoAccessNotice(name, player::askUsbAgain) } })
                }
                // (The test's stand-in has no album: its initial on the slate square, no link.)
                Face.Cover -> CoverFace(shown, readout, onOpenSignal = { settings.pickFace(Face.Signal) }, Modifier.fillMaxSize(), onOpenAlbum = { onGoto(LibraryGoto.Kind.Album) }, linked = !testing)
                Face.Lyrics -> LyricsFace(player, settings, readout, onOpenSignal = { settings.pickFace(Face.Signal) }, Modifier.fillMaxSize())
            }
        }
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
                faces(Modifier.fillMaxWidth().padding(top = 4.dp, bottom = 12.dp))
                faceContent(Modifier.weight(1f).fillMaxWidth().padding(bottom = 12.dp))
            }
            Column(Modifier.weight(1f).fillMaxHeight(), verticalArrangement = Arrangement.Center) { controls() }
        }
    } else {
        val glass = LocalTokens.current.look == Look.Glass
        Column(modifier.fillMaxSize().padding(horizontal = 16.dp)) {
            faces(Modifier.fillMaxWidth().padding(top = 6.dp, bottom = 14.dp).padding(horizontal = if (glass) 44.dp else 0.dp))
            faceContent(Modifier.weight(1f).fillMaxWidth().padding(bottom = 16.dp))
            controls()
        }
    }
}

/** Cover thumbnail, title, "artist · album" and the heart; with nothing playing, what to do. */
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
        // The cover and the album's name open the album in the library, the artist's the artist.
        CoverArt(
            now,
            Modifier.size(48.dp).clip(RoundedCornerShape(12.dp))
                .clickable(enabled = links, role = Role.Button, onClickLabel = s.t("np.openAlbum")) { onGoto(LibraryGoto.Kind.Album) },
        )
        Column(Modifier.weight(1f).padding(horizontal = 10.dp)) {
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
