package dev.local.hifi.ui.enhancers

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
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
import androidx.compose.foundation.background
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import dev.local.hifi.R
import dev.local.hifi.core.AbxRequest
import dev.local.hifi.core.CROSSFEEDS
import dev.local.hifi.core.canTestFilter
import dev.local.hifi.core.canTestProcessing
import dev.local.hifi.core.DSD_ORDERS
import dev.local.hifi.core.DSD_SNR
import dev.local.hifi.core.DsdNotice
import dev.local.hifi.core.DspSettings
import dev.local.hifi.core.FilterNotice
import dev.local.hifi.core.LEVEL_MODES
import dev.local.hifi.core.LoudnessStatus
import dev.local.hifi.core.PlayerState
import dev.local.hifi.core.Tone
import dev.local.hifi.core.UPSAMPLE_FILTERS
import dev.local.hifi.core.UPSAMPLE_KHZ
import dev.local.hifi.core.activeProcessing
import dev.local.hifi.core.deviceLabel
import dev.local.hifi.core.dsdChosen
import dev.local.hifi.core.dsdNotice
import dev.local.hifi.core.dsdOutChoices
import dev.local.hifi.core.dsdOutNoteText
import dev.local.hifi.core.filterNotice
import dev.local.hifi.core.footerKey
import dev.local.hifi.core.loadDigits
import dev.local.hifi.core.loadPercent
import dev.local.hifi.core.loudnessPollMs
import dev.local.hifi.core.otherOutputs
import dev.local.hifi.core.showsFilter
import dev.local.hifi.core.storedName
import dev.local.hifi.i18n.LocalStrings
import dev.local.hifi.i18n.Strings
import dev.local.hifi.ui.components.ChipText
import dev.local.hifi.ui.components.Dot
import dev.local.hifi.ui.components.FullSheet
import dev.local.hifi.ui.components.Ic
import dev.local.hifi.ui.components.QuietLink
import dev.local.hifi.ui.components.ToolChip
import dev.local.hifi.ui.library.PillButton
import dev.local.hifi.ui.settings.SwitchRow
import dev.local.hifi.ui.theme.LocalTokens
import dev.local.hifi.ui.theme.Look
import androidx.compose.ui.graphics.Color
import dev.local.hifi.ui.theme.Type
import dev.local.hifi.ui.theme.toneColor
import dev.local.hifi.ui.theme.toneDot
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/**
 * The sound processing of the picked output (Enhancers.svelte), over the whole screen: whose
 * settings these are and a way to copy another output's, then upsampling with its filter, DSD
 * output, the EQ's summary, crossfeed, peak headroom, volume levelling with the library's
 * measurement and its tags, the two corrections for lossy files, and a last line that says
 * whether the signal stays bit-perfect. Every change goes to the engine at once; what plays
 * continues in place with it.
 */
