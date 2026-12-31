package dev.local.hifi.ui.library

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import coil3.compose.AsyncImage
import dev.local.hifi.AllFilesAccess
import dev.local.hifi.R
import dev.local.hifi.core.PlayedFrom
import dev.local.hifi.core.Album
import dev.local.hifi.core.AlbumChecks
import dev.local.hifi.core.albumChecked
import dev.local.hifi.core.ripFit
import dev.local.hifi.core.ripMiss
import dev.local.hifi.core.ripOffer
import dev.local.hifi.core.LibTrack
import dev.local.hifi.core.LibView
import dev.local.hifi.core.LibraryState
import dev.local.hifi.core.PlayerState
import dev.local.hifi.core.albumFolder
import dev.local.hifi.core.commonFolder
import dev.local.hifi.core.artistLabel
import dev.local.hifi.core.engineError
import dev.local.hifi.core.entry
import dev.local.hifi.core.errorText
import dev.local.hifi.core.folderLabel
import dev.local.hifi.core.folderName
import dev.local.hifi.core.khz
import dev.local.hifi.core.longDuration
import dev.local.hifi.core.resolution
import dev.local.hifi.core.sheetFolder
import dev.local.hifi.core.sheetHidden
import dev.local.hifi.i18n.LocalStrings
import dev.local.hifi.i18n.Strings
import dev.local.hifi.ui.components.Ic
import dev.local.hifi.ui.components.QuietLink
import dev.local.hifi.ui.theme.BarlowSemiCondensed
import dev.local.hifi.ui.theme.LocalTokens
import dev.local.hifi.ui.theme.Look
import dev.local.hifi.ui.theme.Palette
import dev.local.hifi.ui.theme.Type
import dev.local.hifi.ui.theme.glass
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

/**
 * An album's page (Library.svelte's `openAlbum`): Back, the cover, the title with the album's
 * heart, the artist (to that artist's albums), the facts and the format, Play / Shuffle / Add to
 * queue / Add to playlist, where its files are with "Don't show this folder", Android's hint
 * about a CUE sheet it hides, and the tracks: a tap plays the album from one, a swipe hearts it
 * or puts it in a playlist.
 */
