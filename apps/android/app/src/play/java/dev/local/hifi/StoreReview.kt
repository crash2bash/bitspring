package dev.local.hifi

import android.app.Activity
import android.content.Context
import android.util.Log
import com.google.android.play.core.review.ReviewInfo
import com.google.android.play.core.review.ReviewManagerFactory
import com.google.android.play.core.review.testing.FakeReviewManager
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlin.coroutines.resume

/**
 * Google Play's window with the stars (the In-App Review library), in the Google Play build alone:
 * the other two have a stand-in without it (src/noreview). When it opens: core.RatingAsk.
 */
object StoreReview {
    const val AVAILABLE = true

    /**
     * The window, ready to open over an activity; null when the Play Store can't give one. The
     * store draws it and takes the rating; it tells the app nothing about either, and may show
     * nothing at all (its own limit on how often).
     */
    suspend fun prepare(context: Context): ((Activity) -> Unit)? {
        // (A debug build's package isn't in the store, which would refuse every time: Google's
        // stand-in instead, which goes through the same steps and shows nothing.)
        val manager = if (BuildConfig.DEBUG) FakeReviewManager(context) else ReviewManagerFactory.create(context)
        val info = suspendCancellableCoroutine<ReviewInfo?> { answer ->
            manager.requestReviewFlow().addOnCompleteListener { task ->
                if (!task.isSuccessful) Log.i(App.TAG, "rating: the Play Store has no window to give: ${task.exception}")
                if (answer.isActive) answer.resume(if (task.isSuccessful) task.result else null)
            }
        } ?: return null
        return { activity ->
            manager.launchReviewFlow(activity, info).addOnCompleteListener { Log.i(App.TAG, "rating: the window is closed (or Play showed none)") }
        }
    }
}
