package dev.local.hifi.ui.streaming

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyGridScope
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.lazy.grid.itemsIndexed
import androidx.compose.foundation.lazy.grid.rememberLazyGridState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.local.hifi.R
import dev.local.hifi.core.Album
import dev.local.hifi.core.PlayerState
import dev.local.hifi.core.SAlbum
import dev.local.hifi.core.SERVICES
import dev.local.hifi.core.SERVICE_NAME
import dev.local.hifi.core.SPlaylist
import dev.local.hifi.core.STREAM_QUALITIES
import dev.local.hifi.core.STrack
import dev.local.hifi.core.entry
import dev.local.hifi.core.errorText
import dev.local.hifi.core.longDuration
import dev.local.hifi.core.resolution
import dev.local.hifi.core.toLib
import dev.local.hifi.i18n.LocalStrings
import dev.local.hifi.i18n.Strings
import dev.local.hifi.ui.components.ChipText
import dev.local.hifi.ui.components.FieldBox
import dev.local.hifi.ui.components.Ic
import dev.local.hifi.ui.components.QuietLink
import dev.local.hifi.ui.components.ScrollTabs
import dev.local.hifi.ui.components.Segment
import dev.local.hifi.ui.components.SegmentedRow
import dev.local.hifi.ui.components.SwipeGroup
import dev.local.hifi.ui.components.ToolChip
import dev.local.hifi.ui.components.closesSwipes
import dev.local.hifi.ui.library.AlbumTile
import dev.local.hifi.ui.library.CoverArt
import dev.local.hifi.ui.library.PillButton
import dev.local.hifi.ui.library.PlaylistPickerState
import dev.local.hifi.ui.library.TrackLine
import dev.local.hifi.ui.library.trackFormat
import dev.local.hifi.ui.shell.LocalTabEvents
import dev.local.hifi.ui.shell.OnTabReselected
import dev.local.hifi.ui.shell.Tab
import dev.local.hifi.ui.theme.LocalTokens
import dev.local.hifi.ui.theme.Look
import dev.local.hifi.ui.theme.Type
import dev.local.hifi.ui.components.groupLabel

/**
 * The Streaming tab (Streaming.svelte on a phone): Qobuz or TIDAL, and for the one signed in to
 * Search, Favourite albums and Playlists, the stream quality and the account with "Sign out";
 * signed out, what signing in means and the way to it. An album or playlist opens as a page over
 * the lists (Back or the tab again returns), whose tracks play through the normal queue.
 */
@Composable
fun StreamingScreen(state: StreamingState, player: PlayerState, picker: PlaylistPickerState, modifier: Modifier = Modifier) {
    val status = state.status ?: return
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    val grid = rememberLazyGridState()
    val swipes = remember { SwipeGroup() }
    LaunchedEffect(Unit) { state.refresh() }
    BackHandler(enabled = state.open != null) { state.back() }
    OnTabReselected(Tab.Streaming, LocalTabEvents.current) {
        if (state.open != null) state.back() else grid.animateScrollToItem(0)
    }
    // Each page and section opens at its top.
    LaunchedEffect(state.open, state.tab) { grid.scrollToItem(0) }
    val name = SERVICE_NAME[state.service] ?: state.service
    val current = player.shown?.takeIf { !player.testing }?.path

    LazyVerticalGrid(
        columns = GridCells.Fixed(2),
        state = grid,
        modifier = modifier.fillMaxSize().closesSwipes(swipes),
        contentPadding = PaddingValues(start = 16.dp, end = 16.dp, top = 4.dp, bottom = 24.dp),
        horizontalArrangement = Arrangement.spacedBy(14.dp),
        verticalArrangement = Arrangement.spacedBy(18.dp),
    ) {
        if (state.open == null) line("toolbar") { Toolbar(state, status.quality) }
        line("messages") { Messages(state) }
        val page = state.open
        when {
            !state.signedIn -> line("signin") { SignInPrompt(state, name) }
            page is StreamPage.AlbumPage -> albumPage(state, page, player, picker, swipes, current)
            page is StreamPage.PlaylistPage -> playlistPage(state, page, player, picker, swipes, current)
            state.tab == "search" -> {
                val r = state.results
                if (r != null) {
                    if (r.albums.isNotEmpty()) {
                        line("albumsHead") { Heading(s.t("lib.albums")) }
                        items(r.albums, key = { "a" + it.id }) { a -> Tile(a, state) }
                    }
                    if (r.tracks.isNotEmpty()) {
                        line("tracksHead") { Heading(s.t("lib.tracks")) }
                        trackRows(r.tracks, state, player, picker, swipes, current) { tr -> listOfNotNull(tr.artist, tr.album).joinToString(" — ") }
                    }
                    if (r.albums.isEmpty() && r.tracks.isEmpty()) line("none") { None(s.t("lib.nothing")) }
                } else if (!state.loading) {
                    line("hint") { None(s.t("stream.searchHint", "service" to name)) }
                }
            }
            state.tab == "favorites" -> {
                val f = state.favorites
                if (!f.isNullOrEmpty()) items(f, key = { "f" + it.id }) { a -> Tile(a, state) }
                else if (f != null && !state.loading) line("none") { None(s.t("stream.noFavorites", "service" to name)) }
            }
            else -> {
                val l = state.lists
                if (!l.isNullOrEmpty()) items(l, key = { "p" + it.id }) { p -> PlaylistTile(p) { state.openPlaylist(p) } }
                else if (l != null && !state.loading) line("none") { None(s.t("stream.noPlaylists", "service" to name)) }
            }
        }
        if (state.loading) line("loading") { None(s.t("stream.loading")) }
    }
}

