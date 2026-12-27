// SPDX-License-Identifier: LicenseRef-Akroa
package app.akroa.rec

import android.Manifest
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import app.akroa.MainActivity
import app.akroa.R
import app.akroa.core.EndReason
import app.akroa.core.Mode

object Notifications {
    private const val CH_RECORDING = "recording"
    private const val CH_ALERTS = "alerts"

    const val ID_RECORDING = 1
    private const val ID_STOPPED = 2
    private const val ID_RECOVERED = 3
    private const val ID_CANT_START = 4
    private const val ID_UPLOAD = 5
    private const val ID_DROPPED = 6

    fun createChannels(context: Context) {
        val nm = context.getSystemService(NotificationManager::class.java)
        nm.createNotificationChannel(
            // Default importance keeps it in the main group, opened up with Stop and Forget in
            // reach on the lock screen. It is silenced here, so it never sounds over a talk.
            NotificationChannel(CH_RECORDING, context.getString(R.string.notif_channel_recording), NotificationManager.IMPORTANCE_DEFAULT).apply {
                description = context.getString(R.string.notif_channel_recording_desc)
                lockscreenVisibility = NotificationCompat.VISIBILITY_PUBLIC
                setSound(null, null)
                enableVibration(false)
                enableLights(false)
                setShowBadge(false)
            },
        )
        nm.createNotificationChannel(
            NotificationChannel(CH_ALERTS, context.getString(R.string.notif_channel_alerts), NotificationManager.IMPORTANCE_HIGH).apply {
                description = context.getString(R.string.notif_channel_alerts_desc)
                lockscreenVisibility = NotificationCompat.VISIBILITY_PUBLIC
            },
        )
    }

    fun modeName(context: Context, mode: Mode): String =
        context.getString(if (mode == Mode.WORK) R.string.mode_work else R.string.mode_private)

    /**
     * The notification that stays up while the microphone is on: a running
     * timer, Stop, and Forget. Public on the lock screen.
     *
     * Forget is two taps. The first swaps the buttons for "Yes, forget" and
     * "Keep" for a few seconds, so a pocket or a slip cannot erase ten minutes.
     */
    fun recording(context: Context, mode: Mode, startedWall: Long, waiting: Boolean, askForget: Boolean): android.app.Notification {
        val name = modeName(context, mode)
        val b = NotificationCompat.Builder(context, CH_RECORDING)
            .setSmallIcon(R.drawable.ic_mark)
            .setColor(ContextCompat.getColor(context, R.color.record_red))
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setCategory(NotificationCompat.CATEGORY_SERVICE)
            .setPriority(NotificationCompat.PRIORITY_DEFAULT)
            .setSilent(true)
            .setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE)
            .setUsesChronometer(true)
            .setShowWhen(true)
            .setWhen(startedWall)
            .setContentIntent(openApp(context))
            // Android 14 lets a person swipe this away. It comes straight back while recording.
            .setDeleteIntent(service(context, RecorderService.ACTION_REPOST, 10))

        if (askForget) {
            b.setContentTitle(context.getString(R.string.notif_forget_ask))
            b.setContentText(context.getString(R.string.notif_forget_ask_text))
            b.addAction(R.drawable.ic_forget, context.getString(R.string.notif_forget_yes), service(context, RecorderService.ACTION_FORGET, 11))
            b.addAction(R.drawable.ic_check, context.getString(R.string.notif_forget_no), service(context, RecorderService.ACTION_FORGET_NO, 12))
        } else {
            b.setContentTitle(context.getString(if (waiting) R.string.notif_waiting_title else R.string.notif_recording_title, name))
            b.setContentText(context.getString(if (waiting) R.string.notif_waiting_text else R.string.notif_recording_text))
            b.addAction(R.drawable.ic_stop, context.getString(R.string.stop), service(context, RecorderService.ACTION_STOP, 13))
            b.addAction(R.drawable.ic_forget, context.getString(R.string.forget_10), service(context, RecorderService.ACTION_FORGET_ASK, 14))
        }
        return b.build()
    }

    /** A recording ended for a reason other than the person stopping it. */
    fun stopped(context: Context, reason: EndReason) {
        val (title, text) = when (reason) {
            EndReason.CALL -> R.string.stopped_call_title to R.string.stopped_call_text
            EndReason.MIC_TAKEN -> R.string.stopped_mic_taken_title to R.string.stopped_mic_taken_text
            EndReason.MIC_SILENT -> R.string.stopped_mic_silent_title to R.string.stopped_mic_silent_text
            else -> R.string.stopped_error_title to R.string.stopped_error_text
        }
        alert(context, ID_STOPPED, context.getString(title), context.getString(text))
    }

    /** A recording was shorter than the shortest length and was not kept. */
    fun dropped(context: Context, seconds: Int, minimum: Int) {
        alert(
            context, ID_DROPPED, context.getString(R.string.dropped_title),
            context.resources.getQuantityString(R.plurals.dropped_short, seconds, seconds, minimum),
        )
    }

    /** The server refused a recording for a reason that trying again will not fix. */
    fun uploadFailed(context: Context, message: String) {
        alert(context, ID_UPLOAD, context.getString(R.string.upload_failed_title), context.getString(R.string.upload_failed_text, message))
    }

    fun recovered(context: Context, count: Int) {
        val title = context.resources.getQuantityString(R.plurals.recovered, count, count)
        alert(context, ID_RECOVERED, title, context.getString(R.string.recovered_text))
    }

    fun cantStart(context: Context, title: Int, text: Int) =
        alert(context, ID_CANT_START, context.getString(title), context.getString(text))

    fun clearCantStart(context: Context) = NotificationManagerCompat.from(context).cancel(ID_CANT_START)

    private fun alert(context: Context, id: Int, title: String, text: String) {
        if (ContextCompat.checkSelfPermission(context, Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED &&
            android.os.Build.VERSION.SDK_INT >= 33
        ) {
            return
        }
        val n = NotificationCompat.Builder(context, CH_ALERTS)
            .setSmallIcon(R.drawable.ic_mark)
            .setColor(ContextCompat.getColor(context, R.color.record_red))
            .setContentTitle(title)
            .setContentText(text)
            .setStyle(NotificationCompat.BigTextStyle().bigText(text))
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setAutoCancel(true)
            .setContentIntent(openApp(context))
            .build()
        NotificationManagerCompat.from(context).notify(id, n)
    }

    private fun openApp(context: Context): PendingIntent = PendingIntent.getActivity(
        context, 0,
        Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
        PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
    )

    private fun service(context: Context, action: String, code: Int): PendingIntent = PendingIntent.getService(
        context, code,
        Intent(context, RecorderService::class.java).setAction(action),
        PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
    )
}
