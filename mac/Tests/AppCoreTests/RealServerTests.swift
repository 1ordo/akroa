// SPDX-License-Identifier: LicenseRef-Akroa
import XCTest
@testable import AppCore

/// The upload queue against the real server, not the mock. Skipped unless a
/// server is named:
///
///   AKROA_REAL_SERVER=http://127.0.0.1:8791 AKROA_REAL_TOKEN=… swift test --filter RealServerTests
///
/// It sends generated tones only, and deletes what it sent.
final class RealServerTests: XCTestCase {
    private func realAPI() throws -> ServerAPI {
        let env = ProcessInfo.processInfo.environment
        guard let address = env["AKROA_REAL_SERVER"], let token = env["AKROA_REAL_TOKEN"],
              let config = ServerConfig(address: address, token: token) else {
            throw XCTSkip("Set AKROA_REAL_SERVER and AKROA_REAL_TOKEN to run against a real server")
        }
        return ServerAPI(config: config)
    }

    func testUploadModeChangeDeleteAndADeadID() async throws {
        let api = try realAPI()
        let health = try await api.health()
        XCTAssertEqual(health.status, "ok")
        XCTAssertEqual(health.api, 1)

        let store = makeStore()
        let meta = try makeRecording(in: store, startedAt: Date().addingTimeInterval(-3600), mode: .private)
        let ops = PendingOpsStore(url: store.paths.pendingOps)
        let queue = UploadQueue(store: store, ops: ops, api: { api })

        await queue.runOnce()
        let saved = try XCTUnwrap(store.find(meta.clientID))
        XCTAssertEqual(saved.upload.phase, .confirmed, saved.upload.lastError ?? "")
        XCTAssertTrue(audioFiles(store).isEmpty, "confirmed by the real server, so the sound is removed")

        let status = try await api.status(clientID: meta.clientID)
        XCTAssertEqual(status.mode, "private")

        await queue.setMode(meta.clientID, .work)
        await queue.runOnce()
        XCTAssertTrue(ops.all().isEmpty)
        let changed = try await api.status(clientID: meta.clientID)
        XCTAssertEqual(changed.mode, "work")

        ops.add(.delete(meta.clientID))
        await queue.runOnce()
        XCTAssertTrue(ops.all().isEmpty)
        do {
            try await api.delete(clientID: meta.clientID)
            XCTFail("a second delete is 404")
        } catch let error as ServerError {
            XCTAssertEqual(error.status, 404)
        }
        do {
            _ = try await api.register(saved)
            XCTFail("a deleted id stays dead")
        } catch let error as ServerError {
            XCTAssertTrue(error.isDeleted, "\(error.status) \(error.code)")
        }
    }

    func testARecordingDeletedMidUploadIsDroppedByTheQueue() async throws {
        let api = try realAPI()
        let store = makeStore()
        let meta = try makeRecording(in: store, startedAt: Date().addingTimeInterval(-7200))
        _ = try await api.register(meta)
        try await api.delete(clientID: meta.clientID)

        let queue = UploadQueue(store: store, ops: PendingOpsStore(url: store.paths.pendingOps), api: { api })
        await queue.runOnce()
        XCTAssertNil(store.find(meta.clientID))
        XCTAssertTrue(audioFiles(store).isEmpty)
        let summary = await queue.summary()
        XCTAssertEqual(summary.failed, 0)
    }

    func testDamagedBytesAre422AndAWrongTokenIs401() async throws {
        let api = try realAPI()
        let store = makeStore()
        let meta = try makeRecording(in: store, startedAt: Date().addingTimeInterval(-10800), tracks: [.mic])
        _ = try await api.register(meta)
        try Data("not the same bytes".utf8).write(to: store.trackURL(meta, .mic))
        do {
            _ = try await api.putTrack(clientID: meta.clientID, track: meta.tracks[0], file: store.trackURL(meta, .mic))
            XCTFail("expected 422")
        } catch let error as ServerError {
            XCTAssertTrue(error.isHashMismatch, "\(error.status) \(error.code)")
        }
        try await api.delete(clientID: meta.clientID)

        let env = ProcessInfo.processInfo.environment
        let wrong = ServerAPI(config: ServerConfig(address: env["AKROA_REAL_SERVER"]!, token: "not-the-token-not-the-token")!)
        do {
            _ = try await wrong.health()
            XCTFail("expected 401")
        } catch let error as ServerError {
            XCTAssertTrue(error.isAuth)
        }
    }

