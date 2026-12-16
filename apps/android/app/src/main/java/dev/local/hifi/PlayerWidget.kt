package dev.local.hifi

import android.app.ActivityManager
import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapShader
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.RectF
import android.graphics.Shader
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import android.view.View
import android.widget.RemoteViews
import kotlinx.coroutines.CoroutineScope
import androidx.compose.runtime.snapshots.Snapshot
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull

/**
 * The home-screen player: [Wide] (4×1), [Square] (2×2) and [Large] (4×2). They show what the
 * notification shows (the title, the artist, the cover, playing or paused) and have its three
 * keys; [Large] has the album, the time, shuffle and repeat too.
 *
 * Nothing here asks the player anything: [PlaybackService] pushes every change through [show]
 * (a new track, play and pause, a seek, the session's end) and AppCore the play modes through
 * [modes]; the widgets are never refreshed on a timer, and [Large]'s clock is the launcher's to
 * run. A process that starts (App.onCreate) pushes once too ([refresh]): one that died while the
 * music played left the widgets saying it plays.
 *
 * The keys go to [Keys], which hands them to Rust as the notification's do (nativeCommand). Play
 * with no session on resumes where listening stopped (PlayerState.resumeWhenBack), also in a
 * process the press itself started. Play and pause are two keys, not a toggle: a widget drawn
 * while the music played, by a process that died since, must not start it again when pressed.
 */
abstract class PlayerWidget(private val layout: Int, private val coverPx: Int, private val rounded: Boolean) : AppWidgetProvider() {
  /** 4×1: a small rounded cover beside the text. */
  class Wide : PlayerWidget(R.layout.widget_wide, coverPx = 160, rounded = true)

  /** 2×2: the cover fills the widget (Android 12+ clips it to the widget's corners). */
  class Square : PlayerWidget(R.layout.widget_square, coverPx = 320, rounded = false)

  /** 4×2: a large rounded cover, the album and the time, shuffle and repeat. */
  class Large : PlayerWidget(R.layout.widget_large, coverPx = 320, rounded = true) {
    override fun more(ctx: Context, v: RemoteViews, s: Shown) {
      // (No note of its own: the cover's view shows the empty cover, square like a cover.)
      if (s.art == null) v.setImageViewResource(R.id.widget_cover, R.drawable.widget_cover_empty)
      // (On the time's line: four lines don't fit the widget at its smallest.)
      v.setTextViewText(R.id.widget_album, s.album?.takeIf { it.isNotBlank() }?.let { "  ·  $it" }.orEmpty())
      // The time: the launcher runs the clock while it plays; paused, a still text (a stopped
      // Chronometer counts from the moment the launcher draws it again, not from the pause).
      val live = s.title != null
      v.setViewVisibility(R.id.widget_time, if (live) View.VISIBLE else View.GONE)
      if (live) {
        val pos = s.positionAt(SystemClock.elapsedRealtime())
        v.setViewVisibility(R.id.widget_clock, if (s.playing) View.VISIBLE else View.GONE)
        v.setViewVisibility(R.id.widget_elapsed, if (s.playing) View.GONE else View.VISIBLE)
        v.setChronometer(R.id.widget_clock, s.clockAt - s.clockPos, null, s.playing)
        v.setTextViewText(R.id.widget_elapsed, clock(pos))
        v.setTextViewText(R.id.widget_duration, if (s.durationMs > 0) " / ${clock(s.durationMs)}" else "")
      }
      val m = modes
      v.setImageViewResource(R.id.widget_repeat, if (m.repeat == "one") R.drawable.ic_repeat_one else R.drawable.ic_repeat)
      v.setInt(R.id.widget_shuffle, "setColorFilter", if (m.shuffle) ON else OFF)
      v.setInt(R.id.widget_repeat, "setColorFilter", if (m.repeat != "off") ON else OFF)
      v.setContentDescription(R.id.widget_shuffle, m.shuffleLabel)
      v.setContentDescription(R.id.widget_repeat, m.repeatLabel)
      v.setOnClickPendingIntent(R.id.widget_shuffle, key(ctx, ACTION_SHUFFLE))
      v.setOnClickPendingIntent(R.id.widget_repeat, key(ctx, ACTION_REPEAT))
    }
  }

