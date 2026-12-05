package dev.local.hifi

import android.Manifest
import android.content.ActivityNotFoundException
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Color
import android.graphics.Rect
import android.os.Build
import android.os.Bundle
import android.provider.DocumentsContract
import android.view.View
import android.webkit.JavascriptInterface
import android.webkit.WebView
import androidx.activity.OnBackPressedCallback
import androidx.activity.SystemBarStyle
import androidx.activity.enableEdgeToEdge
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat
import java.lang.ref.WeakReference

class MainActivity : TauriActivity() {
  // Back is ours (onWebViewCreate), not wry's: wry's finishes the activity when the WebView has
  // nothing to go back to, and the music stopped with it.
  override val handleBackNavigation: Boolean = false

  companion object {
    /** Rust (android_media.rs): storage access was just granted — scan the Music folder. */
    @JvmStatic external fun nativeStorageGranted()
    /** Rust: the folder picker closed. `uri`: the chosen folder's tree URI, null for none. */
    @JvmStatic external fun nativeFolderPicked(uri: String?)
    private const val REQUEST_STORAGE = 1
    private const val REQUEST_FOLDER = 2
    private var current: WeakReference<MainActivity>? = null

    /**
     * Rust (android_media.rs): show the system's folder picker, opened at `start` (a folder's
     * path) when there is one; the answer comes through [nativeFolderPicked]. False when there
     * is no screen to show it on.
     *
     * The choice is turned into a path, and audio files are read as files under the audio
     * permission. The picker's grant is kept too: it is the only way to the CUE sheets Android
     * hides from an app (see [HiddenSheets]).
     */
    @JvmStatic
    fun pickFolder(start: String?): Boolean {
      val activity = current?.get() ?: return false
      activity.runOnUiThread {
        try {
          val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE)
          start?.let { HiddenSheets.documentUri(it) }?.let { intent.putExtra(DocumentsContract.EXTRA_INITIAL_URI, it) }
          @Suppress("DEPRECATION")
          activity.startActivityForResult(intent, REQUEST_FOLDER)
        } catch (_: ActivityNotFoundException) {
          // A device without the system's file picker (some TVs).
          folderPicked(null)
        }
      }
      return true
    }

