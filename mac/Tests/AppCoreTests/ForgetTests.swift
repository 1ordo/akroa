// SPDX-License-Identifier: LicenseRef-Akroa
import XCTest
@testable import AppCore
import MockServer

final class ForgetTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func ops(_ store: RecordingStore) -> PendingOpsStore {
        PendingOpsStore(url: store.paths.pendingOps)
    }

    /// 440 Hz for the first part, 880 Hz for the rest.
    private func twoTones(first: Double, second: Double) -> [Float] {
        Tone.sine(440, seconds: first) + Tone.sine(880, seconds: second)
    }

    func testIdleWindowIsTheLastTenMinutesOfTheLatestRecording() throws {
        let store = makeStore()
        try makeRecording(in: store, startedAt: t0, seconds: 2)
        let last = try makeRecording(in: store, startedAt: t0.addingTimeInterval(3600), seconds: 2)
        let window = try XCTUnwrap(Forgetter.idleWindow(recordings: store.all()))
        XCTAssertEqual(window.to, last.endedAt)
        XCTAssertEqual(window.to.timeIntervalSince(window.from), 600)
        XCTAssertNil(Forgetter.idleWindow(recordings: []))
    }

    func testRecordingInsideTheStretchIsRemoved() throws {
        let store = makeStore()
        let old = try makeRecording(in: store, startedAt: t0, seconds: 2)
        let recent = try makeRecording(in: store, startedAt: t0.addingTimeInterval(3600), seconds: 2)
        let plan = Forgetter.plan(recordings: store.all(), from: t0.addingTimeInterval(3000), to: t0.addingTimeInterval(3602))
        XCTAssertEqual(plan.steps.map(\.action), [.remove])
        XCTAssertFalse(plan.callServer)

        let outcome = Forgetter.apply(plan, store: store, ops: ops(store), serverSet: true)
        XCTAssertEqual(outcome.removed, 1)
        XCTAssertFalse(outcome.serverAsked, "it never reached the server, so the server is not asked")
        XCTAssertNil(store.find(recent.clientID))
        XCTAssertNotNil(store.find(old.clientID))
        XCTAssertEqual(audioFiles(store).count, 2, "only the old recording's two tracks remain")
        XCTAssertTrue(ops(store).all().isEmpty)
    }

    func testRecordingThatStartedEarlierIsCutNotRemoved() throws {
        let store = makeStore()
        let meta = try makeRecording(in: store, startedAt: t0, seconds: 6, tracks: [.mic]) { _ in
            self.twoTones(first: 2, second: 4)
        }
        // Forget everything from 2 s in.
        let plan = Forgetter.plan(recordings: store.all(), from: t0.addingTimeInterval(2), to: t0.addingTimeInterval(6))
        XCTAssertEqual(plan.steps.map(\.action), [.trim(keepMs: 2000)])
        let outcome = Forgetter.apply(plan, store: store, ops: ops(store), serverSet: false)
        XCTAssertEqual(outcome.trimmed, 1)

        let saved = try XCTUnwrap(store.find(meta.clientID))
        XCTAssertEqual(saved.endedAt, t0.addingTimeInterval(2))
        let track = try XCTUnwrap(saved.track(.mic))
        XCTAssertEqual(Double(track.durationMs), 2000, accuracy: 25)
        XCTAssertEqual(track.sha256, try FileHash.sha256(store.trackURL(saved, .mic)), "the hash follows the cut file")
        XCTAssertNotEqual(track.sha256, meta.track(.mic)?.sha256)

        let sound = try Tone.decode(store.trackURL(saved, .mic))
        XCTAssertGreaterThan(Tone.strength(of: 440, in: Array(sound[9600..<86_400])), 0.2)
        XCTAssertLessThan(Tone.strength(of: 880, in: sound), 0.02, "the forgotten sound is gone from the file")
    }

    func testTrackThatBeganInsideTheStretchIsRemovedWhole() throws {
        let store = makeStore()
        // The app track began 3 s in; forgetting from 2 s leaves none of it.
        let meta = try makeRecording(in: store, startedAt: t0, seconds: 6, appOffsetMs: 3000)
        let plan = Forgetter.plan(recordings: store.all(), from: t0.addingTimeInterval(2), to: t0.addingTimeInterval(6))
        Forgetter.apply(plan, store: store, ops: ops(store), serverSet: false)
        let saved = try XCTUnwrap(store.find(meta.clientID))
        XCTAssertEqual(saved.tracks.map(\.name), [.mic])
        XCTAssertEqual(audioFiles(store).count, 1)
    }

    func testUploadedRecordingAsksTheServer() async throws {
        let server = try startServer()
        let store = makeStore()
        let meta = try makeRecording(in: store, startedAt: t0, seconds: 2)
        let config = ServerConfig(address: server.baseURL, token: server.token)!
        let pending = ops(store)
        let queue = UploadQueue(store: store, ops: pending, api: { ServerAPI(config: config) })
        await queue.runOnce()
        XCTAssertEqual(store.find(meta.clientID)?.upload.phase, .confirmed)

        let from = t0.addingTimeInterval(-598)
        let to = t0.addingTimeInterval(2)
        let plan = Forgetter.plan(recordings: store.all(), from: from, to: to)
        XCTAssertEqual(plan.steps.map(\.action), [.serverOnly])
        XCTAssertTrue(plan.callServer)
        let outcome = Forgetter.apply(plan, store: store, ops: pending, serverSet: true)
        XCTAssertTrue(outcome.serverAsked)
        XCTAssertEqual(pending.all().map(\.kind), [.forget])

        await queue.runOnce()
        XCTAssertTrue(pending.all().isEmpty)
        XCTAssertEqual(server.forgets.count, 1)
        XCTAssertEqual(RFC3339.date(server.forgets[0].from), from)
        XCTAssertEqual(RFC3339.date(server.forgets[0].to), to)
        XCTAssertEqual(server.recordings.values.first?.forgotten, true)
    }

    func testHalfUploadedRecordingIsDeletedOnTheServerAndSentAgainShorter() async throws {
        let server = try startServer()
        let store = makeStore()
        let meta = try makeRecording(in: store, startedAt: t0, seconds: 6, tracks: [.mic])
        let config = ServerConfig(address: server.baseURL, token: server.token)!
        let pending = ops(store)
        let queue = UploadQueue(store: store, ops: pending, api: { ServerAPI(config: config) })
        // It registers, then the upload is cut off.
        server.failWhere { method, _ in method == "PUT" ? 503 : nil }
        await queue.runOnce()
        XCTAssertEqual(store.find(meta.clientID)?.upload.phase, .registered)
        server.failWhere(nil)

        let plan = Forgetter.plan(recordings: store.all(), from: t0.addingTimeInterval(2), to: t0.addingTimeInterval(6))
        XCTAssertTrue(plan.callServer)
        Forgetter.apply(plan, store: store, ops: pending, serverSet: true)

        // The Mac now holds one shorter recording under a new id.
        let all = store.all()
        XCTAssertEqual(all.count, 1)
        XCTAssertNotEqual(all[0].clientID, meta.clientID)
        XCTAssertEqual(all[0].upload.phase, .pending)
        XCTAssertEqual(Set(pending.all().map(\.kind)), [.delete, .forget])

        await queue.runOnce()
        let oldID = meta.clientID.uuidString.lowercased()
        let newID = all[0].clientID.uuidString.lowercased()
        XCTAssertNil(server.recordings[oldID], "the long version is gone from the server")
        let held = try XCTUnwrap(server.recordings[newID])
        XCTAssertEqual(held.tracks["mic"]?.count, Int(all[0].tracks[0].bytes))
        XCTAssertEqual(store.find(all[0].clientID)?.upload.phase, .confirmed)
    }

    func testNothingInTheStretchDoesNothing() throws {
        let store = makeStore()
        let meta = try makeRecording(in: store, startedAt: t0, seconds: 2)
        let plan = Forgetter.plan(recordings: store.all(), from: t0.addingTimeInterval(100), to: t0.addingTimeInterval(700))
        XCTAssertTrue(plan.isEmpty)
        Forgetter.apply(plan, store: store, ops: ops(store), serverSet: true)
        XCTAssertEqual(store.find(meta.clientID), meta)
        XCTAssertTrue(ops(store).all().isEmpty)
    }

    func testWithNoServerSetNothingIsQueuedForIt() throws {
        let store = makeStore()
        var meta = try makeRecording(in: store, startedAt: t0, seconds: 2)
        meta.upload.phase = .confirmed
        try store.save(meta)
        let plan = Forgetter.plan(recordings: store.all(), from: t0, to: t0.addingTimeInterval(2))
        let outcome = Forgetter.apply(plan, store: store, ops: ops(store), serverSet: false)
        XCTAssertFalse(outcome.serverAsked)
        XCTAssertTrue(ops(store).all().isEmpty)
    }
}
