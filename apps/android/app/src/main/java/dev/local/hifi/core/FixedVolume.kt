package dev.local.hifi.core

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

/**
 * [d] can be held at full volume: a USB DAC that our own driver plays on ([driver]: "Bit-perfect
 * for USB DACs" is on), and that doesn't go through Android's mixer all the same
 * ([throughAndroid]: access refused, or the driver couldn't open it). Never the phone's speaker,
 * headphones or Bluetooth: Android's volume is the only one they have. (The engine checks it
 * itself, too: a restored backup may name any output.)
 */
fun canFixVolume(d: Device?, driver: Boolean, throughAndroid: Boolean): Boolean =
    // (The engine's uid of a DAC UsbManager lists: listing::stable_uid. Android's other outputs
    // go by a number, a USB one our driver can't take among them.)
    d?.fixedVolumeKey != null && driver && !throughAndroid

/**
 * What a yes to full volume on this USB DAC is kept under: its settings key and its model, both
 * ("android:Usb:QX13@2972:0101:1.00"). The key alone is a name, and another DAC may have the same
 * ("USB Audio"): it is asked about anew. Null for an output that is no DAC our driver can take, or
 * whose model isn't known. (The engine compares both itself: usb_audio/fixed.rs, `Dac::id`.)
 */
val Device.fixedVolumeKey: String? get() {
    if (transport != "Usb" || !uid.startsWith(DAC_UID)) return null
    // (A second one of the same model has its USB id behind a "#".)
    val model = uid.removePrefix(DAC_UID).substringBefore('#')
    return if (model.isEmpty()) null else "$key@$model"
}

private const val DAC_UID = "android:usb:"

/** [answered], the DAC the listener was asked about, is the output picked now: the list may have
 *  moved on to another while the question stood, and a yes is never for that one. */
fun stillAsked(answered: Device, picked: Device?): Boolean = picked != null && picked.uid == answered.uid && picked.key == answered.key

/**
 * The DACs ([fixedVolumeKey]) held at full volume while our USB driver plays on them, saved as
 * `fixedVolumeOutputs`: those with a volume control of their own. The engine keeps them there; it
 * has the list from [sync], which whatever starts a track waits for.
 */
class FixedVolume(saved: List<String>, private val save: (List<String>) -> Unit, private val send: suspend (List<String>) -> Unit) {
    var keys by mutableStateOf(saved.distinct())
        private set

    /** What the engine has: null until it was told once (an engine that outlives the screens may
     *  still have an earlier list). */
    private var sent: List<String>? = null
    private val sends = Mutex()

    operator fun contains(key: String): Boolean = key in keys

    /** DAC [key] held at full volume from now on, or let go. The engine has yet to be told ([sync]). */
    fun set(key: String, on: Boolean) {
        if (on == (key in keys)) return
        keys = if (on) keys + key else keys - key
        save(keys)
    }

    /** Back once the engine has the list as it is now: one send at a time, the latest last. One
     *  that failed is made again by the next to ask. */
    suspend fun sync() = sends.withLock {
        while (sent != keys) {
            val next = keys
            send(next)
            sent = next
        }
    }
}
