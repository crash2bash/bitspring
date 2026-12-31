package dev.local.hifi

import android.annotation.SuppressLint
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ApplicationInfo
import android.content.pm.ServiceInfo
import android.graphics.BitmapFactory
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.media.MediaMetadata
import android.media.VolumeProvider
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.os.Process
import android.os.SystemClock
import android.os.VibrationAttributes
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import android.util.Log
import androidx.core.content.ContextCompat
import dev.local.hifi.core.AudioFocusRules
import dev.local.hifi.core.VolumeKeyHold
import dev.local.hifi.core.VolumeUndo

/**
 * Keeps BitSpring alive with the screen off (a foreground "media playback" service) and shows the
 * media notification / lock-screen player. All audio is in Rust; this only mirrors what Rust
 * tells it (update / progress / clear) and sends button presses back (nativeCommand). While our
 * own USB driver plays on a DAC, the volume keys and the system's volume panel drive its volume
 * through the session (hardwareVolume / nativeSetVolume): the DAC's own where it has one, else
 * the player's software volume. Otherwise, while music plays with the screen off and long presses
 * of the volume keys skip tracks (Settings → Playback, on by default), the session takes the keys
 * too, for Android's own media volume ([StreamVolume]): a short press steps it as Android would, a
 * long one skips. With the screen on the keys are Android's, as with no app: a remote volume shows
 * in the volume panel as a cast slider and in the media controls as "Other device".
 *
 * The session ends with the user's leaving, as people expect of a music player: swiping the app
 * away from Recents while nothing is heard (paused, finished, nothing loaded) stops playback and
 * takes the controls away ([onTaskRemoved], [AppCore.taskRemoved]); while music plays it goes on,
 * with the controls, until it stops for good.
 *
 * Android's audio focus is kept here too ([AudioFocusRules]): a call or another app's sound
 * pauses the music, a USB DAC our driver holds goes back to Android at once (so the ringtone and
 * the call can be heard on it), and after a call the music goes on where it stopped.
 */
