// SPDX-License-Identifier: LicenseRef-Akroa
package app.akroa.core

import app.akroa.mock.MockAkroaServer
import kotlin.test.AfterTest
import kotlin.test.BeforeTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class ModesTest {
    private val clock = TestClock()
    private lateinit var store: RecordingStore
    private lateinit var ops: ServerOps
    private lateinit var server: MockAkroaServer
    private lateinit var sync: Sync

    @BeforeTest fun setUp() {
        store = RecordingStore(tempDir(), clock)
        ops = ServerOps(store.dir)
        server = MockAkroaServer()
        sync = Sync(store, ops, AkroaApi(server.baseUrl, "test-token"))
    }

    @AfterTest fun tearDown() = server.close()

    @Test fun everyRecordingStartsPrivate() {
        val choice = ModeChoice()
        assertEquals(Mode.PRIVATE, choice.next)
        assertEquals(Mode.PRIVATE, store.create(choice.next, null, RATE).mode)
    }

    @Test fun aChoiceMadeBeforeLastsForOneSessionOnly() {
        val choice = ModeChoice()
        choice.choose(Mode.WORK)
        assertEquals(Mode.WORK, store.create(choice.next, null, RATE).mode)
        // A second part of the same session, after a quiet stretch, keeps the mode.
        assertEquals(Mode.WORK, store.create(choice.next, null, RATE).mode)
        choice.sessionEnded()
        assertEquals(Mode.PRIVATE, choice.next, "the next session is private again")
    }

    @Test fun switchingWhileRecordingChangesTheDescriptionOnDisk() {
        val live = store.create(Mode.PRIVATE, null, RATE)
        Modes.change(store, live.clientId, Mode.WORK)
        assertEquals(Mode.WORK, store.load(live.clientId)!!.mode)
        store.audioFile(live.clientId).append(adtsFrames(framesForMs(5_000)))
        assertEquals(Mode.WORK, store.finalize(live.clientId, EndReason.USER)!!.mode)
    }

    @Test fun switchingBeforeUploadNeedsNoExtraRequest() {
        val r = finished(store, clock.now().minusHours(1), 20_000)
        Modes.change(store, r.clientId, Mode.WORK)
        sync.run()
        assertEquals("work", server.recordings[r.clientId]!!.mode)
        assertEquals(0, server.requests("PATCH"))
        assertFalse(store.load(r.clientId)!!.modeChangePending)
    }

    @Test fun switchingAfterUploadIsSentToTheServer() {
        val r = finished(store, clock.now().minusHours(1), 20_000, mode = Mode.WORK)
        sync.run()
        assertEquals("work", server.recordings[r.clientId]!!.mode)

        Modes.change(store, r.clientId, Mode.PRIVATE)
        assertTrue(store.load(r.clientId)!!.modeChangePending)
        sync.run()

        assertEquals("private", server.recordings[r.clientId]!!.mode)
        assertEquals(1, server.requests("PATCH /api/v1/recordings/${r.clientId} -> 200"))
        assertFalse(store.load(r.clientId)!!.modeChangePending)
        sync.run()
        assertEquals(1, server.requests("PATCH"), "and only once")
    }

    @Test fun aSwitchMadeOfflineIsSentLater() {
        val r = finished(store, clock.now().minusHours(1), 20_000, mode = Mode.WORK)
        sync.run()
        Modes.change(store, r.clientId, Mode.PRIVATE)
        server.failNext("PATCH", 503)
        assertTrue(sync.run().retry)
        assertTrue(store.load(r.clientId)!!.modeChangePending)
        assertFalse(sync.run().retry)
        assertEquals("private", server.recordings[r.clientId]!!.mode)
    }

    @Test fun switchingBackBeforeItWasSentCancelsOut() {
        val r = finished(store, clock.now().minusHours(1), 20_000, mode = Mode.WORK)
        sync.run()
        Modes.change(store, r.clientId, Mode.PRIVATE)
        Modes.change(store, r.clientId, Mode.WORK)
        assertFalse(store.load(r.clientId)!!.modeChangePending)
    }
}
