// SPDX-License-Identifier: LicenseRef-Akroa
package app.akroa.core

import app.akroa.mock.MockAkroaServer
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import okhttp3.OkHttpClient
import java.util.concurrent.TimeUnit
import kotlin.test.AfterTest
import kotlin.test.BeforeTest
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertIs
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** The upload queue, end to end, against the mock server. */
class SyncTest {
    private val clock = TestClock()
    private lateinit var store: RecordingStore
    private lateinit var ops: ServerOps
    private lateinit var server: MockAkroaServer
    private lateinit var sync: Sync
    // The app's own client with shorter waits. OkHttp would otherwise repeat a 408 by itself.
    private val http: OkHttpClient = AkroaApi.defaultClient().newBuilder().connectTimeout(2, TimeUnit.SECONDS).readTimeout(5, TimeUnit.SECONDS).build()

    @BeforeTest fun setUp() {
        store = RecordingStore(tempDir(), clock)
        ops = ServerOps(store.dir)
        server = MockAkroaServer()
        sync = Sync(store, ops, AkroaApi(server.baseUrl, "test-token", http))
    }

    @AfterTest fun tearDown() = server.close()

    private fun one(durationMs: Long = 30_000, mode: Mode = Mode.PRIVATE, minutesAgo: Long = 60, previous: String? = null, seed: Int = 7) =
        finished(store, clock.now().minusMinutes(minutesAgo), durationMs, mode, previous, seed)

    @Test fun roundTrip() {
        val r = one()
        val sent = store.audioFile(r.clientId).readBytes()

        val report = sync.run()

        assertEquals(1, report.confirmed)
        assertFalse(report.retry)
        val remote = assertNotNull(server.recordings[r.clientId])
        assertContentEquals(sent, remote.received["mic"], "the server holds exactly the bytes the phone had")
        assertEquals("queued", remote.status)

        val local = assertNotNull(store.load(r.clientId))
        assertEquals(LocalState.CONFIRMED, local.state)
        assertFalse(local.audioPresent)
        assertFalse(store.audioFile(r.clientId).exists(), "the local copy goes once the server confirmed")
        assertEquals(
            listOf(
                "POST /api/v1/recordings -> 201",
                "PUT /api/v1/recordings/${r.clientId}/tracks/mic -> 200",
                "POST /api/v1/recordings/${r.clientId}/complete -> 200",
                "GET /api/v1/recordings/${r.clientId} -> 200",
            ),
            server.log.toList(),
        )
    }

    @Test fun thePhoneAlwaysSendsRoomNoAppsAndOneMicTrack() {
        val r = one(mode = Mode.WORK)
        sync.run()
        val body = server.recordings[r.clientId]!!.body
        assertEquals("room", body["source"]!!.jsonPrimitive.content)
        assertEquals("work", body["mode"]!!.jsonPrimitive.content)
        assertTrue(body["apps"]!!.jsonArray.isEmpty())
        assertTrue("previous_client_id" in body, "sent even when null")
        val track = body["tracks"]!!.jsonArray.single().jsonObject
        assertEquals("mic", track["name"]!!.jsonPrimitive.content)
        assertEquals("aac", track["format"]!!.jsonPrimitive.content)
        assertEquals("48000", track["sample_rate"]!!.jsonPrimitive.content)
        assertEquals("1", track["channels"]!!.jsonPrimitive.content)
        assertEquals("0", track["offset_ms"]!!.jsonPrimitive.content)
        assertEquals(r.track.sha256, track["sha256"]!!.jsonPrimitive.content)
        assertTrue(body["started_at"]!!.jsonPrimitive.content.endsWith("+02:00"))
    }

    @Test fun offlineKeepsEverythingAndAsksToRetry() {
        val r = one()
        server.close() // nobody is listening any more

        val report = sync.run()

        assertTrue(report.retry)
        assertTrue(report.unreachable)
        val local = store.load(r.clientId)!!
        assertEquals(LocalState.FINALIZED, local.state)
        assertTrue(store.audioFile(r.clientId).exists())
    }

