// SPDX-License-Identifier: LicenseRef-Akroa
import XCTest
@testable import AppCore
import MockServer

final class ServerRoundTripTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    func testHealth() async throws {
        let server = try startServer()
        let health = try await api(server).health()
        XCTAssertEqual(health, ServerAPI.Health(status: "ok", api: 1))
    }

    func testFullRoundTrip() async throws {
        let server = try startServer()
        let store = makeStore()
        let meta = try makeRecording(in: store, startedAt: start)
        let api = api(server)
        let id = meta.clientID.uuidString.lowercased()

        let registered = try await api.register(meta)
        XCTAssertEqual(registered.clientID, id)
        XCTAssertEqual(registered.status, "receiving")
        XCTAssertEqual(registered.missingTracks, ["app", "mic"])

        // Completing early is refused, and says what is missing.
        let early = try await api.complete(clientID: meta.clientID)
        XCTAssertFalse(early.confirmed)
        XCTAssertEqual(early.missingTracks, ["app", "mic"])

        for track in meta.tracks {
            let receipt = try await api.putTrack(clientID: meta.clientID, track: track, file: store.trackURL(meta, track.name))
            XCTAssertEqual(receipt.name, track.name.rawValue)
            XCTAssertEqual(receipt.bytes, track.bytes)
            XCTAssertEqual(receipt.sha256, track.sha256)
        }
        // Putting a track again is safe.
        _ = try await api.putTrack(clientID: meta.clientID, track: meta.tracks[0], file: store.trackURL(meta, .mic))

        // Registering again answers 200 with nothing missing.
        let again = try await api.register(meta)
        XCTAssertEqual(again.missingTracks, [])

        let done = try await api.complete(clientID: meta.clientID)
        XCTAssertTrue(done.confirmed)
        XCTAssertEqual(done.status, "queued")

        let status = try await api.status(clientID: meta.clientID)
        XCTAssertEqual(status.status, "queued")
        XCTAssertEqual(status.mode, "work")

        // The bytes the server holds are the bytes on disk.
        let held = try XCTUnwrap(server.recordings[id])
        XCTAssertEqual(held.tracks["mic"], try Data(contentsOf: store.trackURL(meta, .mic)))
        XCTAssertEqual(held.tracks["app"], try Data(contentsOf: store.trackURL(meta, .app)))
        XCTAssertEqual(server.log.first, "POST /api/v1/recordings")
    }

    func testRegistrationBodyHasExactlyTheContractFields() throws {
        let store = makeStore()
        var meta = try makeRecording(in: store, startedAt: start, appOffsetMs: 500)
        meta.previousClientID = UUID()
        let body = ServerAPI.registrationBody(meta)
        XCTAssertEqual(Set(body.keys), ["client_id", "started_at", "ended_at", "mode", "source", "apps", "previous_client_id", "tracks"])
        let tracks = try XCTUnwrap(body["tracks"] as? [[String: Any]])
        XCTAssertEqual(Set(tracks[0].keys), ["name", "format", "sample_rate", "channels", "duration_ms", "offset_ms", "bytes", "sha256"])
        XCTAssertEqual(tracks[0]["format"] as? String, "aac")
        XCTAssertEqual(tracks[0]["sample_rate"] as? Int, 48_000)
        XCTAssertEqual(tracks[0]["channels"] as? Int, 1)
        XCTAssertEqual(tracks[1]["offset_ms"] as? Int64, 500)
        XCTAssertEqual(body["previous_client_id"] as? String, meta.previousClientID?.uuidString.lowercased())
        let apps = try XCTUnwrap(body["apps"] as? [[String: String]])
        XCTAssertEqual(apps, [["bundle_id": "us.zoom.xos", "name": "Zoom"]])

        // Times carry an offset, as RFC 3339 asks.
        let started = try XCTUnwrap(body["started_at"] as? String)
        XCTAssertNotNil(started.range(of: #"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?(Z|[+-]\d{2}:\d{2})$"#, options: .regularExpression), started)
        XCTAssertEqual(RFC3339.date(started), start)

        meta.previousClientID = nil
        XCTAssertTrue(ServerAPI.registrationBody(meta)["previous_client_id"] is NSNull)
    }

    func testWrongTokenIsRefused() async throws {
        let server = try startServer()
        do {
            _ = try await api(server, token: "wrong").health()
            XCTFail("expected a refusal")
        } catch let error as ServerError {
            XCTAssertEqual(error.status, 401)
            XCTAssertTrue(error.isAuth)
            XCTAssertFalse(error.isRetryable)
            XCTAssertEqual(error.code, "unauthorized")
        }
    }

    func testHashMismatchIs422() async throws {
        let server = try startServer()
        let store = makeStore()
        let meta = try makeRecording(in: store, startedAt: start)
        let api = api(server)
        _ = try await api.register(meta)
        // The file changes after it was measured.
        try Data("not the same bytes".utf8).write(to: store.trackURL(meta, .mic))
        do {
            _ = try await api.putTrack(clientID: meta.clientID, track: meta.tracks[0], file: store.trackURL(meta, .mic))
            XCTFail("expected 422")
        } catch let error as ServerError {
            XCTAssertEqual(error.status, 422)
            XCTAssertTrue(error.isHashMismatch, "the queue sends the track again, a few times")
        }
    }

    func testRetryRule() {
        for status in [408, 429, 500, 502, 503, 599] {
            XCTAssertTrue(ServerError(status: status, code: "", message: "").isRetryable, "\(status)")
        }
        for status in [400, 401, 403, 404, 409, 422] {
            XCTAssertFalse(ServerError(status: status, code: "", message: "").isRetryable, "\(status)")
        }
    }

    func testModeChangeDeleteAndForget() async throws {
        let server = try startServer()
        let store = makeStore()
        let meta = try makeRecording(in: store, startedAt: start, seconds: 2)
        let api = api(server)
        _ = try await api.register(meta)

        let changed = try await api.setMode(clientID: meta.clientID, mode: .private)
        XCTAssertEqual(changed.mode, "private")

        let forgotten = try await api.forget(from: start.addingTimeInterval(1), to: start.addingTimeInterval(60))
        XCTAssertEqual(forgotten.recordingsChanged, 1)
        let none = try await api.forget(from: start.addingTimeInterval(100), to: start.addingTimeInterval(200))
        XCTAssertEqual(none.recordingsChanged, 0)
        XCTAssertEqual(server.forgets.count, 2)

        try await api.delete(clientID: meta.clientID)
        do {
            _ = try await api.status(clientID: meta.clientID)
            XCTFail("expected 404")
        } catch let error as ServerError {
            XCTAssertEqual(error.status, 404)
        }
    }

    func testServerAddressRules() {
        XCTAssertNotNil(ServerConfig(address: "https://example.test/", token: "t"))
        XCTAssertEqual(ServerConfig(address: " https://example.test/ ", token: "t")?.baseURL.absoluteString, "https://example.test")
        XCTAssertNil(ServerConfig(address: "", token: "t"))
        XCTAssertNil(ServerConfig(address: "https://example.test", token: ""))
        XCTAssertNil(ServerConfig(address: "ftp://example.test", token: "t"))
        XCTAssertNil(ServerConfig(address: "example", token: "t"))
    }
}