@Composable
fun AlbumPage(album: Album, library: LibraryState, player: PlayerState, nav: LibraryNav, picker: PlaylistPickerState, checks: AlbumChecks) {
    val s = LocalStrings.current
    val t = LocalTokens.current
    val c = t.colors
    val tracks = remember(album, library.tracks) { library.tracksOf(album) }
    val paths = remember(tracks) { tracks.map { it.path } }
    val current = player.shown?.path
    val marks = player.marks
    val status = library.status
    val folder = remember(paths, status?.folders) { status?.let { albumFolder(paths, it.folders) } }
    val place = remember(paths) { commonFolder(paths) }
    // A CUE sheet Android hides: the builds that ask for every file send to that one switch (as
    // the Folders sheet does), which shows the sheets of all albums; Google Play's to this folder.
    val ctx = LocalContext.current
    val allFiles = rememberAllFilesOffered()
    val sheetIsHidden = remember(tracks, status?.hidden, status?.granted) { status != null && sheetHidden(tracks, status.hidden, status.granted) }
    val askAllFiles = allFiles && sheetIsHidden && !AllFilesAccess.granted.value
    val sheets = remember(tracks, status?.hidden, status?.granted) { status?.let { sheetFolder(tracks, it.hidden, it.granted) } }.takeUnless { allFiles }
    var sheetError by remember(album.id) { mutableStateOf<String?>(null) }
    val scope = rememberCoroutineScope()
    // Each album opens at its top.
    val list = remember(album.id) { LazyListState() }
    LaunchedEffect(list) { snapshotFlow { list.isScrollInProgress }.collect { if (it) nav.swipes.closeAll() } }
    // What earlier quality and rip checks found shows as soon as the album opens.
    LaunchedEffect(album.id, paths) { checks.loadCached(album, tracks) }
    val quality = tracks.mapNotNull { checks.quality[it.path] }
    val checked = albumChecked(paths, checks.quality, library.dynamics)
    val fit = remember(tracks) { ripFit(tracks) }
    val rip = checks.rips[album.id]

    LazyColumn(Modifier.fillMaxSize(), state = list, contentPadding = PaddingValues(start = 16.dp, end = 16.dp, bottom = 24.dp)) {
        item(key = "back") {
            Row(
                Modifier.padding(top = 4.dp).height(40.dp).clip(RoundedCornerShape(20.dp))
                    .clickable(role = Role.Button, onClick = nav::leaveAlbum).padding(start = 4.dp, end = 12.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Ic(R.drawable.ic_arrow_back, c.on, size = 20.dp)
                Text(s.t("lib.back"), style = Type.label, color = c.on, modifier = Modifier.padding(start = 6.dp))
            }
        }
        item(key = "head") {
            Column(Modifier.fillMaxWidth().padding(top = 8.dp)) {
                val corner = RoundedCornerShape(if (t.look == Look.Glass) 28.dp else 24.dp)
                Box(Modifier.fillMaxWidth(0.72f).aspectRatio(1f).align(Alignment.CenterHorizontally).clip(corner).background(c.raised), contentAlignment = Alignment.Center) {
                    Text(album.title.take(1), fontFamily = BarlowSemiCondensed, fontSize = 64.sp, color = c.mistDim)
                    if (album.hasCover) {
                        AsyncImage(
                            model = AlbumCover(album.id, small = false),
                            contentDescription = s.t("common.cover", "album" to album.title),
                            contentScale = ContentScale.Crop,
                            modifier = Modifier.fillMaxSize(),
                        )
                    }
                }
                Row(Modifier.fillMaxWidth().padding(top = 18.dp), verticalAlignment = Alignment.Top) {
                    Text(album.title, style = Type.title, color = c.on, modifier = Modifier.weight(1f).padding(top = 6.dp))
                    val fav = marks.album(album.id)
                    Box(
                        Modifier.padding(start = 8.dp).size(44.dp).clip(CircleShape)
                            .clickable(role = Role.Button, onClick = { marks.setAlbumFavorite(album.id, !fav) }),
                        contentAlignment = Alignment.Center,
                    ) {
                        Ic(if (fav) R.drawable.ic_favorite_fill else R.drawable.ic_favorite, if (fav) c.on else c.mist, label = s.t(if (fav) "fav.removeAlbum" else "fav.addAlbum"))
                    }
                }
                // The artist: to that artist's albums.
                Text(
                    s.artistLabel(album.artist),
                    style = Type.bodyLarge.copy(fontWeight = FontWeight.Medium),
                    color = c.on,
                    modifier = Modifier.padding(top = 2.dp).clip(RoundedCornerShape(8.dp))
                        .clickable(role = Role.Button, onClickLabel = s.t("np.openArtist")) {
                            nav.view = LibView.Artists
                            nav.artist = album.artist
                            nav.leaveAlbum()
                        }
                        .padding(vertical = 4.dp),
                )
                Text(
                    s.list(album.year, album.genre, s.tn("lib.nTracks", album.trackCount), s.longDuration(album.duration)),
                    style = Type.body,
                    color = c.mist,
                    modifier = Modifier.padding(top = 4.dp),
                )
                val res = album.maxBits?.let { b -> s.resolution(b, album.maxRate) + if (b == 1) "" else " ${s.t("unit.khz")}" }
                Text(
                    s.list(album.format, res, if (album.hiRes) "hi-res" else null),
                    style = Type.body,
                    color = if (album.hiRes) Palette.Porcelain else c.mist,
                    modifier = Modifier.padding(top = 2.dp),
                )
                // Two to a row, Play first (the web's phone grid), then the checks of the files.
                val actions = buildList<Triple<String, Boolean, () -> Unit>> {
                    add(Triple(s.t("common.play"), true) { player.playPaths(paths, 0, PlayedFrom(PlayedFrom.Kind.Album, album.id)) })
                    add(Triple(s.t("common.shuffle"), true) { player.playShuffled(paths, PlayedFrom(PlayedFrom.Kind.Album, album.id)) })
                    add(Triple(s.t("lib.enqueue"), true) { player.enqueue(paths) })
                    add(Triple(s.t("pl.add"), true) { picker.open(tracks.map(LibTrack::entry), album.title, s.artistLabel(album.artist)) })
                    if (!checked) add(Triple(s.checkLabel(checks, album), checks.checking == null) { checks.checkQuality(album, tracks) })
                    if (ripOffer(fit, rip)) add(Triple(s.ripLabel(checks, album), checks.ripping == null && checks.ripAsking != album.id) { checks.ripAsking = album.id })
                }
                Column(Modifier.padding(top = 18.dp, bottom = 12.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    actions.chunked(2).forEachIndexed { row, pair ->
                        Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                            pair.forEachIndexed { i, (label, enabled, onClick) ->
                                PillButton(label, primary = row == 0 && i == 0, Modifier.weight(1f), enabled = enabled, onClick = onClick)
                            }
                            if (pair.size == 1) Box(Modifier.weight(1f))
                        }
                    }
                }
                AlbumFiles(album, tracks, checks, library.albumDynamics[album.id], quality)
                // "Show in Folders": the folder all its files are in (a library folder itself too).
                val showInFolders = place?.let { target ->
                    {
                        // The folder in sight: no search, and no filter that would leave none of its tracks.
                        nav.query = ""
                        val kept = tracks.any { (!nav.hiResOnly || it.hiRes) && (!nav.favOnly || marks.fav(it.path)) }
                        if (!kept) {
                            nav.hiResOnly = false
                            nav.favOnly = false
                        }
                        nav.view = LibView.Folders
                        nav.folder = target
                        nav.leaveAlbum()
                    }
                }
                if (folder != null) {
                    FolderLine(folder, nav, library, showInFolders ?: {})
                } else if (place != null && showInFolders != null) {
                    FlowRow(Modifier.fillMaxWidth().padding(bottom = 8.dp), horizontalArrangement = Arrangement.spacedBy(12.dp), verticalArrangement = Arrangement.Center) {
                        Text(folderLabel(place) { s.volumeLabel(it.internal) }, style = Type.body, color = c.mistDim, modifier = Modifier.padding(top = 10.dp))
                        QuietLink(s.t("lib.showInFolders"), onClick = showInFolders)
                    }
                }
                if (askAllFiles || sheets != null) {
                    FlowRow(Modifier.padding(bottom = 8.dp), verticalArrangement = Arrangement.Center) {
                        Text(s.t("lib.oneFileHint"), style = Type.body, color = c.mist, modifier = Modifier.padding(end = 12.dp, top = 10.dp))
                        // (Back from the system's switch, the library scans again: MainActivity.onResume.)
                        if (askAllFiles) QuietLink(s.t("lib.allowAllFiles"), onClick = { AllFilesAccess.open(ctx) })
                        if (sheets != null) QuietLink(s.t("lib.allowAccess"), onClick = {
                            sheetError = null
                            scope.launch {
                                try {
                                    library.change { libraryAllowFolder(sheets) }
                                } catch (e: CancellationException) {
                                    throw e
                                } catch (e: Exception) {
                                    sheetError = s.errorText(engineError(e))
                                }
                            }
                        })
                    }
                    sheetError?.let { Text(it, style = Type.body, color = c.alarm, modifier = Modifier.padding(bottom = 8.dp)) }
                }
            }
        }
        itemsIndexed(tracks, key = { _, tr -> tr.path }, contentType = { _, _ -> "track" }) { i, tr ->
            val report = checks.quality[tr.path]
            val miss = ripMiss(rip, i)
            TrackLine(
                tr, tr.path == current, player.playing, marks, picker, nav.swipes, onPlay = { player.playPaths(paths, i, PlayedFrom(PlayedFrom.Kind.Album, album.id)) }, sub = trackFormat(s, tr),
                marker = if (report != null || miss) ({ TrackMarkers(miss, report) { checks.shown = tr } }) else null,
            )
        }
    }
}

/** Where the album's files are, and a way to leave that folder out of the library (asked first). */
@Composable
private fun FolderLine(folder: String, nav: LibraryNav, library: LibraryState, onShowInFolders: () -> Unit) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    val scope = rememberCoroutineScope()
    var error by remember(folder) { mutableStateOf<String?>(null) }
    FlowRow(Modifier.fillMaxWidth().padding(bottom = 8.dp), horizontalArrangement = Arrangement.spacedBy(12.dp), verticalArrangement = Arrangement.Center) {
        if (nav.hiding) {
            Text(s.t("lib.hideFolderAsk", "name" to folderName(folder)), style = Type.body, color = c.on, modifier = Modifier.padding(top = 10.dp))
            QuietLink(s.t("lib.skip"), onClick = {
                scope.launch {
                    try {
                        library.change { librarySkipFolder(folder) }
                        nav.leaveAlbum()
                    } catch (e: CancellationException) {
                        throw e
                    } catch (e: Exception) {
                        error = s.errorText(engineError(e))
                    }
                }
            })
            QuietLink(s.t("pl.cancel"), onClick = { nav.hiding = false })
        } else {
            Text(folderLabel(folder) { s.volumeLabel(it.internal) }, style = Type.body, color = c.mistDim, modifier = Modifier.padding(top = 10.dp))
            QuietLink(s.t("lib.showInFolders"), onClick = onShowInFolders)
            QuietLink(s.t("lib.hideFolder"), onClick = { nav.hiding = true })
        }
    }
    error?.let { Text(it, style = Type.body, color = c.alarm, modifier = Modifier.padding(bottom = 8.dp)) }
}