class PlaybackService : Service() {
  companion object {
    private const val CHANNEL = "playback"
    private const val NOTIFICATION_ID = 1
    private const val ACTION_TOGGLE = "dev.local.hifi.TOGGLE"
    private const val ACTION_NEXT = "dev.local.hifi.NEXT"
    private const val ACTION_PREV = "dev.local.hifi.PREV"

    // Commands for Rust (android_media.rs); the home-screen player's keys send them too (PlayerWidget).
    private const val CMD_TOGGLE = 0
    internal const val CMD_PLAY = 1
    internal const val CMD_PAUSE = 2
    internal const val CMD_NEXT = 3
    internal const val CMD_PREV = 4
    private const val CMD_SEEK = 5
    /** The previous queue entry however far into the track (a long press of the volume down
     *  key; CMD_PREV restarts a track past its first 3 s, as the button does). */
    private const val CMD_PREV_ENTRY = 6
    /** Pause and give the output back to Android at once: another app is to be heard. */
    private const val CMD_YIELD = 7
    /** That app is done: what was paused for it plays on (where it is gone, nothing starts). */
    private const val CMD_RESUME = 8

    @JvmStatic external fun nativeCommand(cmd: Int, arg: Double)
    /** The volume keys or the system's volume panel set the volume of what our USB driver
     *  plays: the DAC's own, or the player's (android_out.rs). */
    @JvmStatic external fun nativeSetVolume(percent: Int)

    /** Steps of the volume the keys move through: 2 % each, about 1.2 dB of the 60 dB the
     *  percent scale covers. */
    private const val VOLUME_STEPS = 50
    /** [hardwareVolume] from Rust: no volume of ours (Android's own has the keys). */
    private const val VOLUME_NONE = -1
    /** [hardwareVolume] from Rust, [dacLevel]: full level that can't be changed (DSD as DoP to
     *  a DAC with no volume of its own: the bits can't be scaled; or a DAC the listener wants at
     *  full volume, "Fixed volume" in the output sheet). The session keeps the keys
     *  and stays at full: Android's own volume, which would get them otherwise, doesn't reach
     *  the DAC either. */
    private const val VOLUME_FIXED = -2
    /** A DAC's volume going away waits this long before the keys go back to Android's own
     *  volume: between two tracks it goes and comes straight back. */
    private const val LOCAL_AFTER_MS = 1500L
    /** The wake lock is let go this long after our USB stream stops or the music pauses: a
     *  track that can't join on to the one before (a lossy one with the lossy enhancers on,
     *  another rate) stops the stream and starts a new one, and in between, with the screen
     *  off, Android would put the CPU to sleep until something woke it (seconds to a minute
     *  of silence on a 4PDA tester's Redmi). Opening the next track can take a few seconds on
     *  a slow phone and card. */
    private const val WAKE_RELEASE_AFTER_MS = 10_000L

    /** Music, as the session and the route of Android's media volume see it. */
    private val MEDIA: AudioAttributes = AudioAttributes.Builder()
      .setUsage(AudioAttributes.USAGE_MEDIA)
      .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
      .build()

    private var session: MediaSession? = null
    private var metadata: MediaMetadata? = null
    private var playing = false
    /** The service while it runs (from its start to [onDestroy]): the one whose notification
     *  [progress] and [update] refresh. Per instance, not a flag: a session ended and a new one
     *  started at once make a new instance before the old one's [onDestroy] has run. */
    private var running: PlaybackService? = null
    /**
     * A session is on: a track was announced ([update]) and nothing has ended it since ([clear]
     * from Rust, [end] from the app). Without one, what Rust sends that only follows a session
     * ([progress], [hardwareVolume]) leaves the media session alone: the queue thread reads the
     * player, then a `stop` on another thread clears the session, then the queue thread's report
     * of what it read is posted here. Made into a session, it would bring the lock-screen
     * controls back with nothing behind them.
     */
    private var live = false
    /** A session is on ([live]); main thread. */
    internal val isLive: Boolean get() = live
    /**
     * Music started now, with the app out of sight and nothing the user touched, would keep
     * its foreground service: a session is on and its service still foreground. Android takes
     * the foreground away from a session paused for 10 minutes and then stops the service
     * (see [playing]), and from Android 12 nothing in the background may bring it back.
     */
    internal val keepsPlayingUnseen: Boolean
      get() = live && (Build.VERSION.SDK_INT < 31 || running?.foregroundServiceType?.let { it != 0 } == true)
    /** [update] asked for the service and it hasn't started yet (see [onStartCommand]). */
    private var starting = false
    /**
     * The home-screen player's Play with no session on started the service ahead of its track
     * ([prepare]): it stays up, foreground, until the track comes ([update]), there turns out to
     * be nothing to play ([unprepare]), the start is over without one ([opened]: it failed) or
     * the session ends ([teardown]). Without it a slow start (a network track Rust copies
     * first) would come after the tap's leave to start a foreground service, and meanwhile
     * Android freezes a process that has nothing in the foreground.
     */
    private var preparing = false
    private var giveUp: Runnable? = null
    /** Only if the start never reports back: a healthy one, however slow, ends in [opened]. */
    private const val PREPARE_MS = 180_000L
    /** After [opened], for the track's own [update] (posted here by then, normally). */
    private const val AFTER_OPEN_MS = 5_000L
    private val main = Handler(Looper.getMainLooper())
    /** Streams on our own USB driver running now (usually 0 or 1; counted, so the start of
     *  one and the stop of another can come in either order). */
    private var usbStreams = 0
    private var wakeLock: PowerManager.WakeLock? = null
    /** Our USB driver plays and has a volume for the keys (the DAC's own, or the player's).
     *  Only Rust says so ([hardwareVolume]); the keys and the panel only move [dacLevel], so a
     *  step while the keys still sit on a DAC that went away ([LOCAL_AFTER_MS]) can't bring
     *  it back. */
    private var dacOn = false
    /** That volume in percent, or [VOLUME_FIXED]. Kept here so a session made later (the session
     *  is made lazily, released in [clear]) gets it too. */
    private var dacLevel = 0
    /** Counts the DAC volumes that came (from none): the undo of a long press is for the one
     *  it was made on (see [VolumeUndo]). */
    private var dacGen = 0
    /** Counts the changes of the devices Android's streams play on (STREAM_DEVICES_CHANGED): with
     *  [StreamVolume], part of the route a long press's undo checks. */
    private var routeChanges = 0
    /** The session's remote volume while it has one: [DacVolume] or [StreamVolume]. */
    private var volumeProvider: VolumeProvider? = null
    /** The application, once a session was made (the volume keys' providers and timer use it). */
    private var app: Context? = null
    /** Who has the keys again, a while after a DAC's volume went away or the music paused. */
    private val toLocal = Runnable { app?.let { syncVolume(it) } }

    /** Settings → Playback: a long press of a volume key skips (AppCore keeps it current). */
    private var volumeSkip = true
    private val hold = VolumeKeyHold()
    /** Takes back the step the press being held made, once it turns out long. */
    private var undoStep: (() -> Unit)? = null
    /** The provider that got the press being held: its release skips only if the keys are
     *  still there. */
    private var holdProvider: VolumeProvider? = null
    /** A press held with the screen off sends nothing more until its release: a timer tells
     *  when it has been held long enough (a tick to feel; the skip waits for the release). */
    private val holdCheck = Runnable { held(hold.tick(SystemClock.uptimeMillis())) }
    /** Keeps [StreamVolume] at Android's media volume as it changes elsewhere. */
    private var volumeWatch: BroadcastReceiver? = null
    /** The screen is on (long presses skip only while it is off). */
    private var screenOn = true
    private var screenWatch: BroadcastReceiver? = null

    /** Rust calls in from its own threads; MediaSession and notifications live on the main one. */
    private fun onMain(block: () -> Unit) {
      if (Looper.myLooper() == Looper.getMainLooper()) block() else main.post(block)
    }

    private fun session(ctx: Context): MediaSession {
      session?.let { return it }
      val s = MediaSession(ctx.applicationContext, "BitSpring")
      s.setCallback(object : MediaSession.Callback() {
        override fun onPlay() = nativeCommand(CMD_PLAY, 0.0)
        override fun onPause() {
          staysPaused()
          nativeCommand(CMD_PAUSE, 0.0)
        }
        override fun onSkipToNext() = nativeCommand(CMD_NEXT, 0.0)
        override fun onSkipToPrevious() = nativeCommand(CMD_PREV, 0.0)
        override fun onSeekTo(pos: Long) = nativeCommand(CMD_SEEK, pos / 1000.0)
      })
      s.isActive = true
      session = s
      app = ctx.applicationContext
      watchScreen(ctx)
      syncVolume(ctx)
      return s
    }

    /** The screen going off and on moves the keys to the session and back (see [syncVolume]). */
    private fun watchScreen(ctx: Context) {
      if (screenWatch != null) return
      val app = ctx.applicationContext
      screenOn = app.getSystemService(PowerManager::class.java).isInteractive
      val r = object : BroadcastReceiver() {
        override fun onReceive(c: Context?, i: Intent?) {
          val on = i?.action == Intent.ACTION_SCREEN_ON
          if (on == screenOn) return
          screenOn = on
          forgetPress()
          syncVolume(app)
        }
      }
      val filter = IntentFilter().apply {
        addAction(Intent.ACTION_SCREEN_ON)
        addAction(Intent.ACTION_SCREEN_OFF)
      }
      ContextCompat.registerReceiver(app, r, filter, ContextCompat.RECEIVER_NOT_EXPORTED)
      screenWatch = r
    }

    /** Long presses skip now: switched on, the screen off, and music playing (not paused or
     *  stopped: then a long press is only the step it made, also with a DAC's volume). */
    private val skipping get() = volumeSkip && !screenOn && playing

    /** AppCore: Settings' "Skip tracks with volume keys" (on unless switched off). */
    @JvmStatic fun volumeSkip(ctx: Context, on: Boolean) = onMain {
      if (volumeSkip == on) return@onMain
      volumeSkip = on
      Log.i("BitSpring", "volume keys: long press skips ${if (on) "on" else "off"}")
      if (session != null) syncVolume(ctx)
    }

    /**
     * Who has the volume keys: the volume of what our USB driver plays while it plays ([DacVolume]);
     * else, while music plays with the screen off and long presses skip, Android's media volume
     * through the session ([StreamVolume]); else Android itself, as with no app (the screen on,
     * paused, or the switch off). (While paused the session isn't the one Android gives the keys
     * to anyway: it gives them to a session that plays.)
     */
    private fun syncVolume(ctx: Context) {
      val s = session ?: return
      main.removeCallbacks(toLocal)
      when {
        dacOn -> remote(s)
        skipping -> streamVolume(ctx, s)
        else -> local(s)
      }
    }

    /** Rust (UsbAudio.hardwareVolume): the volume of what our USB driver plays now, in percent,
     *  [VOLUME_FIXED] when it can't be changed, or [VOLUME_NONE] when there is none. A change
     *  Rust reports (the app's own slider) only moves what the session shows. */
    @JvmStatic fun hardwareVolume(ctx: Context, percent: Int) = onMain {
      main.removeCallbacks(toLocal)
      app = ctx.applicationContext
      if (percent < 0 && percent != VOLUME_FIXED) {
        dacOn = false
        // (The keys stay on the DAC's provider a while, but it takes nothing more: a press made
        // on it ends here, its release lost.)
        if (volumeProvider is DacVolume) forgetPress()
        main.postDelayed(toLocal, LOCAL_AFTER_MS)
      } else {
        if (!dacOn) dacGen++
        dacOn = true
        dacLevel = if (percent == VOLUME_FIXED) VOLUME_FIXED else percent.coerceAtMost(100)
        // (A track's stream starts before Rust announces the track: the session made then
        // takes the volume over, see [session].)
        if (live) remote(session(ctx))
      }
    }

    /** The keys and the volume panel drive the volume of what our driver plays: a remote volume
     *  on the session (works with the screen off and the app in the background too). When it
     *  can't be changed it stays at full level whatever is pressed. (Not a
     *  VOLUME_CONTROL_FIXED provider: with one, Android 17 hands the keys to its own media
     *  volume, which moves, unheard, for the phone's speaker later.) */
    private fun remote(s: MediaSession) {
      val step = if (dacLevel == VOLUME_FIXED) VOLUME_STEPS else (dacLevel + 1) / 2
      (volumeProvider as? DacVolume)?.let {
        it.currentVolume = step
        return
      }
      stopWatchingVolume()
      // (A press begun on Android's media volume ends there: its release does nothing here.)
      forgetPress()
      val provider = DacVolume(step)
      volumeProvider = provider
      s.setPlaybackToRemote(provider)
    }

    /** The volume of what our USB driver plays, in [VOLUME_STEPS] steps (see [remote]). Long
     *  presses skip here too, with the screen off: the step a press made goes back to where it
     *  was. With the screen on a key held steps on at its repeat rate, as before. */
    private class DacVolume(step: Int) : VolumeProvider(VOLUME_CONTROL_ABSOLUTE, VOLUME_STEPS, step) {
      /** The keys and the panel still reach this DAC: the session's provider (not one replaced,
       *  whose late steps go nowhere) and Rust hasn't said the DAC's volume went away. */
      private val current get() = volumeProvider === this && dacOn

      override fun onSetVolumeTo(volume: Int) = set(volume)
      override fun onAdjustVolume(direction: Int) {
        if (!current) {
          Log.i("BitSpring", "volume step $direction for a DAC volume no longer there: ignored")
          return
        }
        if (!skipping || !fromKeys(direction)) {
          // (Raise and lower only; a remote session gets no mute from Android.)
          if (direction == 1 || direction == -1) set(currentVolume + direction)
          return
        }
        var press: VolumeUndo? = null
        volumeKey(direction, this, apply = {
          val before = currentVolume
          set(currentVolume + it)
          press = VolumeUndo(dacGen, before, currentVolume)
        }, undo = {
          val to = press?.target(dacGen, currentVolume)
          if (to != null) set(to)
          else Log.i("BitSpring", "volume key: the DAC's volume moved during the press (now $currentVolume): left as it is")
        })
      }
      fun set(v: Int) {
        if (!current) {
          // (Said again, so the panel shows the level that stays.)
          currentVolume = currentVolume
          return
        }
        if (dacLevel == VOLUME_FIXED) {
          // (Said again, so a panel dragged down goes back to full.)
          currentVolume = VOLUME_STEPS
          return
        }
        val c = v.coerceIn(0, VOLUME_STEPS)
        currentVolume = c
        dacLevel = c * 2
        nativeSetVolume(c * 2)
      }
    }

    /** The keys go to the session for Android's media volume, so a long press can skip. */
    private fun streamVolume(ctx: Context, s: MediaSession) {
      if (volumeProvider is StreamVolume) return
      forgetPress()
      val audio = ctx.applicationContext.getSystemService(AudioManager::class.java)
      val power = ctx.applicationContext.getSystemService(PowerManager::class.java)
      val provider = StreamVolume(audio, power)
      volumeProvider = provider
      s.setPlaybackToRemote(provider)
      watchVolume(ctx)
      Log.i("BitSpring", "volume keys: on the session (media volume ${provider.currentVolume} of ${provider.maxVolume})")
    }

    /**
     * Android's media volume (STREAM_MUSIC) as the session's remote volume: the same steps and
     * level, so the volume panel shows what Android's own would. A press steps it as Android does
     * with no app (one step of the music stream, the panel shown when the screen is on, as
     * MediaSessionService asks for a key: FLAG_SHOW_UI then, nothing with the screen off); a long
     * one puts it back and skips. The panel's slider sets it.
     */
    private class StreamVolume(private val audio: AudioManager, private val power: PowerManager) :
      VolumeProvider(VOLUME_CONTROL_ABSOLUTE, audio.getStreamMaxVolume(AudioManager.STREAM_MUSIC), audio.getStreamVolume(AudioManager.STREAM_MUSIC)) {
      override fun onSetVolumeTo(volume: Int) {
        audio.setStreamVolume(AudioManager.STREAM_MUSIC, volume.coerceIn(0, maxVolume), 0)
        sync()
      }
      override fun onAdjustVolume(direction: Int) {
        if (!skipping || !fromKeys(direction)) {
          if (direction == 1 || direction == -1) step(direction)
          return
        }
        var press: VolumeUndo? = null
        volumeKey(direction, this, apply = {
          val route = route()
          val before = level()
          step(it)
          press = VolumeUndo(route, before, level())
        }, undo = {
          val to = press?.target(route(), level())
          if (to != null) {
            audio.setStreamVolume(AudioManager.STREAM_MUSIC, to, 0)
            sync()
          } else {
            Log.i("BitSpring", "volume key: media volume or its output changed during the press (now ${level()}): left as it is")
          }
        })
      }
      private fun level() = audio.getStreamVolume(AudioManager.STREAM_MUSIC)
      /** Where music plays now: the output devices (Android 13 on), and how many times the
       *  streams' devices changed (any version; its broadcast may come a little late). */
      private fun route(): Any {
        val devices = if (Build.VERSION.SDK_INT >= 33) {
          runCatching { audio.getAudioDevicesForAttributes(MEDIA).map { it.id } }.getOrNull()
        } else null
        return devices to routeChanges
      }
      private fun step(direction: Int) {
        val flags = if (power.isInteractive) AudioManager.FLAG_SHOW_UI else 0
        audio.adjustStreamVolume(AudioManager.STREAM_MUSIC, if (direction > 0) AudioManager.ADJUST_RAISE else AudioManager.ADJUST_LOWER, flags)
        sync()
      }
      fun sync() {
        val v = audio.getStreamVolume(AudioManager.STREAM_MUSIC)
        if (currentVolume != v) currentVolume = v
      }
    }

    /** Android's media volume changed (the keys, the panel, Settings, another output): the
     *  session's remote volume follows. */
    private fun watchVolume(ctx: Context) {
      if (volumeWatch != null) return
      val r = object : BroadcastReceiver() {
        override fun onReceive(c: Context?, i: Intent?) {
          if (i?.action == "android.media.STREAM_DEVICES_CHANGED_ACTION") routeChanges++
          (volumeProvider as? StreamVolume)?.sync()
        }
      }
      val filter = IntentFilter().apply {
        addAction("android.media.VOLUME_CHANGED_ACTION")
        addAction("android.media.STREAM_DEVICES_CHANGED_ACTION")
      }
      ContextCompat.registerReceiver(ctx.applicationContext, r, filter, ContextCompat.RECEIVER_NOT_EXPORTED)
      volumeWatch = r
    }

    private fun stopWatchingVolume() {
      val r = volumeWatch ?: return
      volumeWatch = null
      app?.let { runCatching { it.unregisterReceiver(r) } }
    }

    /**
     * Whether a step comes from a volume key, by who sent it (asked inside a provider's
     * onAdjustVolume: MediaSession runs it from its callback handler, which keeps the caller for
     * getCurrentControllerInfo, Android 9 on). A key reaches the session from the system:
     * MediaSessionService dispatches it for the window manager (or for our window, "as system
     * service"), and MediaSessionRecord reports it as SYSTEM_UID; with the screen off the system
     * UI may be the one passing it on (on the Nothing Phone, from the dozing lock screen:
     * com.android.systemui, its own uid). So a step from the system or a system app counts as a
     * key's. A media controller's adjustVolume (a watch, another app) comes under that app's own
     * uid: a plain step, never part of a long press, and it sends no release. Should Android not
     * say who it was, the step counts as a key's: a lone ±1 still can't skip, as only a release
     * does (see [VolumeKeyHold]).
     */
    private fun fromKeys(direction: Int): Boolean {
      val caller = try {
        session?.currentControllerInfo
      } catch (e: IllegalStateException) {
        null
      } ?: return true
      if (caller.uid == Process.SYSTEM_UID || isSystemApp(caller.packageName)) return true
      Log.i("BitSpring", "volume step $direction from ${caller.packageName} (a controller, not a key): one step, no skip")
      return false
    }

    /** Whether [pkg] came with the phone (the system UI, the phone's own apps), not installed. */
    private fun isSystemApp(pkg: String): Boolean {
      // (By name first: Android 11 on may hide other apps' package info from us.)
      if (pkg == "com.android.systemui") return true
      val ctx = app ?: return false
      val info = runCatching { ctx.packageManager.getApplicationInfo(pkg, 0) }.getOrNull() ?: return false
      return info.flags and (ApplicationInfo.FLAG_SYSTEM or ApplicationInfo.FLAG_UPDATED_SYSTEM_APP) != 0
    }

    /**
     * A step the session got for a volume key ([direction]: +1 or -1 pressed, 0 released; repeats
     * of a key held in between, where a phone sends them) on [provider], with long presses
     * skipping. A press's first step goes through [apply] at once, so a short press is as quick
     * as without the app. Held [VolumeKeyHold.LONG_MS] the phone ticks; on its release the step
     * is taken back by [undo] and the track skips, once, if the music still plays and the keys
     * are still on [provider] (a pause, a stop, a new track or the keys moving forget the press).
     */
    private fun volumeKey(direction: Int, provider: VolumeProvider, apply: (Int) -> Unit, undo: () -> Unit) {
      // (Each step as it comes: whether a held key repeats on a given phone shows here.)
      Log.d("BitSpring", "volume step $direction")
      val out = hold.adjust(direction, SystemClock.uptimeMillis())
      if (out is VolumeKeyHold.Out.Step) {
        apply(out.direction)
        undoStep = undo
        holdProvider = provider
        main.removeCallbacks(holdCheck)
        hold.dueAt()?.let { main.postAtTime(holdCheck, it) }
      }
      held(out)
    }

    /** A long press may skip now: still skipping, on the provider that got the press. */
    private val holdLive get() = skipping && volumeProvider != null && volumeProvider === holdProvider

    private fun held(out: VolumeKeyHold.Out) {
      when (out) {
        is VolumeKeyHold.Out.Step -> Log.i("BitSpring", "volume key ${dir(out.direction)}: pressed, one step (now ${volumeProvider?.currentVolume})")
        is VolumeKeyHold.Out.Held -> {
          if (!holdLive) {
            forgetPress()
            return
          }
          // (Feedback only: the skip comes with the release.)
          app?.let { buzz(it) }
          Log.i("BitSpring", "volume key ${dir(out.direction)}: held ${VolumeKeyHold.LONG_MS} ms, skips on release")
        }
        is VolumeKeyHold.Out.Released -> {
          main.removeCallbacks(holdCheck)
          undoStep = null
          holdProvider = null
          Log.i("BitSpring", "volume key ${dir(out.direction)}: released after ${out.heldMs} ms (short: the step stays)")
        }
        is VolumeKeyHold.Out.Skip -> {
          main.removeCallbacks(holdCheck)
          val undo = undoStep
          val live = holdLive
          undoStep = null
          holdProvider = null
          if (!live) {
            Log.i("BitSpring", "volume key ${dir(out.direction)}: released after ${out.heldMs} ms, but the music no longer plays here: no skip")
            return
          }
          undo?.invoke()
          val next = out.direction > 0
          Log.i("BitSpring", "volume key ${dir(out.direction)}: released after ${out.heldMs} ms, step taken back (now ${volumeProvider?.currentVolume}), ${if (next) "next" else "previous"} track")
          // (Down: the previous entry, also past a track's first 3 s, where the button's
          // previous only starts the track over.)
          nativeCommand(if (next) CMD_NEXT else CMD_PREV_ENTRY, 0.0)
        }
        VolumeKeyHold.Out.None -> {}
      }
    }

    private fun dir(direction: Int) = if (direction > 0) "up" else "down"

    /** A short tick when a press has been held long enough to skip on its release: with the
     *  screen off it is all that tells the hand it can let go. */
    private fun buzz(ctx: Context) {
      try {
        val v = if (Build.VERSION.SDK_INT >= 31) ctx.getSystemService(VibratorManager::class.java)?.defaultVibrator
          else @Suppress("DEPRECATION") ctx.getSystemService(Vibrator::class.java)
        if (v == null || !v.hasVibrator()) return
        val effect = if (Build.VERSION.SDK_INT >= 29) VibrationEffect.createPredefined(VibrationEffect.EFFECT_CLICK)
          else VibrationEffect.createOneShot(25, VibrationEffect.DEFAULT_AMPLITUDE)
        // (A hardware key's feedback: it follows the phone's setting for that, not touch's.)
        if (Build.VERSION.SDK_INT >= 33) v.vibrate(effect, VibrationAttributes.createForUsage(VibrationAttributes.USAGE_HARDWARE_FEEDBACK))
        else v.vibrate(effect)
      } catch (e: RuntimeException) {
        Log.w("BitSpring", "no tick: $e")
      }
    }

    /** Back to Android's own volume for music. */
    private fun local(s: MediaSession) {
      if (volumeProvider == null) return
      volumeProvider = null
      stopWatchingVolume()
      forgetPress()
      s.setPlaybackToLocal(MEDIA)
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
      live = true
      stopPreparing()
      // (A track that came while a key was held, by itself or by another hand: the release of
      // that press doesn't skip it too.)
      forgetPress()
      session(ctx).setMetadata(metadata)
      showOnWidgets(ctx)
      if (running == null && !starting) startService(ctx) else notifyNow(ctx)
    }

    /** The service, foreground with the notification ([onStartCommand]), for a session that has
     *  none: a new track's, or music playing again after Android stopped it (see [progress]). */
    private fun startService(ctx: Context) {
      val i = Intent(ctx, PlaybackService::class.java)
      try {
        if (Build.VERSION.SDK_INT >= 26) ctx.startForegroundService(i) else ctx.startService(i)
        starting = true
      } catch (e: IllegalStateException) {
        // Android 12+ refuses a foreground service started from the background, unless a
        // media key, the notification, the lock screen or a widget asked: a track started from
        // the phone remote or the local API after the session had ended. It plays on, without
        // the notification, rather than bring the app down.
        Log.w("BitSpring", "playback service not started: ${e.message}")
      }
    }

    /**
     * PlayerWidget: Play on a session that is on. Android takes the foreground away from a
     * session paused for 10 minutes, and a minute later stops the service; the music this Play
     * starts again would play without it, and the process be frozen within seconds. Foreground
     * again now, while the tap lets it.
     */
    @JvmStatic fun playing(ctx: Context) = onMain {
      if (live) backToForeground(ctx)
    }

    /** The service foreground with the notification: started anew if Android stopped it, or
     *  promoted again if it only took the foreground away (see [playing]). */
    private fun backToForeground(ctx: Context) {
      val s = running
      if (s == null) {
        if (!starting) startService(ctx)
        return
      }
      if (Build.VERSION.SDK_INT < 29 || s.foregroundServiceType != 0) return
      try {
        s.startForeground(NOTIFICATION_ID, build(ctx), ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK)
      } catch (e: IllegalStateException) {
        Log.w("BitSpring", "playback service not foreground again: ${e.message}")
      }
    }

    /** PlayerWidget: Play with no session on, now, while the tap lets a foreground service start
     *  (see [preparing]). The notification shows the app until the track comes. */
    @JvmStatic fun prepare(ctx: Context) = onMain {
      if (live || running != null || starting) return@onMain
      try {
        ctx.startForegroundService(Intent(ctx, PlaybackService::class.java))
      } catch (e: IllegalStateException) {
        // (Refused after all: the track's own update tries again, as without the widget.)
        Log.w("BitSpring", "playback service not started ahead of the widget's track: ${e.message}")
        return@onMain
      }
      starting = true
      preparing = true
      giveUpIn(ctx, PREPARE_MS)
    }

    /** PlayerWidget: the start [prepare] waited for is over, a track playing or not. Without a
     *  track by now ([update]) it failed, and the service goes ([AFTER_OPEN_MS]). */
    @JvmStatic fun opened(ctx: Context) = onMain {
      if (preparing) giveUpIn(ctx, AFTER_OPEN_MS)
    }

    private fun giveUpIn(ctx: Context, ms: Long) {
      val app = ctx.applicationContext
      giveUp?.let(main::removeCallbacks)
      giveUp = Runnable { unprepare(app) }.also { main.postDelayed(it, ms) }
    }

    /** PlayerWidget (nothing to resume), [opened] or [PREPARE_MS]: the track [prepare] started
     *  the service for won't come. The service goes, unless a session came meanwhile. */
    @JvmStatic fun unprepare(ctx: Context) = onMain {
      if (!preparing) return@onMain
      stopPreparing()
      if (live) return@onMain
      Log.i("BitSpring", "widget: no track came, the playback service goes")
      // (One still starting is stopped by its onStartCommand, once it is foreground as owed.)
      if (!starting) ctx.stopService(Intent(ctx, PlaybackService::class.java))
      running = null
    }

    private fun stopPreparing() {
      preparing = false
      giveUp?.let(main::removeCallbacks)
      giveUp = null
    }

    /**
     * The cover of the track [update] gave without one, found since (its album's, as the app
     * shows it). Only the picture changes: the track, its position and a key held stay as they
     * are. One that comes after the session ended ([live]) is dropped.
     */
    @JvmStatic fun cover(ctx: Context, cover: ByteArray) = onMain {
      val m = metadata
      if (!live || m == null) return@onMain
      val art = BitmapFactory.decodeByteArray(cover, 0, cover.size) ?: return@onMain
      metadata = MediaMetadata.Builder(m).putBitmap(MediaMetadata.METADATA_KEY_ALBUM_ART, art).build()
      session(ctx).setMetadata(metadata)
      if (running != null) notifyNow(ctx)
      showOnWidgets(ctx)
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
     * reports both through [progress]); let go [WAKE_RELEASE_AFTER_MS] after a pause, a stop or
     * a stream error (it pauses), at once on [clear], [end] and the service's end (`now`). Not
     * on a timeout while it plays: it follows those events instead.
     */
    @SuppressLint("WakelockTimeout")
    private fun syncWakeLock(ctx: Context, now: Boolean = false) {
      val want = playing && usbStreams > 0
      val held = wakeLock?.isHeld == true
      if (want) {
        // Back before the delayed release ran (the next track's stream): kept, never let go.
        main.removeCallbacks(releaseWakeLock)
        if (!held) {
          val lock = wakeLock ?: ctx.applicationContext.getSystemService(PowerManager::class.java)
            .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "BitSpring:usb-playback")
            .also { it.setReferenceCounted(false); wakeLock = it }
          lock.acquire()
          Log.i("BitSpring", "wake lock: held while our USB driver plays")
        }
      } else if (held) {
        main.removeCallbacks(releaseWakeLock)
        // (While it waits the lock is still held, so the delay itself runs: uptime goes on.)
        if (now) releaseWakeLock.run() else main.postDelayed(releaseWakeLock, WAKE_RELEASE_AFTER_MS)
      }
    }

