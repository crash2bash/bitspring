package dev.local.hifi.ui.streaming

import android.annotation.SuppressLint
import android.graphics.Bitmap
import android.util.Log
import android.webkit.CookieManager
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebStorage
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.viewinterop.AndroidView
import dev.local.hifi.App
import dev.local.hifi.BuildConfig
import dev.local.hifi.core.SERVICE_NAME
import dev.local.hifi.WebStorageReader
import dev.local.hifi.core.isSignInRedirect
import dev.local.hifi.core.signInOrigin
import dev.local.hifi.ui.components.FullSheet

/**
 * A streaming service's sign-in page, in a web view of the app's own over the whole screen (the
 * Tauri app opened a window, stream_on.rs). The user signs in on the service's own page; the app
 * never sees the password. When the page is sent to the address the sign-in waits for, that
 * address goes back to the core (`streaming_login_result`), which finishes the sign-in and
 * answers `streaming_login`; the page closes then, whichever way it ended. Closing it is a
 * cancel. JavaScript is on (the services' pages need it), the files on the phone are out of its
 * reach, and its cookies and the storage of every site it visited are cleared when it closes, so
 * nothing of the sign-in stays in the web view. Only those: the profile is the one the web UI of
 * the versions before kept its settings in (WebStorageReader reads them), and that stays.
 */
@Composable
fun SignInSheet(state: StreamingState) {
    val page = state.login
    var last by remember { mutableStateOf<LoginPage?>(null) }
    if (page != null) last = page
    FullSheet(page != null, SERVICE_NAME[state.service] ?: state.service, onClose = state::loginClosed) {
        val p = last ?: return@FullSheet
        SignInPage(p, onRedirect = state::loginRedirected)
    }
}

@SuppressLint("SetJavaScriptEnabled")
@Composable
private fun SignInPage(page: LoginPage, onRedirect: (String) -> Unit) {
    val redirected = rememberUpdatedState(onRedirect)
    // One answer per page: a redirect seen as a navigation and again as a page load is one.
    var answered by remember(page) { mutableStateOf(false) }
    fun caught(url: String?): Boolean {
        if (!isSignInRedirect(url, page.redirect)) return false
        if (!answered) {
            answered = true
            if (BuildConfig.DEBUG) Log.i(App.TAG, "sign-in page went to the redirect: $url")
            redirected.value(url!!)
        }
        return true
    }
    var view by remember { mutableStateOf<WebView?>(null) }
    // Every site the page loaded anything from (its frames' too: TIDAL's bot check runs in a
    // frame of another site), for clearing what they stored. Filled from WebView threads.
    val visited = remember { java.util.concurrent.ConcurrentHashMap.newKeySet<String>() }
    fun visit(url: String?) {
        signInOrigin(url, keep = WebStorageReader.ORIGIN)?.let(visited::add)
    }
    AndroidView(
        modifier = Modifier.fillMaxSize(),
        factory = { ctx ->
            WebView(ctx).apply {
                settings.javaScriptEnabled = true
                settings.domStorageEnabled = true
                settings.allowFileAccess = false
                settings.allowContentAccess = false
                // TIDAL's page checks the visitor in a frame of another site (its bot check),
                // which needs that site's cookie; they all go when the page closes.
                CookieManager.getInstance().setAcceptThirdPartyCookies(this, true)
                webViewClient = object : WebViewClient() {
                    // (Nothing is changed: only noted, every request of the page and its frames.)
                    override fun shouldInterceptRequest(v: WebView, request: WebResourceRequest): WebResourceResponse? {
                        visit(request.url.toString())
                        return null
                    }

                    // The redirect isn't loaded: Qobuz's points at this phone, TIDAL's at a page
                    // that only stands for "done".
                    override fun shouldOverrideUrlLoading(v: WebView, request: WebResourceRequest): Boolean = caught(request.url.toString())

                    // Some redirects show up only as a page that starts loading.
                    override fun onPageStarted(v: WebView, url: String?, favicon: Bitmap?) {
                        visit(url)
                        if (caught(url)) v.stopLoading()
                    }

                    override fun onPageFinished(v: WebView, url: String?) {
                        caught(url)
                    }
                }
                loadUrl(page.url)
                view = this
            }
        },
    )
    DisposableEffect(Unit) {
        onDispose {
            view?.let {
                it.stopLoading()
                it.destroy()
            }
            // Nothing of the sign-in stays: its cookies (the old web UI kept none) and what the
            // sites it visited stored go, never the old web UI's storage (its settings).
            CookieManager.getInstance().removeAllCookies(null)
            val storage = WebStorage.getInstance()
            for (origin in visited) storage.deleteOrigin(origin)
        }
    }
}