@Composable
fun EnhancersSheet(visible: Boolean, player: PlayerState, onClose: () -> Unit, onOpenEq: () -> Unit, onAbx: (AbxRequest) -> Unit) {
    val s = LocalStrings.current
    FullSheet(visible, s.t("enh.dialog"), onClose) {
        // The EQ's state is read as the sheet opens: the Equalizer tab may have changed it.
        LaunchedEffect(Unit) { player.loadEq() }
        Column(
            Modifier.fillMaxSize().verticalScroll(rememberScrollState())
                .padding(start = 16.dp, end = 16.dp, bottom = 32.dp)
                .widthIn(max = 720.dp),
        ) {
            val settings = player.dsp
            val set = { next: DspSettings -> player.changeDsp(next) }
            Whose(player)
            // Bit-perfect mode passes all of it by: only that, what is kept for when it is off,
            // and the way out. Nothing here can be changed until then.
            val bypassed = player.bitPerfectMode
            if (bypassed) BitPerfectBanner(activeProcessing(settings, player.eqName)) { player.setBitPerfectMode(false) }
            if (!bypassed) Column {
            // What plays now, for the blind tests (not the channel test's tones).
            val track = player.now?.takeIf { !player.testing }
            val test = { kind: AbxRequest.Kind ->
                track?.let {
                    onClose()
                    onAbx(AbxRequest(kind, it.path, it.title))
                }
                Unit
            }
            Upsampling(player, settings, set, onFilterTest = if (canTestFilter(track?.path, track?.signal)) ({ test(AbxRequest.Kind.Filters) }) else null)
            DsdOutput(player, settings, set)
            Equalizer(player, onClose, onOpenEq)
            Block(s.t("enh.crossfeed")) {
                Choices(CROSSFEEDS.map { it to (it?.let { v -> s.t("enh.cf.$v") } ?: s.t("enh.offShort")) }, settings.crossfeed) { set(settings.copy(crossfeed = it)) }
                Help(s.t("enh.crossfeedHelp"))
            }
            // Right after the three it protects against: it acts only while one of them is on.
            Block(null) {
                SwitchRow(s.t("enh.peak"), s.t("enh.peakHelp"), null, settings.peakHeadroom, padded = false) { set(settings.copy(peakHeadroom = it)) }
            }
            Levelling(player, settings, set)
            Block(s.t("enh.lossy")) {
                SwitchRow(s.t("enh.headroom"), s.t("enh.headroomHelp"), null, settings.headroom, padded = false) { set(settings.copy(headroom = it)) }
                SwitchRow(s.t("enh.restore"), s.t("enh.restoreHelp"), null, settings.restoreHighs, padded = false) { set(settings.copy(restoreHighs = it)) }
                Help(s.t("enh.losslessNote"), Modifier.padding(bottom = 4.dp))
            }
            // "Do I hear it?", answered by listening: the playing track with and without.
            if (canTestProcessing(track?.path, player.eqName, settings)) {
                Block(null) {
                    PillButton(s.t("enh.abx"), primary = false, modifier = Modifier.fillMaxWidth()) { test(AbxRequest.Kind.Processing) }
                    Help(s.t("enh.abxHelp"))
                }
            }
            }
            if (!bypassed) Footer(settings, player.eqName, pathCanBeExact(player))
        }
    }
}

/** What the processing panel says while Bit-perfect mode is on for its output, and the way out. */
@Composable
private fun BitPerfectBanner(kept: List<String>, onOff: () -> Unit) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    Column(Modifier.fillMaxWidth().padding(top = 12.dp).clip(RoundedCornerShape(16.dp)).background(c.control).padding(14.dp)) {
        Text(s.t("bp.bypassed"), style = Type.bodyLarge, color = c.on)
        val help = if (kept.isEmpty()) s.t("bp.bypassedNothing") else s.t("bp.bypassedKept", "what" to s.list(*kept.map { s.t(it) }.toTypedArray()))
        Text(help, style = Type.small, color = c.mist, modifier = Modifier.padding(top = 4.dp, bottom = 10.dp))
        PillButton(s.t("bp.turnOff"), primary = false, onClick = onOff)
    }
}

/** With nothing on, the picked output's path can be bit-perfect as far as the app can tell: our
 *  USB driver, or a network player. Elsewhere (the speaker, the
 *  headphone jack, Bluetooth) Android or the firmware has the last word, so the footer only says
 *  the app sends the file's samples unchanged. */
private fun pathCanBeExact(player: PlayerState): Boolean {
    // (Device.bitPerfectCapable says what the transport can be, not that Android gives it.)
    val d = player.device ?: return false
    if (d.network) return true
    // Our driver asked for, and had while something plays there: a DAC whose access was refused
    // plays through Android's mixer instead. (What played on another DAC says nothing of it.)
    val live = player.now?.takeIf { it.deviceName == d.name }?.signal
    return d.transport == "Usb" && player.exclusive && (live == null || live.transport != "Usb" || live.exclusive)
}

/** The picked output's name, as the list has it or as it was last seen. */
private fun Strings.dspDeviceName(player: PlayerState): String? {
    val key = player.selectedKey
    return player.devices.find { it.uid == player.selected }?.name
        ?: player.dspByDevice[key]?.let { storedName(key, it.name) ?: t("enh.earlierOutput") }
}

