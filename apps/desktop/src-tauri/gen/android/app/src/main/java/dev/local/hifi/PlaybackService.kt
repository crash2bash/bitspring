package dev.local.hifi

import android.annotation.SuppressLint
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.graphics.BitmapFactory
import android.media.AudioAttributes
import android.media.MediaMetadata
import android.media.VolumeProvider
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import android.util.Log

/**
 * Keeps BitSpring alive with the screen off (a foreground "media playback" service) and shows the
 * media notification / lock-screen player. All audio is in Rust; this only mirrors what Rust
 * tells it (update / progress / clear) and sends button presses back (nativeCommand). While our
 * own USB driver plays on a DAC, the volume keys and the system's volume panel drive its volume
 * through the session (hardwareVolume / nativeSetVolume): the DAC's own where it has one, else
 * the player's software volume.
 */
class PlaybackService : Service() {
  companion object {
    private const val CHANNEL = "playback"
    private const val NOTIFICATION_ID = 1
    private const val ACTION_TOGGLE = "dev.local.hifi.TOGGLE"
    private const val ACTION_NEXT = "dev.local.hifi.NEXT"
    private const val ACTION_PREV = "dev.local.hifi.PREV"

    // Commands for Rust (android_media.rs).
    private const val CMD_TOGGLE = 0
    private const val CMD_PLAY = 1
    private const val CMD_PAUSE = 2
    private const val CMD_NEXT = 3
    private const val CMD_PREV = 4
    private const val CMD_SEEK = 5

    @JvmStatic external fun nativeCommand(cmd: Int, arg: Double)
    /** The volume keys or the system's volume panel set the volume of what our USB driver
     *  plays: the DAC's own, or the player's (android_out.rs). */
    @JvmStatic external fun nativeSetVolume(percent: Int)

    /** Steps of the volume the keys move through: 2 % each, about 1.2 dB of the 60 dB the
     *  percent scale covers. */
    private const val VOLUME_STEPS = 50
    /** [hardwareVolume]: no volume of ours (Android's own has the keys). */
    private const val VOLUME_NONE = -1
    /** [hardwareVolume]: full level that can't be changed (DSD as DoP to a DAC with no volume
     *  of its own: the bits can't be scaled). The session keeps the keys and stays at full:
     *  Android's own volume, which would get them otherwise, doesn't reach the DAC either. */
    private const val VOLUME_FIXED = -2
    /** A DAC's volume going away waits this long before the keys go back to Android's own
     *  volume: between two tracks it goes and comes straight back. */
    private const val LOCAL_AFTER_MS = 1500L

    private var session: MediaSession? = null
    private var metadata: MediaMetadata? = null
    private var playing = false
    private var running = false
    private val main = Handler(Looper.getMainLooper())
    /** Streams on our own USB driver running now (usually 0 or 1; counted, so the start of
     *  one and the stop of another can come in either order). */
    private var usbStreams = 0
    private var wakeLock: PowerManager.WakeLock? = null
    /** The volume of what our USB driver plays, in percent (the DAC's own, or the player's),
     *  or [VOLUME_FIXED], or [VOLUME_NONE] when it plays nothing. Kept here so a session made
     *  later (the session is made lazily, released in [clear]) gets it too. */
    private var hardwareVolume = VOLUME_NONE
    /** The session's remote volume while it has one. */
    private var volumeProvider: VolumeProvider? = null
    private val toLocal = Runnable { session?.let { local(it) } }

    /** Rust calls in from its own threads; MediaSession and notifications live on the main one. */
    private fun onMain(block: () -> Unit) {
      if (Looper.myLooper() == Looper.getMainLooper()) block() else main.post(block)
    }

    private fun session(ctx: Context): MediaSession {
      session?.let { return it }
      val s = MediaSession(ctx.applicationContext, "BitSpring")
      s.setCallback(object : MediaSession.Callback() {
        override fun onPlay() = nativeCommand(CMD_PLAY, 0.0)
        override fun onPause() = nativeCommand(CMD_PAUSE, 0.0)
        override fun onSkipToNext() = nativeCommand(CMD_NEXT, 0.0)
        override fun onSkipToPrevious() = nativeCommand(CMD_PREV, 0.0)
        override fun onSeekTo(pos: Long) = nativeCommand(CMD_SEEK, pos / 1000.0)
      })
      s.isActive = true
      session = s
      if (hardwareVolume != VOLUME_NONE) remote(s)
      return s
    }

    /** Rust (UsbAudio.hardwareVolume): the volume of what our USB driver plays now, in percent,
     *  [VOLUME_FIXED] when it can't be changed, or [VOLUME_NONE] when there is none. A change
     *  Rust reports (the app's own slider) only moves what the session shows. */
    @JvmStatic fun hardwareVolume(ctx: Context, percent: Int) = onMain {
      main.removeCallbacks(toLocal)
      if (percent == VOLUME_FIXED) {
        hardwareVolume = VOLUME_FIXED
        remote(session(ctx))
      } else if (percent < 0) {
        hardwareVolume = VOLUME_NONE
        main.postDelayed(toLocal, LOCAL_AFTER_MS)
      } else {
        hardwareVolume = percent.coerceAtMost(100)
        remote(session(ctx))
      }
    }

    /** The keys and the volume panel drive the volume of what our driver plays: a remote volume
     *  on the session (works with the screen off and the app in the background too). When it
     *  can't be changed it stays at full level whatever is pressed. (Not a
     *  VOLUME_CONTROL_FIXED provider: with one, Android 17 hands the keys to its own media
     *  volume, which moves, unheard, for the phone's speaker later.) */
    private fun remote(s: MediaSession) {
      val step = if (hardwareVolume == VOLUME_FIXED) VOLUME_STEPS else (hardwareVolume + 1) / 2
      volumeProvider?.let {
        it.currentVolume = step
        return
      }
      val provider = object : VolumeProvider(VOLUME_CONTROL_ABSOLUTE, VOLUME_STEPS, step) {
        override fun onSetVolumeTo(volume: Int) = set(volume)
        override fun onAdjustVolume(direction: Int) {
          // (Raise and lower only; a remote session gets no mute from Android.)
          if (direction == 1 || direction == -1) set(currentVolume + direction)
        }
        private fun set(v: Int) {
          if (hardwareVolume == VOLUME_FIXED) {
            // (Said again, so a panel dragged down goes back to full.)
            currentVolume = VOLUME_STEPS
            return
          }
          val c = v.coerceIn(0, VOLUME_STEPS)
          currentVolume = c
          hardwareVolume = c * 2
          nativeSetVolume(c * 2)
        }
      }
      volumeProvider = provider
      s.setPlaybackToRemote(provider)
    }

    /** Back to Android's own volume for music. */
    private fun local(s: MediaSession) {
      if (volumeProvider == null) return
      volumeProvider = null
      s.setPlaybackToLocal(AudioAttributes.Builder()
        .setUsage(AudioAttributes.USAGE_MEDIA)
        .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
        .build())
    }

    /** A new track. Starts the foreground service if it isn't running. */
    @JvmStatic fun update(ctx: Context, title: String, artist: String?, album: String?, durationMs: Long, cover: ByteArray?) = onMain {
      val b = MediaMetadata.Builder()
        .putString(MediaMetadata.METADATA_KEY_TITLE, title)
        .putLong(MediaMetadata.METADATA_KEY_DURATION, durationMs)
      artist?.let { b.putString(MediaMetadata.METADATA_KEY_ARTIST, it) }
      album?.let { b.putString(MediaMetadata.METADATA_KEY_ALBUM, it) }
      cover?.let { bytes ->
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size)?.let { b.putBitmap(MediaMetadata.METADATA_KEY_ALBUM_ART, it) }
      }
      metadata = b.build()
      session(ctx).setMetadata(metadata)
      if (!running) {
        val i = Intent(ctx, PlaybackService::class.java)
        if (Build.VERSION.SDK_INT >= 26) ctx.startForegroundService(i) else ctx.startService(i)
      } else {
        notifyNow(ctx)
      }
    }