/** A row across the grid's two columns. */
private fun LazyGridScope.line(key: String, content: @Composable () -> Unit) =
    item(key = key, span = { GridItemSpan(maxLineSpan) }, contentType = key) { content() }

/**
 * The service, then for the one signed in to: its sections, the search field (in Search), and
 * the stream quality with the account and "Sign out". A dot after a service's name: signed in there.
 */
@Composable
private fun Toolbar(state: StreamingState, quality: String) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    Column(Modifier.fillMaxWidth().padding(top = 4.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        val accounts = state.status?.accounts.orEmpty()
        SegmentedRow(
            SERVICES.map { svc ->
                val on = accounts.find { it.service == svc }?.signedIn == true
                val name = SERVICE_NAME[svc] ?: svc
                Segment(svc, name + if (on) " •" else "", description = if (on) s.list(name, s.t("stream.signedIn")) else null)
            },
            state.service,
            state::pickService,
        )
        if (!state.signedIn) return@Column
        ScrollTabs(StreamingState.TABS.map { Segment(it, s.t("stream.$it")) }, state.tab, state::pickTab, Modifier.groupLabel(s.t("stream.section")))
        if (state.tab == "search") {
            val name = SERVICE_NAME[state.service] ?: state.service
            val searchLabel = s.t("stream.searchIn", "service" to name)
            FieldBox(
                state.query,
                { state.query = it },
                searchLabel,
                leading = R.drawable.ic_search,
                clearLabel = s.t("lib.clearSearch"),
                imeAction = ImeAction.Search,
                onAction = state::search,
                inputLabel = searchLabel,
            )
        }
        Row(verticalAlignment = Alignment.CenterVertically) {
            QualityChip(quality, state::setQuality)
            Text(
                state.account?.user ?: SERVICE_NAME[state.service].orEmpty(),
                style = Type.body,
                color = c.mist,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f).padding(horizontal = 12.dp),
            )
            QuietLink(s.t("stream.signOut"), state::signOut)
        }
    }
}

/** The stream quality (the web's select): a chip that opens the three. */
@Composable
private fun QualityChip(quality: String, onPick: (String) -> Unit) {
    val s = LocalStrings.current
    val t = LocalTokens.current
    var open by remember { mutableStateOf(false) }
    Box {
        ToolChip(onClick = { open = true }, label = s.t("stream.quality")) {
            ChipText(s.t("stream.q.$quality"), on = false)
            Ic(R.drawable.ic_arrow_drop_down, t.colors.mist, size = 20.dp)
        }
        // Opaque in both looks (the glass look's fills are see-through).
        DropdownMenu(open, onDismissRequest = { open = false }, containerColor = if (t.look == Look.Glass) Color(0xFF1C2735) else t.colors.raised) {
            STREAM_QUALITIES.forEach { q ->
                DropdownMenuItem(
                    text = { Text(s.t("stream.q.$q"), style = Type.bodyLarge, color = if (q == quality) t.colors.on else t.colors.mist) },
                    trailingIcon = if (q == quality) ({ Ic(R.drawable.ic_check, t.colors.on, size = 18.dp) }) else null,
                    onClick = {
                        open = false
                        onPick(q)
                    },
                )
            }
        }
    }
}

/** What went wrong, what was saved, and what the service says about the account. */
@Composable
private fun Messages(state: StreamingState) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        state.error?.let { Text(s.errorText(it), style = Type.body, color = c.alarm) }
        state.note?.let { made ->
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(s.tn("stream.savedCopy", made.total, "name" to made.name), style = Type.body, color = c.on, modifier = Modifier.weight(1f, fill = false).padding(end = 12.dp))
                QuietLink(s.t("pl.hide"), { state.note = null })
            }
        }
        state.account?.note?.let { Text(s.t("stream.note.$it"), style = Type.body, color = c.alarm) }
    }
}

