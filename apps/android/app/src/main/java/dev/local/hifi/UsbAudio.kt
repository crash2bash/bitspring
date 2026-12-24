package dev.local.hifi

import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.hardware.usb.UsbConstants
import android.hardware.usb.UsbDevice
import android.hardware.usb.UsbDeviceConnection
import android.hardware.usb.UsbManager
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.ParcelFileDescriptor
import androidx.core.content.ContextCompat
import java.io.IOException

/**
 * The door to Android's UsbManager for our own USB Audio driver (Rust: crates/engine/src/
 * android_out.rs and usb_audio/). On phones without a bit-perfect USB mixer the app takes the
 * DAC from Android and drives it itself over usbfs; this lists the USB audio devices, asks the
 * user for access to one, and opens it, handing Rust the file descriptor.
 *
 * Rust calls these from its own threads, never the main one, and some of them block (the
 * permission request waits for the user). Broadcasts arrive on a thread of our own for the
 * same reason: the main thread may be waiting on Rust while Rust waits for an answer.
 */
object UsbAudio {
  /** Rust: a USB audio device was plugged in or pulled out (its `UsbDevice.getDeviceId()`). */
  @JvmStatic external fun nativeUsbChanged(deviceId: Int, attached: Boolean)

  private const val ACTION_PERMISSION = "dev.local.hifi.USB_PERMISSION"
  private val lock = Any()
  private var watching = false
  private var eventHandler: Handler? = null
  /** Devices Rust has open, by device id: closing a connection closes its file descriptor. */
  private val connections = HashMap<Int, UsbDeviceConnection>()
  private val asks = UsbAsks()

  private fun manager(ctx: Context): UsbManager? = ctx.getSystemService(Context.USB_SERVICE) as UsbManager?

  /** The thread broadcasts for this class run on. */
  private fun events(): Handler = synchronized(lock) {
    eventHandler ?: Handler(HandlerThread("usb-audio-events").apply { start() }.looper).also { eventHandler = it }
  }

  private fun isAudio(d: UsbDevice): Boolean =
    d.deviceClass == UsbConstants.USB_CLASS_AUDIO ||
      (0 until d.interfaceCount).any { d.getInterface(it).interfaceClass == UsbConstants.USB_CLASS_AUDIO }

  private fun find(m: UsbManager, deviceId: Int): UsbDevice? = m.deviceList.values.firstOrNull { it.deviceId == deviceId }

  internal fun deviceOf(intent: Intent): UsbDevice? = runCatching {
    if (Build.VERSION.SDK_INT >= 33) {
      intent.getParcelableExtra(UsbManager.EXTRA_DEVICE, UsbDevice::class.java)
    } else {
      // (An intent from outside may carry anything under that name: no cast that can throw.)
      @Suppress("DEPRECATION")
      intent.getParcelableExtra<android.os.Parcelable>(UsbManager.EXTRA_DEVICE) as? UsbDevice
    }
  }.getOrNull()

  /**
   * The device can play: an AudioStreaming interface (audio class, subclass 2) with an
   * isochronous OUT endpoint. UsbManager lists every interface and alternate setting with its
   * endpoints without opening the device. (A microphone's or a MIDI device's streams have none.)
   */
  internal fun canPlay(d: UsbDevice): Boolean =
    (0 until d.interfaceCount).map { d.getInterface(it) }.any { i ->
      i.interfaceClass == UsbConstants.USB_CLASS_AUDIO && i.interfaceSubclass == 2 &&
        (0 until i.endpointCount).map { i.getEndpoint(it) }.any {
          it.type == UsbConstants.USB_ENDPOINT_XFER_ISOC && it.direction == UsbConstants.USB_DIR_OUT
        }
    }

  /** [d] as UsbManager lists it now (same device id, vendor and product), or null: a device
   *  named by an intent from outside (MainActivity is exported) counts only if it is there. */
  internal fun attachedNow(ctx: Context, d: UsbDevice): UsbDevice? =
    manager(ctx)?.let { find(it, d.deviceId) }?.takeIf { it.vendorId == d.vendorId && it.productId == d.productId }

