package dev.local.hifi.core

import android.content.Context
import android.content.SharedPreferences
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import android.util.Log
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * The core's secrets on Android (`secrets.rs`): a computer's password on the network, the
 * streaming services' sign-ins, the phone remote's address. Each is sealed (AES-GCM) with a key
 * the Android Keystore makes and never lets out of the phone, and kept in preferences of their
 * own that no backup or transfer to a new phone takes (`backup_rules.xml`,
 * `data_extraction_rules.xml`): a copy of the app's data carries nothing that opens anything,
 * and the key would not come with it anyway.
 *
 * Only Rust calls this, over JNI (kept whole in proguard-rules.pro).
 */
object Secrets {
    private const val TAG = "BitSpring"
    private const val PREFS = "secrets"
    private const val KEY = "bitspring-secrets"
    private const val KEYSTORE = "AndroidKeyStore"
    private const val CIPHER = "AES/GCM/NoPadding"
    private const val IV_BYTES = 12

    /** The secret under [account], or null: none, or sealed with a key this phone no longer has. */
    @JvmStatic
    @Synchronized
    fun get(ctx: Context, account: String): String? {
        val sealed = prefs(ctx).getString(account, null) ?: return null
        return try {
            open(sealed)
        } catch (e: Exception) {
            Log.w(TAG, "secret $account: can't be opened", e)
            null
        }
    }

    /** Keep [secret] under [account]. False when it couldn't be sealed or written. */
    @JvmStatic
    @Synchronized
    fun set(ctx: Context, account: String, secret: String): Boolean = try {
        prefs(ctx).edit().putString(account, seal(secret)).commit()
    } catch (e: Exception) {
        Log.w(TAG, "secret $account: not kept", e)
        false
    }

    /** Forget what is under [account] (nothing there: done all the same). */
    @JvmStatic
    @Synchronized
    fun delete(ctx: Context, account: String): Boolean = prefs(ctx).edit().remove(account).commit()

    private fun prefs(ctx: Context): SharedPreferences = ctx.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    private fun key(): SecretKey {
        val store = KeyStore.getInstance(KEYSTORE).apply { load(null) }
        (store.getKey(KEY, null) as? SecretKey)?.let { return it }
        val spec = KeyGenParameterSpec.Builder(KEY, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .build()
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, KEYSTORE).apply { init(spec) }.generateKey()
    }

    /** The IV the Keystore picked, then the sealed text, as Base64. */
    private fun seal(text: String): String {
        val cipher = Cipher.getInstance(CIPHER).apply { init(Cipher.ENCRYPT_MODE, key()) }
        val sealed = cipher.doFinal(text.toByteArray(Charsets.UTF_8))
        return Base64.encodeToString(cipher.iv + sealed, Base64.NO_WRAP)
    }

    private fun open(sealed: String): String {
        val bytes = Base64.decode(sealed, Base64.NO_WRAP)
        val cipher = Cipher.getInstance(CIPHER).apply { init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, bytes, 0, IV_BYTES)) }
        return String(cipher.doFinal(bytes, IV_BYTES, bytes.size - IV_BYTES), Charsets.UTF_8)
    }
}