    private fun folderPicked(uri: String?) {
      try { nativeFolderPicked(uri) } catch (_: UnsatisfiedLinkError) {}
    }
  }

  override fun onCreate(savedInstanceState: Bundle?) {
    // Light status/navigation icons over the app's dark panel colour.
    enableEdgeToEdge(SystemBarStyle.dark(Color.TRANSPARENT), SystemBarStyle.dark(Color.TRANSPARENT))
    super.onCreate(savedInstanceState)
    current = WeakReference(this)
    keepClearOfSystemBars()
    requestAccess()
  }

  /** The system bars and cutout in CSS px, as JSON for the page (safeArea.ts). */
  @Volatile private var insetsJson = "{\"top\":0,\"right\":0,\"bottom\":0,\"left\":0}"
  private var webView: WebView? = null

  /** Android draws edge to edge, and the page draws under the status bar and gesture bar too
   *  (the glass backdrop shows there instead of a flat band). Its WebView reports no safe-area
   *  insets to CSS, so the page gets them from here and keeps its content clear of the bars.
   *  Only the keyboard still shrinks the WebView: it covers the gesture bar, and an input must
   *  stay above it. */
  private fun keepClearOfSystemBars() {
    val root = findViewById<View>(android.R.id.content)
    root.setBackgroundColor(Color.parseColor("#121d23"))
    ViewCompat.setOnApplyWindowInsetsListener(root) { v, insets ->
      val bars = insets.getInsets(WindowInsetsCompat.Type.systemBars() or WindowInsetsCompat.Type.displayCutout())
      val ime = insets.getInsets(WindowInsetsCompat.Type.ime())
      v.setPadding(0, 0, 0, ime.bottom)
      val d = resources.displayMetrics.density
      val bottom = if (ime.bottom > 0) 0 else bars.bottom
      insetsJson = "{\"top\":${bars.top / d},\"right\":${bars.right / d},\"bottom\":${bottom / d},\"left\":${bars.left / d},\"keyboard\":${ime.bottom > 0}}"
      webView?.post { webView?.evaluateJavascript("window.dispatchEvent(new Event('bitspring-insets'))", null) }
      WindowInsetsCompat.CONSUMED
    }
  }

  override fun onWebViewCreate(webView: WebView) {
    super.onWebViewCreate(webView)
    this.webView = webView
    // before the page loads (wry calls this ahead of loadUrl), so the page finds it at start
    webView.addJavascriptInterface(InsetsBridge(), "BitSpringInsets")
    // Back goes back in the WebView's history first: a full-screen sheet or a page the app went
    // into (sheet.ts) puts an entry there, so Back closes it. With nothing to go back to, the app
    // goes to the background like any music player, and the music plays on.
    onBackPressedDispatcher.addCallback(this, object : OnBackPressedCallback(true) {
      override fun handleOnBackPressed() {
        if (webView.canGoBack()) webView.goBack() else moveTaskToBack(true)
      }
    })
  }

  private inner class InsetsBridge {
    @JavascriptInterface
    fun get(): String = insetsJson

    /** The page's sliders and the EQ curve near the screen's sides (gestureGuard.ts), as JSON
     *  [[left, top, right, bottom], …] in CSS px: a drag that starts there moves them instead of
     *  being taken for the Back gesture. */
    @JavascriptInterface
    fun excludeGestures(json: String) {
      if (Build.VERSION.SDK_INT < 29) return
      val view = webView ?: return
      val d = resources.displayMetrics.density
      val rects = try {
        val list = org.json.JSONArray(json)
        (0 until list.length()).map { i ->
          val r = list.getJSONArray(i)
          Rect((r.getDouble(0) * d).toInt(), (r.getDouble(1) * d).toInt(), (r.getDouble(2) * d).toInt(), (r.getDouble(3) * d).toInt())
        }
      } catch (_: Exception) {
        return
      }
      view.post { view.systemGestureExclusionRects = rects }
    }
  }

  /** The shared Music folder (and folder.jpg covers) needs the media permissions; the media
   *  notification needs the notification one on Android 13+. The Google Play build goes without
   *  the images one (see build.gradle.kts): embedded art and the app's own folder still work. */
  private fun requestAccess() {
    val wanted = if (Build.VERSION.SDK_INT >= 33) {
      listOfNotNull(
        Manifest.permission.READ_MEDIA_AUDIO,
        if (BuildConfig.PLAY_STORE) null else Manifest.permission.READ_MEDIA_IMAGES,
        Manifest.permission.POST_NOTIFICATIONS,
      ).toTypedArray()
    } else {
      arrayOf(Manifest.permission.READ_EXTERNAL_STORAGE)
    }
    val missing = wanted.filter { checkSelfPermission(it) != PackageManager.PERMISSION_GRANTED }
    if (missing.isNotEmpty()) requestPermissions(missing.toTypedArray(), REQUEST_STORAGE)
  }

  @Deprecated("Deprecated in Java")
  override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
    @Suppress("DEPRECATION")
    super.onActivityResult(requestCode, resultCode, data)
    if (requestCode != REQUEST_FOLDER) return
    val uri = if (resultCode == RESULT_OK) data?.data else null
    if (uri != null) {
      // Kept across restarts (HiddenSheets reads the folder's CUE sheets through it).
      try {
        contentResolver.takePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
      } catch (_: SecurityException) {}
    }
    folderPicked(uri?.toString())
  }

  override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
    super.onRequestPermissionsResult(requestCode, permissions, grantResults)
    if (requestCode != REQUEST_STORAGE) return
    val storage = setOf(Manifest.permission.READ_MEDIA_AUDIO, Manifest.permission.READ_EXTERNAL_STORAGE)
    val granted = permissions.indices.any { permissions[it] in storage && grantResults[it] == PackageManager.PERMISSION_GRANTED }
    if (granted) {
      try { nativeStorageGranted() } catch (_: UnsatisfiedLinkError) {}
    }
  }
}
