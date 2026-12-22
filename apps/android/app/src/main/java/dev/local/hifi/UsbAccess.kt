package dev.local.hifi

import android.content.Context
import android.hardware.usb.UsbManager

/**
 * The app's access to the USB DAC behind an output, as Android's UsbManager has it: what the
 * screens go by to say that "Bit-perfect for USB DACs" can't work because access was refused or
 * never answered, and how "Ask again" has Android ask with nothing playing. (A track that starts
 * asks by itself: Rust calls [UsbAudio.requestPermission].)
 */
object UsbAccess {
    /** Longest wait for the user's answer, as the engine's own (android_out.rs, PERMISSION_WAIT). */
    private const val ANSWER_WAIT_MS = 60_000L

    /** True: the app has access; false: it hasn't; null: [uid] is no USB DAC attached now. */
    fun granted(ctx: Context, uid: String): Boolean? {
        val device = UsbAudio.attachedAs(ctx, uid) ?: return null
        return (ctx.getSystemService(Context.USB_SERVICE) as UsbManager?)?.hasPermission(device)
    }

    /** Bring up Android's question about output [uid]'s DAC and wait for the answer (at
     *  once when the app has access already, or the DAC is gone): the id of the USB
     *  device access wasn't given to, or null. Blocks: never on the main thread. */
    fun ask(ctx: Context, uid: String): Int? {
        val device = UsbAudio.attachedAs(ctx, uid) ?: return null
        return device.deviceId.takeIf { UsbAudio.requestPermission(ctx, it, ANSWER_WAIT_MS) != 1 }
    }
}