/** Whose settings these are (each output keeps its own), and "Copy from…" the others'. */
@Composable
private fun Whose(player: PlayerState) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    val others = otherOutputs(player.dspByDevice, player.selectedKey, s.t("enh.earlierOutput"))
    Row(Modifier.fillMaxWidth().padding(top = 4.dp), verticalAlignment = Alignment.CenterVertically) {
        val name = s.dspDeviceName(player)
        Text(
            name?.let { s.t("enh.forDevice", "device" to s.deviceLabel(it)) }.orEmpty(),
            style = Type.label,
            color = c.on,
            modifier = Modifier.weight(1f).padding(end = 12.dp),
        )
        // (Not in Bit-perfect mode: what is kept for the output stays as the banner says.)
        if (others.isNotEmpty() && !player.bitPerfectMode) {
            var open by remember { mutableStateOf(false) }
            Box {
                // An action, not a setting: it goes back to its prompt after a pick.
                ToolChip(onClick = { open = true }, label = s.t("enh.copyFrom")) {
                    ChipText(s.t("enh.copyFrom"), on = false)
                    Ic(R.drawable.ic_arrow_drop_down, c.mist, size = 20.dp)
                }
                // Opaque in both looks: the glass look's tonal fills are see-through, and the help under it showed.
                val menu = if (LocalTokens.current.look == Look.Glass) Color(0xFF1C2735) else c.raised
                DropdownMenu(open, onDismissRequest = { open = false }, containerColor = menu) {
                    others.forEach { (key, other) ->
                        DropdownMenuItem(
                            text = { Text(s.deviceLabel(other), style = Type.bodyLarge, color = c.on) },
                            onClick = {
                                open = false
                                player.copyDspFrom(key)
                            },
                        )
                    }
                }
            }
        }
    }
    Help(s.t("enh.perDevice"), Modifier.padding(bottom = 4.dp))
}

/** The processing's share of a core, where a long filter or DSD output runs. */
private fun Strings.loadText(player: PlayerState): String? {
    val signal = player.now?.takeIf { !player.testing }?.signal
    val pct = loadPercent(signal, player.status.load) ?: return null
    return t("enh.load", "pct" to num(pct, loadDigits(pct)))
}

@Composable
private fun Upsampling(player: PlayerState, settings: DspSettings, set: (DspSettings) -> Unit, onFilterTest: (() -> Unit)?) {
    val s = LocalStrings.current
    val signal = player.now?.takeIf { !player.testing }?.signal
    Block(s.t("enh.upsampling")) {
        Choices(UPSAMPLE_KHZ.map { it to (it?.let { k -> s.t("enh.upTo", "rate" to s.num(k)) } ?: s.t("enh.offShort")) }, settings.upsampleKhz) { set(settings.copy(upsampleKhz = it)) }
        Help(s.t("enh.upsamplingHelp", "a" to s.num(44.1), "b" to s.num(352.8)))
        if (settings.dsdOut != null) Help(s.t("enh.dsdUpsampling"))
        // DSD output upsamples too (to its own rate), through the filter chosen here. The length
        // isn't offered: phones play the shorter one only.
        if (showsFilter(settings)) {
            SubTitle(s.t("enh.filter"))
            DescribedChoices(
                UPSAMPLE_FILTERS.map { f -> (f ?: "standard").let { k -> Triple(f, s.t("enh.filter.$k"), s.t("enh.filter.${k}Help")) } },
                settings.upsampleFilter,
            ) { set(settings.copy(upsampleFilter = it)) }
            val load = s.loadText(player)
            if (load != null && signal?.dsdOut == null) Figure(load)
            when (val n = filterNotice(player.filterStepped, settings)) {
                is FilterNotice.Shorter -> Notice(s.shortened(n.taps))
                FilterNotice.Standard -> Notice(s.t("enh.stepStandard"))
                null -> {}
            }
            // The long filter against the standard one, blind: only while one plays this track.
            if (onFilterTest != null) {
                PillButton(s.t("enh.abxFilter"), primary = false, modifier = Modifier.fillMaxWidth().padding(top = 12.dp), onClick = onFilterTest)
                Help(s.t("enh.abxFilterHelp"))
            }
        }
    }
}