    @Test fun aServerErrorIsRetriedAndTheSecondPassFinishes() {
        val r = one()
        server.failNext("PUT .*/tracks/mic", 503)

        val first = sync.run()
        assertTrue(first.retry)
        assertEquals(0, first.confirmed)
        assertTrue(store.audioFile(r.clientId).exists())
        assertEquals(LocalState.REGISTERED, store.load(r.clientId)!!.state)

        val second = sync.run()
        assertEquals(1, second.confirmed)
        assertEquals(1, server.requests("POST /api/v1/recordings -> 200"), "registering again is answered with 200")
        assertFalse(store.audioFile(r.clientId).exists())
    }

    @Test fun tooManyRequestsAndTimeoutsAreRetriedToo() {
        val r = one()
        server.failNext("POST /api/v1/recordings$", 429)
        assertTrue(sync.run().retry)
        server.failNext("complete", 408)
        assertTrue(sync.run().retry)
        assertEquals(1, sync.run().confirmed)
        assertEquals(LocalState.CONFIRMED, store.load(r.clientId)!!.state)
    }

    @Test fun aRefusalIsShownAndNotRetried() {
        val r = one()
        server.failNext("POST /api/v1/recordings$", 400)

        val report = sync.run()

        assertFalse(report.retry, "a 4xx is not retried")
        assertEquals(400, report.failures.single().http)
        val local = store.load(r.clientId)!!
        assertEquals(LocalState.FAILED, local.state)
        assertEquals("injected", local.error!!.code)
        assertTrue(store.audioFile(r.clientId).exists(), "a refused recording stays on the phone")

        val before = server.log.size
        sync.run()
        assertEquals(before, server.log.size, "and is left alone until the person says try again")

        Sync.requeue(store, r.clientId)
        assertEquals(1, sync.run().confirmed)
    }

    @Test fun aWrongTokenStopsThePassAndChangesNothing() {
        val a = one(minutesAgo = 90)
        val b = one(minutesAgo = 60, seed = 9)
        ops.add(ServerOp(type = ServerOp.Type.FORGET, from = Rfc3339.format(clock.now().minusMinutes(10)), to = Rfc3339.format(clock.now())))

        for ((bad, code) in listOf("not-the-token" to "unauthorized", "mcp-token" to "forbidden")) {
            val before = server.log.size
            val report = Sync(store, ops, AkroaApi(server.baseUrl, bad, http)).run()
            assertEquals(code, assertNotNull(report.blocked).code)
            assertEquals(code, report.failures.single().code, "it is shown")
            assertFalse(report.retry, "and not retried until the settings change")
            assertEquals(1, server.log.size - before, "one refusal is enough: the pass stops")
            for (r in listOf(a, b)) {
                assertEquals(LocalState.FINALIZED, store.load(r.clientId)!!.state, "no recording is blamed for it")
                assertTrue(store.audioFile(r.clientId).exists())
            }
            assertEquals(1, ops.pending().size, "the forget still waits")
        }

        // With the right token the same pass simply carries on. Nobody has to tap Retry.
        val report = sync.run()
        assertEquals(2, report.confirmed)
        assertEquals(1, report.opsDone)
    }

    @Test fun aRecordingDeletedOnTheServerIsDroppedAndNeverSentAgain() {
        val r = one()
        server.neverConfirm = true
        sync.run()
        assertTrue(store.audioFile(r.clientId).exists())
        server.neverConfirm = false
        server.deleteOnServer(r.clientId)

        val report = sync.run()
        assertEquals(1, report.dropped)
        assertTrue(report.failures.isEmpty(), "a deleted recording is not a failure to show")
        assertFalse(report.retry)
        assertNull(store.load(r.clientId), "410: the record goes")
        assertFalse(store.audioFile(r.clientId).exists(), "and so does the sound")

        val before = server.log.size
        sync.run()
        assertEquals(before, server.log.size, "nothing is left to send")
        assertTrue(server.recordings.isEmpty())
    }

    @Test fun a404AloneNeverDeletesSound() {
        val r = one()
        // A 404 on the track, from a server that never said "deleted".
        server.failNext("PUT ", 404)
        val first = sync.run()
        assertTrue(first.retry, "it starts again from register")
        assertTrue(first.failures.isEmpty())
        assertTrue(store.audioFile(r.clientId).exists(), "the sound stays")
        assertEquals(LocalState.REGISTERED, store.load(r.clientId)!!.state)

        assertEquals(1, sync.run().confirmed)
    }

