package dev.local.hifi

import android.content.Context
import android.hardware.usb.UsbManager

/**
 * Whether the app may open the USB DAC behind an output, as Android's UsbManager says: what the
 * screens go by to say that "Bit-perfect for USB DACs" can't work because access was refused or
 * never answered. Read-only: asking is [UsbAudio.requestPermission]'s, which Rust calls.
 */
object UsbAccess {
    /** The output's uid names its DAC: `android:usb:<vendor>:<product>[:<version>][#<device id>]`
     *  (hex ids; crates/engine/src/usb_audio/listing.rs `stable_uid`). */
    private val UID = Regex("^android:usb:([0-9a-f]{4}):([0-9a-f]{4})(?::[^#]*)?(?:#(\\d+))?$")

    /** True: the app has access; false: it hasn't; null: [uid] is no USB DAC attached now. */
    fun granted(ctx: Context, uid: String): Boolean? {
        val m = UID.find(uid) ?: return null
        val vendor = m.groupValues[1].toInt(16)
        val product = m.groupValues[2].toInt(16)
        val id = m.groupValues[3].toIntOrNull()
        val manager = ctx.getSystemService(Context.USB_SERVICE) as UsbManager? ?: return null
        val device = manager.deviceList.values.firstOrNull { it.vendorId == vendor && it.productId == product && (id == null || it.deviceId == id) }
            ?: return null
        return manager.hasPermission(device)
    }
}
