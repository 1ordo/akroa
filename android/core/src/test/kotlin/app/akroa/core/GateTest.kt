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

/** The server did not process a recording and says so. The phone shows it and carries the answer. */
class GateTest {
    private val clock = TestClock()
    private lateinit var store: RecordingStore
    private lateinit var ops: ServerOps
    private lateinit var server: MockAkroaServer
    private lateinit var api: AkroaApi
    private lateinit var sync: Sync

    @BeforeTest fun setUp() {
        store = RecordingStore(tempDir(), clock)
        ops = ServerOps(store.dir)
        server = MockAkroaServer()
        api = AkroaApi(server.baseUrl, "test-token")
        sync = Sync(store, ops, api)
    }

    @AfterTest fun tearDown() = server.close()

    private fun sent(mode: Mode = Mode.WORK): RecordingMeta {
        val r = finished(store, clock.now().minusHours(1), 20_000, mode)
        assertEquals(1, sync.run().confirmed)
        return store.load(r.clientId)!!
    }

    private fun asks(pattern: String) = server.requests(pattern)

    @Test fun aWaitingRecordingCarriesItsReasonAndIsNotAskedAboutAgain() {
        val r = sent()
        server.ask(r.clientId, "personal")
        sync.run()

        val local = store.load(r.clientId)!!
        assertEquals(ServerStatus.WAITING, local.serverStatus)
        assertEquals("personal", local.serverReason)

        val before = server.log.size
        assertFalse(sync.run().retry)
        assertEquals(before, server.log.size, "only an answer changes it, so the phone stops asking")
    }

    @Test fun aPrivateRecordingTheServerKeepsUnprocessedRestsToo() {
        server.holdPrivate = true
        val r = sent(Mode.PRIVATE)
        assertEquals(ServerStatus.UNPROCESSED, r.serverStatus, "the answer to complete already says so")
        assertNull(r.serverReason)
        val before = server.log.size
        sync.run()
        assertEquals(before, server.log.size)
    }

    @Test fun anAnswerGivenOnTheWebPageShowsAfterALook() {
        val r = sent()
        server.ask(r.clientId, "unsure")
        sync.run()
        // The owner pressed "Keep as Private" on the web page.
        server.recordings.getValue(r.clientId).apply { mode = "private"; status = "unprocessed"; reason = null }

        sync.run()
        assertEquals(ServerStatus.WAITING, store.load(r.clientId)!!.serverStatus, "an ordinary pass does not ask")

        sync.run(recheck = true)
        val local = store.load(r.clientId)!!
        assertEquals(ServerStatus.UNPROCESSED, local.serverStatus)
        assertNull(local.serverReason)
        assertEquals(Mode.PRIVATE, local.mode, "the card follows what the server holds")
        assertFalse(local.modeChangePending)
        assertEquals(0, asks("PATCH"), "and nothing is sent back")
    }

    @Test fun aModeChangeMadeHereIsNotOverwrittenByALook() {
        val r = sent()
        server.ask(r.clientId, "unsure")
        sync.run()
        server.failNext("PATCH", 503)
        Modes.change(store, r.clientId, Mode.PRIVATE)
        sync.run(recheck = true)
        assertEquals(Mode.PRIVATE, store.load(r.clientId)!!.mode, "the phone's own change waits, it is not undone")
        sync.run()
        assertEquals("private", server.recordings.getValue(r.clientId).mode)
    }

    @Test fun processAsWorkIsSentAndTheRecordingMovesOn() {
        val r = sent()
        server.ask(r.clientId, "personal")
        sync.run()

        val done = assertIs<Decide.Outcome.Done>(Decide.apply(store, api, r.clientId, Decision.WORK))
        val local = assertNotNull(done.meta)
        assertEquals("queued", local.serverStatus)
        assertNull(local.serverReason)
        assertEquals(Mode.WORK, local.mode)
        assertEquals(1, asks("POST /api/v1/recordings/${r.clientId}/decision -> 200"))

        server.recordings.getValue(r.clientId).status = "done"
        sync.run()
        assertEquals("done", store.load(r.clientId)!!.serverStatus, "it is followed again until it is done")
    }