  /**
   * The uid the engine lists DAC [d] under, as listing::stable_uid makes it from [list]: the
   * model (vendor, product, version), with the device id added unless it is the lowest of the
   * attached ones of that model.
   */
  internal fun outputUid(ctx: Context, d: UsbDevice): String {
    fun model(u: UsbDevice): String {
      val id = "%04x:%04x".format(u.vendorId, u.productId)
      val version = field(u.version)
      return if (version.isEmpty()) id else "$id:$version"
    }
    val key = model(d)
    val first = manager(ctx)?.deviceList?.values.orEmpty().filter { isAudio(it) && model(it) == key }.minOfOrNull { it.deviceId }
    return if (first == null || first == d.deviceId) "android:usb:$key" else "android:usb:$key#${d.deviceId}"
  }

  /** The attached DAC the engine lists under [uid] ([outputUid]), or null. */
  internal fun attachedAs(ctx: Context, uid: String): UsbDevice? =
    if (!uid.startsWith("android:usb:")) null
    else manager(ctx)?.deviceList?.values?.firstOrNull { isAudio(it) && outputUid(ctx, it) == uid }

  /** One field of a [list] line: no tabs or line breaks inside. */
  private fun field(s: String?): String = (s ?: "").replace('\t', ' ').replace('\n', ' ').trim()

  /**
   * Rust: the attached USB devices with an audio interface, one line each, fields split by tabs:
   * device id (stable while attached), vendor id, product id, 1 if we may open it already
   * (else 0), product name, manufacturer name, version (bcdDevice, "1.04"), 1 if it can play
   * ([canPlay], else 0). Nothing is opened to list them, and no dialog is shown.
   */
  @JvmStatic
  fun list(ctx: Context): Array<String> {
    val app = ctx.applicationContext
    watch(app)
    val m = manager(app) ?: return emptyArray()
    return m.deviceList.values.filter(::isAudio).map { d ->
      val permitted = if (m.hasPermission(d)) 1 else 0
      val playback = if (canPlay(d)) 1 else 0
      "${d.deviceId}\t${d.vendorId}\t${d.productId}\t$permitted\t${field(d.productName)}\t${field(d.manufacturerName)}\t${field(d.version)}\t$playback"
    }.toTypedArray()
  }

  /**
   * Rust, and "Ask again" with nothing playing ([UsbAccess.ask]): ask the user for access to the
   * device (the system's "Allow BitSpring to access …?" dialog) and wait for the answer, up to
   * [timeoutMs]. Asked by both at once, there is one dialog ([UsbAsks]). 1: allowed (or was already), 0: denied,
   * -1: no answer in time, or the device is gone. Blocks: never call it on the main thread.
   */
  @JvmStatic
  fun requestPermission(ctx: Context, deviceId: Int, timeoutMs: Long): Int {
    val app = ctx.applicationContext
    val m = manager(app) ?: return -1
    val device = find(m, deviceId) ?: return -1
    if (m.hasPermission(device)) return 1
    val granted = asks.ask(deviceId, timeoutMs) { answer -> showRequest(app, m, device, answer) }
    // (Asked of Android again: the answer may have come another way, or just after the wait.)
    return if (granted == true || m.hasPermission(device)) 1 else if (granted == false) 0 else -1
  }