/** Signed out: what signing in means (the password stays on the service's page), the plan it
 *  takes, how the app talks to the service, and the way in. */
@Composable
private fun SignInPrompt(state: StreamingState, name: String) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    Column(Modifier.fillMaxWidth().padding(top = 24.dp).widthIn(max = 560.dp)) {
        Text(name, style = Type.heading, color = c.on)
        Text(
            s.sentences(s.t("stream.signinText", "service" to name), s.t(if (state.service == "qobuz") "stream.needPlanQobuz" else "stream.needPlan")),
            style = Type.bodyLarge, color = c.on, modifier = Modifier.padding(top = 10.dp),
        )
        Text(
            s.t(if (state.service == "qobuz") "stream.unofficialWeb" else "stream.unofficialAndroid", "service" to name),
            style = Type.small, color = c.mist, modifier = Modifier.padding(top = 10.dp),
        )
        PillButton(
            if (state.signingIn) s.t("stream.waiting") else s.t("stream.signIn", "service" to name),
            primary = true,
            modifier = Modifier.padding(top = 20.dp),
            enabled = !state.signingIn,
            onClick = state::signIn,
        )
    }
}

@Composable
private fun Heading(text: String) {
    Text(text, style = Type.section, color = LocalTokens.current.colors.on, modifier = Modifier.padding(top = 8.dp))
}

@Composable
private fun None(text: String) {
    Text(text, style = Type.body, color = LocalTokens.current.colors.mist, modifier = Modifier.padding(vertical = 16.dp))
}

/** A service's album as the library's tiles show albums (api.ts streamAlbumToLib). */
private fun SAlbum.toLib() = Album(
    id = id, title = title, artist = artist, year = year, genre = genre, tracks = emptyList(), duration = duration,
    maxRate = rate ?: 0, maxBits = bits, format = if (rate != null) "FLAC" else if (hiRes) "Hi-Res" else "FLAC", hiRes = hiRes,
    hasCover = !cover.isNullOrBlank(), trackCount = trackCount,
)

@Composable
private fun Tile(a: SAlbum, state: StreamingState) {
    AlbumTile(a.toLib(), playing = false, favorite = false, favTracks = 0, cover = artworkUrl(a.cover)) { state.openAlbum(a) }
}

/** Catalogue artwork is a remote URL; local file and content models belong to the device library. */
private fun artworkUrl(cover: String?) = cover?.takeIf { it.startsWith("https://", ignoreCase = true) }

/** A playlist of the service: its artwork, name and length. */
@Composable
private fun PlaylistTile(p: SPlaylist, onOpen: () -> Unit) {
    val s = LocalStrings.current
    val t = LocalTokens.current
    val c = t.colors
    val shape = RoundedCornerShape(if (t.look == Look.Glass) 20.dp else 16.dp)
    Column(Modifier.fillMaxWidth().clickable(role = Role.Button, onClick = onOpen)) {
        Box(Modifier.fillMaxWidth().aspectRatio(1f).clip(shape).background(c.raised), contentAlignment = Alignment.Center) {
            CoverArt(p.name, artworkUrl(p.cover), 48.sp)
        }
        Text(p.name, style = Type.label, color = c.on, maxLines = 2, overflow = TextOverflow.Ellipsis, modifier = Modifier.padding(top = 8.dp))
        Text(s.tn("lib.nTracks", p.trackCount), style = Type.small, color = c.mist)
    }
}

/** "FLAC 24/96 kHz", or what the service promises when it doesn't say (Streaming.svelte `fmt`). */
private fun Strings.streamFormat(bits: Int?, rate: Int?, hiRes: Boolean): String = when {
    bits != null && rate != null -> "FLAC ${resolution(bits, rate)} ${t("unit.khz")}"
    hiRes -> t("stream.hiresUpTo")
    else -> "FLAC ${resolution(16, 44100)} ${t("unit.khz")}"
}

private fun LazyGridScope.trackRows(
    tracks: List<STrack>,
    state: StreamingState,
    player: PlayerState,
    picker: PlaylistPickerState,
    swipes: SwipeGroup,
    current: String?,
    sub: @Composable (STrack) -> String?,
) {
    itemsIndexed(tracks, key = { i, tr -> "t$i" + tr.uri }, span = { _, _ -> GridItemSpan(maxLineSpan) }, contentType = { _, _ -> "track" }) { i, tr ->
        val lib = remember(tr) { tr.toLib() }
        TrackLine(
            lib, tr.uri == current, player.playing, player.marks, picker, swipes,
            onPlay = { state.play(tracks, i) }, sub = sub(tr), entry = tr.entry(),
        )
    }
}