    @Test fun a404OnRegisterIsShownAndKeepsTheSound() {
        // A wrong address answers 404 to everything. Nothing may be deleted.
        val r = one()
        server.failNext(".", 404, times = 10)
        val report = sync.run()
        assertEquals(404, report.failures.single().http)
        assertEquals(LocalState.FAILED, store.load(r.clientId)!!.state)
        assertTrue(store.audioFile(r.clientId).exists())
    }

    @Test fun a410WithoutTheServersWordKeepsTheSound() {
        // Something in between answering 410 is not the server saying "deleted".
        val r = one()
        server.failNext("POST /api/v1/recordings$", 410)
        sync.run()
        assertNotNull(store.load(r.clientId))
        assertTrue(store.audioFile(r.clientId).exists())
    }

    @Test fun aRecordingSwallowedByAnEarlierForgetLeavesNothingHere() {
        val r = one()
        server.goneOnComplete = true
        val report = sync.run()
        assertEquals(1, report.dropped)
        assertNull(store.load(r.clientId))
        assertFalse(store.audioFile(r.clientId).exists())
    }

    @Test fun aConfirmedRecordingDeletedOnTheWebPageLosesItsCard() {
        val r = one()
        sync.run()
        assertEquals(LocalState.CONFIRMED, store.load(r.clientId)!!.state)
        server.deleteOnServer(r.clientId)

        val report = sync.run()
        assertEquals(1, report.dropped)
        assertNull(store.load(r.clientId))
        val before = server.log.size
        sync.run()
        assertEquals(before, server.log.size, "and it is not asked about again")
    }

    @Test fun aModeChangeForARecordingThatIsGoneDropsTheCard() {
        val r = one(mode = Mode.WORK)
        sync.run()
        server.recordings.getValue(r.clientId).status = "done"
        sync.run()
        server.deleteOnServer(r.clientId)
        store.update(r.clientId) { it.copy(mode = Mode.PRIVATE) }

        val report = sync.run()
        assertTrue(report.failures.isEmpty(), "no notification for something that is simply gone")
        assertFalse(report.retry)
        assertNull(store.load(r.clientId))
    }

    @Test fun damagedBytesHaveTheirOwnCount() {
        val r = one()
        // Three server errors first. They must not use up the tries for damaged bytes.
        repeat(3) {
            server.failNext("PUT ", 503)
            assertTrue(sync.run().retry)
        }
        server.failNext("PUT ", 422)
        val report = sync.run()
        assertTrue(report.retry, "the first damaged upload is sent again")
        assertTrue(report.failures.isEmpty())
        assertEquals(LocalState.REGISTERED, store.load(r.clientId)!!.state)
        assertEquals(1, sync.run().confirmed)
    }

    @Test fun withoutConfirmedTrueTheLocalCopyStays() {
        val r = one()
        server.neverConfirm = true

        val report = sync.run()

        assertTrue(report.retry)
        assertTrue(store.audioFile(r.clientId).exists())
        assertEquals(LocalState.REGISTERED, store.load(r.clientId)!!.state)
        assertTrue(store.load(r.clientId)!!.audioPresent)

        server.neverConfirm = false
        assertEquals(1, sync.run().confirmed)
        assertEquals(1, server.requests("PUT .* -> 200"), "the track is not sent twice: the server said nothing was missing")
    }

    @Test fun damagedBytesAreRetriedThenShown() {
        val r = one()
        server.failNext("PUT .*/tracks/mic", 422, times = 3)
        assertTrue(sync.run().retry)
        assertTrue(sync.run().retry)
        val third = sync.run()
        assertEquals(422, third.failures.single().http)
        assertEquals(LocalState.FAILED, store.load(r.clientId)!!.state)
        assertTrue(store.audioFile(r.clientId).exists())
    }

    @Test fun aFileThatChangedAfterItWasAnnouncedIsNotSent() {
        val r = one()
        store.audioFile(r.clientId).append(adtsFrames(10, seed = 99))
        val report = sync.run()
        assertEquals("local_changed", report.failures.single().code)
        assertNull(server.recordings[r.clientId]!!.received["mic"])
    }

