package dev.local.hifi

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
import android.util.Log
import android.view.View
import android.widget.RemoteViews
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull

/**
 * The home-screen player: [Wide] (4×1) and [Square] (2×2). They show what the notification shows
 * (the title, the artist, the cover, playing or paused) and have its three keys.
 *
 * Nothing here asks the player anything: [PlaybackService] pushes every change through [show]
 * (a new track, play and pause, the session's end), and the widgets are never refreshed on a
 * timer. A process that starts (App.onCreate) pushes once too ([refresh]): one that died while
 * the music played left the widgets saying it plays.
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

  override fun onUpdate(ctx: Context, manager: AppWidgetManager, ids: IntArray) {
    manager.updateAppWidget(ids, views(ctx))
  }

  private fun views(ctx: Context): RemoteViews {
    val s = shown
    val v = RemoteViews(ctx.packageName, layout)
    v.setTextViewText(R.id.widget_title, s.title ?: ctx.getString(R.string.widget_idle))
    v.setTextViewText(R.id.widget_artist, s.artist.orEmpty())
    v.setViewVisibility(R.id.widget_artist, if (s.artist.isNullOrBlank()) View.GONE else View.VISIBLE)
    val cover = s.art?.let { cover(it) }
    if (cover != null) v.setImageViewBitmap(R.id.widget_cover, cover)
    v.setViewVisibility(R.id.widget_cover, if (cover != null) View.VISIBLE else View.GONE)
    v.setViewVisibility(R.id.widget_note, if (cover != null) View.GONE else View.VISIBLE)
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
    ctx.packageManager.getLaunchIntentForPackage(ctx.packageName)?.let {
      v.setOnClickPendingIntent(android.R.id.background, PendingIntent.getActivity(ctx, 0, it, PendingIntent.FLAG_IMMUTABLE))
    }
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

  /** The three keys, to Rust. A receiver of our own, not exported: no other app can press them. */
  class Keys : BroadcastReceiver() {
    override fun onReceive(ctx: Context, intent: Intent) {
      val cmd = when (intent.action) {
        ACTION_PLAY -> PlaybackService.CMD_PLAY
        ACTION_PAUSE -> PlaybackService.CMD_PAUSE
        ACTION_NEXT -> PlaybackService.CMD_NEXT
        ACTION_PREV -> PlaybackService.CMD_PREV
        else -> return
      }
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
            app.core.player.resumeWhenBack { PlaybackService.opened(ctx) }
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
  }

  /** What the widgets show: nothing playing until [PlaybackService] says otherwise. */
  private data class Shown(val title: String? = null, val artist: String? = null, val art: Bitmap? = null, val playing: Boolean = false)

  companion object {
    private const val ACTION_PLAY = "dev.local.hifi.widget.PLAY"
    private const val ACTION_PAUSE = "dev.local.hifi.widget.PAUSE"
    /** A receiver may run on in the background ([BroadcastReceiver.goAsync]) for 10 s at most. */
    private const val RESUME_WAIT_MS = 9_000L
    private const val ACTION_NEXT = "dev.local.hifi.widget.NEXT"
    private const val ACTION_PREV = "dev.local.hifi.widget.PREV"

    private val KINDS = listOf(Wide::class.java to Wide(), Square::class.java to Square())

    // (Main thread only: PlaybackService calls from there, and so does Android, for onUpdate.)
    private var shown = Shown()
    /** The current track's cover, made for each widget size once ([cover]). */
    private val covers = HashMap<Class<out PlayerWidget>, Bitmap?>()

    /**
     * PlaybackService: what plays now; null [title] when nothing does (the session ended). Only a
     * change reaches the launcher: the queue thread's reports come often and mostly change only
     * the position, which the widgets don't show.
     */
    fun show(ctx: Context, title: String?, artist: String?, art: Bitmap?, playing: Boolean) {
      check(Looper.myLooper() == Looper.getMainLooper())
      val next = Shown(title, artist, art, playing && title != null)
      val old = shown
      if (next.title == old.title && next.artist == old.artist && next.art === old.art && next.playing == old.playing) return
      if (next.art !== old.art) covers.clear()
      shown = next
      refresh(ctx)
    }

    /** Draws every widget of ours that is on a home screen again, from [shown]. */
    fun refresh(ctx: Context) {
      val manager = AppWidgetManager.getInstance(ctx) ?: return
      for ((cls, widget) in KINDS) {
        runCatching {
          val ids = manager.getAppWidgetIds(ComponentName(ctx, cls))
          if (ids.isNotEmpty()) manager.updateAppWidget(ids, widget.views(ctx))
        }.onFailure { Log.w("BitSpring", "widget not updated: $it") }
      }
    }

    private fun key(ctx: Context, action: String): PendingIntent =
      PendingIntent.getBroadcast(ctx, action.hashCode(), Intent(ctx, Keys::class.java).setAction(action),
        PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)

    /** [art] cut to a centred square of [px] (no larger than it is), its corners rounded when
     *  asked (the 4×1 one: RemoteViews can't clip an image before Android 12). */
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
      val r = if (rounded) out * 0.2f else 0f
      canvas.drawRoundRect(RectF(0f, 0f, out.toFloat(), out.toFloat()), r, r, paint)
      return result
    }
  }
}
