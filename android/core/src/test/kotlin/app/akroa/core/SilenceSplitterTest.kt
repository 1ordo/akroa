// SPDX-License-Identifier: LicenseRef-Akroa
package app.akroa.core

import app.akroa.core.SilenceSplitter.Event
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertIs
import kotlin.test.assertTrue

class SilenceSplitterTest {
    private val speech = -30.0
    private val room = -62.0

    /** Feeds [ms] of sound at [db] and returns every event that is not None. */
    private fun SilenceSplitter.feed(ms: Long, db: Double): List<Event> =
        (0 until ms / 100).map { onWindow(db) }.filter { it != Event.None }

    @Test fun talkWithPausesNeverSplits() {
        val s = SilenceSplitter()
        repeat(20) {
            assertTrue(s.feed(40_000, speech).isEmpty())
            assertTrue(s.feed(4 * 60_000 + 59_000, room).isEmpty(), "4:59 of quiet is not enough")
        }
    }

    @Test fun fiveQuietMinutesEndTheRecordingWhereTheTalkEnded() {
        val s = SilenceSplitter()
        s.feed(60_000, speech)
        val events = s.feed(5 * 60_000, room)
        val split = assertIs<Event.Split>(events.single())
        assertTrue(split.hadSound)
        assertEquals(60_000L + 1500, split.keepMs, "keeps the talk and a short tail, not the five quiet minutes")
        assertTrue(s.waiting)
    }

    @Test fun theNextSoundStartsANewRecording() {
        val s = SilenceSplitter()
        s.feed(10_000, speech)
        s.feed(5 * 60_000, room)
        assertTrue(s.feed(30 * 60_000, room).isEmpty(), "nothing happens while the room stays quiet")
        assertEquals(listOf<Event>(Event.Resume), s.feed(100, speech))
        assertFalse(s.waiting)
        // And the new one can end the same way.
        s.feed(20_000, speech)
        val split = assertIs<Event.Split>(s.feed(5 * 60_000, room).single())
        assertEquals(20_100L + 1500, split.keepMs)
    }

    @Test fun aRecordingThatNeverHeardAnythingKeepsNothing() {
        val s = SilenceSplitter()
        val split = assertIs<Event.Split>(s.feed(5 * 60_000, room).single())
        assertFalse(split.hadSound)
        assertEquals(0L, split.keepMs)
    }

    @Test fun aNoisyRoomIsJudgedAgainstItsOwnNoise() {
        val s = SilenceSplitter()
        val fan = -48.0
        s.feed(30_000, fan)
        // Speech only 10 dB over a loud fan still counts as sound.
        s.feed(10_000, -38.0)
        assertTrue(s.feed(4 * 60_000, fan).isEmpty())
        val split = assertIs<Event.Split>(s.feed(60_000, fan).single())
        assertTrue(split.hadSound)
        // In a silent room that same fan counts as sound when it starts, until it
        // has gone on long enough to be the room's own noise.
        val quiet = SilenceSplitter()
        quiet.feed(30_000, -80.0)
        assertTrue(quiet.feed(5 * 60_000, fan).isEmpty())
        assertIs<Event.Split>(quiet.feed(60_000, fan).single())
    }

    @Test fun anythingClearlyAudibleAlwaysCounts() {
        val s = SilenceSplitter()
        // A steady loud sound never becomes "the room's own noise".
        assertTrue(s.feed(20 * 60_000, -35.0).isEmpty())
    }

    @Test fun quietSpeechInAQuietRoomIsNotLost() {
        val s = SilenceSplitter()
        s.feed(30_000, -85.0)
        s.feed(5 * 60_000, -85.0)
        assertTrue(s.waiting)
        assertEquals(listOf<Event>(Event.Resume), s.feed(100, -60.0), "far-away speech at -60 dBFS wakes it up")
    }

    @Test fun digitalZeroIsCaughtQuickly() {
        val g = ZeroGuard(limitMs = 3000)
        repeat(29) { assertEquals(null, g.onBlock(allZero = true, blockMs = 100)) }
        assertEquals(3000L, g.onBlock(allZero = true, blockMs = 100))
        g.reset()
        repeat(20) { g.onBlock(true, 100) }
        assertEquals(null, g.onBlock(false, 100), "one real sample and the count starts again")
        repeat(29) { assertEquals(null, g.onBlock(true, 100)) }
    }

    @Test fun levelsAreMeasuredInDbFullScale() {
        val full = ShortArray(480) { if (it % 2 == 0) Short.MAX_VALUE else Short.MIN_VALUE }
        assertTrue(Levels.rmsDb(full, 0, full.size) > -0.1)
        val zero = ShortArray(480)
        assertEquals(Levels.FLOOR_DB, Levels.rmsDb(zero, 0, zero.size))
        assertTrue(Levels.allZero(zero, 0, zero.size))
        val tenth = ShortArray(480) { if (it % 2 == 0) 3277 else -3277 }
        assertEquals(-20.0, Levels.rmsDb(tenth, 0, tenth.size), 0.1)
    }
}