    /// The gate, against the server's own code: a Private recording is kept
    /// and not processed until the owner asks, and an answer changes it.
    func testAPrivateRecordingIsKeptUnprocessedUntilAsked() async throws {
        let api = try realAPI()
        let store = makeStore()
        let meta = try makeRecording(in: store, startedAt: Date(), mode: .private)
        let queue = UploadQueue(store: store, ops: PendingOpsStore(url: store.paths.pendingOps), api: { api })
        await queue.runOnce()
        XCTAssertEqual(store.find(meta.clientID)?.upload.phase, .confirmed)

        var result = try await api.result(clientID: meta.clientID)
        guard result.isUnprocessed else {
            try await api.delete(clientID: meta.clientID)
            throw XCTSkip("This server processes Private recordings (PRIVATE_PROCESSING=full): status \(result.status)")
        }
        XCTAssertTrue(result.lines.isEmpty && result.points.isEmpty)

        try await api.decide(clientID: meta.clientID, .transcribe)
        result = try await api.result(clientID: meta.clientID)
        XCTAssertFalse(result.isUnprocessed, "asked for, so it is on its way: \(result.status)")
        XCTAssertEqual(result.mode, "private")

        try await api.decide(clientID: meta.clientID, .delete)
        do {
            _ = try await api.result(clientID: meta.clientID)
            XCTFail("deleted, so it is gone")
        } catch let error as ServerError {
            XCTAssertTrue(error.status == 404 || error.isDeleted)
        }
    }

    /// Voices, against the server's own code: its list of people decodes,
    /// a result carries its voices, and a voice that is not in the recording
    /// is refused. A generated tone has no voice, so nothing is named here.
    func testPeopleAndVoicesDecodeFromTheRealServer() async throws {
        let api = try realAPI()
        let people: [ServerAPI.Person]
        do {
            people = try await api.people()
        } catch let error as ServerError where error.status == 404 {
            throw XCTSkip("This server does not tell voices apart yet")
        }
        XCTAssertEqual(Set(people.map(\.id)).count, people.count)
        XCTAssertTrue(people.allSatisfy { $0.voiceSamples != nil && $0.me != nil })
        XCTAssertLessThanOrEqual(people.filter { $0.me == true }.count, 1)

        let store = makeStore()
        let meta = try makeRecording(in: store, startedAt: Date(), mode: .work)
        let queue = UploadQueue(store: store, ops: PendingOpsStore(url: store.paths.pendingOps), api: { api })
        await queue.runOnce()
        var result = try await api.result(clientID: meta.clientID)
        for _ in 0..<60 where !result.isSettled {
            if result.needsAnswer { try await api.decide(clientID: meta.clientID, .work) }
            try await Task.sleep(for: .milliseconds(500))
            result = try await api.result(clientID: meta.clientID)
        }
        XCTAssertNotNil(result.speakers, "the real server always sends the voices, even when there are none")
        do {
            _ = try await api.setSpeaker(clientID: meta.clientID, label: "mic:SPEAKER_42", .me(remember: false))
            XCTFail("a voice that is not in the recording is refused")
        } catch let error as ServerError {
            XCTAssertEqual(error.status, 404)
        }
        try await api.delete(clientID: meta.clientID)
    }

    /// Companies, against the server's own code: the list is read, and a
    /// point takes a company the owner picks and gives it back.
    func testAPointTakesACompanyFromTheOwnersList() async throws {
        let api = try realAPI()
        let list: [ServerAPI.Company]
        do {
            list = try await api.companies()
        } catch let error as ServerError where error.status == 404 {
            throw XCTSkip("This server has no companies yet")
        }
        guard let company = list.first else { throw XCTSkip("The owner's list of companies is empty on this server") }

        let store = makeStore()
        let meta = try makeRecording(in: store, startedAt: Date(), mode: .work)
        let queue = UploadQueue(store: store, ops: PendingOpsStore(url: store.paths.pendingOps), api: { api })
        await queue.runOnce()
        var result = try await api.result(clientID: meta.clientID)
        for _ in 0..<60 where !result.isSettled {
            if result.needsAnswer { try await api.decide(clientID: meta.clientID, .work) }
            try await Task.sleep(for: .milliseconds(500))
            result = try await api.result(clientID: meta.clientID)
        }
        guard result.status == "done" else {
            try await api.delete(clientID: meta.clientID)
            throw XCTSkip("The server did not finish a generated tone: status \(result.status)")
        }

        // A tone may give no points. The whole recording still takes a company.
        result = try await api.setCompany(clientID: meta.clientID, company: company.id)
        XCTAssertEqual(result.status, "done")
        XCTAssertEqual(result.points.compactMap(\.companyID).filter { $0 != company.id }, [])
        if let point = result.points.first?.id {
            result = try await api.setCompany(clientID: meta.clientID, point: point, company: company.id)
            XCTAssertEqual(result.points.first?.companyID, company.id)
            XCTAssertEqual(result.points.first?.companyManual, true)
            XCTAssertEqual(result.companies?.contains(company), true)
        }
        do {
            _ = try await api.setCompany(clientID: meta.clientID, company: -1)
            XCTFail("a company that is not in the list is refused")
        } catch let error as ServerError {
            XCTAssertEqual(error.status, 400)
        }

        result = try await api.setCompany(clientID: meta.clientID, company: nil)
        XCTAssertEqual(result.companies, [])
        try await api.delete(clientID: meta.clientID)
    }

    func testForgetIsAccepted() async throws {
        let api = try realAPI()
        let answer = try await api.forget(from: Date().addingTimeInterval(-600), to: Date())
        XCTAssertGreaterThanOrEqual(answer.recordingsChanged, 0)
    }
}
