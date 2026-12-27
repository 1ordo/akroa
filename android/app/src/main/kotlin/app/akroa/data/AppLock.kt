// SPDX-License-Identifier: LicenseRef-Akroa
package app.akroa.data

import android.content.Context
import androidx.biometric.BiometricManager
import androidx.biometric.BiometricManager.Authenticators.BIOMETRIC_WEAK
import androidx.biometric.BiometricManager.Authenticators.DEVICE_CREDENTIAL
import androidx.biometric.BiometricPrompt
import androidx.core.content.ContextCompat
import androidx.fragment.app.FragmentActivity
import kotlinx.coroutines.flow.MutableStateFlow

/**
 * The optional lock on the app's screens. It uses whatever the phone already has:
 * fingerprint, face, PIN, pattern or password. The app never sees any of them,
 * Android only says yes or no.
 *
 * The lock covers the list of recordings and the settings. Starting and stopping
 * from the notification and the widget work without it, as they do on a locked phone.
 */
object AppLock {
    private const val ALLOWED = BIOMETRIC_WEAK or DEVICE_CREDENTIAL

    val locked = MutableStateFlow(false)

    fun start(settings: Settings) {
        locked.value = settings.appLock
    }

    /** The app left the screen. */
    fun onBackground(settings: Settings) {
        if (settings.appLock) locked.value = true
    }

    /** False when the phone has no screen lock at all. */
    fun available(context: Context): Boolean =
        BiometricManager.from(context).canAuthenticate(ALLOWED) == BiometricManager.BIOMETRIC_SUCCESS

    fun prompt(activity: FragmentActivity, title: String, subtitle: String, onResult: (Boolean) -> Unit) {
        val prompt = BiometricPrompt(
            activity,
            ContextCompat.getMainExecutor(activity),
            object : BiometricPrompt.AuthenticationCallback() {
                override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) {
                    locked.value = false
                    onResult(true)
                }

                override fun onAuthenticationError(errorCode: Int, errString: CharSequence) = onResult(false)
            },
        )
        prompt.authenticate(
            BiometricPrompt.PromptInfo.Builder()
                .setTitle(title)
                .setSubtitle(subtitle)
                .setAllowedAuthenticators(ALLOWED)
                .build(),
        )
    }
}