    /** Let the wake lock go, unless our USB driver plays again by now (see [syncWakeLock]). */
    private val releaseWakeLock = Runnable {
      if (playing && usbStreams > 0) return@Runnable
      if (wakeLock?.isHeld == true) {
        wakeLock?.release()
        Log.i("BitSpring", "wake lock: let go")
      }
    }

    /** (Asked from Rust's threads too, [mayPlay]: used only in [follow] and under its lock.
     *  Nothing done under it waits for Rust.) */
    private val focus = AudioFocusRules()
    /** What plays is on a network player, which the phone only steers ([progress]): a call on the
     *  phone doesn't pause the living room. */
    private var onNetwork = false
    private var focusRequest: AudioFocusRequest? = null
    /** How long music that has the focus may take to be heard, at a start or after a call (its
     *  DAC taken again, its file opened from a network folder). */
    private const val START_MS = 30_000L
    /** Runs [START_MS] after the last such start: each has the whole time to itself. */
    private var startTimer: Runnable? = null

    /**
     * Rust, on its own thread, before music starts on an output of this phone: true if it may.
     * False during a call: it stays paused, and starts by itself after it ([AudioFocusRules]).
     * Asked before the start rather than on its report: a DAC our driver took for a moment
     * would be gone from the call.
     */
    @JvmStatic fun mayPlay(ctx: Context): Boolean = synchronized(focus) {
      follow(ctx) { asks() }
      !focus.waits
    }

