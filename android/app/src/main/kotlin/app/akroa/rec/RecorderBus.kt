// SPDX-License-Identifier: LicenseRef-Akroa
package app.akroa.rec

import app.akroa.core.EndReason
import app.akroa.core.Mode
import kotlinx.coroutines.flow.MutableStateFlow

sealed interface RecState {
    data object Idle : RecState

    data class Active(
        /** SystemClock.elapsedRealtime() at the start of the session, for the on-screen timer. */
        val startedElapsed: Long,
        /** Wall-clock time of the same moment, for the notification's timer. */
        val startedWall: Long,
        val mode: Mode,
        /** Quiet for five minutes: the microphone is on, but nothing is being saved until there is sound. */
        val waiting: Boolean = false,
        /** The button was pressed and the microphone is opening. */
        val starting: Boolean = false,
    ) : RecState
}

/** Something the person should be told the next time they look at the app. */
sealed interface Notice {
    data class Stopped(val reason: EndReason) : Notice
    data class Forgot(val removedMs: Long) : Notice
    /**
     * The recording was [seconds] long, under the shortest length of [minimum], and was not
     * kept. [reason] is set when something other than the person ended it.
     */
    data class Dropped(val seconds: Int, val minimum: Int, val reason: EndReason? = null) : Notice
}

/** What the recorder is doing right now, for the screen, the widget and the tile. */
object RecorderBus {
    val state = MutableStateFlow<RecState>(RecState.Idle)

    /** Loudness from 0 to 1, about ten times a second while recording. */
    val level = MutableStateFlow(0f)

    val notice = MutableStateFlow<Notice?>(null)
}
