package dev.local.hifi.ui.eq

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import dev.local.hifi.BuildConfig
import dev.local.hifi.core.DeviceEq
import dev.local.hifi.core.EngineError
import dev.local.hifi.core.EqBand
import dev.local.hifi.core.EqChanged
import dev.local.hifi.core.EqFormat
import dev.local.hifi.core.EqImported
import dev.local.hifi.core.EqPreset
import dev.local.hifi.core.EqState
import dev.local.hifi.core.PlayerApi
import dev.local.hifi.core.PlayerState
import dev.local.hifi.core.StoredPreset
import dev.local.hifi.core.UiSettings
import dev.local.hifi.core.editIdOf
import dev.local.hifi.core.engineError
import dev.local.hifi.core.eqHintFor
import dev.local.hifi.core.heardOn
import dev.local.hifi.core.newBand
import dev.local.hifi.core.newBandFreq
import dev.local.hifi.core.uniqueName
import dev.local.hifi.i18n.Strings
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import java.io.File

/**
 * The Equalizer tab's brain (Equalizer.svelte's script): the preset the picked output shows,
 * the draft being edited with its undo history, and every command, plus the headphone hint
 * (+page.svelte's `eqHint`). Edits apply as they happen and are written when a gesture ends:
 * [edit] with `final` false sends `eq_save` with `persist` false (the engine applies it, the disk
 * is left alone); `final` true writes it and makes an undo step. One save is in flight at a time:
 * what comes meanwhile waits, the latest only, so a dragged band never floods the engine.
 *
 * Lives with the shell (not the screen), so the picker and the paste sheet can open over any
 * tab and the debug extras can set it up.
 */
