// SPDX-License-Identifier: LicenseRef-Akroa
import XCTest
@testable import AppCore
import MockServer

final class UploadQueueTests: XCTestCase {
    private let clock = TestClock()

    private func makeQueue(_ store: RecordingStore, server: MockServer?, ops: PendingOpsStore? = nil) -> UploadQueue {
        let ops = ops ?? PendingOpsStore(url: store.paths.pendingOps)
        let config = server.flatMap { ServerConfig(address: $0.baseURL, token: $0.token) }
        let clock = self.clock
        return UploadQueue(store: store, ops: ops, api: { config.map { ServerAPI(config: $0) } },
                           now: { clock.now }, jitter: { 0 })
    }

    func testUploadsThenDeletesTheLocalCopyOnlyAfterConfirmed() async throws {
        let server = try startServer()
        let store = makeStore()
        let meta = try makeRecording(in: store, startedAt: clock.now)
        let queue = makeQueue(store, server: server)

        // Everything goes up, but the server fails the final confirmation.
        server.failWhere { method, path in method == "POST" && path.hasSuffix("/complete") ? 503 : nil }
        await queue.runOnce()
        XCTAssertEqual(audioFiles(store).count, 2, "the sound stays until the server confirms")
        var saved = try XCTUnwrap(store.find(meta.clientID))
        XCTAssertEqual(saved.upload.phase, .registered)
        XCTAssertEqual(saved.upload.attempts, 1)
        XCTAssertEqual(server.recordings.values.first?.tracks.count, 2)

        // Too early to try again.
        let before = server.log.count
        clock.advance(4)
        await queue.runOnce()
        XCTAssertEqual(server.log.count, before)

        server.failWhere(nil)
        clock.advance(2)
        await queue.runOnce()
        saved = try XCTUnwrap(store.find(meta.clientID))
        XCTAssertEqual(saved.upload.phase, .confirmed)
        XCTAssertEqual(saved.upload.serverStatus, "queued")
        XCTAssertTrue(audioFiles(store).isEmpty, "confirmed, so the sound is removed")
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.jsonURL(saved).path), "the small record stays")
        // The second try sent only what was still needed: nothing was missing.
        XCTAssertFalse(server.log.dropFirst(before).contains { $0.hasPrefix("PUT") })
    }

    func testWaitsGrow() async throws {
        let server = try startServer()
        let store = makeStore()
        let meta = try makeRecording(in: store, startedAt: clock.now)
        let queue = makeQueue(store, server: server)
        server.failWhere { _, _ in 500 }

        var waits: [TimeInterval] = []
        for _ in 0..<6 {
            await queue.runOnce()
            let saved = try XCTUnwrap(store.find(meta.clientID))
            let wait = try XCTUnwrap(saved.upload.nextAttemptAt).timeIntervalSince(clock.now)
            waits.append(wait)
            clock.advance(wait)
        }
        XCTAssertEqual(waits, [5, 10, 20, 40, 80, 160])
        XCTAssertEqual(Backoff.delay(attempt: 30), 1800, "capped at half an hour")
        XCTAssertEqual(store.find(meta.clientID)?.upload.phase, .pending)
        XCTAssertEqual(audioFiles(store).count, 2)
    }

    func testOfflineKeepsRecordingsAndUploadsLater() async throws {
        let server = try startServer()
        let store = makeStore()
        let meta = try makeRecording(in: store, startedAt: clock.now)
        let down = MockServer()
        try down.start()
        let port = down.port
        down.stop() // nothing listens here now: the same as being offline

        let ops = PendingOpsStore(url: store.paths.pendingOps)
        let clock = self.clock
        let address = UncheckedBox("http://127.0.0.1:\(port)")
        let queue = UploadQueue(store: store, ops: ops,
                                api: { ServerConfig(address: address.value, token: "test-token").map { ServerAPI(config: $0) } },
                                now: { clock.now }, jitter: { 0 })
        await queue.runOnce()
        var saved = try XCTUnwrap(store.find(meta.clientID))
        XCTAssertEqual(saved.upload.phase, .pending)
        XCTAssertEqual(saved.upload.attempts, 1)
        XCTAssertNotNil(saved.upload.lastError)
        XCTAssertEqual(audioFiles(store).count, 2)

        // The network comes back.
        address.value = server.baseURL
        clock.advance(6)
        await queue.runOnce()
        saved = try XCTUnwrap(store.find(meta.clientID))
        XCTAssertEqual(saved.upload.phase, .confirmed)
        XCTAssertTrue(audioFiles(store).isEmpty)
    }

    func testQueueSurvivesARestart() async throws {
        let server = try startServer()
        let store = makeStore()
        let first = try makeRecording(in: store, startedAt: clock.now)
        let second = try makeRecording(in: store, startedAt: clock.now.addingTimeInterval(60), tracks: [.mic], mode: .private)

        server.failWhere { method, _ in method == "PUT" ? 502 : nil }
        await makeQueue(store, server: server).runOnce()
        XCTAssertEqual(store.find(first.clientID)?.upload.phase, .registered)

        // The app quits. A new queue over the same folder knows where it was.
        server.failWhere(nil)
        let restarted = makeQueue(RecordingStore(paths: store.paths), server: server)
        var summary = await restarted.summary()
        XCTAssertEqual(summary.waiting, 2)
        XCTAssertNotNil(summary.nextTry)

        await restarted.runOnce()
        XCTAssertEqual(store.find(first.clientID)?.upload.phase, .registered, "its wait is still honoured after the restart")

        clock.advance(6)
        await restarted.runOnce()
        XCTAssertEqual(store.find(first.clientID)?.upload.phase, .confirmed)
        XCTAssertEqual(store.find(second.clientID)?.upload.phase, .confirmed)
        summary = await restarted.summary()
        XCTAssertEqual(summary.waiting, 0)
        XCTAssertEqual(server.recordings.count, 2)
    }

    func testWithNoServerRecordingsJustStay() async throws {
        let store = makeStore()
        let meta = try makeRecording(in: store, startedAt: clock.now)
        let queue = makeQueue(store, server: nil)
        await queue.runOnce()
        let summary = await queue.summary()
        XCTAssertFalse(summary.serverSet)
        XCTAssertEqual(summary.waiting, 1)
        XCTAssertEqual(store.find(meta.clientID)?.upload.attempts, 0)
        XCTAssertEqual(audioFiles(store).count, 2)
    }

    func testOtherClientErrorsAreShownNotRetried() async throws {
        let server = try startServer()
        let store = makeStore()
        let meta = try makeRecording(in: store, startedAt: clock.now)
        let queue = makeQueue(store, server: server)
        server.failWhere { method, path in method == "POST" && path == "/api/v1/recordings" ? 400 : nil }

        await queue.runOnce()
        let saved = try XCTUnwrap(store.find(meta.clientID))
        XCTAssertEqual(saved.upload.phase, .failed)
        XCTAssertNotNil(saved.upload.lastError)
        XCTAssertEqual(audioFiles(store).count, 2)
        var summary = await queue.summary()
        XCTAssertEqual(summary.failed, 1)
        XCTAssertNotNil(summary.lastError)

        // Time passing does not retry it.
        let before = server.log.count
        clock.advance(3600)
        await queue.runOnce()
        XCTAssertEqual(server.log.count, before)

        // Asking to retry does.
        server.failWhere(nil)
        await queue.retryEverything()
        await queue.runOnce()
        summary = await queue.summary()
        XCTAssertEqual(summary.failed, 0)
        XCTAssertEqual(store.find(meta.clientID)?.upload.phase, .confirmed)
    }

    func testRefusedTokenStopsTheQueueWithoutFailingRecordings() async throws {
        let server = try startServer()
        let store = makeStore()
        let a = try makeRecording(in: store, startedAt: clock.now)
        _ = try makeRecording(in: store, startedAt: clock.now.addingTimeInterval(10))
        let ops = PendingOpsStore(url: store.paths.pendingOps)
        let clock = self.clock
        let token = UncheckedBox("wrong")
        let base = server.baseURL
        let queue = UploadQueue(store: store, ops: ops,
                                api: { ServerConfig(address: base, token: token.value).map { ServerAPI(config: $0) } },
                                now: { clock.now }, jitter: { 0 })
        await queue.runOnce()
        var summary = await queue.summary()
        XCTAssertNotNil(summary.blocked)
        XCTAssertEqual(summary.failed, 0)
        XCTAssertEqual(summary.waiting, 2)
        XCTAssertEqual(server.log.count, 1, "it stopped at the first refusal")
        XCTAssertEqual(store.find(a.clientID)?.upload.phase, .pending)

        token.value = server.token
        await queue.retryEverything()
        await queue.runOnce()
        summary = await queue.summary()
        XCTAssertNil(summary.blocked)
        XCTAssertEqual(summary.waiting, 0)
    }

    func testOnlyMissingTracksAreSentAgain() async throws {
        let server = try startServer()
        let store = makeStore()
        let meta = try makeRecording(in: store, startedAt: clock.now)
        // An earlier run got the microphone track up before it was cut off.
        let api = self.api(server)
        _ = try await api.register(meta)
        _ = try await api.putTrack(clientID: meta.clientID, track: meta.tracks[0], file: store.trackURL(meta, .mic))
        let before = server.log.count

        await makeQueue(store, server: server).runOnce()
        let puts = server.log.dropFirst(before).filter { $0.hasPrefix("PUT") }
        XCTAssertEqual(puts.count, 1)
        XCTAssertTrue(puts[0].hasSuffix("/tracks/app"))
        XCTAssertEqual(store.find(meta.clientID)?.upload.phase, .confirmed)
    }

    func testPendingCallsAreSentAndSurviveBeingOffline() async throws {
        let server = try startServer()
        let store = makeStore()
        let ops = PendingOpsStore(url: store.paths.pendingOps)
        let from = clock.now.addingTimeInterval(-600)
        ops.add(.forget(from: from, to: clock.now))
        ops.add(.delete(UUID())) // the server never had it: 404 counts as done

        server.failNext([500])
        let queue = makeQueue(store, server: server, ops: ops)
        await queue.runOnce()
        XCTAssertEqual(ops.all().count, 1, "the delete went through, the forget waits")
        XCTAssertEqual(ops.all().first?.kind, .forget)
        XCTAssertEqual(ops.all().first?.attempts, 1)

        // Still there after a restart.
        let reopened = PendingOpsStore(url: store.paths.pendingOps)
        XCTAssertEqual(reopened.all().count, 1)

        clock.advance(6)
        await makeQueue(store, server: server, ops: reopened).runOnce()
        XCTAssertTrue(reopened.all().isEmpty)
        XCTAssertEqual(server.forgets.count, 1)
        XCTAssertEqual(RFC3339.date(server.forgets[0].from), from)
    }
}