    /** Let the audio focus go as the music stops being heard on this phone (and ask for it, where
     *  the start didn't: [mayPlay]). */
    private fun syncFocus(ctx: Context) = follow(ctx) { sounds(live && playing && !onNetwork) }

    /** Tell [focus] what happened, and do what it answers. */
    private fun follow(ctx: Context, event: AudioFocusRules.() -> AudioFocusRules.Do): Unit = synchronized(focus) {
      val app = ctx.applicationContext
      val audio = app.getSystemService(AudioManager::class.java)
      val before = focus.starting
      val what = focus.event()
      if (focus.starting != before) {
        startTimer?.let(main::removeCallbacks)
        startTimer = if (focus.starting) Runnable { follow(app) { startTimedOut() } }.also { main.postDelayed(it, START_MS) } else null
      }
      when (what) {
        AudioFocusRules.Do.Nothing -> {}
        AudioFocusRules.Do.Request -> {
          val request = focusRequest ?: AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
            .setAudioAttributes(MEDIA)
            // Music started during a call waits for its end.
            .setAcceptsDelayedFocusGain(true)
            .setOnAudioFocusChangeListener({ change ->
              Log.i("BitSpring", "audio focus: $change")
              follow(app) { changed(change) }
            }, main)
            .build().also { focusRequest = it }
          val result = audio.requestAudioFocus(request)
          if (result != AudioManager.AUDIOFOCUS_REQUEST_GRANTED) Log.i("BitSpring", "audio focus: asked, answer $result")
          follow(app) { answered(result) }
        }
        AudioFocusRules.Do.Abandon -> focusRequest?.let { audio.abandonAudioFocusRequest(it) }
        AudioFocusRules.Do.Yield -> nativeCommand(CMD_YIELD, 0.0)
        // (After more than 10 minutes Android has taken the service's foreground away, and music
        // started now with no screen up would be frozen or muted within seconds: it stays paused.)
        AudioFocusRules.Do.Resume ->
          if (keepsPlayingUnseen || (app as? App)?.let { it.isStarted && it.core.player.onScreen } == true) {
            nativeCommand(CMD_RESUME, 0.0)
          } else {
            Log.i("BitSpring", "audio focus: back after a long while, the music stays paused")
            follow(app) { ended() }
          }
      }
    }