    /** The cover of the track [update] gave without one, found since (its album's). Only the
     *  picture changes; one that comes after [clear] is dropped. */
    @JvmStatic fun cover(ctx: Context, cover: ByteArray) = onMain {
      val m = metadata ?: return@onMain
      val art = BitmapFactory.decodeByteArray(cover, 0, cover.size) ?: return@onMain
      metadata = MediaMetadata.Builder(m).putBitmap(MediaMetadata.METADATA_KEY_ALBUM_ART, art).build()
      session(ctx).setMetadata(metadata)
      if (running) notifyNow(ctx)
    }

    /** Rust (UsbAudio.streaming): a stream on our own USB driver started or stopped. */
    @JvmStatic fun usbStreaming(ctx: Context, on: Boolean) = onMain {
      usbStreams = if (on) usbStreams + 1 else maxOf(0, usbStreams - 1)
      syncWakeLock(ctx)
    }

    /**
     * Keep the CPU awake while our own USB driver plays: through AAudio the audio server holds a
     * wake lock for us, but with our driver nothing does, and with the screen off Android may let
     * the CPU sleep between our wake-ups (dropouts) or suspend altogether. Held only while a
     * stream on our driver runs and the playback isn't paused or finished (the queue thread
     * reports both through [progress]); let go on pause, stop, a stream error (it pauses),
     * [clear] and the service's end. Not on a timeout: it follows those events instead.
     */
    @SuppressLint("WakelockTimeout")
    private fun syncWakeLock(ctx: Context) {
      val want = playing && usbStreams > 0
      val held = wakeLock?.isHeld == true
      if (want && !held) {
        val lock = wakeLock ?: ctx.applicationContext.getSystemService(PowerManager::class.java)
          .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "BitSpring:usb-playback")
          .also { it.setReferenceCounted(false); wakeLock = it }
        lock.acquire()
        Log.i("BitSpring", "wake lock: held while our USB driver plays")
      } else if (!want && held) {
        wakeLock?.release()
        Log.i("BitSpring", "wake lock: let go")
      }
    }

    /** Position and play state; Android runs the clock on from here by itself. */
    @JvmStatic fun progress(ctx: Context, positionMs: Long, isPlaying: Boolean) = onMain {
      playing = isPlaying
      syncWakeLock(ctx)
      val actions = PlaybackState.ACTION_PLAY or PlaybackState.ACTION_PAUSE or PlaybackState.ACTION_PLAY_PAUSE or
        PlaybackState.ACTION_SKIP_TO_NEXT or PlaybackState.ACTION_SKIP_TO_PREVIOUS or PlaybackState.ACTION_SEEK_TO
      val state = PlaybackState.Builder()
        .setActions(actions)
        .setState(if (isPlaying) PlaybackState.STATE_PLAYING else PlaybackState.STATE_PAUSED, positionMs, if (isPlaying) 1f else 0f, SystemClock.elapsedRealtime())
        .build()
      session(ctx).setPlaybackState(state)
      if (running) notifyNow(ctx)
    }

    /** Nothing loaded: remove the notification and stop being a foreground service. */
    @JvmStatic fun clear(ctx: Context) = onMain {
      playing = false
      syncWakeLock(ctx)
      ctx.stopService(Intent(ctx, PlaybackService::class.java))
      session?.isActive = false
      session?.release()
      session = null
      volumeProvider = null
      metadata = null
    }

    private fun notifyNow(ctx: Context) {
      ctx.getSystemService(NotificationManager::class.java).notify(NOTIFICATION_ID, build(ctx))
    }

    private fun action(ctx: Context, icon: Int, title: String, action: String): Notification.Action {
      val pi = PendingIntent.getService(ctx, action.hashCode(), Intent(ctx, PlaybackService::class.java).setAction(action),
        PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
      return Notification.Action.Builder(android.graphics.drawable.Icon.createWithResource(ctx, icon), title, pi).build()
    }

    private fun build(ctx: Context): Notification {
      val nm = ctx.getSystemService(NotificationManager::class.java)
      // Created every time: for an existing channel this only renames it, so its name in
      // Settings follows the app's language.
      if (Build.VERSION.SDK_INT >= 26) {
        nm.createNotificationChannel(NotificationChannel(CHANNEL, ctx.getString(R.string.playback_channel), NotificationManager.IMPORTANCE_LOW))
      }
      val open = ctx.packageManager.getLaunchIntentForPackage(ctx.packageName)?.let {
        PendingIntent.getActivity(ctx, 0, it, PendingIntent.FLAG_IMMUTABLE)
      }
      val m = metadata
      val b = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(ctx, CHANNEL) else @Suppress("DEPRECATION") Notification.Builder(ctx)
      return b.setSmallIcon(android.R.drawable.ic_media_play)
        .setContentTitle(m?.getString(MediaMetadata.METADATA_KEY_TITLE) ?: "BitSpring")
        .setContentText(m?.getString(MediaMetadata.METADATA_KEY_ARTIST))
        .setLargeIcon(m?.getBitmap(MediaMetadata.METADATA_KEY_ALBUM_ART))
        .setContentIntent(open)
        .setOngoing(playing)
        .setVisibility(Notification.VISIBILITY_PUBLIC)
        .addAction(action(ctx, android.R.drawable.ic_media_previous, ctx.getString(R.string.action_prev), ACTION_PREV))
        .addAction(if (playing) action(ctx, android.R.drawable.ic_media_pause, ctx.getString(R.string.action_pause), ACTION_TOGGLE)
                   else action(ctx, android.R.drawable.ic_media_play, ctx.getString(R.string.action_play), ACTION_TOGGLE))
        .addAction(action(ctx, android.R.drawable.ic_media_next, ctx.getString(R.string.action_next), ACTION_NEXT))
        .setStyle(Notification.MediaStyle().setMediaSession(session(ctx).sessionToken).setShowActionsInCompactView(0, 1, 2))
        .build()
    }
  }

  override fun onBind(intent: Intent?): IBinder? = null

  override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
    when (intent?.action) {
      ACTION_TOGGLE -> nativeCommand(CMD_TOGGLE, 0.0)
      ACTION_NEXT -> nativeCommand(CMD_NEXT, 0.0)
      ACTION_PREV -> nativeCommand(CMD_PREV, 0.0)
    }
    if (!running) {
      running = true
      val n = build(this)
      if (Build.VERSION.SDK_INT >= 29) startForeground(NOTIFICATION_ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK)
      else startForeground(NOTIFICATION_ID, n)
    }
    return START_NOT_STICKY
  }

  override fun onDestroy() {
    running = false
    // (Normally let go already: clear() stops the service.)
    wakeLock?.let {
      if (it.isHeld) {
        it.release()
        Log.i("BitSpring", "wake lock: let go (service ended)")
      }
    }
    super.onDestroy()
  }
}
