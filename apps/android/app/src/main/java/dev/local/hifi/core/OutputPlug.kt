package dev.local.hifi.core

/** Settings → Playback: "Play when headphones are connected" (off unless switched on). */
var UiSettings.playOnPlug: Boolean
    get() = bool("playOnPlug", false)
    set(v) = putBool("playOnPlug", v)

/**
 * An output plugged in, as Android tells it (AppCore): the player moves to it once the output
 * list has it ([pluggedOutput]). Headphones by their AudioDeviceInfo id; a USB DAC by the
 * UsbManager device it is (the plug itself, not Android's audio output for it, which also comes
 * back each time our own driver gives a DAC back to Android).
 */
sealed interface Plugged {
    /** Headphones in the jack, or Bluetooth ones (or a Bluetooth speaker) connected. */
    data class Headphones(val androidId: Int) : Plugged

    /** A USB DAC, by the uid the engine lists it under (UsbAudio.outputUid). */
    data class Usb(val uid: String) : Plugged
}

/**
 * The output in [devices] that [p] is, or null while the list doesn't have it yet (Android
 * lists a USB DAC's output a moment after the plug; the engine lists one Android doesn't 3 s
 * after it). The engine's uids: `android:<id>` for an output of Android's that is no DAC of
 * ours, `android:usb:<vendor>:<product>[:<version>][#<usb id>]` for a DAC (listing::stable_uid).
 */
fun pluggedOutput(p: Plugged, devices: List<Device>): Device? = when (p) {
    is Plugged.Headphones -> devices.find { it.uid == "android:${p.androidId}" }
    is Plugged.Usb -> devices.find { it.uid == p.uid }
}

/**
 * Headphones connected before the player started, which no plug told of: the output to start
 * on instead of the phone's own speaker, or null to stay on [selected]. Only away from the
 * speaker: any other output kept from last time is the user's. [speakerOver]: the headphones
 * the speaker was picked over ([headphonesBeside]); still connected, they are passed over
 * (connected again they have a new uid, and are taken).
 */
fun headphonesAtStart(devices: List<Device>, selected: String, speakerOver: List<String>): Device? {
    if (devices.find { it.uid == selected }?.isSpeaker != true) return null
    val there = devices.filter { it.isHeadphones && it.uid !in speakerOver }
    return there.find { it.isDefault } ?: there.firstOrNull()
}

/** The headphones connected while the output [uid] is picked by hand, when that is the phone's
 *  speaker: the choice [headphonesAtStart] keeps to. Empty for any other output. */
fun headphonesBeside(devices: List<Device>, uid: String): List<String> =
    if (devices.find { it.uid == uid }?.isSpeaker == true) devices.filter { it.isHeadphones }.map { it.uid } else emptyList()

// (The engine's own names for Android's built-in outputs: android_out.rs, classify.)
private val Device.isSpeaker get() = transport == "BuiltIn" && name == "Speaker"
private val Device.isHeadphones get() = transport == "Bluetooth" || (transport == "BuiltIn" && name == "Headphones")