    /** What is paused for a call or another app stays paused after it: the listener paused it, or
     *  its output went (AppCore). */
    internal fun staysPaused() {
      app?.let { ctx -> follow(ctx) { staysPaused() } }
    }

    /** The sleep timer has ended the music (Rust, on its own thread): the focus goes back at
     *  once. The pause itself is reported later, and until then a call would count as having
     *  interrupted music, and start it again at its end. */
    @JvmStatic fun fellAsleep() {
      app?.let { ctx -> follow(ctx) { ended() } }
    }

    /** Position and play state; Android runs the clock on from here by itself. [network]: a
     *  network player plays it. */
    @JvmStatic fun progress(ctx: Context, positionMs: Long, isPlaying: Boolean, network: Boolean) = onMain {
      // (A report from before the session ended, see [live].)
      if (!live) return@onMain
      playing = isPlaying
      if (network != onNetwork) {
        onNetwork = network
        // (The end of a call doesn't start the network player for what was paused here.)
        if (network) follow(ctx) { ended() }
      }
      // (A long press held while the music paused or stopped doesn't skip on its release.)
      if (!isPlaying) forgetPress()
      syncWakeLock(ctx)
      val actions = PlaybackState.ACTION_PLAY or PlaybackState.ACTION_PAUSE or PlaybackState.ACTION_PLAY_PAUSE or
        PlaybackState.ACTION_SKIP_TO_NEXT or PlaybackState.ACTION_SKIP_TO_PREVIOUS or PlaybackState.ACTION_SEEK_TO
      val state = PlaybackState.Builder()
        .setActions(actions)
        .setState(if (isPlaying) PlaybackState.STATE_PLAYING else PlaybackState.STATE_PAUSED, positionMs, if (isPlaying) 1f else 0f, SystemClock.elapsedRealtime())
        .build()
      session(ctx).setPlaybackState(state)
      // Android's media volume goes to the session while music plays with the screen off (long
      // presses skip; [watchScreen] moves it on the screen's going off and on), back
      // to Android a while after it stops: not between two tracks. (Not while a DAC's volume
      // is on the session, or on its way off it: [hardwareVolume] and [toLocal] see to that.)
      if (!dacOn && volumeProvider !is DacVolume) {
        if (isPlaying) syncVolume(ctx)
        else if (volumeProvider != null) {
          main.removeCallbacks(toLocal)
          main.postDelayed(toLocal, LOCAL_AFTER_MS)
        }
      }
      // (Playing again after a long pause, in which Android took the service's foreground away
      // or stopped it: a headset's or the lock screen's Play may bring it back; from elsewhere
      // it is refused, and logged.)
      if (isPlaying) backToForeground(ctx)
      // (After it: Android 15 on refuses the focus to a service that isn't foreground.)
      syncFocus(ctx)
      if (running != null) notifyNow(ctx)
      showOnWidgets(ctx, positionMs)
    }

