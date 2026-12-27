// SPDX-License-Identifier: LicenseRef-Akroa
package app.akroa.core

import kotlin.test.BeforeTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertIs
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import org.testng.SkipException

/**
 * The sync pass against the real server, not the mock. Skipped unless a server
 * is named:
 *
 *   AKROA_REAL_SERVER=http://127.0.0.1:8791 AKROA_REAL_TOKEN=… ./gradlew :core:test --tests '*RealServerTest'
 *
 * It sends generated noise only, and deletes what it sent.
 */
class RealServerTest {
    private val url: String? = System.getenv("AKROA_REAL_SERVER")
    private val token: String? = System.getenv("AKROA_REAL_TOKEN")
    private val clock = TestClock(java.time.Instant.now())
    private lateinit var store: RecordingStore
    private lateinit var ops: ServerOps
    private lateinit var api: AkroaApi
    private lateinit var sync: Sync

    @BeforeTest fun setUp() {
        if (url.isNullOrBlank() || token.isNullOrBlank()) {
            throw SkipException("Set AKROA_REAL_SERVER and AKROA_REAL_TOKEN to run against a real server")
        }
        store = RecordingStore(tempDir(), clock)
        ops = ServerOps(store.dir)
        api = AkroaApi(url!!, token!!, AkroaApi.defaultClient())
        sync = Sync(store, ops, api)
    }

    @Test fun uploadModeChangeDeleteAndADeadId() {
        val health = assertIs<ApiResult.Ok<Health>>(api.health()).value
        assertEquals("ok", health.status)
        assertEquals(1, health.api)

        val r = finished(store, clock.now().minusMinutes(60), 20_000, Mode.PRIVATE)
        val report = sync.run()
        assertEquals(1, report.confirmed, report.failures.toString())
        val local = assertNotNull(store.load(r.clientId))
        assertEquals(LocalState.CONFIRMED, local.state)
        assertFalse(store.audioFile(r.clientId).exists(), "confirmed by the real server, so the sound is removed")
        assertEquals(Mode.PRIVATE, assertIs<ApiResult.Ok<RemoteRecording>>(api.status(r.clientId)).value.mode)

        store.update(r.clientId) { it.copy(mode = Mode.WORK) }
        sync.run()
        assertEquals(Mode.WORK, assertIs<ApiResult.Ok<RemoteRecording>>(api.status(r.clientId)).value.mode)
        assertFalse(store.load(r.clientId)!!.modeChangePending)

        ops.add(ServerOp(type = ServerOp.Type.DELETE, clientId = r.clientId))
        assertEquals(1, sync.run().opsDone)
        assertEquals(404, assertIs<ApiResult.Refused>(api.delete(r.clientId)).http, "a second delete is 404")
        assertTrue(assertIs<ApiResult.Refused>(api.register(local.toRegisterRequest())).deleted, "a deleted id stays dead")
    }

    @Test fun aPrivateRecordingIsKeptUnprocessedUntilAsked() {
        val r = finished(store, clock.now().minusMinutes(90), 20_000, Mode.PRIVATE, seed = 23)
        assertEquals(1, sync.run().confirmed)
        val local = assertNotNull(store.load(r.clientId))
        if (local.serverStatus != ServerStatus.UNPROCESSED) {
            Delete.apply(store, ops, r.clientId)
            sync.run()
            throw SkipException("This server processes Private recordings: status was ${local.serverStatus}")
        }
        val held = assertIs<ApiResult.Ok<RemoteRecording>>(api.status(r.clientId)).value
        assertEquals(ServerStatus.UNPROCESSED, held.status)
        assertNull(held.reason, "a reason comes with waiting only")

        val kept = assertNotNull(assertIs<Decide.Outcome.Done>(Decide.apply(store, api, r.clientId, Decision.PRIVATE)).meta)
        assertEquals(ServerStatus.UNPROCESSED, kept.serverStatus, "keeping it Private changes nothing")

        val asked = assertNotNull(assertIs<Decide.Outcome.Done>(Decide.apply(store, api, r.clientId, Decision.TRANSCRIBE)).meta)
        assertEquals(Mode.PRIVATE, asked.mode)
        assertFalse(ServerStatus.asks(asked.serverStatus), "asked for, so it is no longer at rest: ${asked.serverStatus}")
        assertEquals(Mode.PRIVATE, assertIs<ApiResult.Ok<RemoteRecording>>(api.status(r.clientId)).value.mode)

        assertNull(assertIs<Decide.Outcome.Done>(Decide.apply(store, api, r.clientId, Decision.DELETE)).meta)
        assertNull(store.load(r.clientId))
        assertEquals(404, assertIs<ApiResult.Refused>(api.status(r.clientId)).http, "deleted by the answer")
    }

    @Test fun aRecordingDeletedMidUploadIsDropped() {
        val r = finished(store, clock.now().minusMinutes(120), 20_000, seed = 11)
        assertIs<ApiResult.Ok<Registered>>(api.register(r.toRegisterRequest()))
        assertIs<ApiResult.Ok<Unit>>(api.delete(r.clientId))

        val report = sync.run()
        assertEquals(1, report.dropped)
        assertTrue(report.failures.isEmpty())
        assertNull(store.load(r.clientId))
        assertFalse(store.audioFile(r.clientId).exists())
    }

    @Test fun damagedBytesAre422AndAWrongTokenStopsThePass() {
        val r = finished(store, clock.now().minusMinutes(180), 20_000, seed = 13)
        assertIs<ApiResult.Ok<Registered>>(api.register(r.toRegisterRequest()))
        val damaged = java.io.File(store.dir, "damaged.bin").apply { writeText("not the same bytes") }
        assertEquals(422, assertIs<ApiResult.Refused>(api.putTrack(r.clientId, "mic", damaged, r.track.sha256)).http)
        damaged.delete()

        val wrong = Sync(store, ops, AkroaApi(url!!, "not-the-token-not-the-token", AkroaApi.defaultClient())).run()
        assertEquals(401, assertNotNull(wrong.blocked).http)
        assertTrue(store.audioFile(r.clientId).exists(), "nothing is blamed on the recording")

        assertEquals(1, sync.run().confirmed)
        ops.add(ServerOp(type = ServerOp.Type.DELETE, clientId = r.clientId))
        sync.run()
    }

    @Test fun forgetIsAccepted() {
        val now = clock.now()
        val answer = assertIs<ApiResult.Ok<ForgetAck>>(api.forget(Rfc3339.format(now.minusMinutes(10)), Rfc3339.format(now)))
        assertTrue(answer.value.recordingsChanged >= 0)
    }
}