    @Test fun keepAsPrivateTurnsTheCardPrivateWithoutASecondRequest() {
        val r = sent()
        server.ask(r.clientId, "personal")
        sync.run()

        val local = assertNotNull(assertIs<Decide.Outcome.Done>(Decide.apply(store, api, r.clientId, Decision.PRIVATE)).meta)
        assertEquals(Mode.PRIVATE, local.mode)
        assertEquals(ServerStatus.UNPROCESSED, local.serverStatus)
        assertFalse(local.modeChangePending)
        sync.run()
        assertEquals(0, asks("PATCH"))
        assertEquals("private", server.recordings.getValue(r.clientId).mode)
    }

    @Test fun transcribeForMyEyesOnlyKeepsItPrivateAndStartsTheWork() {
        server.holdPrivate = true
        val r = sent(Mode.PRIVATE)
        val local = assertNotNull(assertIs<Decide.Outcome.Done>(Decide.apply(store, api, r.clientId, Decision.TRANSCRIBE)).meta)
        assertEquals(Mode.PRIVATE, local.mode)
        assertEquals("queued", local.serverStatus)
        assertEquals("private", server.recordings.getValue(r.clientId).mode)
    }

    @Test fun deleteRemovesItFromTheServerAndThePhone() {
        val r = sent()
        server.ask(r.clientId, "unsure")
        sync.run()

        assertNull(assertIs<Decide.Outcome.Done>(Decide.apply(store, api, r.clientId, Decision.DELETE)).meta)
        assertNull(store.load(r.clientId))
        assertNull(server.recordings[r.clientId])
        assertEquals(1, asks("POST /api/v1/recordings/${r.clientId}/decision -> 204"))
        assertTrue(ops.pending().isEmpty(), "the answer already deleted it: no second request is queued")
    }

    @Test fun anAnswerForARecordingDeletedOnTheWebPageDropsTheCard() {
        val r = sent()
        server.ask(r.clientId, "personal")
        sync.run()
        server.deleteOnServer(r.clientId)
        assertNull(assertIs<Decide.Outcome.Done>(Decide.apply(store, api, r.clientId, Decision.WORK)).meta)
        assertNull(store.load(r.clientId))
    }

    @Test fun anAnswerTheServerRefusesChangesNothingHere() {
        val r = sent(Mode.WORK)
        server.recordings.getValue(r.clientId).status = "done"
        sync.run()
        val refused = assertIs<Decide.Outcome.Refused>(Decide.apply(store, api, r.clientId, Decision.TRANSCRIBE))
        assertTrue(refused.message.isNotBlank())
        assertEquals(Mode.WORK, store.load(r.clientId)!!.mode)
        assertEquals("done", store.load(r.clientId)!!.serverStatus)
    }

    @Test fun anAnswerThatCannotReachTheServerLeavesTheQuestionOpen() {
        val r = sent()
        server.ask(r.clientId, "personal")
        sync.run()
        server.close()
        assertEquals(Decide.Outcome.Unreachable, Decide.apply(store, api, r.clientId, Decision.DELETE))
        val local = assertNotNull(store.load(r.clientId), "nothing is removed on a guess")
        assertEquals(ServerStatus.WAITING, local.serverStatus)
    }

    @Test fun aStatusThePhoneDoesNotKnowIsStillFollowed() {
        val r = sent()
        server.recordings.getValue(r.clientId).status = "something-new"
        sync.run()
        assertEquals("something-new", store.load(r.clientId)!!.serverStatus)
        assertFalse(ServerStatus.rests("something-new"))
        val before = asks("GET /api/v1/recordings/${r.clientId}")
        sync.run()
        assertEquals(before + 1, asks("GET /api/v1/recordings/${r.clientId}"), "it is asked about again, as before")
    }

    @Test fun aServerFromBeforeTheGateSendsNoReason() {
        val old = CoreJsonForTests.decodeFromString(
            RemoteRecording.serializer(),
            """{"client_id":"x","status":"processing","mode":"work","title":null,"error":null}""",
        )
        assertNull(old.reason)
        assertEquals("processing", old.status)
    }
}

private val CoreJsonForTests = kotlinx.serialization.json.Json { ignoreUnknownKeys = true }