/** The step-down notice. A length written with an abbreviation's dot ("64 тыс.") ends the
 *  sentence with that dot, not a second one. */
private fun Strings.shortened(taps: Int): String {
    val length = t("enh.len.$taps")
    val text = t("enh.stepShorter", "length" to length)
    return if (length.endsWith(".")) text.replace("$length.", length) else text
}

@Composable
private fun DsdOutput(player: PlayerState, settings: DspSettings, set: (DspSettings) -> Unit) {
    val s = LocalStrings.current
    val signal = player.now?.takeIf { !player.testing }?.signal
    val chosen = dsdChosen(settings)
    Block(s.t("enh.dsd")) {
        Choices(dsdOutChoices().map { it to (it?.let { r -> "DSD$r" } ?: s.t("enh.offShort")) }, chosen) { set(settings.copy(dsdOut = it)) }
        Help(s.sentences(s.t("enh.dsdHelp"), s.t("enh.dsdNeeds")))
        if (chosen != null) {
            SubTitle(s.t("enh.modulator"))
            DescribedChoices(
                DSD_ORDERS.map { o -> Triple(o, s.t("enh.modulator.$o"), s.t("enh.modulator.${o}Help", "db" to s.num(DSD_SNR.getValue(chosen).getValue(o)))) },
                settings.dsdOrder,
            ) { set(settings.copy(dsdOrder = it)) }
        }
        val load = s.loadText(player)
        if (load != null && signal?.dsdOut != null) Figure(load)
        // Outside the block above: "turned off" stays readable while the row shows "Off".
        val notice = when (val n = dsdNotice(player.dsdStepped, settings, signal)) {
            DsdNotice.StepOff -> s.t("enh.dsdStepOff")
            DsdNotice.StepOrder -> s.t("enh.dsdStepOrder")
            is DsdNotice.StepRate -> s.t("enh.dsdStepRate", "dsd" to "DSD${n.dsd}")
            is DsdNotice.Off -> s.t("enh.dsdOff", "reason" to s.dsdOutNoteText(n.note))
            is DsdNotice.Limited -> s.t("enh.dsdLimited", "dsd" to "DSD${n.dsd}")
            null -> null
        }
        if (notice != null) Notice(notice)
    }
}

/** The EQ in one line (the preset playing here, and the impulse response) and the way to it. */
@Composable
private fun Equalizer(player: PlayerState, onClose: () -> Unit, onOpenEq: () -> Unit) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    val name = player.eqName
    Block(s.t("enh.eq")) {
        Text(name ?: s.t("enh.offShort"), style = if (name != null) Type.label else Type.body, color = if (name != null) c.on else c.mist)
        player.ir?.let { Text(s.t("enh.convolutionWith", "name" to it.name), style = Type.small, color = c.mist, modifier = Modifier.padding(top = 2.dp)) }
        PillButton(s.t("enh.eqOpen"), primary = false, modifier = Modifier.fillMaxWidth().padding(top = 12.dp)) {
            onClose()
            onOpenEq()
        }
        Help(s.t("enh.eqHelp"))
    }
}

/**
 * Volume levelling, and how much of the library is measured: asked while the sheet is open and
 * levelling is on, more often while the measuring or the tag writing runs. Writing into the
 * listener's files is asked about first.
 */
