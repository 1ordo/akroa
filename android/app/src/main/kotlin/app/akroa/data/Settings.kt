// SPDX-License-Identifier: LicenseRef-Akroa
package app.akroa.data

import android.content.Context
import android.media.MediaRecorder
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import androidx.core.content.edit
import kotlinx.coroutines.flow.MutableStateFlow
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

class Settings(context: Context) {
    private val prefs = context.getSharedPreferences("settings", Context.MODE_PRIVATE)

    /** Bumped on every change, so screens can redraw. */
    val version = MutableStateFlow(0)

    var onboardingDone: Boolean
        get() = prefs.getBoolean("onboarding_done", false)
        set(v) = put { putBoolean("onboarding_done", v) }

    /** One of MediaRecorder.AudioSource. Speech-tuned and without call-style noise cutting by default. */
    var audioSource: Int
        get() = prefs.getInt("audio_source", MediaRecorder.AudioSource.VOICE_RECOGNITION)
        set(v) = put { putInt("audio_source", v) }

    var wifiOnly: Boolean
        get() = prefs.getBoolean("wifi_only", true)
        set(v) = put { putBoolean("wifi_only", v) }

    /**
     * A recording that ends its session shorter than this many seconds is removed, and the
     * app says so. 0 keeps every recording.
     */
    var minimumSeconds: Int
        get() = prefs.getInt("minimum_seconds", 15).coerceAtLeast(0)
        set(v) = put { putInt("minimum_seconds", v.coerceAtLeast(0)) }

    /** A Private recording stays on this phone: it is not sent, so nothing transcribes it. */
    var privateStaysHere: Boolean
        get() = prefs.getBoolean("private_stays_here", true)
        set(v) = put { putBoolean("private_stays_here", v) }

    var appLock: Boolean
        get() = prefs.getBoolean("app_lock", false)
        set(v) = put { putBoolean("app_lock", v) }

    var serverUrl: String?
        get() = prefs.getString("server_url", null)
        set(v) = put { if (v.isNullOrBlank()) remove("server_url") else putString("server_url", v) }

    /**
     * The token is stored only as ciphertext. The key that opens it lives in
     * the Android Keystore and cannot be read out of the phone.
     */
    var token: String?
        get() = prefs.getString("token_box", null)?.let(TokenVault::open)
        set(v) = put { if (v.isNullOrBlank()) remove("token_box") else putString("token_box", TokenVault.seal(v)) }

    val serverConfigured: Boolean
        get() = !serverUrl.isNullOrBlank() && prefs.contains("token_box")

    private fun put(change: android.content.SharedPreferences.Editor.() -> Unit) {
        prefs.edit(commit = true, action = change)
        version.value++
    }
}

/** AES-256-GCM with a key that never leaves the Android Keystore. */
private object TokenVault {
    private const val ALIAS = "akroa_token_key"
    private const val TRANSFORM = "AES/GCM/NoPadding"

    private fun key(): SecretKey {
        val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (ks.getKey(ALIAS, null) as? SecretKey)?.let { return it }
        val spec = KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .build()
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").run {
            init(spec)
            generateKey()
        }
    }

    fun seal(plain: String): String {
        val cipher = Cipher.getInstance(TRANSFORM).apply { init(Cipher.ENCRYPT_MODE, key()) }
        val box = cipher.iv + cipher.doFinal(plain.toByteArray())
        return Base64.encodeToString(box, Base64.NO_WRAP)
    }

    fun open(sealed: String): String? = try {
        val box = Base64.decode(sealed, Base64.NO_WRAP)
        val cipher = Cipher.getInstance(TRANSFORM).apply {
            init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, box, 0, 12))
        }
        String(cipher.doFinal(box, 12, box.size - 12))
    } catch (_: Exception) {
        null
    }
}
