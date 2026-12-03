package dev.local.hifi

import android.annotation.SuppressLint
import android.content.Context
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import android.webkit.RenderProcessGoneDetail
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebView
import android.webkit.WebViewClient
import dev.local.hifi.core.PlayerApi
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonPrimitive

/**
 * Reads what the web UI of the versions before this one kept in localStorage, the supported way:
 * a WebView of this app's own (same package, same `app_webview` profile) opens a page at the old
 * page's origin and hands back what the storage holds. LevelDB is never parsed and nothing in the
 * profile is changed or removed: someone who goes back to the old version finds it all there.
 *
 * The WebView never reaches the network: the one page is answered from here
 * ([WebViewClient.shouldInterceptRequest], so even the http:// address is never looked up or
 * refused as cleartext: the old release app ran on it with cleartext traffic off), anything else
 * it might ask for gets an empty 404 from here too, network loads are blocked on top of that, and
 * Safe Browsing (which would ask Google about the address) is off for it. No JavaScript of the
 * page runs: the page is an empty document, and the one script is ours.
 */
object WebStorageReader {
    /** The old page's origin. Tauri 2 serves an app's pages on Android at http://tauri.localhost
     *  (wry's `http://<scheme>.localhost`, https only with `useHttpsScheme`, which the app never
     *  set); the release app's own storage on the emulator carries this origin as its key prefix. */
    const val ORIGIN = "http://tauri.localhost"

    private const val PAGE = "$ORIGIN/"
    private const val TAG = "BitSpring"

    /** Every key and its stored text, as an object: localStorage's own entries, nothing else. */
    private const val READ = "(function(){var o={};for(var i=0;i<localStorage.length;i++){var k=localStorage.key(i);o[k]=localStorage.getItem(k);}return JSON.stringify(o);})()"

    /**
     * On the main thread. [done] runs once, on the main thread: with the entries (empty when the
     * profile holds none), or with null when the read failed (no WebView on this system just
     * now, a crash of its renderer, no answer within [timeoutMs]): worth trying again another
     * time. The WebView is destroyed before [done] runs.
     */
    @SuppressLint("SetJavaScriptEnabled")
    fun read(context: Context, timeoutMs: Long, done: (Map<String, String>?) -> Unit) {
        val main = Handler(Looper.getMainLooper())
        val started = SystemClock.elapsedRealtime()
        var view: WebView? = null
        var finished = false
        lateinit var giveUp: Runnable
        fun finish(result: Map<String, String>?, why: String) {
            if (finished) return
            finished = true
            main.removeCallbacks(giveUp)
            view?.let { v ->
                runCatching {
                    v.stopLoading()
                    v.destroy()
                }
            }
            view = null
            Log.i(TAG, "web settings: $why (${result?.size ?: 0} entries, ${SystemClock.elapsedRealtime() - started} ms)")
            done(result)
        }
        giveUp = Runnable { finish(null, "no answer in time") }
        main.postDelayed(giveUp, timeoutMs)
        try {
            val v = WebView(context)
            view = v
            v.settings.apply {
                javaScriptEnabled = true
                // (Off by default in a WebView: localStorage is null without it.)
                domStorageEnabled = true
                allowFileAccess = false
                allowContentAccess = false
                blockNetworkLoads = true
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) safeBrowsingEnabled = false
            }
            v.webViewClient = object : WebViewClient() {
                override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse {
                    val url = request.url.toString()
                    return if (url == PAGE) {
                        WebResourceResponse("text/html", "utf-8", "<!doctype html><title></title>".byteInputStream())
                    } else {
                        WebResourceResponse("text/plain", "utf-8", 404, "Not Found", emptyMap(), "".byteInputStream())
                    }
                }

                // Nowhere else: the page has no links, and nothing may lead it away.
                override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest) = true

                override fun onPageFinished(view: WebView, url: String) {
                    if (finished || url != PAGE) return
                    view.evaluateJavascript(READ) { answer -> finish(entries(answer), "read") }
                }

                override fun onReceivedError(view: WebView, request: WebResourceRequest, error: WebResourceError) {
                    if (request.isForMainFrame) finish(null, "page failed: ${error.errorCode} ${error.description}")
                }

                override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean {
                    finish(null, "renderer gone")
                    return true
                }
            }
            v.loadUrl(PAGE)
        } catch (e: Throwable) {
            // No WebView installed or being updated (MissingWebViewPackageException), or a
            // profile another process holds: nothing to be had this time.
            finish(null, "no web view: ${e.javaClass.simpleName}")
        }
    }

    /** evaluateJavascript's answer is the script's value as JSON: here a JSON string holding the
     *  object. Only text values are kept (localStorage holds nothing else). */
    private fun entries(answer: String?): Map<String, String>? = runCatching {
        val text = PlayerApi.json.parseToJsonElement(answer ?: return null).jsonPrimitive.content
        (PlayerApi.json.parseToJsonElement(text) as JsonObject).mapNotNull { (k, v) ->
            (v as? JsonPrimitive)?.takeIf { it.isString }?.let { k to it.content }
        }.toMap()
    }.getOrNull()
}
