// SPDX-License-Identifier: LicenseRef-Akroa
import XCTest
@testable import AppCore
import MockServer

/// What the queue does when the server says a recording is gone, when the
/// bytes arrive damaged, and when a request is refused for good.
final class GoneRecordingTests: XCTestCase {
    private let clock = TestClock()

    private func makeQueue(_ store: RecordingStore, server: MockServer, ops: PendingOpsStore? = nil) -> UploadQueue {
        let ops = ops ?? PendingOpsStore(url: store.paths.pendingOps)
        let config = ServerConfig(address: server.baseURL, token: server.token)!
        let clock = self.clock
        return UploadQueue(store: store, ops: ops, api: { ServerAPI(config: config) },
                           now: { clock.now }, jitter: { 0 })
    }

    func testARecordingDeletedOnTheServerIsDroppedHereAndNeverSentAgain() async throws {
        let server = try startServer()
        let store = makeStore()
        let meta = try makeRecording(in: store, startedAt: clock.now)
        let queue = makeQueue(store, server: server)

        // It is registered, but the upload does not finish.
        server.failWhere { method, path in method == "POST" && path.hasSuffix("/complete") ? 503 : nil }
        await queue.runOnce()
        XCTAssertEqual(audioFiles(store).count, 2)
        server.failWhere(nil)

        // Meanwhile it is deleted on the server, as the web page does.
        try await ServerAPI(config: ServerConfig(address: server.baseURL, token: server.token)!).delete(clientID: meta.clientID)

        clock.advance(7200)
        await queue.runOnce()
        XCTAssertNil(store.find(meta.clientID), "410: the record goes")
        XCTAssertTrue(audioFiles(store).isEmpty, "and so does the sound")
        let summary = await queue.summary()
        XCTAssertEqual(summary.failed, 0, "a deleted recording is not a failure to show")
        XCTAssertEqual(summary.waiting, 0)

        let before = server.log.count
        await queue.retryEverything()
        await queue.runOnce()
        XCTAssertEqual(server.log.count, before, "nothing is left to send")
        XCTAssertTrue(server.recordings.isEmpty)
    }

    func testA404AloneNeverDeletesSound() async throws {
        let server = try startServer()
        let store = makeStore()
        let meta = try makeRecording(in: store, startedAt: clock.now)
        let queue = makeQueue(store, server: server)

        // A 404 on a track, from a server that never said "deleted".
        server.failWhere { method, _ in method == "PUT" ? 404 : nil }
        await queue.runOnce()
        var saved = try XCTUnwrap(store.find(meta.clientID))
        XCTAssertEqual(audioFiles(store).count, 2, "the sound stays")
        XCTAssertEqual(saved.upload.phase, .pending, "it starts again from register")
        XCTAssertNotNil(saved.upload.nextAttemptAt)

        server.failWhere(nil)
        clock.advance(7200)
        await queue.runOnce()
        saved = try XCTUnwrap(store.find(meta.clientID))
        XCTAssertEqual(saved.upload.phase, .confirmed)
    }

    func testA404OnRegisterIsShownAndKeepsTheSound() async throws {
        // A wrong address answers 404 to everything. Nothing may be deleted.
        let server = try startServer()
        let store = makeStore()
        let meta = try makeRecording(in: store, startedAt: clock.now)
        let queue = makeQueue(store, server: server)
        server.failWhere { _, _ in 404 }
        await queue.runOnce()
        let saved = try XCTUnwrap(store.find(meta.clientID))
        XCTAssertEqual(saved.upload.phase, .failed)
        XCTAssertEqual(audioFiles(store).count, 2)
    }

    func testA410WithoutTheServersWordKeepsTheSound() async throws {
        // Some proxy answering 410 is not the server saying "deleted".
        let server = try startServer()
        let store = makeStore()
        let meta = try makeRecording(in: store, startedAt: clock.now)
        let queue = makeQueue(store, server: server)
        server.failWhere { _, _ in 410 }
        await queue.runOnce()
        XCTAssertNotNil(store.find(meta.clientID))
        XCTAssertEqual(audioFiles(store).count, 2)
    }

