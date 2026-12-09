package dev.local.hifi.ui.shell

import androidx.annotation.DrawableRes
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.staticCompositionLocalOf
import dev.local.hifi.R
import dev.local.hifi.core.StreamingStatus
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.filter

/**
 * The app's tabs. [id] is the web UI's `screen` value (kept under `screen` in ui-settings.json).
 * Streaming shows only where the build has the services; Network (media servers and shared
 * folders) is in every build, beside it.
 */
enum class Tab(val id: String, val label: String, @DrawableRes val icon: Int, @DrawableRes val iconOn: Int) {
    Player("player", "tab.player", R.drawable.ic_album, R.drawable.ic_album_fill),
    Library("library", "tab.library", R.drawable.ic_grid_view, R.drawable.ic_grid_view_fill),
    Streaming("streaming", "tab.streaming", R.drawable.ic_cloud, R.drawable.ic_cloud_fill),
    Network("network", "tab.network", R.drawable.ic_lan, R.drawable.ic_lan_fill),
    Equalizer("eq", "tab.eq", R.drawable.ic_instant_mix, R.drawable.ic_instant_mix_fill),
    Queue("queue", "tab.queue", R.drawable.ic_queue_music, R.drawable.ic_queue_music_fill);

    companion object {
        fun of(id: String?): Tab? = entries.find { it.id == id }
    }
}

/**
 * The tabs shown: Streaming only once the core has said this build has the services
 * (`streaming_status().available`; false in the Google Play build, as in every build without
 * the `streaming` feature), never by the build's flavor. Network always.
 */
fun shownTabs(streaming: StreamingStatus?): List<Tab> = Tab.entries.filter { it != Tab.Streaming || streaming?.available == true }

/** A tap on the tab that is already open: that screen goes back to its start (out of an album, up to the top). */
class TabEvents {
    private val flow = MutableSharedFlow<Tab>(extraBufferCapacity = 4)
    val reselected: SharedFlow<Tab> get() = flow
    fun reselect(tab: Tab) {
        flow.tryEmit(tab)
    }
}

val LocalTabEvents = staticCompositionLocalOf { TabEvents() }

/** Runs [action] each time [tab] is tapped while it is open. */
@Composable
fun OnTabReselected(tab: Tab, events: TabEvents, action: suspend () -> Unit) {
    val current = rememberUpdatedState(action)
    LaunchedEffect(tab, events) {
        events.reselected.filter { it == tab }.collect { current.value() }
    }
}