  override fun onUpdate(ctx: Context, manager: AppWidgetManager, ids: IntArray) {
    manager.updateAppWidget(ids, views(ctx))
  }

  /** What only some sizes show, on top of [views]. */
  protected open fun more(ctx: Context, v: RemoteViews, s: Shown) {}

  private fun views(ctx: Context): RemoteViews {
    val s = shown
    val v = RemoteViews(ctx.packageName, layout)
    v.setTextViewText(R.id.widget_title, s.title ?: ctx.getString(R.string.widget_idle))
    v.setTextViewText(R.id.widget_artist, s.artist.orEmpty())
    v.setViewVisibility(R.id.widget_artist, if (s.artist.isNullOrBlank()) View.GONE else View.VISIBLE)
    val cover = s.art?.let { cover(it) }
    if (cover != null) v.setImageViewBitmap(R.id.widget_cover, cover)
    if (this !is Large) {
      v.setViewVisibility(R.id.widget_cover, if (cover != null) View.VISIBLE else View.GONE)
      v.setViewVisibility(R.id.widget_note, if (cover != null) View.GONE else View.VISIBLE)
    }
    v.setImageViewResource(R.id.widget_toggle, if (s.playing) R.drawable.ic_pause_fill else R.drawable.ic_play_arrow_fill)
    v.setContentDescription(R.id.widget_toggle, ctx.getString(if (s.playing) R.string.action_pause else R.string.action_play))
    v.setOnClickPendingIntent(R.id.widget_toggle, key(ctx, if (s.playing) ACTION_PAUSE else ACTION_PLAY))
    // The skips act on a track that is loaded (Rust moves from it): with nothing playing they
    // would do nothing, so they show as off.
    val live = s.title != null
    for ((id, action) in listOf(R.id.widget_prev to ACTION_PREV, R.id.widget_next to ACTION_NEXT)) {
      v.setOnClickPendingIntent(id, if (live) key(ctx, action) else null)
      v.setBoolean(id, "setEnabled", live)
      v.setInt(id, "setImageAlpha", if (live) 255 else 90)
    }
    openApp(ctx)?.let { v.setOnClickPendingIntent(android.R.id.background, it) }
    more(ctx, v, s)
    return v
  }

  /**
   * The cover at the size this widget shows it: a RemoteViews carries its bitmaps whole, and a
   * full-size cover (often 3000 px square, 36 MB) is more than the launcher takes. Made once per
   * track and size.
   */
  private fun cover(art: Bitmap): Bitmap? = covers.getOrPut(this::class.java) {
    runCatching { scaled(art, coverPx, rounded) }.onFailure { Log.w("BitSpring", "widget cover: $it") }.getOrNull()
  }

  /** The keys, to Rust (shuffle and repeat to the app). A receiver of our own, not exported: no
   *  other app can press them. */
  class Keys : BroadcastReceiver() {
    override fun onReceive(ctx: Context, intent: Intent) {
      when (intent.action) {
        ACTION_SHUFFLE -> return withApp(ctx) { it.toggleShuffleWhenBack() }
        ACTION_REPEAT -> return withApp(ctx) { it.cycleRepeat() }
      }
      val cmd = when (intent.action) {
        ACTION_PLAY -> PlaybackService.CMD_PLAY
        ACTION_PAUSE -> PlaybackService.CMD_PAUSE
        ACTION_NEXT -> PlaybackService.CMD_NEXT
        ACTION_PREV -> PlaybackService.CMD_PREV
        else -> return
      }
      if (cmd == PlaybackService.CMD_PLAY && PlaybackService.isLive) PlaybackService.playing(ctx)
      if (cmd != PlaybackService.CMD_PLAY || PlaybackService.isLive) return PlaybackService.nativeCommand(cmd, 0.0)
      // Nothing loaded (maybe a process this press started): the playback service first, while
      // the tap lets it start; then the resume, through the app once it is up.
      PlaybackService.prepare(ctx)
      val app = ctx.applicationContext as App
      val pending = goAsync()
      CoroutineScope(Dispatchers.Main).launch {
        try {
          val resumed = withTimeoutOrNull(RESUME_WAIT_MS) {
            app.awaitStart()
            app.core.player.resumeWhenBack {
              PlaybackService.opened(ctx)
              // No task in Recents (the press started the process, or the app was swiped away
              // before): nothing would end the session, whose notification would then stay
              // paused for ever. As after a swipe: it ends when the music stops for good.
              if (!hasTask(ctx)) app.core.taskRemoved()
            }
          }
          // (Not in time: the app is still starting. The service waits on: another tap's start
          // may need it, and its own time limit ends it if nothing comes.)
          if (resumed == null) Log.w("BitSpring", "widget: play not done in time")
          if (resumed == false) PlaybackService.unprepare(ctx)
        } finally {
          pending.finish()
        }
      }
    }