    /** The home-screen player (PlayerWidget) shows what the notification does; [positionMs] when
     *  Rust has just said where the track is ([progress]: a play, a pause, a seek). */
    private fun showOnWidgets(ctx: Context, positionMs: Long? = null) {
      val m = metadata
      PlayerWidget.show(ctx, m?.getString(MediaMetadata.METADATA_KEY_TITLE), m?.getString(MediaMetadata.METADATA_KEY_ARTIST),
        m?.getString(MediaMetadata.METADATA_KEY_ALBUM), m?.getBitmap(MediaMetadata.METADATA_KEY_ALBUM_ART),
        m?.getLong(MediaMetadata.METADATA_KEY_DURATION) ?: 0L, playing, positionMs)
    }

    /** Rust: nothing loaded. Remove the notification and stop being a foreground service. */
    @JvmStatic fun clear(ctx: Context) = onMain { teardown(ctx) }

    /** The app ends the session itself (AppCore, the task swiped away), at once and whatever
     *  Rust is doing: the core's `stop` follows, and its [clear] then finds nothing left. */
    @JvmStatic fun end(ctx: Context) = onMain { teardown(ctx) }

    /** No session any more: the media session, the notification (with the service), the wake
     *  lock. Twice is harmless: Rust's [clear] after [end], or a `stop` with nothing loaded. */
    private fun teardown(ctx: Context) {
      // (A service started ahead of a track stops too: by onStartCommand if it is still starting.)
      stopPreparing()
      live = false
      playing = false
      follow(ctx) { ended() }
      syncWakeLock(ctx, now = true)
      main.removeCallbacks(toLocal)
      // (One still starting is stopped by its onStartCommand, once it is foreground as owed.)
      if (!starting) ctx.stopService(Intent(ctx, PlaybackService::class.java))
      // (Said now, not in onDestroy: an update right after this must start the service anew.)
      running = null
      session?.isActive = false
      session?.release()
      session = null
      volumeProvider = null
      stopWatchingVolume()
      screenWatch?.let { r -> app?.let { runCatching { it.unregisterReceiver(r) } } }
      screenWatch = null
      forgetPress()
      metadata = null
      showOnWidgets(ctx)
    }

