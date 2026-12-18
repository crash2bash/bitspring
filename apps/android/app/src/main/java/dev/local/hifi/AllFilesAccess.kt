package dev.local.hifi

import android.Manifest
import android.annotation.SuppressLint
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.Settings
import androidx.compose.runtime.mutableStateOf

/**
 * "All files access" (Android 11+): what lets the library see the music Android hides from a
 * player with the audio permission alone. Under that permission an app sees only the files the
 * system takes for audio, and before Android 17 that leaves out DSD (.dsf, .dff, filed as
 * application/octet-stream); SACD .iso images, .cue sheets and the .zip and .rar archives the
 * library lists the music of are left out on every version.
 * With this access the scanner reads every folder whole, memory cards included.
 *
 * The website and 4PDA builds ask for it (src/main/AndroidManifest.xml); Google Play allows it
 * only to file managers and the like, so the Play build goes without (src/play), and there the
 * library stays as it was. Android 9 and 10 need none of this: there the storage permission
 * still covers every file (10 through requestLegacyExternalStorage).
 */
// (The API 30 names below are constants copied into the app, and only read on 11 and later.)
@SuppressLint("InlinedApi")
object AllFilesAccess {
    /** Whether the app reads every file of shared storage, as of the process's start or its
     *  last return to the front: what the library's last scan could see (App, MainActivity). */
    val granted = mutableStateOf(false)

    /** This build asks for it, on a system that has it. */
    fun offered(ctx: Context): Boolean = Build.VERSION.SDK_INT >= 30 && declared(ctx)

    /** Whether the app reads every file now: "All files access" on 11 and later; the storage
     *  permission on 9, and on 10 under requestLegacyExternalStorage (the same rule as
     *  android_media.rs `sees_all_files`). */
    fun readsAll(ctx: Context): Boolean = when {
        Build.VERSION.SDK_INT >= 30 -> Environment.isExternalStorageManager()
        Build.VERSION.SDK_INT == 29 && !Environment.isExternalStorageLegacy() -> false
        else -> ctx.checkSelfPermission(Manifest.permission.READ_EXTERNAL_STORAGE) == PackageManager.PERMISSION_GRANTED
    }

    /** The system's switch for this app (or, where a phone's settings lack that page, its list
     *  of apps with the access, or else the app's own page). The answer is read when the app
     *  comes back to the front. */
    fun open(ctx: Context) {
        val own = Intent(Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION, Uri.parse("package:${ctx.packageName}"))
        try {
            ctx.startActivity(own)
        } catch (_: ActivityNotFoundException) {
            try {
                ctx.startActivity(Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION))
            } catch (_: ActivityNotFoundException) {
                // Neither: the app's own page, where the permissions are.
                try {
                    ctx.startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:${ctx.packageName}")))
                } catch (_: ActivityNotFoundException) {
                }
            }
        }
    }

    private fun declared(ctx: Context): Boolean = runCatching {
        val info = if (Build.VERSION.SDK_INT >= 33) {
            ctx.packageManager.getPackageInfo(ctx.packageName, PackageManager.PackageInfoFlags.of(PackageManager.GET_PERMISSIONS.toLong()))
        } else {
            @Suppress("DEPRECATION")
            ctx.packageManager.getPackageInfo(ctx.packageName, PackageManager.GET_PERMISSIONS)
        }
        info.requestedPermissions?.contains(Manifest.permission.MANAGE_EXTERNAL_STORAGE) == true
    }.getOrDefault(false)
}