    @Test fun oldestGoesFirstAndLinksAreSent() {
        val a = one(minutesAgo = 90, seed = 1)
        val b = one(minutesAgo = 60, previous = a.clientId, seed = 2)
        val c = one(minutesAgo = 30, previous = b.clientId, seed = 3)

        assertEquals(3, sync.run().confirmed)

        assertEquals(listOf(a.clientId, b.clientId, c.clientId), server.recordings.keys.toList())
        assertEquals(b.clientId, server.recordings[c.clientId]!!.body["previous_client_id"]!!.jsonPrimitive.content)
    }

    @Test fun oneBadRecordingDoesNotBlockTheRest() {
        val a = one(minutesAgo = 90, seed = 1)
        val b = one(minutesAgo = 60, seed = 2)
        server.failNext("POST /api/v1/recordings$", 400)

        val report = sync.run()

        assertEquals(1, report.confirmed)
        assertEquals(LocalState.FAILED, store.load(a.clientId)!!.state)
        assertEquals(LocalState.CONFIRMED, store.load(b.clientId)!!.state)
    }

    @Test fun aRecordingStillBeingWrittenIsNotSent() {
        val live = store.create(Mode.PRIVATE, null, RATE)
        store.audioFile(live.clientId).append(adtsFrames(500))
        val report = sync.run()
        assertEquals(0, report.confirmed)
        assertTrue(server.log.isEmpty())
    }

    @Test fun forgetAndDeleteWaitForTheNetworkThenGoFirst() {
        val gone = one(minutesAgo = 8, durationMs = 60_000)
        assertEquals(1, sync.run().confirmed)
        server.log.clear()

        // Offline: the request is written down, nothing is lost.
        Forget.apply(store, ops)
        val offline = MockAkroaServer().also { it.close() }
        val report = Sync(store, ops, AkroaApi(offline.baseUrl, "test-token", http)).run()
        assertTrue(report.unreachable)
        assertEquals(1, ops.pending().size)

        // Back online, with a new recording waiting as well.
        val fresh = one(minutesAgo = 120)
        val online = sync.run()
        assertEquals(1, online.opsDone)
        assertTrue(ops.all().isEmpty())
        val window = server.forgets.single()
        assertEquals(Rfc3339.format(clock.now().minusMinutes(10)), window.first)
        assertEquals(Rfc3339.format(clock.now()), window.second)
        assertTrue(server.log.first().startsWith("POST /api/v1/forget"), "forget goes before any upload")
        assertEquals(LocalState.CONFIRMED, store.load(fresh.clientId)!!.state)
        assertNull(store.load(gone.clientId))
    }

    @Test fun deletingWhatTheServerNeverHadCountsAsDone() {
        ops.add(ServerOp(type = ServerOp.Type.DELETE, clientId = "5c0f6f0e-0000-4000-8000-00000000dead"))
        val report = sync.run()
        assertEquals(1, report.opsDone)
        assertTrue(ops.all().isEmpty())
    }

    @Test fun aRefusedForgetIsKeptAndShown() {
        ops.add(ServerOp(type = ServerOp.Type.FORGET, from = "nonsense", to = "more nonsense"))
        server.failNext("POST /api/v1/forget", 400)
        val report = sync.run()
        assertEquals(400, report.failures.single().http)
        assertEquals(1, ops.failed().size)
        assertTrue(ops.pending().isEmpty())
    }

    @Test fun aCutRecordingIsDeletedOnTheServerAndSentAgainShorter() {
        val r = finished(store, clock.now().minusMinutes(15), 10 * 60_000)
        server.neverConfirm = true
        sync.run() // the server has the description and the sound, but has not confirmed
        server.neverConfirm = false
        assertNotNull(server.recordings[r.clientId])

        val result = Forget.apply(store, ops)
        val newId = result.reissued.getValue(r.clientId)
        sync.run()

        assertNull(server.recordings[r.clientId], "the long version is gone from the server")
        val remote = assertNotNull(server.recordings[newId])
        val kept = store.load(newId)!!
        assertEquals(LocalState.CONFIRMED, kept.state)
        assertEquals(kept.track.bytes, remote.received["mic"]!!.size.toLong())
        assertTrue(kept.track.durationMs in 299_950..300_000)
        assertEquals(1, server.forgets.size)
    }
}
