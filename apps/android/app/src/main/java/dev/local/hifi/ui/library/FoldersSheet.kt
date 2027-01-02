package dev.local.hifi.ui.library

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.local.hifi.AllFilesAccess
import dev.local.hifi.R
import dev.local.hifi.core.FolderRow
import dev.local.hifi.core.LibraryState
import dev.local.hifi.core.LibraryStatus
import dev.local.hifi.core.LibrarySubfolder
import dev.local.hifi.core.PlayerApi
import dev.local.hifi.core.below
import dev.local.hifi.core.engineError
import dev.local.hifi.core.errorText
import dev.local.hifi.core.folderGroups
import dev.local.hifi.core.isStorageRoot
import dev.local.hifi.core.folderName
import dev.local.hifi.core.removableCount
import dev.local.hifi.i18n.LocalStrings
import dev.local.hifi.i18n.Strings
import dev.local.hifi.ui.components.ChipText
import dev.local.hifi.ui.components.Ic
import dev.local.hifi.ui.components.QuietLink
import dev.local.hifi.ui.components.ToolChip
import dev.local.hifi.ui.theme.LocalTokens
import dev.local.hifi.ui.theme.Look
import dev.local.hifi.ui.theme.Type
import dev.local.hifi.ui.theme.glass
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

/**
 * The library's folders (LibraryFolders.svelte), behind the count in the toolbar: the folders
 * scanned, under the storage they are on; the folders inside them that are skipped ("Music,
 * except Recordings"); a walk through the folders that hold music to skip one; removing a folder,
 * adding one through Android's picker, scanning again, and access to the CUE sheets Android hides
 * (a folder at a time, or every file at once: [AllFilesCard]).
 */
@Composable
fun FoldersSheet(library: LibraryState) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    val status = library.status ?: return
    val scope = rememberCoroutineScope()
    var error by remember { mutableStateOf<String?>(null) }

    /** What each library folder holds, by path: asked again only when a scan or the lists change. */
    var held by remember { mutableStateOf<Map<String, LibrarySubfolder>>(emptyMap()) }
    val shape = remember(status.revision, status.folders, status.skipped) { listOf(status.revision, status.folders, status.skipped) }
    LaunchedEffect(shape) {
        runCatching { library.subfolders(null) }.getOrNull()?.let { roots -> held = roots.associateBy { it.path } }
    }

    // ---- "Skip a folder": the folders walked into, the library folder first. Empty: closed. ----
    var trail by remember { mutableStateOf<List<Pair<String, String>>>(emptyList()) }
    var choices by remember { mutableStateOf<List<LibrarySubfolder>>(emptyList()) }

    fun run(change: suspend PlayerApi.() -> LibraryStatus?) {
        error = null
        scope.launch {
            try {
                library.change(change)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                error = s.errorText(engineError(e))
            }
        }
    }

    fun enter(path: String, name: String) {
        error = null
        scope.launch {
            runCatching { library.subfolders(path) }.getOrNull()?.let {
                choices = it
                trail = trail + (path to name)
            }
        }
    }

    fun back() {
        val up = trail.dropLast(1)
        scope.launch {
            if (up.isNotEmpty()) runCatching { library.subfolders(up.last().first) }.getOrNull()?.let { choices = it }
            trail = up
        }
    }

    // Back in the walk goes up a level, as its own arrow does; at the top it closes the sheet.
    BackHandler(enabled = trail.isNotEmpty(), onBack = ::back)

    // A long list of folders outgrows the sheet: it scrolls inside it.
    val maxHeight = (LocalConfiguration.current.screenHeightDp * 0.75f).dp
    Text(s.t("lib.foldersDialog"), style = Type.heading, color = c.on, modifier = Modifier.padding(bottom = 8.dp))
    Column(Modifier.fillMaxWidth().heightIn(max = maxHeight).verticalScroll(rememberScrollState())) {
        if (trail.isNotEmpty()) {
            Walker(trail.last().second, choices, onBack = ::back, onEnter = { enter(it.path, it.name) }, onSkip = { f ->
                trail = emptyList()
                run { librarySkipFolder(f.path) }
            })
        } else {
            AllFilesCard()
            Text(s.t("lib.androidTitle"), style = Type.section, color = c.on, modifier = Modifier.padding(top = 4.dp, bottom = 4.dp))
            val cards = removableCount(status)
            folderGroups(status).forEach { g ->
                g.volume?.let { v ->
                    // Two cards (or a card and a USB drive) are told apart by their ids.
                    val label = s.volumeLabel(v.internal) + if (!v.internal && cards > 1) " ${v.key}" else ""
                    Text(label, style = Type.caption, color = c.mist, modifier = Modifier.padding(top = 12.dp))
                }
                g.rows.forEach { r ->
                    FolderItem(r, held[r.path], onRun = ::run, onEnter = { enter(r.path, s.rowName(r)) })
                    HorizontalDivider(color = c.outline.copy(alpha = 0.6f))
                }
            }
            if (status.folders.isEmpty()) Text(s.t("lib.noFolders"), style = Type.body, color = c.mist, modifier = Modifier.padding(top = 8.dp))
            Row(Modifier.padding(top = 16.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(14.dp)) {
                PillButton(s.t("lib.addFolder"), primary = true) { run { libraryPickFolder() } }
                QuietLink(s.t("common.rescan"), onClick = { run { libraryRescan() } }, enabled = status.scanning == null)
            }
            error?.let { Text(it, style = Type.body, color = c.alarm, modifier = Modifier.padding(top = 10.dp)) }
            if (status.failed > 0) Text(s.tn("lib.failed", status.failed), style = Type.body, color = c.mist, modifier = Modifier.padding(top = 10.dp))
        }
    }
}

