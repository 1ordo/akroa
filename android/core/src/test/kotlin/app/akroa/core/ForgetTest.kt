// SPDX-License-Identifier: LicenseRef-Akroa
package app.akroa.core

import kotlin.test.BeforeTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

class ForgetTest {
    private val clock = TestClock()
    private lateinit var store: RecordingStore
    private lateinit var ops: ServerOps
    private val now get() = clock.now()

    @BeforeTest fun setUp() {
        store = RecordingStore(tempDir(), clock)
        ops = ServerOps(store.dir)
    }

    @Test fun aRecordingInsideTheLastTenMinutesIsRemoved() {
        val r = finished(store, now.minusMinutes(8), 3 * 60_000)

        val result = Forget.apply(store, ops)

        assertNull(store.load(r.clientId))
        assertFalse(store.audioFile(r.clientId).exists())
        assertEquals(setOf(r.clientId), result.deleted)
        assertTrue(ops.all().isEmpty(), "the server never had it, so it is not asked anything")
        assertFalse(result.serverAsked)
    }

    @Test fun aRecordingThatStartedEarlierIsCutAtTheTenMinuteMark() {
        val r = finished(store, now.minusMinutes(15), 10 * 60_000) // 15 to 5 minutes ago
        val before = RecordingStore.sha256(store.audioFile(r.clientId))

        val result = Forget.apply(store, ops)

        val kept = assertNotNull(store.load(r.clientId))
        assertTrue(kept.track.durationMs in 299_950..300_000, "five minutes remain, got ${kept.track.durationMs}")
        assertFalse(kept.ended.isAfter(result.from), "nothing after the ten-minute mark is left")
        assertEquals(store.audioFile(r.clientId).length(), kept.track.bytes)
        assertEquals(RecordingStore.sha256(store.audioFile(r.clientId)), kept.track.sha256)
        assertNotEquals(before, kept.track.sha256)
        assertEquals(LocalState.FINALIZED, kept.state)
        assertTrue(result.removedMs in 299_950..300_050)
        assertEquals(r.clientId, result.survivor(r.clientId))
    }

    @Test fun olderRecordingsAreNotTouched() {
        val old = finished(store, now.minusMinutes(40), 20 * 60_000) // ended 20 minutes ago
        Forget.apply(store, ops)
        assertEquals(old, store.load(old.clientId))
    }

    @Test fun aCutRecordingTheServerKnowsGetsANewIdentity() {
        val r = finished(store, now.minusMinutes(15), 10 * 60_000)
        store.update(r.clientId) { it.copy(state = LocalState.REGISTERED, onServer = true, serverMode = Mode.PRIVATE) }

        val result = Forget.apply(store, ops)

        assertNull(store.load(r.clientId), "the old identity is gone from the phone")
        val newId = assertNotNull(result.reissued[r.clientId])
        val kept = assertNotNull(store.load(newId))
        assertFalse(kept.onServer)
        assertEquals(LocalState.FINALIZED, kept.state)
        assertTrue(kept.track.durationMs in 299_950..300_000)
        assertEquals(newId, result.survivor(r.clientId))

        val queued = ops.all()
        assertEquals(listOf(ServerOp.Type.DELETE, ServerOp.Type.FORGET), queued.map { it.type })
        assertEquals(r.clientId, queued[0].clientId)
        assertEquals(Rfc3339.format(now.minusMinutes(10)), queued[1].from)
        assertEquals(Rfc3339.format(now), queued[1].to)
    }

    @Test fun anUploadedRecordingIsForgottenOnTheServer() {
        val r = finished(store, now.minusMinutes(6), 2 * 60_000)
        store.update(r.clientId) { it.copy(state = LocalState.CONFIRMED, onServer = true, audioPresent = false) }
        store.deleteAudio(r.clientId)

        val result = Forget.apply(store, ops)

        assertTrue(result.serverAsked)
        assertNull(store.load(r.clientId), "it no longer shows in the list")
        assertEquals(listOf(ServerOp.Type.FORGET), ops.all().map { it.type })
    }

    @Test fun aRecordingStillUploadingIsDeletedOnTheServerToo() {
        val r = finished(store, now.minusMinutes(4), 60_000)
        store.update(r.clientId) { it.copy(state = LocalState.REGISTERED, onServer = true) }

        Forget.apply(store, ops)

        assertNull(store.load(r.clientId))
        assertEquals(listOf(ServerOp.Type.DELETE, ServerOp.Type.FORGET), ops.all().map { it.type })
    }

    @Test fun aRemainderTooShortToBeATalkIsRemovedWhole() {
        // Started 10 minutes and half a second ago: only half a second would remain.
        val r = finished(store, now.minusMinutes(10).minusNanos(500_000_000), 60_000)
        val result = Forget.apply(store, ops)
        assertNull(store.load(r.clientId))
        assertNull(result.survivor(r.clientId))
    }

    @Test fun aChainOfRecordingsIsHandledPieceByPiece() {
        val a = finished(store, now.minusMinutes(30), 5 * 60_000)             // untouched
        val b = finished(store, now.minusMinutes(14), 6 * 60_000, previous = a.clientId) // cut to 4 minutes
        val c = finished(store, now.minusMinutes(5), 2 * 60_000, previous = b.clientId)  // removed

        val result = Forget.apply(store, ops)

        assertEquals(a, store.load(a.clientId))
        assertTrue(store.load(b.clientId)!!.track.durationMs in 239_950..240_000)
        assertNull(store.load(c.clientId))
        // What comes next links to the last piece that still exists.
        assertEquals(b.clientId, result.survivor(c.clientId) ?: result.survivor(b.clientId))
    }

    @Test fun aSentRecordingCutByAForgetLosesTheTitleMadeFromIt() {
        // 15 to 5 minutes ago, already on the server, sound gone from the phone.
        val r = finished(store, now.minusMinutes(15), 10 * 60_000)
        store.update(r.clientId) {
            it.copy(state = LocalState.CONFIRMED, audioPresent = false, onServer = true, serverStatus = "done", title = "Falcon pricing")
        }
        store.deleteAudio(r.clientId)

        val result = Forget.apply(store, ops)

        val kept = assertNotNull(store.load(r.clientId), "the part before the ten-minute mark stays on the server")
        assertNull(kept.title, "the title was made from words that are being forgotten")
        assertEquals("queued", kept.serverStatus, "so the phone asks the server again for the new one")
        assertTrue(result.serverAsked)
        assertEquals(listOf(ServerOp.Type.FORGET), ops.all().map { it.type })
    }
}
