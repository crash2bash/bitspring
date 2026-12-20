package dev.local.hifi.core

/** Settings → Playback: "Play when headphones are connected" (off unless switched on). */
var UiSettings.playOnPlug: Boolean
    get() = bool("playOnPlug", false)
    set(v) = putBool("playOnPlug", v)

/**
 * An output plugged in, as Android tells it (AppCore): the player moves to it once the output
 * list has it ([pluggedOutput]). Wired headphones by their AudioDeviceInfo id; a USB DAC by the
 * UsbManager device it is (the plug itself, not Android's audio output for it, which also comes
 * back each time our own driver gives a DAC back to Android).
 */
sealed interface Plugged {
    /** A headset or headphones in the jack (TYPE_WIRED_HEADSET / TYPE_WIRED_HEADPHONES). */
    data class Wired(val androidId: Int) : Plugged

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
    is Plugged.Wired -> devices.find { it.uid == "android:${p.androidId}" }
    is Plugged.Usb -> devices.find { it.uid == p.uid }
}
