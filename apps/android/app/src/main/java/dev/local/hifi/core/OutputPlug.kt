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
    /** Headphones in the jack, or Bluetooth ones (or a Bluetooth speaker) connected ([wireless]). */
    data class Headphones(val androidId: Int, val wireless: Boolean = false) : Plugged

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
 * A wire comes before Bluetooth: [plugged], a Bluetooth output that has just connected, does not
 * take the sound from [selected] while that is a wired one still there (a USB DAC, the jack, a
 * line or HDMI output). Picked by hand, it plays as any other.
 */
fun wireKeepsSound(plugged: Device, devices: List<Device>, selected: String): Boolean =
    plugged.transport == "Bluetooth" && devices.find { it.uid == selected }?.isWired == true

/**
 * Headphones connected before the player started, which no plug told of: the output to start
 * on instead of the phone's own speaker, or null to stay on [selected]. Only away from the
 * speaker: any other output kept from last time is the user's. Wired ones come before Bluetooth
 * ones, and so does a USB DAC (which alone doesn't take over from the speaker here).
 * [speakerOver]: the outputs the speaker was picked over ([headphonesBeside]); still connected,
 * they are passed over (headphones connected again have a new uid, and are taken).
 */
fun headphonesAtStart(devices: List<Device>, selected: String, speakerOver: List<String>): Device? {
    if (devices.find { it.uid == selected }?.isSpeaker != true) return null
    val there = devices.filter { it.isHeadphones && it.uid !in speakerOver }
    if (there.isEmpty()) return null
    return there.find { it.isWired }
        ?: devices.find { it.transport == "Usb" && it.uid !in speakerOver }
        ?: there.find { it.isDefault }
        ?: there.first()
}

/** The headphones and USB DACs connected while the output [uid] is picked by hand, when that is
 *  the phone's speaker: the choice [headphonesAtStart] keeps to. Empty for any other output. */
fun headphonesBeside(devices: List<Device>, uid: String): List<String> =
    if (devices.find { it.uid == uid }?.isSpeaker != true) emptyList()
    else devices.filter { it.isHeadphones || it.transport == "Usb" }.map { it.uid }

// (The engine's own names for Android's built-in outputs: android_out.rs, classify.)
private val Device.isSpeaker get() = transport == "BuiltIn" && name == "Speaker"
private val Device.isWired get() = !network && transport != "Bluetooth" && !isSpeaker
private val Device.isHeadphones get() = transport == "Bluetooth" || (transport == "BuiltIn" && name == "Headphones")
