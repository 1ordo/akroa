// SPDX-License-Identifier: LicenseRef-Akroa
package app.akroa.core

import app.akroa.mock.MockAkroaServer
import kotlin.test.AfterTest
import kotlin.test.BeforeTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertIs
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** What is kept when a recording ends, and what is allowed to leave the phone. */
class KeepRulesTest {
    private val clock = TestClock()
    private lateinit var store: RecordingStore
    private lateinit var ops: ServerOps
    private lateinit var server: MockAkroaServer
    private lateinit var sync: Sync

    private val fifteen = KeepRules(minimumMs = 15_000)
    private val stays = KeepRules(holdPrivate = true)

    @BeforeTest fun setUp() {
        store = RecordingStore(tempDir(), clock)
        ops = ServerOps(store.dir)
        server = MockAkroaServer()
        sync = Sync(store, ops, AkroaApi(server.baseUrl, "test-token"))
    }

    @AfterTest fun tearDown() = server.close()

    /** A recording still being written, with [ms] of sound in it. */
    private fun live(ms: Long, mode: Mode = Mode.WORK, previous: String? = null): RecordingMeta {
        val meta = store.create(mode, previous, RATE, clock.now().minusMinutes(5))
        store.audioFile(meta.clientId).append(adtsFrames(framesForMs(ms)))
        return meta
    }

    // --- the shortest length

    @Test fun aRecordingUnderTheShortestLengthIsRemovedAndItsLengthReported() {
        val r = live(4_000)
        val closed = assertIs<RecordingStore.Closed.TooShort>(store.close(r.clientId, EndReason.USER, fifteen))
        assertTrue(closed.durationMs in 3_900..4_100, "it says how long it was: ${closed.durationMs}")
        assertNull(store.load(r.clientId))
        assertFalse(store.audioFile(r.clientId).exists(), "the sound goes with it")
    }

    @Test fun aRecordingAtOrOverTheShortestLengthIsKept() {
        val r = live(16_000)
        val kept = assertIs<RecordingStore.Closed.Kept>(store.close(r.clientId, EndReason.USER, fifteen)).meta
        assertEquals(LocalState.FINALIZED, kept.state)
        assertTrue(store.audioFile(r.clientId).exists())
    }

    @Test fun zeroKeepsEveryRecording() {
        val r = live(2_000)
        assertIs<RecordingStore.Closed.Kept>(store.close(r.clientId, EndReason.USER, KeepRules(minimumMs = 0)))
    }

    @Test fun aShortPartClosedByAQuietRoomIsKept() {
        val r = live(6_000)
        assertIs<RecordingStore.Closed.Kept>(store.close(r.clientId, EndReason.SILENCE, fifteen), "the session goes on")
    }

    @Test fun aShortLastPartOfALongMeetingIsKept() {
        val first = finished(store, clock.now().minusHours(1), 40_000, Mode.WORK)
        val last = live(5_000, previous = first.clientId)
        assertIs<RecordingStore.Closed.Kept>(store.close(last.clientId, EndReason.USER, fifteen))
    }

    @Test fun aShortRecordingCutOffByACallIsRemovedToo() {
        val r = live(5_000)
        assertIs<RecordingStore.Closed.TooShort>(store.close(r.clientId, EndReason.CALL, fifteen))
    }

    @Test fun whatACrashLeftBehindIsNeverDroppedForBeingShort() {
        val r = live(5_000)
        assertIs<RecordingStore.Closed.Kept>(store.close(r.clientId, EndReason.CRASH, fifteen, recovered = true))
    }

    @Test fun lessThanASecondIsStillRemovedWithoutARule() {
        val r = live(300)
        assertIs<RecordingStore.Closed.Empty>(store.close(r.clientId, EndReason.USER, KeepRules()))
        assertNull(store.load(r.clientId))
    }

    // --- Private stays on this phone

    @Test fun aPrivateRecordingIsHeldTheMomentItIsFinished() {
        val r = live(20_000, Mode.PRIVATE)
        val kept = assertIs<RecordingStore.Closed.Kept>(store.close(r.clientId, EndReason.USER, stays)).meta
        assertTrue(kept.held)
        assertEquals(HeldWhy.PRIVATE, kept.heldWhy)
        assertEquals(LocalState.FINALIZED, kept.state)
        assertFalse(kept.waitsToBeSent)
    }

    @Test fun aHeldRecordingIsNeverSentAndKeepsItsSound() {
        val r = live(20_000, Mode.PRIVATE)
        store.close(r.clientId, EndReason.USER, stays)

        val report = sync.run()
        assertEquals(0, report.confirmed)
        assertFalse(report.retry, "there is nothing to try again")
        assertTrue(server.log.isEmpty(), "the server was not told about it: ${server.log}")
        assertTrue(store.audioFile(r.clientId).exists())
        assertEquals(Sync.Outcome.Skipped, sync.upload(r.clientId))
    }

