package dev.local.hifi.ui.shell

import androidx.compose.ui.unit.IntOffset
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.TextAutoSize
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.scale
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.local.hifi.i18n.LocalStrings
import dev.local.hifi.ui.components.CountBadge
import dev.local.hifi.ui.components.Ic
import dev.local.hifi.ui.theme.GlassTint
import dev.local.hifi.ui.theme.LocalTokens
import dev.local.hifi.ui.theme.Look
import dev.local.hifi.ui.theme.Type
import dev.local.hifi.ui.theme.glass

/**
 * The tabs: Material's navigation bar (a pill behind the active icon) at the bottom, or a rail
 * on the side in landscape. Glass: a floating capsule with the queue as a separate circle.
 */
@Composable
fun NavBar(tabs: List<Tab>, current: Tab, queueCount: Int, onTab: (Tab) -> Unit, rail: Boolean, modifier: Modifier = Modifier) {
    val glass = LocalTokens.current.look == Look.Glass
    when {
        glass && rail -> GlassRail(tabs, current, queueCount, onTab, modifier)
        glass -> GlassDock(tabs, current, queueCount, onTab, modifier)
        rail -> MaterialRail(tabs, current, queueCount, onTab, modifier)
        else -> MaterialBar(tabs, current, queueCount, onTab, modifier)
    }
}

@Composable
private fun MaterialBar(tabs: List<Tab>, current: Tab, queueCount: Int, onTab: (Tab) -> Unit, modifier: Modifier) {
    val c = LocalTokens.current.colors
    Row(
        modifier.fillMaxWidth().background(c.bar).windowInsetsPadding(WindowInsets.navigationBars)
            .height(74.dp).padding(horizontal = 6.dp).selectableGroup(),
    ) {
        tabs.forEach { tab -> MaterialItem(tab, tab == current, if (tab == Tab.Queue) queueCount else 0, onTab, Modifier.weight(1f).fillMaxHeight()) }
    }
}

@Composable
private fun MaterialRail(tabs: List<Tab>, current: Tab, queueCount: Int, onTab: (Tab) -> Unit, modifier: Modifier) {
    val c = LocalTokens.current.colors
    BoxWithConstraints(modifier.fillMaxHeight().width(88.dp).background(c.bar).windowInsetsPadding(WindowInsets.statusBars)) {
        // Six tabs on a phone on its side: each a little shorter, so all of them fit.
        val item = railStep(maxHeight, tabs.size, 68.dp, gap = 4.dp, extra = 0.dp)
        Column(
            Modifier.fillMaxSize().selectableGroup(),
            verticalArrangement = Arrangement.spacedBy(4.dp, Alignment.CenterVertically),
        ) {
            tabs.forEach { tab -> MaterialItem(tab, tab == current, if (tab == Tab.Queue) queueCount else 0, onTab, Modifier.fillMaxWidth().height(item)) }
        }
    }
}

/** A rail item's length: [full], or less when [count] of them (with [gap] between and [extra]
 *  besides) would not fit in [room]; never under the 48 dp a finger needs. */
private fun railStep(room: Dp, count: Int, full: Dp, gap: Dp, extra: Dp): Dp {
    if (count == 0) return full
    val fits = (room - extra - gap * (count - 1)) / count
    return minOf(full, maxOf(48.dp, fits))
}

@Composable
private fun MaterialItem(tab: Tab, on: Boolean, count: Int, onTab: (Tab) -> Unit, modifier: Modifier) {
    val c = LocalTokens.current.colors
    val s = LocalStrings.current
    val pill by animateFloatAsState(if (on) 1f else 0f, spring(dampingRatio = 0.6f, stiffness = 700f), label = "navPill")
    val label by animateColorAsState(if (on) c.on else c.mist, label = "navLabel")
    Column(
        modifier.selectable(selected = on, role = Role.Tab) { onTab(tab) },
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(4.dp, Alignment.CenterVertically),
    ) {
        Box(Modifier.size(60.dp, 32.dp), contentAlignment = Alignment.Center) {
            // The pill grows out from the icon's middle: Material's indicator.
            Box(Modifier.fillMaxSize().scale(scaleX = 0.4f + 0.6f * pill, scaleY = 1f).clip(RoundedCornerShape(16.dp)).background(c.indicator.copy(alpha = pill)))
            Ic(if (on) tab.iconOn else tab.icon, if (on) c.on else c.mist)
            if (count > 0) CountBadge(count, Modifier.align(Alignment.TopCenter).offset(x = 16.dp, y = (-4).dp))
        }
        // (Six tabs on a narrow phone: a long name comes down a size before it is cut.)
        Text(s.t(tab.label), style = Type.tab, color = label, maxLines = 1, overflow = TextOverflow.Ellipsis, autoSize = TextAutoSize.StepBased(10.sp, 12.sp), modifier = Modifier.padding(horizontal = 2.dp))
    }
}