final class UncheckedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: T

    init(_ value: T) {
        stored = value
    }

    var value: T {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); stored = newValue; lock.unlock() }
    }
}

final class ModeAfterRecordingTests: XCTestCase {
    private let clock = TestClock()

    func testModeChangeBeforeUploadTravelsWithTheRecording() async throws {
        let server = try startServer()
        let store = makeStore()
        let meta = try makeRecording(in: store, startedAt: clock.now, mode: .work)
        let config = ServerConfig(address: server.baseURL, token: server.token)!
        let ops = PendingOpsStore(url: store.paths.pendingOps)
        let queue = UploadQueue(store: store, ops: ops, api: { ServerAPI(config: config) })

        await queue.setMode(meta.clientID, .private)
        XCTAssertTrue(ops.all().isEmpty, "the server has not seen it yet, so there is nothing to tell it")
        await queue.runOnce()
        XCTAssertEqual(server.recordings.values.first?.mode, "private")
        XCTAssertEqual(store.find(meta.clientID)?.mode, .private)
    }

    func testTurningPrivateBeforeUploadKeepsItOnThisMac() async throws {
        let server = try startServer()
        let store = makeStore()
        let meta = try makeRecording(in: store, startedAt: clock.now, mode: .work)
        let config = ServerConfig(address: server.baseURL, token: server.token)!
        let queue = UploadQueue(store: store, ops: PendingOpsStore(url: store.paths.pendingOps), api: { ServerAPI(config: config) })

        await queue.setMode(meta.clientID, .private, privateStaysHere: true)
        await queue.runOnce()
        XCTAssertTrue(server.recordings.isEmpty, "a Private recording that stays here is never sent")
        XCTAssertEqual(store.find(meta.clientID)?.upload.heldWhy, .privateMode)
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.trackURL(meta, .mic).path))

        // Back to Work: it goes up like any other.
        await queue.setMode(meta.clientID, .work, privateStaysHere: true)
        await queue.runOnce()
        XCTAssertEqual(server.recordings.values.first?.mode, "work")
    }

    func testTurningWorkDoesNotReleaseARecordingHeldForAnotherReason() async throws {
        let server = try startServer()
        let store = makeStore()
        let meta = try makeRecording(in: store, startedAt: clock.now, mode: .private)
        Hold.holdWaiting(in: store) // recorded while no server was set
        let config = ServerConfig(address: server.baseURL, token: server.token)!
        let queue = UploadQueue(store: store, ops: PendingOpsStore(url: store.paths.pendingOps), api: { ServerAPI(config: config) })

        await queue.setMode(meta.clientID, .work, privateStaysHere: true)
        await queue.runOnce()
        XCTAssertTrue(server.recordings.isEmpty)
        XCTAssertEqual(store.find(meta.clientID)?.upload.isHeld, true)
    }

    func testModeChangeAfterUploadIsSentToTheServer() async throws {
        let server = try startServer()
        let store = makeStore()
        let meta = try makeRecording(in: store, startedAt: clock.now, mode: .work)
        let config = ServerConfig(address: server.baseURL, token: server.token)!
        let ops = PendingOpsStore(url: store.paths.pendingOps)
        let queue = UploadQueue(store: store, ops: ops, api: { ServerAPI(config: config) })
        await queue.runOnce()
        XCTAssertEqual(server.recordings.values.first?.mode, "work")

        await queue.setMode(meta.clientID, .private)
        XCTAssertEqual(ops.all().map(\.kind), [.setMode])
        await queue.runOnce()
        XCTAssertEqual(server.recordings.values.first?.mode, "private")
        XCTAssertTrue(ops.all().isEmpty)
        XCTAssertTrue(server.log.contains { $0.hasPrefix("PATCH ") })
    }
}