class EqualizerState(
    private val api: PlayerApi,
    private val player: PlayerState,
    private val settings: UiSettings,
    private val scope: CoroutineScope,
) {
    /** The engine's state (the player keeps it, for the summaries elsewhere). */
    val eqs: EqState? get() = player.eqState

    /** The output picked: whose EQ this screen shows and sets. Empty: no output at all. */
    val device: String get() = player.selected
    /** Its settings key: what its EQ is kept under. */
    val deviceKey: String get() = player.selectedKey
    /** The uid to hand the backend; null when there is no output at all. */
    private val target: String? get() = device.ifEmpty { null }

    val editId: String? get() = eqs?.let { editIdOf(it, deviceKey) }
    val editing: StoredPreset? get() = eqs?.presets?.find { it.id == editId }
    /** The preset shown is this output's: the EQ switch, kept through its Bit-perfect mode. */
    val bound: Boolean get() = eqs?.let { heardOn(it, deviceKey) } == true
    /** The preset shown plays on this output (not in its Bit-perfect mode, which passes it by). */
    val heard: Boolean get() = !player.bitPerfectMode && bound

    var draft by mutableStateOf<EqPreset?>(null)
        private set
    private var draftOf: String? = null
    var past by mutableStateOf<List<EqPreset>>(emptyList())
        private set
    var future by mutableStateOf<List<EqPreset>>(emptyList())
        private set
    private var base: EqPreset? = null

    var selectedBand by mutableStateOf<Int?>(null)
    /** ± dB the curve shows. */
    var range by mutableStateOf(12)
    var error by mutableStateOf<EngineError?>(null)

    /** The preset the Delete key asks about ("Delete?", for 3 seconds); null: none. Kept by id,
     *  so the question is about the preset it was asked for: another one shown meanwhile isn't
     *  armed, and is never the one a second press deletes. */
    private var armedId by mutableStateOf<String?>(null)
    val confirmDelete: Boolean get() = armedId != null && armedId == editId
    private var confirmTimer: Job? = null

    /** The paste sheet is open, with what has been typed. */
    var pasting by mutableStateOf(false)
    var pasteText by mutableStateOf("")
    var pasteName by mutableStateOf("")

    /** The headphone picker is open, with this in its search at first (null: closed). */
    var picking by mutableStateOf<String?>(null)

    /** What a command just did, for the toast ("2 presets imported", "Saved: …"): taken by the shell. */
    var said by mutableStateOf<Pair<String, Int>?>(null)
        private set

    private fun say(text: String, lines: Int = 1) {
        said = text to lines
    }

    fun saidShown() {
        said = null
    }

    // ---- from the backend ---------------------------------------------------------------------

    /** The screen came up: the state as it is now (another screen or the remote may have changed it). */
    fun open() {
        scope.launch {
            try {
                player.eqChanged(EqChanged(api.eqState()))
                syncDraft()
                error = null
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                error = engineError(e)
            }
        }
    }

    /** A different output was picked, or the state came in: show its preset. */
    fun follow() {
        if (eqs != null && draftOf != editId) syncDraft()
    }

    private fun applyChanged(res: EqChanged, sync: Boolean = true) {
        player.eqChanged(res)
        if (sync) syncDraft()
    }

    private fun syncDraft() {
        val p = eqs?.presets?.find { it.id == editId }
        if (p == null) {
            draft = null
            draftOf = null
            return
        }
        if (draftOf != p.id) {
            past = emptyList()
            future = emptyList()
            selectedBand = null
        }
        draft = p.preset()
        draftOf = p.id
        base = draft
    }

    private fun run(fn: suspend () -> EqChanged) {
        scope.launch {
            try {
                applyChanged(fn())
                error = null
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                error = engineError(e)
            }
        }
    }

    // ---- edits: applied as they happen, written when a gesture ends ---------------------------

    private var inflight = false
    private var queued: Pair<EqPreset, Boolean>? = null

    private fun push(p: EqPreset, persist: Boolean) {
        if (inflight) {
            // The latest only; written if any of those it replaces was to be.
            queued = p to (persist || queued?.second == true)
            return
        }
        inflight = true
        val id = editId
        scope.launch {
            try {
                val res = api.eqSave(id, p, persist, target)
                if (BuildConfig.DEBUG && persist) {
                    android.util.Log.i("BitSpring", "eq_save $id persist=true ${PlayerApi.json.encodeToString(EqPreset.serializer(), p).take(600)}")
                }
                applyChanged(res, sync = false)
                error = null
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                error = engineError(e)
            } finally {
                inflight = false
            }
            queued?.let { (qp, qpersist) ->
                queued = null
                push(qp, qpersist)
            }
        }
    }

    /** A change to the draft: heard at once; [final] (the gesture has ended) writes it and makes
     *  an undo step. */
    fun edit(p: EqPreset, final: Boolean) {
        draft = p
        val b = base
        if (final && b != null) {
            past = past.takeLast(99) + b
            future = emptyList()
            base = p
        }
        push(p, final)
    }

    fun patch(over: (EqPreset) -> EqPreset) {
        draft?.let { edit(over(it), true) }
    }

    fun patchBand(i: Int, over: (EqBand) -> EqBand) {
        val d = draft ?: return
        edit(d.copy(bands = d.bands.mapIndexed { j, b -> if (j == i) over(b) else b }), true)
    }

    fun undo() {
        val d = draft ?: return
        if (past.isEmpty()) return
        future = listOf(d) + future
        val prev = past.last()
        past = past.dropLast(1)
        base = prev
        draft = prev
        push(prev, true)
    }

    fun redo() {
        val d = draft ?: return
        if (future.isEmpty()) return
        past = past + d
        val next = future.first()
        future = future.drop(1)
        base = next
        draft = next
        push(next, true)
    }

    fun addBand() {
        val d = draft ?: return
        edit(d.copy(bands = d.bands + newBand(freq = newBandFreq(d.bands), q = 1.41)), true)
        selectedBand = d.bands.size
    }

    fun removeBand(i: Int) {
        val d = draft ?: return
        edit(d.copy(bands = d.bands.filterIndexed { j, _ -> j != i }), true)
        selectedBand = null
    }

    // ---- presets ------------------------------------------------------------------------------

    /** A preset picked in the list starts playing on this output. */
    fun choose(id: String) = run { api.eqBindDevice(device, DeviceEq.preset(id)) }

    /** Make [preset]: it starts playing on this output, and only here. */
    fun create(preset: EqPreset) = run { api.eqSave(null, preset, true, target) }

    /** [base], or with a number after it, whichever no preset is called yet. */
    fun freshName(base: String) = uniqueName(base, eqs?.presets?.map { it.name }.orEmpty())

    fun duplicate(s: Strings) {
        val d = draft ?: return
        create(d.copy(name = freshName(s.t("eq.copyName", "name" to d.name))))
    }

    /** The first press arms it ("Delete?" for 3 seconds), the second deletes; the outputs that
     *  played it go to off. */
    fun remove() {
        val id = editId ?: return
        if (armedId != id) {
            armedId = id
            disarmLater()
            return
        }
        confirmTimer?.cancel()
        armedId = null
        run { api.eqDelete(id) }
    }

    /** A finger is on "Delete?": the question stays until it lifts. The 3 seconds running out
     *  under a press put the trash key back in its place between the press and the release,
     *  and the tap that was to delete did nothing. */
    fun holdDelete(held: Boolean) {
        if (held) confirmTimer?.cancel() else if (armedId != null) disarmLater()
    }

    private fun disarmLater() {
        confirmTimer?.cancel()
        confirmTimer = scope.launch {
            delay(3000)
            armedId = null
        }
    }

    /** This output's EQ on (the preset the editor shows) or off. */
    fun toggleOn() {
        val id = editId ?: return
        if (eqs == null) return
        val on = bound
        run { api.eqBindDevice(device, if (on) DeviceEq.Off else DeviceEq.preset(id)) }
    }

    fun toggleCompare() {
        val bypass = eqs?.bypass ?: return
        run { api.eqSetBypass(!bypass) }
    }

    // ---- import / export ----------------------------------------------------------------------

    /** New presets came in; the backend has the first playing on this output already. */
    fun afterImport(res: EqImported, s: Strings) {
        applyChanged(res.changed)
        say(s.tn("eq.imported", res.ids.size))
    }

    fun importText(s: Strings) {
        scope.launch {
            try {
                afterImport(api.eqImportText(pasteText, pasteName.trim().ifEmpty { s.t("eq.defaultName") }, target), s)
                pasting = false
                pasteText = ""
                pasteName = ""
                error = null
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                error = engineError(e)
            }
        }
    }

    /** Opens the system's file picker ([EqFilePicker] sets it, with the shell's sheets). */
    var openFile: () -> Unit = {}

    /** A preset file, or a backup of them all, read by the engine as eq_import_file does on the
     *  desktop: it guesses the text's encoding and names the preset after the file. [source]
     *  says where the file is: a picked document is a content:// address with no path, so it is
     *  copied into a folder of its own first, which goes once read ([temporary]). The output is
     *  the one shown when the import was asked for, not when a slow copy ends. */
    fun importFile(source: suspend () -> File, temporary: Boolean, s: Strings) {
        val into = target
        scope.launch {
            var file: File? = null
            try {
                file = source()
                afterImport(api.eqImportFile(file.path, into), s)
                error = null
            } catch (e: CancellationException) {
                throw e
            } catch (e: EqFileError) {
                error = e.error
            } catch (e: Exception) {
                error = engineError(e)
            } finally {
                if (temporary) file?.parentFile?.deleteRecursively()
            }
        }
    }

    /** Opens the system's save dialog for [EqSave] ([EqFilePicker] sets it); false: the device
     *  has none. */
    var saveFile: (EqSave) -> Boolean = { false }

    /**
     * The preset (or, [all], every preset: the backup) as [format], through the system's save
     * dialog, as the Mac and Windows apps save it: where the person chooses, so a backup outlives
     * the app (its own folder goes with it) and Import from a file reaches it again. The text is
     * asked for first, so a refusal shows before any dialog; with no dialog on the device it goes
     * into the app's own folder, as before. The toast says where it went.
     */
    fun exportAs(format: EqFormat, all: Boolean, s: Strings) {
        val ids = if (all) eqs?.presets?.map { it.id }.orEmpty() else listOfNotNull(editId)
        if (ids.isEmpty()) return
        val name = (if (all) "BitSpring EQ" else editing?.name?.trim()?.ifEmpty { null } ?: "EQ") +
            (if (format == EqFormat.GraphicEq) " GraphicEQ" else "") + "." + format.ext
        scope.launch {
            try {
                val text = api.eqExportText(ids, format)
                if (!saveFile(EqSave(name.replace('/', '_'), format.mime, text))) {
                    say(s.t("eq.saved", "path" to api.eqExport(ids, format, null)), lines = 3)
                }
                error = null
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                error = engineError(e)
            }
        }
    }

    /** The save dialog's answer: [save] written to [write]'s document, or why not. [shown] is the
     *  name the document ended up with (the provider may have changed it). */
    fun saved(save: EqSave, write: suspend (String) -> String, s: Strings) {
        scope.launch {
            try {
                val shown = write(save.text)
                say(s.t("eq.saved", "path" to shown), lines = 3)
                error = null
            } catch (e: CancellationException) {
                throw e
            } catch (e: EqFileError) {
                error = e.error
            } catch (e: Exception) {
                error = engineError(e)
            }
        }
    }

    /** The preset as Equalizer APO text, handed to [copy] (the clipboard). */
    fun copyText(s: Strings, copy: (String) -> Unit) {
        val id = editId ?: return
        scope.launch {
            try {
                copy(api.eqExportText(listOf(id), EqFormat.Apo))
                say(s.t("eq.copied"))
                error = null
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                error = engineError(e)
            }
        }
    }

    // ---- the headphone picker -----------------------------------------------------------------

    suspend fun headphones() = api.eqHeadphones()
    suspend fun catalog(refresh: Boolean) = api.eqCatalog(refresh)

    /** A profile becomes a preset, playing on this output. */
    suspend fun addHeadphone(name: String, index: Int?, source: String): EqImported =
        if (index != null) api.eqAddCatalog(index, name, source, target) else api.eqAddHeadphone(name, target)

    // ---- the headphone hint (+page.svelte) ---------------------------------------------------

    /** Outputs (by settings key) not to offer headphone profiles for again. */
    var hintDismissed by mutableStateOf(settings.stringList("eqHintDismissed"))
        private set

    /** The engine's answer for an output: the model to search the profiles for, if any. */
    private var hintAnswer by mutableStateOf<Pair<String, String?>?>(null)

    /** Debug builds (`--es eqHint <model>`): the notice as if the engine had found that model. */
    var hintForced by mutableStateOf<String?>(null)

    /** The output profiles may be offered for now. */
    val hintDevice get() = eqHintFor(player.eqAdopted, player.eqState, player.devices.find { it.uid == player.selected }, hintDismissed)

    /** What the notice offers: shown only while every condition holds, for the output it was asked for. */
    val hint: String?
        get() = hintForced ?: hintDevice?.let { d -> hintAnswer?.takeIf { it.first == d.key }?.second }

    /** Ask the engine about the output (a later question makes an earlier answer stale). */
    suspend fun askHint(key: String, name: String, transport: String) {
        val model = runCatching { api.eqSuggest(name, transport) }.getOrNull()
        if (hintDevice?.key == key) hintAnswer = key to model
    }

    fun dismissHint(key: String = deviceKey) {
        hintForced = null
        if (key in hintDismissed) return
        hintDismissed = hintDismissed + key
        settings.putStringList("eqHintDismissed", hintDismissed)
    }

    /** "Choose": it has done its job, whatever is picked (or not); the picker opens with the model typed in. */
    fun pickFromHint(model: String) {
        dismissHint()
        picking = model
    }
}