/** A row's name: the app's own folder for what it is, a whole storage (the group above names
 *  which) as "All folders", any other by its own name. */
private fun Strings.rowName(r: FolderRow): String = when {
    r.own -> t("lib.ownFolder")
    isStorageRoot(r.path) -> t("lib.wholeStorage")
    else -> folderName(r.path)
}

/** A library folder: its name, what it holds and where it is, its action, the folders skipped in it. */
@Composable
private fun FolderItem(r: FolderRow, info: LibrarySubfolder?, onRun: (suspend PlayerApi.() -> LibraryStatus?) -> Unit, onEnter: () -> Unit) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    // A build that asks for every file: that one switch (the card on top) covers the CUE sheets
    // and the DSD files, so neither the folder's own link nor the own folder's hint is shown.
    val allFiles = rememberAllFilesOffered()
    val name = s.rowName(r)
    val where = r.volume?.inside?.dropLast(1)?.joinToString(" / ") ?: r.path.substringBeforeLast('/')
    val facts = s.list(
        // An empty folder of the app's own says what it is for, not "0 tracks".
        when {
            r.off -> s.t("lib.skippedState")
            info != null && !(r.own && info.tracks == 0) -> s.tn("lib.nTracks", info.tracks)
            else -> null
        },
        // (Its help says Android hides DSD elsewhere: where all files can be allowed, the card says so.)
        when {
            // (A whole storage: nowhere more to say.)
            !r.own -> where.ifEmpty { null }
            allFiles -> r.volume?.inside?.joinToString("/") ?: r.path
            else -> s.t("lib.ownFolderHelp", "path" to (r.volume?.inside?.joinToString("/") ?: r.path))
        },
    )
    val canSkipInside = info?.hasSubfolders == true
    Column(Modifier.fillMaxWidth()) {
        Row(Modifier.fillMaxWidth().heightIn(min = 56.dp), verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f).padding(vertical = 8.dp)) {
                Text(name, style = Type.bodyLarge, color = if (r.off) c.mist else c.on, maxLines = 1, overflow = TextOverflow.Ellipsis)
                if (facts.isNotEmpty()) Text(facts, style = Type.caption, color = c.mist)
            }
            when {
                r.off -> RowAction(s.t("lib.include"), s.t("lib.includeFolder", "path" to name)) { onRun { libraryUnskipFolder(r.path) } }
                r.fixed -> RowAction(s.t("lib.skip"), s.t("lib.skipThis", "path" to name)) { onRun { librarySkipFolder(r.path) } }
                else -> RowAction(s.t("lib.remove"), s.t("lib.removeFolder", "path" to r.path), danger = true) { onRun { libraryRemoveFolder(r.path) } }
            }
        }
        // What is left out of this folder reads on from its name: "Music, except Recordings".
        if (!r.off && r.except.isNotEmpty()) {
            FlowRow(Modifier.padding(bottom = 10.dp), horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(s.t("lib.except"), style = Type.body, color = c.mist, modifier = Modifier.align(Alignment.CenterVertically))
                r.except.forEach { skipped ->
                    val way = below(skipped, r.path)
                    ToolChip(onClick = { onRun { libraryUnskipFolder(skipped) } }, label = s.t("lib.includeFolder", "path" to way), modifier = Modifier.widthIn(max = 260.dp)) {
                        Box(Modifier.weight(1f, fill = false)) { ChipText(way, true) }
                        Ic(R.drawable.ic_close, c.mist, size = 14.dp)
                    }
                }
                if (canSkipInside) {
                    ToolChip(onClick = onEnter, label = s.t("lib.skipFolder")) { Ic(R.drawable.ic_add, c.mist, size = 16.dp, label = s.t("lib.skipFolder")) }
                }
            }
        } else if (!r.off && canSkipInside) {
            QuietLink(s.t("lib.skipFolder"), onClick = onEnter, modifier = Modifier.padding(bottom = 4.dp))
        }
        // Android: why albums ripped to one file play whole here, and the way to fix it. (Not
        // on a whole storage, which the picker won't give: there an album's page asks for its
        // folder, and the All files card is first in the sheet.)
        if (r.hidden && !allFiles && !isStorageRoot(r.path)) {
            FlowRow(Modifier.padding(bottom = 8.dp), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                Text(s.t("lib.sheetsHidden"), style = Type.body, color = c.mist, modifier = Modifier.padding(top = 10.dp))
                QuietLink(s.t("lib.allowAccess"), onClick = { onRun { libraryAllowFolder(r.path) } })
            }
        }
    }
}

