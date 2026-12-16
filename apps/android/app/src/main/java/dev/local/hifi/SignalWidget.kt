package dev.local.hifi

import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.text.SpannableStringBuilder
import android.text.Spanned
import android.text.style.ForegroundColorSpan
import android.text.style.RelativeSizeSpan
import android.util.Log
import android.view.View
import android.widget.RemoteViews
import dev.local.hifi.core.Readout
import dev.local.hifi.core.Tone

/**
 * The signal widget (4×1): the player's lamp and its words ("Bit-perfect", in brass), where the
 * sound goes ("FiiO Q7, USB") and the big numbers ("96 kHz 24 bit", "DSD128 DoP"), as the
 * player's signal card shows them. AppCore works the readout out as the Player tab does and
 * pushes every change ([show]); a tap opens the app.
 */
class SignalWidget : AppWidgetProvider() {
  override fun onUpdate(ctx: Context, manager: AppWidgetManager, ids: IntArray) {
    manager.updateAppWidget(ids, views(ctx))
  }

  /** What the widget shows: the readout's lamp, place and numbers, with the units' words. */
  data class Line(
    val tone: Tone,
    val lamp: String,
    val where: String?,
    val rate: String?,
    val bits: String?,
    val dsd: String?,
    val dsdUnit: String,
    val khz: String,
    val bit: String,
  ) {
    companion object {
      fun of(r: Readout, khz: String, bit: String) = Line(r.tone, r.lamp, r.where, r.rate, r.bits, r.dsd, r.dsdUnit, khz, bit)
    }
  }

  companion object {
    // (Main thread only: AppCore calls from there, and so does Android, for onUpdate.)
    private var line: Line? = null

    /** AppCore: what the readout says now. Only a change reaches the launcher. */
    fun show(ctx: Context, l: Line) {
      if (l == line) return
      line = l
      refresh(ctx)
    }

    /** A signal widget is on a home screen. */
    fun isOut(ctx: Context): Boolean = runCatching {
      AppWidgetManager.getInstance(ctx)?.getAppWidgetIds(ComponentName(ctx, SignalWidget::class.java))?.isNotEmpty() == true
    }.getOrDefault(false)

    fun refresh(ctx: Context) {
      val manager = AppWidgetManager.getInstance(ctx) ?: return
      runCatching {
        val ids = manager.getAppWidgetIds(ComponentName(ctx, SignalWidget::class.java))
        if (ids.isNotEmpty()) manager.updateAppWidget(ids, views(ctx))
      }.onFailure { Log.w("BitSpring", "signal widget not updated: $it") }
    }

    private fun views(ctx: Context): RemoteViews {
      val v = RemoteViews(ctx.packageName, R.layout.widget_signal)
      PlayerWidget.openApp(ctx)?.let { v.setOnClickPendingIntent(android.R.id.background, it) }
      // (Before the app has said anything: the layout's own, the word "Signal" and "– –".)
      val l = line ?: return v
      v.setInt(R.id.signal_dot, "setColorFilter", dot(l.tone))
      v.setTextViewText(R.id.signal_lamp, l.lamp)
      v.setTextColor(R.id.signal_lamp, text(l.tone))
      v.setTextViewText(R.id.signal_where, l.where.orEmpty())
      v.setViewVisibility(R.id.signal_where, if (l.where.isNullOrBlank()) View.GONE else View.VISIBLE)
      val quiet = l.rate == null && l.dsd == null
      v.setTextColor(R.id.signal_numbers, if (quiet) MIST_DIM else ON)
      v.setTextViewText(R.id.signal_numbers, numbers(l))
      return v
    }

    /** "96 kHz  24 bit", "DSD128 DoP", "– –": the numbers big, their units small, in mist. */
    private fun numbers(l: Line): CharSequence {
      val b = SpannableStringBuilder()
      fun pair(n: String, unit: String) {
        if (b.isNotEmpty()) b.append("  ")
        b.append(n)
        val start = b.length
        b.append(" ").append(unit)
        b.setSpan(RelativeSizeSpan(0.46f), start, b.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
        b.setSpan(ForegroundColorSpan(MIST), start, b.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
      }
      when {
        l.dsd != null -> pair(l.dsd, l.dsdUnit)
        l.rate != null -> {
          pair(l.rate, l.khz)
          l.bits?.let { pair(it, l.bit) }
        }
        else -> b.append("– –")
      }
      return b
    }

    // The player's tone colours (Theme.kt: toneDot, toneColor), as the classic look has them.
    private const val ON = 0xFFE3E9E6.toInt()
    private const val MIST = 0xFFA3B3B8.toInt()
    private const val MIST_DIM = 0xFF62777D.toInt()

    private fun dot(t: Tone): Int = when (t) {
      Tone.Ok -> 0xFFC9A45C.toInt()
      Tone.Dsp -> 0xFF8C7AE6.toInt()
      Tone.Alarm -> 0xFFE5625E.toInt()
      Tone.Off -> 0xFF3D5059.toInt()
      Tone.Plain -> ON
    }

    private fun text(t: Tone): Int = when (t) {
      Tone.Ok -> 0xFFDCBB76.toInt()
      Tone.Dsp -> 0xFFA699EE.toInt()
      Tone.Alarm -> 0xFFE5625E.toInt()
      Tone.Off -> MIST_DIM
      Tone.Plain -> ON
    }
  }
}
