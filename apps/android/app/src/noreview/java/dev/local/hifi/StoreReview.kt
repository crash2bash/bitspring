package dev.local.hifi

import android.app.Activity
import android.content.Context

/** The website's and 4PDA's builds: no store to rate the app in, and none of Google's library
 *  (the Google Play build's own: src/play). */
object StoreReview {
    const val AVAILABLE = false

    @Suppress("UNUSED_PARAMETER", "RedundantSuspendModifier")
    suspend fun prepare(context: Context): ((Activity) -> Unit)? = null
}