  /** Bring up the system's dialog for [device]; [answer] gets what the user says. Returns what
   *  ends the listening for it. */
  private fun showRequest(app: Context, m: UsbManager, device: UsbDevice, answer: (Boolean) -> Unit): () -> Unit {
    val deviceId = device.deviceId
    val action = "$ACTION_PERMISSION.$deviceId"
    val receiver = object : BroadcastReceiver() {
      override fun onReceive(c: Context, intent: Intent) {
        val d = deviceOf(intent)
        if (d != null && d.deviceId != deviceId) return
        answer(intent.getBooleanExtra(UsbManager.EXTRA_PERMISSION_GRANTED, false))
      }
    }
    val stop = { runCatching { app.unregisterReceiver(receiver) }; Unit }
    ContextCompat.registerReceiver(app, receiver, IntentFilter(action), null, events(), ContextCompat.RECEIVER_NOT_EXPORTED)
    try {
      // Explicit (our package) and mutable: UsbManager adds the device and the answer to it,
      // and Android 14 refuses a mutable PendingIntent with an implicit intent.
      val intent = Intent(action).setPackage(app.packageName)
      val flags = PendingIntent.FLAG_UPDATE_CURRENT or (if (Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0)
      m.requestPermission(device, PendingIntent.getBroadcast(app, deviceId, intent, flags))
    } catch (e: Throwable) {
      stop()
      throw e
    }
    return stop
  }

  /**
   * Rust: open the device and keep the connection until [close]. Returns a duplicate of the
   * connection's file descriptor, which Rust owns (and closes) from then on, or -1 without
   * permission or when it couldn't be opened.
   *
   * Duplicated here, under [lock], before the connection goes into [connections] (where a
   * detach finds it to close it, see [close]): so the duplicate is always of the open device.
   * Rust duplicating the returned number itself, after this returned, could pick up a number a
   * detach had closed meanwhile and the system had reused for another file.
   */
  @JvmStatic
  fun open(ctx: Context, deviceId: Int): Int {
    val m = manager(ctx.applicationContext) ?: return -1
    val device = find(m, deviceId) ?: return -1
    if (!m.hasPermission(device)) return -1
    synchronized(lock) {
      connections.remove(deviceId)?.close()
      val c = m.openDevice(device) ?: return -1
      val fd = try {
        ParcelFileDescriptor.fromFd(c.fileDescriptor).detachFd()
      } catch (_: IOException) {
        c.close()
        return -1
      }
      connections[deviceId] = c
      return fd
    }
  }

  /** Rust: the raw descriptors of a device [open] opened (for the log), or null. */
  @JvmStatic
  fun descriptors(deviceId: Int): ByteArray? = synchronized(lock) { connections[deviceId] }?.rawDescriptors

  /** Rust: done with the device. Closing the connection lets go of everything it held. */
  @JvmStatic
  fun close(deviceId: Int) {
    synchronized(lock) { connections.remove(deviceId) }?.close()
  }

  /** Rust: a stream on our driver started or stopped (the wake lock, see [PlaybackService.usbStreaming]). */
  @JvmStatic
  fun streaming(ctx: Context, on: Boolean) {
    PlaybackService.usbStreaming(ctx, on)
  }

  /** Rust: the volume of what our driver plays (the DAC's own, or the player's), in percent,
   *  -2 when it can't be changed, or -1 for none (the volume keys, see
   *  [PlaybackService.hardwareVolume]). */
  @JvmStatic
  fun hardwareVolume(ctx: Context, percent: Int) {
    PlaybackService.hardwareVolume(ctx, percent)
  }

  /** Tell Rust when USB audio devices come and go (once, on the first [list]). */
  private fun watch(app: Context) {
    synchronized(lock) {
      if (watching) return
      watching = true
    }
    val filter = IntentFilter().apply {
      addAction(UsbManager.ACTION_USB_DEVICE_ATTACHED)
      addAction(UsbManager.ACTION_USB_DEVICE_DETACHED)
    }
    val receiver = object : BroadcastReceiver() {
      override fun onReceive(c: Context, intent: Intent) {
        val d = deviceOf(intent) ?: return
        val attached = intent.action == UsbManager.ACTION_USB_DEVICE_ATTACHED
        // (A detached device may come without its interfaces: Rust ignores ids it doesn't know.)
        if (attached && !isAudio(d)) return
        try { nativeUsbChanged(d.deviceId, attached) } catch (_: UnsatisfiedLinkError) {}
        if (!attached) {
          close(d.deviceId)
          asks.gone(d.deviceId)
        }
      }
    }
    // (System broadcasts reach a receiver that isn't exported.)
    ContextCompat.registerReceiver(app, receiver, filter, null, events(), ContextCompat.RECEIVER_NOT_EXPORTED)
  }
}