/** Whether this build asks for "All files access" (the website and 4PDA builds, on Android 11+). */
@Composable
internal fun rememberAllFilesOffered(): Boolean {
    val ctx = LocalContext.current
    return remember { AllFilesAccess.offered(ctx) }
}

/**
 * The website and 4PDA builds on Android 11+, first in the sheet until the access is on: what
 * Android hides from the audio permission (DSD files, SACD images, CUE sheets) and the system's
 * switch that shows it all; the library scans again when the app comes back (MainActivity.onResume).
 * A card, not a line at the bottom: it is the one thing here that finds more of the music.
 */
@Composable
private fun AllFilesCard() {
    val s = LocalStrings.current
    val t = LocalTokens.current
    val c = t.colors
    val ctx = LocalContext.current
    if (!rememberAllFilesOffered() || AllFilesAccess.granted.value) return
    val glass = t.look == Look.Glass
    val shape = RoundedCornerShape(t.shapes.inset)
    // Glass: a pane inside the (opaque) sheet, with no shadow and nothing to blur. Material: a tonal fill.
    val surface = if (glass) Modifier.glass(shape, lift = false, blur = false) else Modifier.clip(shape).background(c.raised)
    Column(Modifier.fillMaxWidth().padding(top = 4.dp, bottom = 18.dp).then(surface).padding(16.dp)) {
        Row(verticalAlignment = Alignment.Top) {
            Box(Modifier.size(40.dp).clip(CircleShape).background(if (glass) c.control else c.indicator), contentAlignment = Alignment.Center) {
                Ic(R.drawable.ic_folder_open, c.on, size = 22.dp)
            }
            Column(Modifier.weight(1f).padding(start = 12.dp)) {
                Text(s.t("lib.allFilesTitle"), style = Type.bodyLarge.copy(fontWeight = FontWeight.SemiBold), color = c.on, modifier = Modifier.padding(top = 1.dp, bottom = 4.dp))
                Text(s.t("lib.allFilesCard"), style = Type.body, color = c.mist)
            }
        }
        PillButton(
            s.t("lib.allowAllFiles"), primary = true, solid = true, icon = R.drawable.ic_lock_open,
            modifier = Modifier.fillMaxWidth().padding(top = 14.dp),
        ) { AllFilesAccess.open(ctx) }
    }
}

@Composable
private fun RowAction(text: String, label: String, danger: Boolean = false, onClick: () -> Unit) {
    val c = LocalTokens.current.colors
    Text(
        text,
        style = Type.label,
        color = if (danger) c.alarm else c.mist,
        modifier = Modifier.heightIn(min = 44.dp).clip(RoundedCornerShape(12.dp))
            .clickable(role = Role.Button, onClickLabel = label, onClick = onClick)
            .padding(horizontal = 10.dp, vertical = 13.dp),
    )
}

/** One level of the walk: the folders with music in it, each to walk into (when it has more
 *  inside) or to skip. */
@Composable
private fun Walker(title: String, choices: List<LibrarySubfolder>, onBack: () -> Unit, onEnter: (LibrarySubfolder) -> Unit, onSkip: (LibrarySubfolder) -> Unit) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        Box(Modifier.size(44.dp).clip(CircleShape).clickable(role = Role.Button, onClick = onBack), contentAlignment = Alignment.Center) {
            Ic(R.drawable.ic_arrow_back, c.on, size = 20.dp, label = s.t("lib.back"))
        }
        Text(title, style = Type.section, color = c.on, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.padding(start = 4.dp).weight(1f))
    }
    Text(s.t("lib.skipHelp"), style = Type.body, color = c.mist, modifier = Modifier.padding(top = 4.dp, bottom = 8.dp))
    if (choices.isEmpty()) {
        Text(s.t("lib.skipNone"), style = Type.body, color = c.mist)
        return
    }
    choices.forEach { f ->
        Row(Modifier.fillMaxWidth().heightIn(min = 56.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            // A folder with nothing deeper is still a full-strength row: only its Skip acts.
            Row(
                Modifier.weight(1f).heightIn(min = 56.dp).clip(RoundedCornerShape(12.dp))
                    .clickable(enabled = f.hasSubfolders, role = Role.Button, onClickLabel = s.t("lib.openFolder", "name" to f.name)) { onEnter(f) }
                    .padding(start = 4.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Column(Modifier.weight(1f).padding(vertical = 8.dp)) {
                    Text(f.name, style = Type.bodyLarge, color = c.on, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    Text(s.tn("lib.nTracks", f.tracks), style = Type.caption, color = c.mist)
                }
                if (f.hasSubfolders) Ic(R.drawable.ic_chevron_right, c.mist, size = 20.dp)
            }
            ToolChip(onClick = { onSkip(f) }, label = s.t("lib.skipThis", "path" to f.name)) {
                Text(s.t("lib.skip"), style = Type.label.copy(fontWeight = FontWeight.SemiBold), color = c.on)
            }
        }
        HorizontalDivider(color = c.outline.copy(alpha = 0.6f))
    }
}