    @Test fun aWorkRecordingIsNotHeld() {
        val r = live(20_000, Mode.WORK)
        val kept = assertIs<RecordingStore.Closed.Kept>(store.close(r.clientId, EndReason.USER, stays)).meta
        assertFalse(kept.held)
        assertEquals(1, sync.run().confirmed)
    }

    @Test fun switchingToPrivateWhileRecordingHoldsItAtTheEnd() {
        val r = live(20_000, Mode.WORK)
        Modes.change(store, r.clientId, Mode.PRIVATE, holdPrivate = true)
        assertFalse(store.load(r.clientId)!!.held, "nothing is held while it is still being written")
        assertTrue(assertIs<RecordingStore.Closed.Kept>(store.close(r.clientId, EndReason.USER, stays)).meta.held)
    }

    @Test fun withTheRuleOffAPrivateRecordingGoesUpAsBefore() {
        val r = live(20_000, Mode.PRIVATE)
        store.close(r.clientId, EndReason.USER, KeepRules(holdPrivate = false))
        assertEquals(1, sync.run().confirmed)
        assertEquals("private", server.recordings.getValue(r.clientId).mode)
    }

    @Test fun sendingAHeldRecordingReleasesIt() {
        val r = live(20_000, Mode.PRIVATE)
        store.close(r.clientId, EndReason.USER, stays)
        val freed = assertNotNull(Hold.release(store, r.clientId))
        assertFalse(freed.held)
        assertNull(freed.heldWhy)
        assertEquals(1, sync.run().confirmed)
        assertEquals("private", server.recordings.getValue(r.clientId).mode, "it goes up as what it is")
    }

    @Test fun turningAnUnsentRecordingPrivateHoldsItAndWorkLetsItGo() {
        val r = finished(store, clock.now().minusHours(1), 20_000, Mode.WORK)
        val held = assertNotNull(Modes.change(store, r.clientId, Mode.PRIVATE, holdPrivate = true))
        assertTrue(held.held)
        assertEquals(HeldWhy.PRIVATE, held.heldWhy)
        assertEquals(0, sync.run().confirmed)

        val freed = assertNotNull(Modes.change(store, r.clientId, Mode.WORK, holdPrivate = true))
        assertFalse(freed.held)
        assertEquals(1, sync.run().confirmed)
        assertEquals("work", server.recordings.getValue(r.clientId).mode)
    }

    @Test fun turningWorkDoesNotReleaseARecordingHeldForAnotherReason() {
        val r = finished(store, clock.now().minusHours(1), 20_000, Mode.PRIVATE)
        store.update(r.clientId) { it.copy(held = true, heldWhy = null) }
        val still = assertNotNull(Modes.change(store, r.clientId, Mode.WORK, holdPrivate = true))
        assertTrue(still.held)
        assertEquals(0, sync.run().confirmed)
    }

    @Test fun aRecordingTheServerAlreadyHasIsNotHeldByAModeChange() {
        val r = finished(store, clock.now().minusHours(1), 20_000, Mode.WORK)
        sync.run()
        val changed = assertNotNull(Modes.change(store, r.clientId, Mode.PRIVATE, holdPrivate = true))
        assertFalse(changed.held, "the server has it: the change is sent, and the server keeps it unprocessed")
        assertTrue(changed.modeChangePending)
    }

    @Test fun aPrivateRecordingFoundAfterACrashIsHeldToo() {
        val r = live(8_000, Mode.PRIVATE)
        val kept = Recovery.run(store, holdPrivate = true).single()
        assertEquals(r.clientId, kept.clientId)
        assertTrue(kept.held)
        assertTrue(kept.recovered)
        assertEquals(0, sync.run().confirmed)
    }

    @Test fun deletingAHeldRecordingAsksNothingOfTheServer() {
        val r = live(20_000, Mode.PRIVATE)
        store.close(r.clientId, EndReason.USER, stays)
        assertTrue(Delete.apply(store, ops, r.clientId))
        assertNull(store.load(r.clientId))
        assertFalse(store.audioFile(r.clientId).exists())
        assertTrue(ops.pending().isEmpty())
    }

    @Test fun aRecordingFileFromBeforeTheRulesStillLoads() {
        val r = finished(store, clock.now().minusHours(1), 20_000, Mode.PRIVATE)
        val file = store.metaFile(r.clientId)
        val old = file.readText().lines().filterNot { it.contains("\"held") || it.contains("\"server_reason\"") }.joinToString("\n")
        file.writeText(old)
        val loaded = assertNotNull(store.load(r.clientId))
        assertFalse(loaded.held)
        assertNull(loaded.heldWhy)
        assertTrue(loaded.waitsToBeSent, "what was waiting before the update still goes up")
    }
}