    /** A key the app carries out (the play modes live in PlayerState), once it is up. */
    private fun withApp(ctx: Context, block: suspend (dev.local.hifi.core.PlayerState) -> Unit) {
      val app = ctx.applicationContext as App
      val pending = goAsync()
      CoroutineScope(Dispatchers.Main).launch {
        try {
          withTimeoutOrNull(RESUME_WAIT_MS) {
            app.awaitStart()
            block(app.core.player)
            // With no screen and no music the process may be frozen once this returns: the new
            // mode's save (UiSettings writes on its own thread) and the widget's redraw first.
            Snapshot.sendApplyNotifications()
            delay(MODE_SETTLE_MS)
          }
        } finally {
          pending.finish()
        }
      }
    }
  }

  /** What the widgets show: nothing playing until [PlaybackService] says otherwise. The clock:
   *  at [clockAt] (elapsedRealtime) the track was at [clockPos], playing on from there or not. */
  protected data class Shown(
    val title: String? = null,
    val artist: String? = null,
    val album: String? = null,
    val art: Bitmap? = null,
    val durationMs: Long = 0,
    val playing: Boolean = false,
    val clockPos: Long = 0,
    val clockAt: Long = 0,
  ) {
    fun positionAt(now: Long): Long = if (playing) clockPos + (now - clockAt) else clockPos
  }

  /** The play modes ([Large]), with the words for them (AppCore has the app's language). */
  data class Modes(val shuffle: Boolean = false, val repeat: String = "off", val shuffleLabel: String = "", val repeatLabel: String = "")