/** Back over the lists, and the page's head: its artwork, name, who, facts, and its four actions, two to a row. */
@Composable
private fun PageHead(
    title: String,
    by: String?,
    cover: String?,
    facts: List<String>,
    actions: List<Triple<String, Boolean, () -> Unit>>,
    onBack: () -> Unit,
) {
    val s = LocalStrings.current
    val t = LocalTokens.current
    val c = t.colors
    Column(Modifier.fillMaxWidth()) {
        Row(
            Modifier.padding(top = 4.dp).height(40.dp).clip(RoundedCornerShape(20.dp)).clickable(role = Role.Button, onClick = onBack).padding(start = 4.dp, end = 12.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Ic(R.drawable.ic_arrow_back, c.on, size = 20.dp)
            Text(s.t("lib.back"), style = Type.label, color = c.on, modifier = Modifier.padding(start = 6.dp))
        }
        Row(Modifier.padding(top = 12.dp), verticalAlignment = Alignment.Top) {
            val shape = RoundedCornerShape(if (t.look == Look.Glass) 20.dp else 16.dp)
            Box(Modifier.size(112.dp).clip(shape).background(c.raised), contentAlignment = Alignment.Center) {
                CoverArt(title, artworkUrl(cover), 40.sp)
            }
            Column(Modifier.weight(1f).padding(start = 16.dp)) {
                Text(title, style = Type.title, color = c.on)
                by?.let { Text(it, style = Type.bodyLarge, color = c.on, modifier = Modifier.padding(top = 2.dp)) }
                facts.forEachIndexed { i, f -> Text(f, style = Type.body, color = c.mist, modifier = Modifier.padding(top = if (i == 0) 4.dp else 2.dp)) }
            }
        }
        Column(Modifier.padding(top = 18.dp, bottom = 4.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            actions.chunked(2).forEachIndexed { row, pair ->
                Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    pair.forEachIndexed { i, (label, enabled, onClick) ->
                        PillButton(label, primary = row == 0 && i == 0, Modifier.weight(1f), enabled = enabled, onClick = onClick)
                    }
                    if (pair.size == 1) Box(Modifier.weight(1f))
                }
            }
        }
    }
}

private fun LazyGridScope.albumPage(state: StreamingState, page: StreamPage.AlbumPage, player: PlayerState, picker: PlaylistPickerState, swipes: SwipeGroup, current: String?) {
    val a = page.album
    val tracks = page.tracks
    line("head") {
        val s = LocalStrings.current
        PageHead(
            a.title, a.artist, a.cover,
            listOf(
                s.list(a.year, a.genre, s.tn("lib.nTracks", tracks.size), if (a.duration > 0) s.longDuration(a.duration) else null),
                s.streamFormat(a.bits, a.rate, a.hiRes),
            ),
            listOf(
                Triple(s.t("common.play"), tracks.isNotEmpty()) { state.play(tracks, 0) },
                Triple(s.t("common.shuffle"), tracks.isNotEmpty()) { state.shuffle(tracks) },
                Triple(s.t("lib.enqueue"), true) { state.enqueue(tracks) },
                Triple(s.t("pl.add"), tracks.isNotEmpty()) { picker.open(tracks.map { it.entry() }, a.title, a.artist) },
            ),
            onBack = state::back,
        )
    }
    // Under each title its format, as on a library album's page.
    trackRows(tracks, state, player, picker, swipes, current) { tr -> trackFormat(LocalStrings.current, tr.toLib()) }
}

private fun LazyGridScope.playlistPage(state: StreamingState, page: StreamPage.PlaylistPage, player: PlayerState, picker: PlaylistPickerState, swipes: SwipeGroup, current: String?) {
    val p = page.playlist
    val tracks = page.tracks
    line("head") {
        val s = LocalStrings.current
        PageHead(
            p.name, p.owner, p.cover,
            listOf(s.tn("lib.nTracks", tracks.size)),
            listOf(
                Triple(s.t("common.play"), tracks.isNotEmpty()) { state.play(tracks, 0) },
                Triple(s.t("common.shuffle"), tracks.isNotEmpty()) { state.shuffle(tracks) },
                Triple(s.t("lib.enqueue"), true) { state.enqueue(tracks) },
                // A copy among the user's own playlists, to edit and export.
                Triple(s.t("stream.saveToMine"), true) { state.importPlaylist(p) },
            ),
            onBack = state::back,
        )
    }
    trackRows(tracks, state, player, picker, swipes, current) { tr -> listOfNotNull(tr.artist, tr.album).joinToString(" — ").ifEmpty { null } }
}