@Composable
private fun Levelling(player: PlayerState, settings: DspSettings, set: (DspSettings) -> Unit) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    val scope = rememberCoroutineScope()
    var loudness by remember { mutableStateOf<LoudnessStatus?>(null) }
    var confirmTags by remember { mutableStateOf(false) }
    val on = settings.level != null
    // Only while the app is in sight (a locked phone with the sheet open asks nothing).
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    LaunchedEffect(on, lifecycle) {
        if (!on) return@LaunchedEffect
        lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) {
            while (true) {
                loudness = runCatching { player.loudnessStatus() }.getOrNull()
                delay(loudnessPollMs(loudness))
            }
        }
    }
    // A start or a stop, then the state it left at once.
    fun after(block: suspend PlayerState.() -> Unit) {
        scope.launch {
            runCatching { player.block() }
            loudness = runCatching { player.loudnessStatus() }.getOrNull() ?: loudness
        }
    }
    Block(s.t("enh.level")) {
        Choices(LEVEL_MODES.map { it to (it?.let { m -> s.t("enh.level.$m") } ?: s.t("enh.offShort")) }, settings.level) { set(settings.copy(level = it)) }
        Help(s.t("enh.levelHelp"))
        val l = loudness
        if (on && l != null && l.tracks > 0) {
            val running = l.running
            if (running != null) {
                Measure(s.t("enh.levelRunning", "done" to s.num(running[0]), "total" to s.num(running[1])), s.t("enh.levelStop")) { after { loudnessAnalyze(false) } }
            } else {
                Measure(
                    s.t("enh.levelStatus", "done" to s.num(l.analysed), "total" to s.num(l.tracks)),
                    if (l.analysed < l.tracks) s.t("enh.levelAnalyze") else null,
                ) { after { loudnessAnalyze(true) } }
            }
            val tagging = l.tagging
            if (tagging != null) {
                Measure(s.t("enh.tagsRunning", "done" to s.num(tagging[0]), "total" to s.num(tagging[1])), s.t("enh.levelStop")) { after { loudnessWriteTags(false) } }
            } else {
                l.tagged?.let { (written, failed) ->
                    Measure(s.sentences(s.t("enh.tagsDone", "written" to s.num(written)), if (failed > 0) s.t("enh.tagsFailed", "failed" to s.num(failed)) else null), null) {}
                }
                if (l.untagged > 0 && running == null) {
                    if (confirmTags) {
                        // The question on a line of its own, the two answers under it.
                        Column(Modifier.padding(top = 12.dp).semantics { liveRegion = LiveRegionMode.Polite }) {
                            Text(s.t("enh.tagsConfirm", "count" to s.num(l.untagged)), style = Type.body, color = c.on)
                            Row(Modifier.padding(top = 4.dp)) {
                                QuietLink(s.t("enh.tagsYes"), {
                                    confirmTags = false
                                    after { loudnessWriteTags(true) }
                                }, Modifier.padding(end = 16.dp))
                                QuietLink(s.t("pl.cancel"), { confirmTags = false })
                            }
                        }
                    } else {
                        Measure(s.t("enh.tagsOffer", "count" to s.num(l.untagged)), s.t("enh.tagsWrite")) { confirmTags = true }
                    }
                }
            }
        }
    }
}

/** A line of the library's measurement, with its action at the end. */
@Composable
private fun Measure(text: String, action: String?, onAction: () -> Unit) {
    val c = LocalTokens.current.colors
    // (One height with its action or without: the lines don't jump as the action comes and goes.)
    Row(Modifier.fillMaxWidth().padding(top = 8.dp).heightIn(min = 40.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(text, style = Type.body.copy(fontFeatureSettings = "tnum"), color = c.mist, modifier = Modifier.weight(1f).padding(end = 12.dp))
        if (action != null) QuietLink(action, onAction)
    }
}

/** The last line: bit-perfect in brass, or what breaks it in violet (the lossy corrections and
 *  the headroom don't, and needn't be turned off to get it back). */
@Composable
private fun Footer(settings: DspSettings, eqName: String?, exact: Boolean) {
    val s = LocalStrings.current
    val on = activeProcessing(settings, eqName)
    val tone = if (on.isNotEmpty()) Tone.Dsp else if (exact) Tone.Ok else Tone.Plain
    val key = footerKey(settings, eqName).let { if (on.isEmpty() && !exact) "${it}Shared" else it }
    val text = if (on.isEmpty()) s.t(key) else s.t(key, "what" to s.list(*on.map { s.t(it) }.toTypedArray()))
    Row(Modifier.fillMaxWidth().padding(start = 4.dp, end = 4.dp, top = 20.dp)) {
        Dot(toneDot(tone), Modifier.padding(top = 6.dp))
        Text(text, style = Type.label, color = toneColor(tone), modifier = Modifier.padding(start = 10.dp))
    }
}