/** "Internal storage", "Removable storage". */
fun Strings.volumeLabel(internal: Boolean): String = t(if (internal) "lib.internalStorage" else "lib.removableStorage")

/** "FLAC 24/96", "MP3": TrackTable.svelte's format column. */
fun trackFormat(s: Strings, tr: LibTrack): String = tr.format + when {
    !tr.lossless || tr.sampleRate == 0 -> ""
    tr.bits != null -> " ${s.resolution(tr.bits, tr.sampleRate)}"
    else -> " ${s.khz(tr.sampleRate)} ${s.t("unit.khz")}"
}

/**
 * The library's buttons: the main action filled in porcelain, the others outlined (glass in that look).
 *
 * @param solid a main action that must stand out from a card around it: solid porcelain in the
 *   glass look too (where [primary] alone is a translucent white).
 * @param icon an icon before the label.
 */
@Composable
fun PillButton(
    label: String,
    primary: Boolean,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
    solid: Boolean = false,
    icon: Int? = null,
    onClick: () -> Unit,
) {
    val t = LocalTokens.current
    val c = t.colors
    val shape = RoundedCornerShape(22.dp)
    val surface = when {
        primary && solid -> Modifier.clip(shape).background(c.mark)
        primary -> Modifier.clip(shape).background(c.selected)
        t.look == Look.Glass -> Modifier.glass(shape, blur = false)
        else -> Modifier.clip(shape).border(1.dp, c.outline, shape)
    }
    val ink = when {
        primary && solid -> c.onMark
        primary -> c.onSelected
        else -> c.on
    }
    Row(
        modifier.heightIn(min = 44.dp).widthIn(min = 64.dp).then(surface).clip(shape)
            .clickable(enabled = enabled, role = Role.Button, onClick = onClick).alpha(if (enabled) 1f else 0.55f).padding(horizontal = 18.dp),
        horizontalArrangement = Arrangement.Center,
        verticalAlignment = Alignment.CenterVertically,
    ) {
        if (icon != null) Ic(icon, ink, size = 19.dp, modifier = Modifier.padding(end = 7.dp))
        Text(
            label,
            style = if (solid) Type.label.copy(fontWeight = FontWeight.SemiBold) else Type.label,
            color = ink,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.weight(1f, fill = false),
        )
    }
}
