// SPDX-License-Identifier: LicenseRef-Akroa
package app.akroa.quick

import android.Manifest
import android.app.Activity
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import androidx.core.content.ContextCompat
import app.akroa.MainActivity
import app.akroa.graph
import app.akroa.rec.RecState
import app.akroa.rec.RecorderBus
import app.akroa.rec.RecorderService

/**
 * What a tap on the widget opens. It shows nothing and closes at once.
 *
 * Android lets the microphone service start only from something the person can
 * see. For the length of this tap the app is on screen, so the start is allowed
 * the ordinary way, with no special case to rely on.
 *
 * The widget says what it wants, start or stop, so a widget that still shows
 * "Stop" after the app was killed can never start a recording by mistake.
 */
class ToggleActivity : Activity() {
    private var handled = false

    override fun onResume() {
        super.onResume()
        if (handled) return
        handled = true
        val active = RecorderBus.state.value is RecState.Active
        when (intent?.action) {
            ACTION_STOP -> if (active) RecorderService.stop(this)
            ACTION_START -> when {
                active -> Unit
                // First launch not finished, or the microphone was never allowed: the app explains.
                !graph.settings.onboardingDone || !micAllowed(this) ->
                    startActivity(Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                else -> RecorderService.start(this)
            }
        }
        AkroaWidget.refresh(this)
        finish()
        @Suppress("DEPRECATION")
        overridePendingTransition(0, 0)
    }

    companion object {
        const val ACTION_START = "app.akroa.quick.START"
        const val ACTION_STOP = "app.akroa.quick.STOP"

        fun micAllowed(context: Context) =
            ContextCompat.checkSelfPermission(context, Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED

        fun pending(context: Context, action: String): PendingIntent = PendingIntent.getActivity(
            context,
            if (action == ACTION_START) 10 else 11,
            Intent(context, ToggleActivity::class.java).setAction(action)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_NO_ANIMATION),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
    }
}