  companion object {
    private const val ACTION_PLAY = "dev.local.hifi.widget.PLAY"
    private const val ACTION_PAUSE = "dev.local.hifi.widget.PAUSE"
    private const val ACTION_NEXT = "dev.local.hifi.widget.NEXT"
    private const val ACTION_PREV = "dev.local.hifi.widget.PREV"
    private const val ACTION_SHUFFLE = "dev.local.hifi.widget.SHUFFLE"
    private const val ACTION_REPEAT = "dev.local.hifi.widget.REPEAT"
    /** A receiver may run on in the background ([BroadcastReceiver.goAsync]) for 10 s at most. */
    private const val RESUME_WAIT_MS = 9_000L
    /** How long a shuffle or repeat press keeps the process up after it ([Keys.withApp]). */
    private const val MODE_SETTLE_MS = 500L
    /** A play mode on (brass, as the player's own keys) and off (mist). */
    private const val ON = 0xFFC9A45C.toInt()
    private const val OFF = 0xFF62777D.toInt()

    private val KINDS = listOf(Wide::class.java to Wide(), Square::class.java to Square(), Large::class.java to Large())

    // (Main thread only: PlaybackService and AppCore call from there, and so does Android, for onUpdate.)
    private var shown = Shown()
    private var modes = Modes()
    /** The current track's cover, made for each widget size once ([cover]). */
    private val covers = HashMap<Class<out PlayerWidget>, Bitmap?>()

    /**
     * PlaybackService: what plays now; null [title] when nothing does (the session ended).
     * [positionMs]: where the track is now, from Rust's reports, which come only on a play, a
     * pause or a seek; null when this call doesn't know it (the clock stays as it was). Only a
     * change reaches the launcher.
     */
    fun show(ctx: Context, title: String?, artist: String?, album: String?, art: Bitmap?, durationMs: Long, playing: Boolean, positionMs: Long?) {
      check(Looper.myLooper() == Looper.getMainLooper())
      val old = shown
      val on = playing && title != null
      val next = if (positionMs != null) {
        Shown(title, artist, album, art, durationMs, on, positionMs, SystemClock.elapsedRealtime())
      } else {
        // (The clock runs on, or stops where it is.)
        val now = SystemClock.elapsedRealtime()
        Shown(title, artist, album, art, durationMs, on, if (old.playing != on) old.positionAt(now) else old.clockPos, if (old.playing != on) now else old.clockAt)
      }
      if (positionMs == null && next.copy(art = null) == old.copy(art = null) && next.art === old.art) return
      if (next.art !== old.art) covers.clear()
      shown = next
      refresh(ctx)
    }

    /** AppCore: shuffle and repeat changed (or their words). Only [Large] shows them. */
    fun modes(ctx: Context, m: Modes) {
      check(Looper.myLooper() == Looper.getMainLooper())
      if (m == modes) return
      modes = m
      refresh(ctx, Large::class.java)
    }

    /** Draws every widget of ours that is on a home screen again (of one size: [only]). */
    fun refresh(ctx: Context, only: Class<out PlayerWidget>? = null) {
      val manager = AppWidgetManager.getInstance(ctx) ?: return
      for ((cls, widget) in KINDS) {
        if (only != null && cls != only) continue
        runCatching {
          val ids = manager.getAppWidgetIds(ComponentName(ctx, cls))
          if (ids.isNotEmpty()) manager.updateAppWidget(ids, widget.views(ctx))
        }.onFailure { Log.w("BitSpring", "widget not updated: $it") }
      }
    }

    private fun key(ctx: Context, action: String): PendingIntent =
      PendingIntent.getBroadcast(ctx, action.hashCode(), Intent(ctx, Keys::class.java).setAction(action),
        PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)

    /** The app has a task in Recents (its screens open, or kept there). */
    private fun hasTask(ctx: Context): Boolean =
      runCatching { ctx.getSystemService(ActivityManager::class.java).appTasks.isNotEmpty() }.getOrDefault(true)

    /** A tap on the widget itself (not a key): the app. */
    internal fun openApp(ctx: Context): PendingIntent? = ctx.packageManager.getLaunchIntentForPackage(ctx.packageName)?.let {
      PendingIntent.getActivity(ctx, 0, it, PendingIntent.FLAG_IMMUTABLE)
    }

    /** "03:07", "1:02:45": as the Chronometer beside it counts. */
    internal fun clock(ms: Long): String = android.text.format.DateUtils.formatElapsedTime((ms / 1000).coerceAtLeast(0))

    /** [art] cut to a centred square of [px] (no larger than it is), its corners rounded when
     *  asked (RemoteViews can't clip an image before Android 12). */
    internal fun scaled(art: Bitmap, px: Int, rounded: Boolean): Bitmap {
      val side = minOf(art.width, art.height)
      val out = minOf(px, side)
      val result = Bitmap.createBitmap(out, out, Bitmap.Config.ARGB_8888)
      val canvas = Canvas(result)
      val paint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
      val scale = out.toFloat() / side
      val shader = BitmapShader(art, Shader.TileMode.CLAMP, Shader.TileMode.CLAMP)
      shader.setLocalMatrix(android.graphics.Matrix().apply {
        setTranslate(-(art.width - side) / 2f, -(art.height - side) / 2f)
        postScale(scale, scale)
      })
      paint.shader = shader
      val r = if (rounded) out * (if (px > 200) 0.12f else 0.2f) else 0f
      canvas.drawRoundRect(RectF(0f, 0f, out.toFloat(), out.toFloat()), r, r, paint)
      return result
    }
  }
}
