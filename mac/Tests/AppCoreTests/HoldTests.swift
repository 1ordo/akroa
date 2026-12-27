// SPDX-License-Identifier: LicenseRef-Akroa
import XCTest
@testable import AppCore
import MockServer

/// Recordings made before a server was set are not swept up when one is added.
final class HoldTests: XCTestCase {
    private let clock = TestClock()

    private func makeQueue(_ store: RecordingStore, server: MockServer) -> UploadQueue {
        let config = ServerConfig(address: server.baseURL, token: server.token)
        let clock = self.clock
        return UploadQueue(store: store, ops: PendingOpsStore(url: store.paths.pendingOps),
                           api: { config.map { ServerAPI(config: $0) } }, now: { clock.now }, jitter: { 0 })
    }

    func testAHeldRecordingIsNeitherSentNorRemoved() async throws {
        let server = try startServer()
        let store = makeStore()
        let old = try makeRecording(in: store, startedAt: clock.now.addingTimeInterval(-86_400))
        XCTAssertEqual(Hold.holdWaiting(in: store), 1)

        let queue = makeQueue(store, server: server)
        await queue.runOnce()
        await queue.retryEverything()       // the Try Uploading Now button
        await queue.runOnce()

        XCTAssertTrue(server.log.isEmpty, "nothing about a held recording reaches the server")
        XCTAssertEqual(audioFiles(store).count, 2, "its sound stays on the Mac")
        let saved = try XCTUnwrap(store.find(old.clientID))
        XCTAssertTrue(saved.upload.isHeld)
        XCTAssertEqual(saved.upload.phase, .pending)
        let summary = await queue.summary()
        XCTAssertEqual(summary.held, 1)
        XCTAssertEqual(summary.waiting, 0, "held is not waiting: the menu must not offer to upload it")
    }

    func testARecordingMadeAfterwardsStillGoesUp() async throws {
        let server = try startServer()
        let store = makeStore()
        let old = try makeRecording(in: store, startedAt: clock.now.addingTimeInterval(-86_400))
        Hold.holdWaiting(in: store)
        let new = try makeRecording(in: store, startedAt: clock.now)

        let queue = makeQueue(store, server: server)
        await queue.runOnce()

        XCTAssertEqual(Array(server.recordings.keys), [new.clientID.uuidString.lowercased()])
        XCTAssertEqual(store.find(new.clientID)?.upload.phase, .confirmed)
        XCTAssertEqual(store.find(old.clientID)?.upload.phase, .pending)
    }

    func testReleasingSendsIt() async throws {
        let server = try startServer()
        let store = makeStore()
        let old = try makeRecording(in: store, startedAt: clock.now.addingTimeInterval(-86_400))
        Hold.holdWaiting(in: store)
        let queue = makeQueue(store, server: server)
        await queue.runOnce()
        XCTAssertTrue(server.recordings.isEmpty)

        Hold.release(old.clientID, in: store)
        await queue.runOnce()
        XCTAssertEqual(store.find(old.clientID)?.upload.phase, .confirmed)
        XCTAssertNil(store.find(old.clientID)?.upload.held)
    }

    func testOnlyRecordingsThatNeverStartedGoingUpAreHeld() throws {
        let store = makeStore()
        var sent = try makeRecording(in: store, startedAt: clock.now.addingTimeInterval(-300))
        sent.upload.phase = .confirmed
        try store.save(sent)
        var half = try makeRecording(in: store, startedAt: clock.now.addingTimeInterval(-200))
        half.upload.phase = .registered
        try store.save(half)
        let waiting = try makeRecording(in: store, startedAt: clock.now.addingTimeInterval(-100))

        XCTAssertEqual(Hold.holdWaiting(in: store), 1)
        XCTAssertTrue(try XCTUnwrap(store.find(waiting.clientID)).upload.isHeld)
        XCTAssertFalse(try XCTUnwrap(store.find(sent.clientID)).upload.isHeld)
        XCTAssertFalse(try XCTUnwrap(store.find(half.clientID)).upload.isHeld)
    }

    func testARecordWrittenBeforeTheFieldExistedStillLoads() throws {
        let store = makeStore()
        let meta = try makeRecording(in: store, startedAt: clock.now)
        let text = try String(contentsOf: store.jsonURL(meta), encoding: .utf8)
        XCTAssertFalse(text.contains("\"held\""), "an unheld record does not carry the field")
        XCTAssertFalse(try XCTUnwrap(store.find(meta.clientID)).upload.isHeld)
    }
}
