// SPDX-License-Identifier: LicenseRef-Akroa
import XCTest
@testable import AppCore
import MockServer

final class CrashRecoveryTests: XCTestCase {
    private let slack = AppRef(bundleID: "com.tinyspeck.slackmacgap", name: "Slack")

    /// Starts a session, feeds it sound, and walks away without stopping it:
    /// what a force quit or a power cut leaves behind.
    private func abandonedSession(seconds: Double, apps: [AppRef] = []) throws -> SessionHarness {
        let h = SessionHarness(self, apps: apps)
        try h.begin()
        h.run(seconds, mic: SessionHarness.tone(440), app: apps.isEmpty ? nil : SessionHarness.tone(1000))
        return h
    }

    func testForceQuitRecordingIsFoundKeptAndMarked() throws {
        let h = try abandonedSession(seconds: 4, apps: [slack])
        let before = try XCTUnwrap(h.store.all().first)
        XCTAssertEqual(before.state, .recording)

        // The next launch opens the same folder.
        let relaunched = RecordingStore(paths: h.store.paths)
        let recovery = relaunched.recoverUnfinished()
        XCTAssertEqual(recovery.kept.count, 1)
        XCTAssertEqual(recovery.emptyRemoved, 0)

        let meta = try XCTUnwrap(relaunched.all().first)
        XCTAssertEqual(meta.clientID, before.clientID)
        XCTAssertEqual(meta.state, .finished)
        XCTAssertTrue(meta.recovered)
        XCTAssertEqual(meta.endReason, .crash)
        XCTAssertEqual(meta.tracks.map(\.name), [.mic, .app])
        XCTAssertEqual(meta.apps, [slack])
        // Sound up to the last moment the mixer had written is there.
        let mic = try XCTUnwrap(meta.track(.mic))
        XCTAssertGreaterThan(mic.durationMs, 3400)
        XCTAssertLessThanOrEqual(mic.durationMs, 4000)
        XCTAssertEqual(mic.bytes, FileHash.size(relaunched.trackURL(meta, .mic)))
        XCTAssertEqual(mic.sha256, try FileHash.sha256(relaunched.trackURL(meta, .mic)))
        let ended = try XCTUnwrap(meta.endedAt)
        XCTAssertEqual(ended.timeIntervalSince(meta.startedAt), Double(mic.durationMs) / 1000, accuracy: 0.05)

        let sound = try Tone.decode(relaunched.trackURL(meta, .mic))
        XCTAssertGreaterThan(Tone.strength(of: 440, in: Array(sound[24_000..<120_000])), 0.2)
        let app = try Tone.decode(relaunched.trackURL(meta, .app))
        XCTAssertGreaterThan(Tone.strength(of: 1000, in: Array(app[24_000..<120_000])), 0.2)
    }

    func testPowerCutMidFrameIsRepaired() throws {
        let h = try abandonedSession(seconds: 3)
        let meta = try XCTUnwrap(h.store.all().first)
        let url = h.store.trackURL(meta, .mic)
        let whole = try ADTS.scan(url)
        // A frame header and half a frame made it to disk, then the power went.
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(ADTS.header(payloadSize: 180) + [UInt8](repeating: 0x55, count: 60)))
        try handle.close()
        XCTAssertTrue(try ADTS.scan(url).isTorn)

        let recovery = RecordingStore(paths: h.store.paths).recoverUnfinished()
        XCTAssertEqual(recovery.kept.count, 1)
        let repaired = try ADTS.scan(url)
        XCTAssertFalse(repaired.isTorn)
        XCTAssertEqual(repaired.frames, whole.frames)
        XCTAssertNoThrow(try Tone.decode(url))
    }

    func testUnfinishedRecordingWithNoSoundIsRemoved() throws {
        let store = makeStore()
        var meta = RecordingMeta(startedAt: Date(), mode: .private, source: .room)
        meta.tracks = [TrackInfo(name: .mic, file: RecordingStore.trackFileName(meta, .mic))]
        try store.save(meta)
        FileManager.default.createFile(atPath: store.trackURL(meta, .mic).path, contents: Data())

        let recovery = store.recoverUnfinished()
        XCTAssertEqual(recovery.kept.count, 0)
        XCTAssertEqual(recovery.emptyRemoved, 1)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: store.folder.path).isEmpty)
    }

    func testLostAppTrackStillKeepsTheMicrophone() throws {
        let h = try abandonedSession(seconds: 3, apps: [slack])
        let meta = try XCTUnwrap(h.store.all().first)
        try FileManager.default.removeItem(at: h.store.trackURL(meta, .app))
        let recovery = RecordingStore(paths: h.store.paths).recoverUnfinished()
        XCTAssertEqual(recovery.kept.first?.tracks.map(\.name), [.mic])
    }

    func testFinishedRecordingsAreLeftAlone() throws {
        let store = makeStore()
        let meta = try makeRecording(in: store, startedAt: Date(timeIntervalSince1970: 1_800_000_000))
        let recovery = store.recoverUnfinished()
        XCTAssertTrue(recovery.kept.isEmpty)
        XCTAssertEqual(store.find(meta.clientID), meta)
    }

    func testRecoveryRunsOnceOnly() throws {
        let h = try abandonedSession(seconds: 2)
        let store = RecordingStore(paths: h.store.paths)
        XCTAssertEqual(store.recoverUnfinished().kept.count, 1)
        XCTAssertEqual(store.recoverUnfinished().kept.count, 0)
    }

    func testRecoveredRecordingUploadsLikeAnyOther() async throws {
        let h = try abandonedSession(seconds: 3, apps: [slack])
        let store = RecordingStore(paths: h.store.paths)
        let meta = try XCTUnwrap(store.recoverUnfinished().kept.first)

        let server = try startServer()
        let config = ServerConfig(address: server.baseURL, token: server.token)!
        let queue = UploadQueue(store: store, ops: PendingOpsStore(url: store.paths.pendingOps),
                                api: { ServerAPI(config: config) })
        await queue.runOnce()
        XCTAssertEqual(store.find(meta.clientID)?.upload.phase, .confirmed)
        XCTAssertEqual(server.recordings[meta.clientID.uuidString.lowercased()]?.tracks.count, 2)
    }
}
