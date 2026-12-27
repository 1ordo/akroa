// SPDX-License-Identifier: LicenseRef-Akroa
package app.akroa.core

import kotlin.test.BeforeTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

class DeleteTest {
    private val clock = TestClock()
    private lateinit var store: RecordingStore
    private lateinit var ops: ServerOps
    private val now get() = clock.now()

    @BeforeTest fun setUp() {
        store = RecordingStore(tempDir(), clock)
        ops = ServerOps(store.dir)
    }

    @Test fun aRecordingTheServerNeverSawIsRemovedAndTheServerIsNotAsked() {
        val r = finished(store, now.minusHours(1), 60_000)

        assertTrue(Delete.apply(store, ops, r.clientId))

        assertNull(store.load(r.clientId))
        assertFalse(store.audioFile(r.clientId).exists())
        assertTrue(ops.all().isEmpty())
    }

    @Test fun aRecordingOnTheServerIsDeletedThereToo() {
        val r = finished(store, now.minusHours(1), 60_000)
        store.update(r.clientId) { it.copy(state = LocalState.CONFIRMED, onServer = true, audioPresent = false) }
        store.deleteAudio(r.clientId)

        assertTrue(Delete.apply(store, ops, r.clientId))

        assertNull(store.load(r.clientId))
        val op = ops.pending().single()
        assertEquals(ServerOp.Type.DELETE, op.type)
        assertEquals(r.clientId, op.clientId)
    }

    @Test fun theRecordingThatContinuedItIsLinkedToTheOneBefore() {
        val a = finished(store, now.minusHours(3), 60_000)
        val b = finished(store, now.minusHours(2), 60_000, previous = a.clientId)
        val c = finished(store, now.minusHours(1), 60_000, previous = b.clientId)

        Delete.apply(store, ops, b.clientId)

        assertEquals(a.clientId, store.load(c.clientId)!!.previousClientId)
    }

    @Test fun aRecordingBeingWrittenIsLeftAlone() {
        val r = store.create(Mode.PRIVATE, null, RATE, now)

        assertFalse(Delete.apply(store, ops, r.clientId))

        assertEquals(LocalState.RECORDING, store.load(r.clientId)!!.state)
    }
}