@Composable
private fun GlassDock(tabs: List<Tab>, current: Tab, queueCount: Int, onTab: (Tab) -> Unit, modifier: Modifier) {
    val main = tabs.filter { it != Tab.Queue }
    // Larger text (the system's font size) makes the dock taller with it, so the icon and its
    // name keep their room above and below.
    val height = 64.dp + ((LocalDensity.current.fontScale - 1f).coerceAtLeast(0f) * 30f).dp
    Row(
        modifier.fillMaxWidth().windowInsetsPadding(WindowInsets.navigationBars).padding(start = 16.dp, end = 16.dp, top = 6.dp, bottom = 10.dp),
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        GlassCapsule(main, current, onTab, Modifier.weight(1f).height(height), vertical = false)
        if (Tab.Queue in tabs) QueueCircle(current == Tab.Queue, queueCount, { onTab(Tab.Queue) }, height)
    }
}

@Composable
private fun GlassRail(tabs: List<Tab>, current: Tab, queueCount: Int, onTab: (Tab) -> Unit, modifier: Modifier) {
    val main = tabs.filter { it != Tab.Queue }
    val queue = Tab.Queue in tabs
    BoxWithConstraints(modifier.fillMaxHeight().windowInsetsPadding(WindowInsets.statusBars).padding(start = 12.dp, top = 12.dp, bottom = 12.dp)) {
        // The capsule's tabs and the queue's circle a little shorter when they wouldn't fit
        // (six tabs on a phone on its side); the rail keeps its width.
        val step = railStep(maxHeight, main.size + if (queue) 1 else 0, 72.dp, gap = 0.dp, extra = 10.dp + if (queue) 10.dp else 0.dp)
        Column(
            Modifier.fillMaxHeight(),
            verticalArrangement = Arrangement.spacedBy(10.dp, Alignment.CenterVertically),
        ) {
            GlassCapsule(main, current, onTab, Modifier.width(72.dp).height(step * main.size + 10.dp), vertical = true)
            if (queue) QueueCircle(current == Tab.Queue, queueCount, { onTab(Tab.Queue) }, step, width = 72.dp)
        }
    }
}

/** The capsule of tabs with a lit pane that slides to the open one. */
@Composable
private fun GlassCapsule(tabs: List<Tab>, current: Tab, onTab: (Tab) -> Unit, modifier: Modifier, vertical: Boolean) {
    val c = LocalTokens.current.colors
    val s = LocalStrings.current
    BoxWithConstraints(modifier.glass(RoundedCornerShape(32.dp)).padding(5.dp)) {
        val at = tabs.indexOf(current)
        val step: Dp = if (vertical) maxHeight / tabs.size else maxWidth / tabs.size
        // (Read in the offset's lambda, at placement: the slide moves the pane without composing the dock.)
        val pos = animateDpAsState(step * at.coerceAtLeast(0), spring(dampingRatio = 0.62f, stiffness = 500f), label = "dockPill")
        if (at >= 0) {
            val pane = Modifier.glass(RoundedCornerShape(27.dp), GlassTint.Lit, lift = false)
            Box(
                if (vertical) Modifier.offset { IntOffset(0, pos.value.roundToPx()) }.height(step).fillMaxWidth().then(pane)
                else Modifier.offset { IntOffset(pos.value.roundToPx(), 0) }.width(step).fillMaxHeight().then(pane),
            )
        }
        val items = @Composable {
            tabs.forEach { tab ->
                val on = tab == current
                Column(
                    Modifier.then(if (vertical) Modifier.fillMaxWidth().height(step) else Modifier.width(step).fillMaxHeight())
                        .selectable(selected = on, role = Role.Tab) { onTab(tab) },
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(2.dp, Alignment.CenterVertically),
                ) {
                    Ic(if (on) tab.iconOn else tab.icon, if (on) c.on else c.mist)
                    Text(s.t(tab.label), style = Type.tab.copy(fontSize = 11.sp), color = if (on) c.on else c.mist, maxLines = 1, overflow = TextOverflow.Ellipsis, autoSize = TextAutoSize.StepBased(9.sp, 11.sp), modifier = Modifier.padding(horizontal = 2.dp))
                }
            }
        }
        // Rounded once, as the capsule's inside: a rounded clip of each tab of its own cut into
        // a long name's letters at its corners ("Streamin" losing the g's tail).
        val inside = Modifier.clip(RoundedCornerShape(27.dp)).selectableGroup()
        if (vertical) Column(inside) { items() } else Row(inside) { items() }
    }
}

/** The queue beside the capsule: its own circle, with the count of what is queued. */
@Composable
private fun QueueCircle(on: Boolean, count: Int, onClick: () -> Unit, size: Dp, width: Dp = size) {
    val c = LocalTokens.current.colors
    val s = LocalStrings.current
    Box(
        Modifier.size(width, size).glass(CircleShape).then(if (on) Modifier.background(Color.White.copy(alpha = 0.16f)) else Modifier)
            .clip(CircleShape)
            .selectable(selected = on, role = Role.Tab, onClick = onClick)
            .semantics { contentDescription = s.t(Tab.Queue.label) },
        contentAlignment = Alignment.Center,
    ) {
        Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Ic(if (on) Tab.Queue.iconOn else Tab.Queue.icon, if (on) c.on else c.mist)
            Text(s.t(Tab.Queue.label), style = Type.tab.copy(fontSize = 11.sp), color = if (on) c.on else c.mist, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.padding(horizontal = 4.dp))
        }
        if (count > 0) CountBadge(count, Modifier.align(Alignment.TopEnd).offset(x = (-9).dp, y = 8.dp), height = 17.dp)
    }
}
