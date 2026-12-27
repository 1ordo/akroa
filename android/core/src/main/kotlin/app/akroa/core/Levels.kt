// SPDX-License-Identifier: LicenseRef-Akroa
package app.akroa.core

import kotlin.math.log10
import kotlin.math.sqrt

/** Loudness of a block of 16-bit samples in dB relative to full scale. Digital zero is [FLOOR_DB]. */
object Levels {
    const val FLOOR_DB = -120.0

    fun rmsDb(samples: ShortArray, offset: Int, count: Int): Double {
        if (count <= 0) return FLOOR_DB
        var sum = 0.0
        for (i in offset until offset + count) {
            val s = samples[i].toDouble()
            sum += s * s
        }
        val rms = sqrt(sum / count) / 32768.0
        return if (rms <= 1e-6) FLOOR_DB else 20 * log10(rms)
    }

    fun allZero(samples: ShortArray, offset: Int, count: Int): Boolean {
        for (i in offset until offset + count) if (samples[i].toInt() != 0) return false
        return true
    }
}

/**
 * Decides when a quiet room ends one recording and when sound starts the next.
 *
 * "Sound" is judged against the room, not against a fixed number: the quietest
 * moment of the last twenty seconds is taken as the room's own noise, and a
 * window counts as sound when it rises [marginDb] above that. The threshold is
 * held between [minThresholdDb] and [maxThresholdDb], so anything clearly
 * audible always counts, whatever the room is doing.
 *
 * Time is counted in milliseconds of sound fed in, not by the clock, which
 * keeps this exact and testable.
 */
class SilenceSplitter(
    private val silenceMs: Long = 5 * 60_000L,
    private val tailMs: Long = 1500,
    private val marginDb: Double = 8.0,
    private val minThresholdDb: Double = -65.0,
    private val maxThresholdDb: Double = -40.0,
    floorWindowMs: Long = 20_000,
    warmupMs: Long = 1000,
    private val windowMs: Long = 100,
) {
    sealed interface Event {
        data object None : Event
        /** Close the current recording, keeping its first [keepMs]. Nothing was heard when [hadSound] is false. */
        data class Split(val keepMs: Long, val hadSound: Boolean) : Event
        /** Sound again after a split: start a new recording. */
        data object Resume : Event
    }

    private val floorWindows = (floorWindowMs / windowMs).toInt().coerceAtLeast(1)
    private val warmupWindows = warmupMs / windowMs
    private val recent = ArrayDeque<Pair<Long, Double>>() // (window number, dB), increasing dB: a sliding minimum
    private var windowNo = 0L
    private var partMs = 0L
    private var lastSoundMs = 0L
    private var hadSound = false

    var waiting = false
        private set

    val thresholdDb: Double
        get() {
            // Until the room has been heard for a moment its noise is unknown, and
            // only what is clearly audible counts.
            if (windowNo < warmupWindows) return maxThresholdDb
            val floor = recent.firstOrNull()?.second ?: Levels.FLOOR_DB
            return (floor + marginDb).coerceIn(minThresholdDb, maxThresholdDb)
        }

    /** Call when a new recording starts for a reason other than [Event.Resume]. */
    fun startPart() {
        partMs = 0
        lastSoundMs = 0
        hadSound = false
        waiting = false
    }

    /** Feed the loudness of the next [windowMs] of sound. */
    fun onWindow(db: Double): Event {
        val threshold = thresholdDb
        while (recent.isNotEmpty() && recent.last().second >= db) recent.removeLast()
        recent.addLast(windowNo to db)
        while (recent.first().first <= windowNo - floorWindows) recent.removeFirst()
        windowNo++

        val sound = db >= threshold
        if (waiting) {
            if (!sound) return Event.None
            waiting = false
            partMs = windowMs
            lastSoundMs = partMs
            hadSound = true
            return Event.Resume
        }
        partMs += windowMs
        if (sound) {
            lastSoundMs = partMs
            hadSound = true
            return Event.None
        }
        if (partMs - lastSoundMs >= silenceMs) {
            waiting = true
            return Event.Split(keepMs = if (hadSound) lastSoundMs + tailMs else 0, hadSound = hadSound)
        }
        return Event.None
    }
}

/**
 * Notices when the microphone delivers exact digital zero, which a real
 * microphone never does for long. Android hands an app zeros when a call or
 * another app has the microphone, or when the microphone switch is off.
 */
class ZeroGuard(private val limitMs: Long = 3000) {
    private var zeroMs = 0L

    /** Returns how many milliseconds of zeros to cut once the limit is reached, else null. */
    fun onBlock(allZero: Boolean, blockMs: Long): Long? {
        if (!allZero) {
            zeroMs = 0
            return null
        }
        zeroMs += blockMs
        return if (zeroMs >= limitMs) zeroMs else null
    }

    fun reset() {
        zeroMs = 0
    }
}