    /** No press of a volume key in progress (the session's remote volume went away). */
    private fun forgetPress() {
      main.removeCallbacks(holdCheck)
      hold.reset()
      undoStep = null
      holdProvider = null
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
        .setStyle(Notification.MediaStyle().setMediaSession(session?.sessionToken).setShowActionsInCompactView(0, 1, 2))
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
    // A start by [update] owes Android a startForeground even when the session has ended
    // meanwhile: a service stopped before it is foreground brings the app down.
    val owed = starting
    starting = false
    if ((live || owed) && running !== this) {
      running = this
      val n = build(this)
      if (Build.VERSION.SDK_INT >= 29) startForeground(NOTIFICATION_ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK)
      else startForeground(NOTIFICATION_ID, n)
      // (Android 15 on gives the focus only to an app in sight or with a foreground service, and
      // the track's own report can come before this.)
      follow(this) { if (refused) AudioFocusRules.Do.Request else AudioFocusRules.Do.Nothing }
    }
    if (!live && !preparing) {
      // The session ended while the service was starting, or a key of a notification already
      // gone was pressed (the command went to Rust: Play starts a track, whose update starts
      // the service again). Nothing to show. (Started ahead of a track, [prepare]: it waits.)
      if (running === this) {
        running = null
        stopForeground(STOP_FOREGROUND_REMOVE)
      }
      stopSelf()
    }
    return START_NOT_STICKY
  }

  /**
   * The user swiped the app away from Recents (or cleared them all). Called only on a running
   * service, so only with a session on. Music that plays goes on; a session where nothing is
   * heard ends now (AppCore decides, from the player's state, and watches what plays on).
   */
  override fun onTaskRemoved(rootIntent: Intent?) {
    Log.i("BitSpring", "task removed (playing: $playing)")
    val app = application as App
    if (app.isStarted) app.core.taskRemoved() else teardown(this)
    super.onTaskRemoved(rootIntent)
  }

  override fun onDestroy() {
    if (running === this) running = null
    // (Normally let go already: clear() stops the service.)
    main.removeCallbacks(releaseWakeLock)
    wakeLock?.let {
      if (it.isHeld) {
        it.release()
        Log.i("BitSpring", "wake lock: let go (service ended)")
      }
    }
    super.onDestroy()
  }
}