    func testDamagedBytesAreSentAgainThreeTimesThenShown() async throws {
        let server = try startServer()
        let store = makeStore()
        let meta = try makeRecording(in: store, startedAt: clock.now)
        let queue = makeQueue(store, server: server)
        server.failWhere { method, _ in method == "PUT" ? 422 : nil }

        for round in 1...UploadQueue.maxHashRetries {
            await queue.runOnce()
            let saved = try XCTUnwrap(store.find(meta.clientID))
            if round < UploadQueue.maxHashRetries {
                XCTAssertNotEqual(saved.upload.phase, .failed, "round \(round) is tried again")
            } else {
                XCTAssertEqual(saved.upload.phase, .failed, "after three it is shown")
            }
            XCTAssertEqual(audioFiles(store).count, 2, "the sound stays in every case")
            clock.advance(7200)
        }

        // The damage stops, the person asks again, and it goes up.
        server.failWhere(nil)
        await queue.retryEverything()
        await queue.runOnce()
        XCTAssertEqual(store.find(meta.clientID)?.upload.phase, .confirmed)
    }

    func testARecordingSwallowedByAnEarlierForgetLeavesNothingHere() async throws {
        let server = try startServer()
        let store = makeStore()
        let meta = try makeRecording(in: store, startedAt: clock.now)
        let queue = makeQueue(store, server: server)
        server.goneOnComplete(true)
        await queue.runOnce()
        XCTAssertNil(store.find(meta.clientID))
        XCTAssertTrue(audioFiles(store).isEmpty)
    }

    func testAModeChangeForARecordingThatIsGoneIsDropped() async throws {
        let server = try startServer()
        let store = makeStore()
        let meta = try makeRecording(in: store, startedAt: clock.now, mode: .work)
        let ops = PendingOpsStore(url: store.paths.pendingOps)
        let queue = makeQueue(store, server: server, ops: ops)
        await queue.runOnce()
        try await ServerAPI(config: ServerConfig(address: server.baseURL, token: server.token)!).delete(clientID: meta.clientID)

        await queue.setMode(meta.clientID, .private)
        await queue.runOnce()
        XCTAssertTrue(ops.all().isEmpty, "404: nothing to change, and nothing to show")
        let summary = await queue.summary()
        XCTAssertEqual(summary.failedOps, 0)
    }

    func testARefusedRequestIsCountedAndShown() async throws {
        let server = try startServer()
        let store = makeStore()
        let ops = PendingOpsStore(url: store.paths.pendingOps)
        let queue = makeQueue(store, server: server, ops: ops)
        ops.add(.forget(from: clock.now.addingTimeInterval(-600), to: clock.now))
        server.failWhere { method, path in method == "POST" && path.hasSuffix("/forget") ? 400 : nil }
        await queue.runOnce()
        let summary = await queue.summary()
        XCTAssertEqual(summary.failedOps, 1, "a forget the server refused must not look done")
        XCTAssertEqual(summary.pendingOps, 0)
        XCTAssertNotNil(summary.lastError)
    }

    func testAnOldRecordWithoutTheNewFieldStillLoads() throws {
        var state = UploadState()
        state.attempts = 2
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(state)) as? [String: Any])
        object.removeValue(forKey: "hash_retries")
        let loaded = try JSONDecoder().decode(UploadState.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertEqual(loaded.attempts, 2)
        XCTAssertNil(loaded.hashRetries)
    }

    func testEveryTrailingSlashIsDropped() {
        XCTAssertEqual(ServerConfig(address: " https://box.example:10445// ", token: "t")?.baseURL.absoluteString,
                       "https://box.example:10445")
    }
}
