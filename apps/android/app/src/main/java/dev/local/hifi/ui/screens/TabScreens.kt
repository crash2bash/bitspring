package dev.local.hifi.ui.screens

import dev.local.hifi.ui.components.MarqueeText
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import dev.local.hifi.R
import dev.local.hifi.core.PlayerState
import dev.local.hifi.ui.library.PlaylistPickerState
import dev.local.hifi.i18n.LocalStrings
import dev.local.hifi.ui.components.Ic
import dev.local.hifi.ui.shell.LocalTabEvents
import dev.local.hifi.ui.shell.OnTabReselected
import dev.local.hifi.ui.shell.Tab
import dev.local.hifi.ui.theme.LocalLive
import dev.local.hifi.ui.theme.LocalTokens
import dev.local.hifi.ui.theme.Type

// The Queue tab, and the empty state a tab shows with nothing in it. A second tap on the open tab
// brings it back to its top.

@Composable
private fun EmptyTab(tab: Tab, title: String, icon: Int, lines: List<String>, modifier: Modifier) {
    val c = LocalTokens.current.colors
    val scroll = rememberScrollState()
    OnTabReselected(tab, LocalTabEvents.current) { scroll.animateScrollTo(0) }
    Column(modifier.fillMaxSize().verticalScroll(scroll).padding(horizontal = 16.dp)) {
        Text(title, style = Type.heading, color = c.on, modifier = Modifier.padding(top = 8.dp, bottom = 24.dp))
        Column(Modifier.fillMaxWidth().padding(top = 48.dp, start = 24.dp, end = 24.dp), horizontalAlignment = Alignment.CenterHorizontally) {
            Ic(icon, c.mistDim, size = 40.dp)
            lines.forEachIndexed { i, line ->
                Text(
                    line,
                    style = if (i == 0) Type.section else Type.body,
                    color = if (i == 0) c.on else c.mist,
                    textAlign = TextAlign.Center,
                    modifier = Modifier.padding(top = if (i == 0) 16.dp else 6.dp),
                )
            }
        }
    }
}

/** The queue: each track by name, the one playing in the signal's colour. A tap plays it; the
 *  cross takes it out; "Clear" empties the queue and stops. */
@Composable
fun QueueScreen(player: PlayerState, picker: PlaylistPickerState, modifier: Modifier = Modifier) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    val live = LocalLive.current
    val list = rememberLazyListState()
    OnTabReselected(Tab.Queue, LocalTabEvents.current) { list.animateScrollToItem(0) }
    if (player.queue.isEmpty()) {
        EmptyTab(Tab.Queue, s.t("tab.queue"), R.drawable.ic_queue_music, listOf(s.t("queue.emptyAndroid")), modifier)
        return
    }
    // The rows and their keys from one look at the queue: the list can read the queue again
    // before this recomposes (a folder played through adds to it as its last track starts), and
    // keys worked out for the shorter queue would then run out.
    val queue = player.queue
    val keys = remember(queue, player.queuePlaces) { queueKeys(queue, player.queuePlaces) }
    LazyColumn(modifier.fillMaxSize(), state = list, contentPadding = PaddingValues(start = 16.dp, end = 16.dp, bottom = 16.dp)) {
        item(key = "head") {
            Row(Modifier.fillMaxWidth().padding(top = 8.dp, bottom = 16.dp), verticalAlignment = Alignment.CenterVertically) {
                Text(s.t("tab.queue"), style = Type.heading, color = c.on, modifier = Modifier.weight(1f))
                // Save the queue to a playlist (the tags come from the library on the engine's side).
                Box(
                    Modifier.size(44.dp).clip(CircleShape).clickable(role = Role.Button) {
                        val entries = player.queue.map(player.labels::entryOf)
                        picker.open(entries, s.t("tab.queue"), s.tn("lib.nTracks", entries.size))
                    },
                    contentAlignment = Alignment.Center,
                ) {
                    Ic(R.drawable.ic_swipe_playlist, c.on, size = 22.dp, label = s.t("pl.saveQueue"))
                }
                Text(
                    s.t("queue.clear"),
                    style = Type.label,
                    color = c.on,
                    modifier = Modifier.clip(RoundedCornerShape(20.dp)).clickable(role = Role.Button, onClick = player::clearQueue)
                        .padding(horizontal = 14.dp, vertical = 10.dp),
                )
            }
        }
        // (Keyed by the entry, not its file: the same file may be in the queue twice, and a row
        // keeps its key as rows around it go.)
        itemsIndexed(queue, key = { i, _ -> keys[i] }, contentType = { _, _ -> "entry" }) { i, path ->
            val current = i == player.index
            val name = player.labels.labelOf(path)
            Row(
                Modifier.fillMaxWidth().heightIn(min = 56.dp).clip(RoundedCornerShape(16.dp))
                    .then(if (current) Modifier.background(c.raised) else Modifier)
                    .clickable(role = Role.Button) { player.playIndex(i) }
                    .padding(start = 12.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.Start,
            ) {
                Text(
                    s.num(i + 1),
                    style = Type.figures,
                    color = if (current) live.text else c.mist,
                    modifier = Modifier.width(28.dp),
                )
                MarqueeText(
                    name,
                    Type.bodyLarge,
                    color = if (current) live.text else c.on,
                    modifier = Modifier.weight(1f),
                )
                if (current) Ic(if (player.playing) R.drawable.ic_graphic_eq else R.drawable.ic_pause_fill, live.text, size = 20.dp)
                Box(
                    Modifier.size(48.dp).clip(CircleShape).clickable(role = Role.Button) { player.removeAt(i) },
                    contentAlignment = Alignment.Center,
                ) {
                    Ic(R.drawable.ic_close, c.mist, size = 18.dp, label = s.t("queue.remove", "name" to name))
                }
            }
        }
    }
}

/** A key for each queue entry: its place in the order it was added in ([places], one of its own,
 *  kept as other entries go). Without usable places, its file, and for the second time the file
 *  is in the queue on, which time it is ("path", "path\u00002", …). */
internal fun queueKeys(queue: List<String>, places: List<Int> = emptyList()): List<String> {
    if (places.size == queue.size && places.toHashSet().size == places.size) return places.map { "#$it" }
    val seen = HashMap<String, Int>(queue.size * 2)
    return queue.map { path ->
        val n = seen.merge(path, 1, Int::plus)!!
        if (n == 1) path else "$path\u0000$n"
    }
}
