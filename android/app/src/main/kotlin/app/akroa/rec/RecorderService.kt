// SPDX-License-Identifier: LicenseRef-Akroa
package app.akroa.rec

import android.Manifest
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.media.AudioManager
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import android.util.Log
import androidx.core.app.NotificationManagerCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.ProcessLifecycleOwner
import app.akroa.R
import app.akroa.core.EndReason
import app.akroa.core.Forget
import app.akroa.core.Mode
import app.akroa.core.RecordingMeta
import app.akroa.graph

/**
 * The foreground service that owns the microphone.
 *
 * It starts only because a person pressed something: the button in the app,
 * the widget, or the tile. It is not sticky, so after a kill it stays off. A
 * call ends it, and it stays off then too.
 */
class RecorderService : Service(), RecorderEngine.Listener {
    private val main = Handler(Looper.getMainLooper())
    private var engine: RecorderEngine? = null
    private var stopping = false
    private var restartWhenStopped = false
    private var wakeLock: PowerManager.WakeLock? = null

    /**
     * The wake lock is taken for two hours and taken again every hour while recording. A talk
     * can last all day, and a lock with an end means Android cleans up after a crash.
     */
    private val holdWakeLock = object : Runnable {
        override fun run() {
            val lock = wakeLock ?: return
            lock.acquire(WAKE_LOCK_MS)
            main.postDelayed(this, WAKE_LOCK_MS / 2)
        }
    }
    private var mode = Mode.PRIVATE
    private var startedWall = 0L
    private var waiting = false
    private var askForgetUntil = 0L
    /** The shortest length this session was started with, and the length of what it dropped. */
    private var minimumSeconds = 0
    private var droppedMs: Long? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_START -> begin()
            ACTION_STOP -> end()
            ACTION_FORGET_ASK -> askForget()
            ACTION_FORGET_NO -> {
                askForgetUntil = 0
                repost()
            }
            ACTION_FORGET -> {
                askForgetUntil = 0
                val e = engine
                if (e != null && !stopping) e.forgetLastTen() else forgetWhileIdle()
            }
            ACTION_MODE -> {
                mode = if (intent.getStringExtra(EXTRA_MODE) == Mode.WORK.wire) Mode.WORK else Mode.PRIVATE
                engine?.setMode(mode)
                (RecorderBus.state.value as? RecState.Active)?.let { RecorderBus.state.value = it.copy(mode = mode) }
                repost()
            }
            ACTION_REPOST -> repost()
        }
        if (engine == null) quit()
        return START_NOT_STICKY
    }

    private fun begin() {
        if (engine != null) {
            // Pressed again while the last recording is still closing: start once it has.
            if (stopping) restartWhenStopped = true
            return
        }
        val graph = graph
        mode = graph.modeChoice.next
        startedWall = System.currentTimeMillis()
        waiting = false
        askForgetUntil = 0

        if (ContextCompat.checkSelfPermission(this, Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
            return refuse(R.string.cant_start_title, R.string.cant_start_permission)
        }
        try {
            ServiceCompat.startForeground(
                this, Notifications.ID_RECORDING,
                Notifications.recording(this, mode, startedWall, waiting = false, askForget = false),
                // Android 10 does not know this type yet and ServiceCompat leaves it out there.
                @Suppress("InlinedApi") ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE,
            )
        } catch (e: Exception) {
            // Android refuses a microphone service that was not started by a visible app,
            // a notification or a widget.
            Log.w(TAG, "foreground start refused", e)
            return refuse(R.string.cant_start_title, R.string.cant_start_background)
        }
        if (RecorderEngine.inCall(getSystemService(AudioManager::class.java))) {
            return refuse(R.string.cant_start_call_title, R.string.cant_start_call_text)
        }
        val rules = graph.keepRules
        minimumSeconds = (rules.minimumMs / 1000).toInt()
        droppedMs = null
        val e = RecorderEngine(
            this, graph.store, graph.ops, graph.settings.audioSource, mode, this, rules,
            TestFlags.keepZeros(this), TestFlags.silenceMs(this),
        )
        if (!e.start()) {
            return refuse(R.string.cant_start_mic_title, R.string.cant_start_mic_text)
        }
        engine = e
        stopping = false
        Notifications.clearCantStart(this)
        wakeLock = getSystemService(PowerManager::class.java)
            .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "akroa:recording")
            .apply { setReferenceCounted(false) }
        holdWakeLock.run()
        RecorderBus.notice.value = null
        RecorderBus.state.value = RecState.Active(SystemClock.elapsedRealtime(), startedWall, mode)
    }

    private fun refuse(title: Int, text: Int) {
        Notifications.cantStart(this, title, text)
        RecorderBus.state.value = RecState.Idle
    }

    private fun end() {
        val e = engine ?: return
        if (stopping) return
        stopping = true
        restartWhenStopped = false
        e.stop(EndReason.USER)
        // The screen answers at once. The file is closed a moment later, on the recorder thread.
        RecorderBus.state.value = RecState.Idle
    }

    private fun askForget() {
        if (engine == null) return
        askForgetUntil = SystemClock.elapsedRealtime() + ASK_FORGET_MS
        repost()
        main.postDelayed({
            if (askForgetUntil != 0L && SystemClock.elapsedRealtime() >= askForgetUntil) {
                askForgetUntil = 0
                repost()
            }
        }, ASK_FORGET_MS + 50)
    }

    private fun forgetWhileIdle() {
        val graph = graph
        val result = Forget.apply(graph.store, graph.ops)
        graph.refresh()
        RecorderBus.notice.value = Notice.Forgot(result.removedMs)
        AfterRecording.changed(this)
    }

    private fun repost() {
        if (engine == null || stopping) return
        val asking = SystemClock.elapsedRealtime() < askForgetUntil
        NotificationManagerCompat.from(this).let {
            if (ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED ||
                android.os.Build.VERSION.SDK_INT < 33
            ) {
                it.notify(Notifications.ID_RECORDING, Notifications.recording(this, mode, startedWall, waiting, asking))
            }
        }
    }

    private fun quit() {
        ServiceCompat.stopForeground(this, ServiceCompat.STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    // --- Engine callbacks. They arrive on the recorder thread. ---

    override fun onWaitingChanged(waiting: Boolean) { main.post {
        this.waiting = waiting
        (RecorderBus.state.value as? RecState.Active)?.let { RecorderBus.state.value = it.copy(waiting = waiting) }
        repost()
    } }

    override fun onPartFinished(meta: RecordingMeta?) { main.post {
        graph.refresh()
        AfterRecording.changed(this)
    } }

    override fun onDropped(durationMs: Long) { main.post { droppedMs = durationMs } }

    override fun onForgot(result: Forget.Result) { main.post {
        graph.refresh()
        RecorderBus.notice.value = Notice.Forgot(result.removedMs)
        AfterRecording.changed(this)
        repost()
    } }

    override fun onEnded(reason: EndReason) { main.post {
        engine = null
        stopping = false
        main.removeCallbacks(holdWakeLock)
        wakeLock?.let { if (it.isHeld) it.release() }
        wakeLock = null
        val graph = graph
        graph.refresh()
        val dropped = droppedMs
        droppedMs = null
        if (reason != EndReason.USER) Notifications.stopped(this, reason)
        if (dropped != null) {
            // Never dropped in silence: the screen says so, and so does a notification when the
            // app is not in front, as after a stop from the widget, the tile or the notification.
            val seconds = (dropped / 1000).toInt().coerceAtLeast(1)
            RecorderBus.notice.value = Notice.Dropped(seconds, minimumSeconds, reason.takeIf { it != EndReason.USER })
            if (!ProcessLifecycleOwner.get().lifecycle.currentState.isAtLeast(Lifecycle.State.STARTED)) {
                Notifications.dropped(this, seconds, minimumSeconds)
            }
        } else if (reason != EndReason.USER) {
            RecorderBus.notice.value = Notice.Stopped(reason)
        }
        if (restartWhenStopped) {
            restartWhenStopped = false
            begin()
            if (engine != null) return@post
        }
        graph.modeChoice.sessionEnded()
        RecorderBus.state.value = RecState.Idle
        AfterRecording.changed(this)
        quit()
    } }

    override fun onDestroy() {
        // Android is taking the service down. Close the file properly on the way out.
        engine?.stop(EndReason.USER)
        main.removeCallbacks(holdWakeLock)
        wakeLock?.let { if (it.isHeld) it.release() }
        super.onDestroy()
    }

    companion object {
        private const val TAG = "Akroa"
        private const val WAKE_LOCK_MS = 2 * 60 * 60 * 1000L
        private const val ASK_FORGET_MS = 8_000L

        const val ACTION_START = "app.akroa.START"
        const val ACTION_STOP = "app.akroa.STOP"
        const val ACTION_FORGET_ASK = "app.akroa.FORGET_ASK"
        const val ACTION_FORGET_NO = "app.akroa.FORGET_NO"
        const val ACTION_FORGET = "app.akroa.FORGET"
        const val ACTION_MODE = "app.akroa.MODE"
        const val ACTION_REPOST = "app.akroa.REPOST"
        const val EXTRA_MODE = "mode"

        private fun intent(context: Context, action: String) =
            Intent(context, RecorderService::class.java).setAction(action)

        /**
         * Call only while the app is on screen. The screen flips to "recording"
         * at once, and the microphone follows within a fraction of a second.
         */
        fun start(context: Context) {
            if (RecorderBus.state.value is RecState.Idle) {
                RecorderBus.state.value = RecState.Active(
                    SystemClock.elapsedRealtime(), System.currentTimeMillis(), context.graph.modeChoice.next, starting = true,
                )
            }
            ContextCompat.startForegroundService(context, intent(context, ACTION_START))
        }

        fun stop(context: Context) = send(context, intent(context, ACTION_STOP))

        fun forget(context: Context) = send(context, intent(context, ACTION_FORGET))

        fun setMode(context: Context, mode: Mode) {
            val state = RecorderBus.state.value
            if (state is RecState.Active) {
                send(context, intent(context, ACTION_MODE).putExtra(EXTRA_MODE, mode.wire))
            } else {
                context.graph.modeChoice.choose(mode)
            }
        }

        private fun send(context: Context, intent: Intent) {
            try {
                context.startService(intent)
            } catch (e: IllegalStateException) {
                Log.w(TAG, "service not reachable from the background", e)
            }
        }
    }
}
