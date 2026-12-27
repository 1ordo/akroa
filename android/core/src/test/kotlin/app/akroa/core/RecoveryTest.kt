// SPDX-License-Identifier: LicenseRef-Akroa
package app.akroa.core

import kotlin.test.BeforeTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

class RecoveryTest {
    private val clock = TestClock()
    private lateinit var store: RecordingStore

    @BeforeTest fun setUp() {
        store = RecordingStore(tempDir(), clock)
    }

    @Test fun anUnfinishedRecordingIsKeptAndSaidSo() {
        val meta = store.create(Mode.WORK, null, RATE)
        val audio = store.audioFile(meta.clientId)
        audio.append(adtsFrames(framesForMs(90_000)))
        audio.append(adtsFrames(1).copyOf(9)) // the frame being written when the battery died

        val kept = Recovery.run(store)

        assertEquals(1, kept.size)
        val r = kept.single()
        assertEquals(meta.clientId, r.clientId)
        assertTrue(r.recovered)
        assertEquals(LocalState.FINALIZED, r.state)
        assertEquals(EndReason.CRASH, r.endedReason)
        assertEquals(Mode.WORK, r.mode)
        assertTrue(r.track.durationMs in 89_990..90_030, "duration ${r.track.durationMs}")
        assertEquals(audio.length(), r.track.bytes)
        assertEquals(RecordingStore.sha256(audio), r.track.sha256)
        assertEquals(0L, audio.length() % 23, "the torn frame is gone")
        assertEquals(r.started.plusNanos(r.track.durationMs * 1_000_000), r.ended)
        assertTrue(r.endedAt!!.endsWith("+02:00"))
    }

    @Test fun runningTwiceChangesNothing() {
        val meta = store.create(Mode.PRIVATE, null, RATE)
        store.audioFile(meta.clientId).append(adtsFrames(framesForMs(5_000)))
        assertEquals(1, Recovery.run(store).size)
        val first = store.load(meta.clientId)
        assertEquals(0, Recovery.run(store).size)
        assertEquals(first, store.load(meta.clientId))
    }

    @Test fun anUnfinishedRecordingWithNoSoundIsRemoved() {
        val empty = store.create(Mode.PRIVATE, null, RATE)
        val blip = store.create(Mode.PRIVATE, null, RATE)
        store.audioFile(blip.clientId).append(adtsFrames(framesForMs(300)))

        assertTrue(Recovery.run(store).isEmpty())
        assertNull(store.load(empty.clientId))
        assertNull(store.load(blip.clientId))
        assertFalse(store.audioFile(blip.clientId).exists())
    }

    @Test fun soundWithoutADescriptionGetsOne() {
        val audio = store.audioFile("5c0f6f0e-0000-4000-8000-000000000001")
        audio.append(adtsFrames(framesForMs(10_000)))
        audio.setLastModified(clock.at.toEpochMilli())

        val r = Recovery.run(store).single()
        assertEquals(Mode.PRIVATE, r.mode, "an unknown recording is treated as private")
        assertTrue(r.recovered)
        assertTrue(r.track.durationMs in 9_990..10_030)
    }

    @Test fun finishedRecordingsAreLeftAlone() {
        val done = finished(store, clock.now().minusHours(1), 20_000)
        assertTrue(Recovery.run(store).isEmpty())
        assertEquals(done, store.load(done.clientId))
    }

    @Test fun soundAlreadyConfirmedByTheServerIsCleanedUp() {
        val done = finished(store, clock.now().minusHours(1), 20_000)
        // Killed between "server confirmed" and "remove the file".
        store.update(done.clientId) { it.copy(state = LocalState.CONFIRMED, audioPresent = false) }
        assertTrue(store.audioFile(done.clientId).exists())

        Recovery.run(store)

        assertFalse(store.audioFile(done.clientId).exists())
        assertNotNull(store.load(done.clientId))
    }

    @Test fun aHalfWrittenDescriptionIsIgnored() {
        store.dir.resolve("abc.json.tmp").writeText("{\"client_id\":")
        Recovery.run(store)
        assertFalse(store.dir.resolve("abc.json.tmp").exists())
    }
}
