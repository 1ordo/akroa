// SPDX-License-Identifier: LicenseRef-Akroa
import AVFoundation
import XCTest
@testable import AppCore
import MockServer

final class ResultAndImportTests: XCTestCase {
    func testResultCarriesLinesAndPoints() async throws {
        let server = try startServer()
        let store = makeStore()
        let meta = try makeRecording(in: store, startedAt: Date())
        let queue = UploadQueue(store: store, ops: PendingOpsStore(url: store.paths.pendingOps),
                                api: { [server] in ServerAPI(config: ServerConfig(address: server.baseURL, token: server.token)!) })
        await queue.runOnce()
        let id = meta.clientID.uuidString.lowercased()

        var result = try await api(server).result(clientID: meta.clientID)
        XCTAssertEqual(result.status, "queued")
        XCTAssertTrue(result.lines.isEmpty && result.points.isEmpty)
        XCTAssertFalse(result.isSettled)

        server.finish(id, title: "Falcon pricing",
                      lines: [["n": 1, "start_ms": 1200, "speaker": "Me", "text": "Good morning.", "failed": false]],
                      points: [["text": "The price stays fixed until March.", "lines": [1]]])
        result = try await api(server).result(clientID: meta.clientID)
        XCTAssertEqual(result.title, "Falcon pricing")
        XCTAssertEqual(result.lines, [.init(n: 1, startMs: 1200, speaker: "Me", text: "Good morning.", failed: false)])
        XCTAssertEqual(result.points, [.init(id: 1, text: "The price stays fixed until March.", lines: [1], companyManual: false)])
        XCTAssertTrue(result.isSettled)

        do {
            _ = try await api(server).result(clientID: UUID())
            XCTFail("an unknown id is an error")
        } catch let error as ServerError {
            XCTAssertEqual(error.status, 404)
        }
    }

    func testResultCarriesTheCutsAndAnOlderServerHasNone() throws {
        let body = """
        {"client_id": "a", "status": "done", "reason": null, "mode": "work", "title": "T", "error": null,
         "lines": [{"n": 1, "start_ms": 0, "end_ms": 4000, "label": "mic:0", "speaker": "Me", "text": "one", "failed": false},
                   {"n": 4, "start_ms": 15000, "end_ms": 19000, "label": "mic:0", "speaker": "Me", "text": "four", "failed": false}],
         "points": [], "companies": [], "speakers": [],
         "cuts": [{"id": 7, "start_ms": 5000, "end_ms": 14000, "lines": 2}],
         "points_stale": true, "language": "ar", "speaker_counts": {"mic": 2}, "length_ms": 60000}
        """
        let result = try JSONDecoder().decode(ServerAPI.RecordingResult.self, from: Data(body.utf8))
        XCTAssertEqual(result.cuts, [.init(id: 7, startMs: 5000, endMs: 14000, lines: 2)])
        XCTAssertEqual(result.lines.map(\.n), [1, 4], "the numbers of the lines that are left do not change")
        XCTAssertEqual(result.lines[0].endMs, 4000)
        XCTAssertTrue(result.canCut)
        XCTAssertEqual(result.pointsStale, true)
        XCTAssertEqual(result.language, "ar")

        let older = """
        {"client_id": "a", "status": "done", "mode": "work", "title": "T", "error": null,
         "lines": [{"n": 1, "start_ms": 0, "speaker": "Me", "text": "one", "failed": false}], "points": []}
        """
        let before = try JSONDecoder().decode(ServerAPI.RecordingResult.self, from: Data(older.utf8))
        XCTAssertNil(before.cuts)
        XCTAssertFalse(before.canCut, "a server that cannot cut is not offered cuts")
        XCTAssertNil(before.lines[0].endMs)
    }

    func testAListRowBecomesARecordTheAppCanShow() throws {
        let json = """
        {"recordings": [{"client_id": "0B8F6C1E-5D4A-4F0E-9F57-3A1C2B7D9E10", "status": "done", "reason": null,
          "mode": "work", "title": "Harbour rota", "error": null,
          "started_at": "2026-12-22T09:00:00+02:00", "ended_at": "2026-12-22T09:05:00+02:00",
          "length_ms": 300000, "source": "room", "apps": [], "speakers": 2, "points": 1,
          "companies": [{"id": 3, "name": "Lantern Freight"}]}],
         "next": "1798009200000:0b8f6c1e-5d4a-4f0e-9f57-3a1c2b7d9e10", "total": 7}
        """
        let page = try JSONDecoder().decode(ServerAPI.RecordingPage.self, from: Data(json.utf8))
        XCTAssertEqual(page.total, 7)
        XCTAssertNotNil(page.next)
        let row = try XCTUnwrap(page.recordings.first)
        let meta = try XCTUnwrap(row.meta)
        XCTAssertEqual(meta.clientID, UUID(uuidString: "0B8F6C1E-5D4A-4F0E-9F57-3A1C2B7D9E10"))
        XCTAssertEqual(meta.mode, .work)
        XCTAssertEqual(meta.state, .finished)
        XCTAssertEqual(meta.upload.phase, .confirmed)                 // nothing here is waiting to be sent
        XCTAssertEqual(meta.endedAt?.timeIntervalSince(meta.startedAt), 300)
        XCTAssertEqual(row.companies?.first?.name, "Lantern Freight")

        let found = try JSONDecoder().decode(ServerAPI.Found.self, from: Data("""
        {"recordings": [], "lines": [{"client_id": "0b8f6c1e-5d4a-4f0e-9f57-3a1c2b7d9e10", "n": 2, "start_ms": 6000,
          "speaker": "Speaker 2", "text": "and the ferry leaves", "title": null,
          "started_at": "2026-12-22T09:00:00+02:00", "mode": "work"}]}
        """.utf8))
        XCTAssertEqual(found.lines.first?.n, 2)
        XCTAssertEqual(found.lines.first?.uuid, meta.clientID)
    }

    func testWhatIsRunAgainIsSaidInTheServersWords() {
        XCTAssertEqual(ServerAPI.Again.points.body as? [String: String], ["what": "points"])
        XCTAssertEqual(ServerAPI.Again.speakers.body as? [String: String], ["what": "speakers"])
        XCTAssertEqual(ServerAPI.Again.transcript(language: "ar").body as? [String: String], ["what": "transcript", "language": "ar"])
        XCTAssertEqual(ServerAPI.Again.transcript(language: nil).body as? [String: String], ["what": "transcript", "language": "auto"])
    }

    func testAWaitingRecordingCarriesItsReasonAndTakesAnAnswer() async throws {
        let server = try startServer()
        let store = makeStore()
        let meta = try makeRecording(in: store, startedAt: Date(), mode: .work)
        let queue = UploadQueue(store: store, ops: PendingOpsStore(url: store.paths.pendingOps),
                                api: { [server] in ServerAPI(config: ServerConfig(address: server.baseURL, token: server.token)!) })
        await queue.runOnce()
        let id = meta.clientID.uuidString.lowercased()

        server.rest(id, status: "waiting", reason: "personal")
        var result = try await api(server).result(clientID: meta.clientID)
        XCTAssertTrue(result.needsAnswer)
        XCTAssertEqual(result.reason, "personal")
        XCTAssertTrue(result.isResting, "the app stops asking: only an answer changes it")
        XCTAssertFalse(result.isSettled)

        try await api(server).decide(clientID: meta.clientID, .private)
        result = try await api(server).result(clientID: meta.clientID)
        XCTAssertTrue(result.isUnprocessed)
        XCTAssertNil(result.reason)
        XCTAssertEqual(server.recordings[id]?.mode, "private")

        try await api(server).decide(clientID: meta.clientID, .transcribe)
        XCTAssertEqual(server.recordings[id]?.status, "queued")

        try await api(server).decide(clientID: meta.clientID, .delete)
        XCTAssertNil(server.recordings[id])
    }

    /// What happened on 24 Dec: an imported memo arrived Private, the server
    /// kept it unprocessed, its owner switched it to Work, and the window went
    /// on showing the answer it had for Private.
    func testAnAnswerForTheOtherModeIsOutOfDateAndAskedAgain() async throws {
        let server = try startServer()
        let store = makeStore()
        let meta = try makeRecording(in: store, startedAt: Date(), mode: .private)
        let queue = UploadQueue(store: store, ops: PendingOpsStore(url: store.paths.pendingOps),
                                api: { [server] in ServerAPI(config: ServerConfig(address: server.baseURL, token: server.token)!) })
        await queue.runOnce()
        let id = meta.clientID.uuidString.lowercased()
        server.rest(id, status: "unprocessed", reason: nil)

        let kept = try await api(server).result(clientID: meta.clientID)
        XCTAssertTrue(kept.isUnprocessed)
        XCTAssertTrue(kept.settles(.private), "Private and at rest: nothing to ask")

        await queue.setMode(meta.clientID, .work)
        XCTAssertFalse(kept.isAbout(.work), "the answer in hand was given for Private")
        XCTAssertFalse(kept.settles(.work), "so the server is asked again")

        await queue.runOnce()
        let now = try await api(server).result(clientID: meta.clientID)
        XCTAssertEqual(now.status, "queued", "saying Work started it")
        XCTAssertTrue(now.isAbout(.work))
        XCTAssertFalse(now.settles(.work), "still being worked on")

        do {
            try await api(server).decide(clientID: meta.clientID, .transcribe)
            XCTFail("only a Private recording is transcribed for the owner's eyes")
        } catch let error as ServerError {
            XCTAssertEqual(error.status, 409)
            XCTAssertEqual(error.code, "not_private")
        }

        server.finish(id, title: "A memo", lines: [], points: [])
        let done = try await api(server).result(clientID: meta.clientID)
        XCTAssertTrue(done.settles(.work))
    }

    /// An answer from a server that does not say the mode is taken as it is.
    func testAnAnswerWithoutAModeIsTakenForTheModeHeldHere() {
        let old = ServerAPI.RecordingResult(clientID: "x", status: "done", mode: nil, title: nil, error: nil, lines: [], points: [])
        XCTAssertTrue(old.isAbout(.work) && old.isAbout(.private))
        XCTAssertTrue(old.settles(.work))
    }

    func testAPointCarriesItsCompanyAndTheOwnerCanCorrectIt() async throws {
        let server = try startServer()
        let store = makeStore()
        let meta = try makeRecording(in: store, startedAt: Date(), mode: .work)
        let queue = UploadQueue(store: store, ops: PendingOpsStore(url: store.paths.pendingOps),
                                api: { [server] in ServerAPI(config: ServerConfig(address: server.baseURL, token: server.token)!) })
        await queue.runOnce()
        let id = meta.clientID.uuidString.lowercased()
        server.add(company: 1, name: "Lantern Freight")
        server.add(company: 2, name: "Quillon Labs")
        server.finish(id, title: "Two things", lines: [], points: [["text": "The dock opens at six.", "lines": [1]],
                                                                    ["text": "Falcon ships on Monday.", "lines": [2]]])

        let list = try await api(server).companies()
        XCTAssertEqual(list, [.init(id: 1, name: "Lantern Freight"), .init(id: 2, name: "Quillon Labs")])

        var result = try await api(server).result(clientID: meta.clientID)
        XCTAssertEqual(result.companies, [])
        XCTAssertNil(result.points[0].companyID)

        result = try await api(server).setCompany(clientID: meta.clientID, point: try XCTUnwrap(result.points[1].id), company: 2)
        XCTAssertEqual(result.points[1].company, "Quillon Labs")
        XCTAssertEqual(result.points[1].companyManual, true)
        XCTAssertNil(result.points[0].company)
        XCTAssertEqual(result.companies, [.init(id: 2, name: "Quillon Labs")])

        result = try await api(server).setCompany(clientID: meta.clientID, company: 1)
        XCTAssertEqual(result.points.map(\.companyID), [1, 1])

        result = try await api(server).setCompany(clientID: meta.clientID, company: nil)
        XCTAssertEqual(result.companies, [])

        do {
            _ = try await api(server).setCompany(clientID: meta.clientID, company: 9)
            XCTFail("a company that is not in the list is refused")
        } catch let error as ServerError {
            XCTAssertEqual(error.status, 400)
        }
    }

    func testAVoiceIsNamedRememberedAndAGuessAnswered() async throws {
        let server = try startServer()
        let store = makeStore()
        let meta = try makeRecording(in: store, startedAt: Date(), mode: .work)
        let queue = UploadQueue(store: store, ops: PendingOpsStore(url: store.paths.pendingOps),
                                api: { [server] in ServerAPI(config: ServerConfig(address: server.baseURL, token: server.token)!) })
        await queue.runOnce()
        let id = meta.clientID.uuidString.lowercased()
        server.add(person: 1, name: "Me", me: true)
        server.add(person: 2, name: "Dana")
        server.add(person: 3, name: "Sam")
        server.finish(id, title: "Three voices", lines: [], points: [])
        server.voices(id, [("mic:SPEAKER_00", "Speaker 1", nil), ("app:SPEAKER_00", "Speaker 2", nil), ("app:SPEAKER_01", "Speaker 3", 3)])

        let people = try await api(server).people()
        XCTAssertEqual(people.map(\.name), ["Me", "Dana", "Sam"])
        XCTAssertEqual(people.map { $0.me ?? false }, [true, false, false])

        var result = try await api(server).result(clientID: meta.clientID)
        XCTAssertEqual(result.speakers?.map(\.name), ["Speaker 1", "Speaker 2", "Speaker 3"])
        XCTAssertEqual(result.speakers?[2].guess, .init(personID: 3, name: "Sam"))
        XCTAssertNil(result.speakers?[0].match)

        // "This is me", and remember the voice. The label has a colon in it.
        result = try await api(server).setSpeaker(clientID: meta.clientID, label: "mic:SPEAKER_00", .me(remember: true))
        XCTAssertEqual(result.speakers?[0].name, "Me")
        XCTAssertEqual(result.speakers?[0].me, true)
        XCTAssertEqual(result.speakers?[0].remembered, true)

        // A person, name only: nothing of the voice is kept.
        result = try await api(server).setSpeaker(clientID: meta.clientID, label: "app:SPEAKER_00", .person(2, remember: false))
        XCTAssertEqual(result.speakers?[1].name, "Dana")
        XCTAssertEqual(result.speakers?[1].remembered, false)

        // The guess, answered no: the voice stays unnamed and the question is gone.
        result = try await api(server).setSpeaker(clientID: meta.clientID, label: "app:SPEAKER_01", .confirm(false))
        XCTAssertNil(result.speakers?[2].guess)
        XCTAssertNil(result.speakers?[2].personID)

        // A name typed for this recording, then cleared.
        result = try await api(server).setSpeaker(clientID: meta.clientID, label: "app:SPEAKER_01", .name("The driver"))
        XCTAssertEqual(result.speakers?[2].name, "The driver")
        result = try await api(server).setSpeaker(clientID: meta.clientID, label: "app:SPEAKER_01", .name(nil))
        XCTAssertEqual(result.speakers?[2].name, "Speaker 3")

        let after = try await api(server).people()
        XCTAssertEqual(after.map { $0.voiceSamples ?? 0 }, [1, 0, 0])

        do {
            _ = try await api(server).setSpeaker(clientID: meta.clientID, label: "app:SPEAKER_09", .me(remember: false))
            XCTFail("a voice that is not in the recording is refused")
        } catch let error as ServerError {
            XCTAssertEqual(error.status, 404)
        }
    }

    func testAVoiceFromAPrivateRecordingIsNotRemembered() async throws {
        let server = try startServer()
        let store = makeStore()
        let meta = try makeRecording(in: store, startedAt: Date(), mode: .private)
        let queue = UploadQueue(store: store, ops: PendingOpsStore(url: store.paths.pendingOps),
                                api: { [server] in ServerAPI(config: ServerConfig(address: server.baseURL, token: server.token)!) })
        await queue.runOnce()
        let id = meta.clientID.uuidString.lowercased()
        server.add(person: 2, name: "Dana")
        server.finish(id, title: "Private", lines: [], points: [])
        server.voices(id, [("mic:SPEAKER_00", "Speaker 1", nil)])
        do {
            _ = try await api(server).setSpeaker(clientID: meta.clientID, label: "mic:SPEAKER_00", .person(2, remember: true))
            XCTFail("a Private recording gives no voice sample")
        } catch let error as ServerError {
            XCTAssertEqual(error.code, "not_work")
        }
    }

    func testAResultFromAServerWithoutCompaniesStillDecodes() throws {
        let body = Data(#"{"client_id":"x","status":"done","mode":"work","title":"T","error":null,"lines":[],"points":[{"text":"A point.","lines":[1]}]}"#.utf8)
        let result = try JSONDecoder().decode(ServerAPI.RecordingResult.self, from: body)
        XCTAssertNil(result.companies)
        XCTAssertNil(result.speakers)
        XCTAssertNil(result.points[0].id)
        XCTAssertEqual(result.points[0].text, "A point.")
    }

    func testAStatusTheAppDoesNotKnowStillDecodes() throws {
        let body = Data(#"{"client_id":"x","status":"something-new","mode":"work","title":null,"error":null,"lines":[],"points":[]}"#.utf8)
        let result = try JSONDecoder().decode(ServerAPI.RecordingResult.self, from: body)
        XCTAssertEqual(result.status, "something-new")
        XCTAssertNil(result.reason, "a server from before the gate sends no reason")
        XCTAssertFalse(result.isResting)
    }

    /// A generated tone in a WAV file comes out as one finished, private
    /// recording in the app's own format, ready for the queue.
    func testImportingASoundFileMakesAFinishedRecording() throws {
        let store = makeStore()
        let source = temporaryFolder(self).appendingPathComponent("tone.wav")
        do {
            // The file is closed when it goes out of scope, and only then is it whole.
            let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
            let file = try AVAudioFile(forWriting: source, settings: format.settings)
            let frames = AVAudioFrameCount(44_100 * 3)
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
            buffer.frameLength = frames
            for channel in 0..<2 {
                let samples = buffer.floatChannelData![channel]
                for i in 0..<Int(frames) { samples[i] = 0.3 * sinf(2 * .pi * 660 * Float(i) / 44_100) }
            }
            try file.write(from: buffer)
        }

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let meta = try SoundImport.importFile(source, mode: .private, into: store, now: now)

        XCTAssertEqual(meta.state, .finished)
        XCTAssertEqual(meta.mode, .private)
        XCTAssertEqual(meta.source, .room)
        XCTAssertEqual(meta.tracks.map(\.name), [.mic])
        XCTAssertEqual(meta.upload.phase, .pending)
        let track = try XCTUnwrap(meta.track(.mic))
        // The encoder adds a few packets of lead-in and padding.
        XCTAssertEqual(Double(track.durationMs), 3000, accuracy: 110)
        XCTAssertEqual(track.sha256.count, 64)
        XCTAssertEqual(meta.endedAt, now)
        XCTAssertEqual(try XCTUnwrap(meta.startedAt.timeIntervalSince1970), now.timeIntervalSince1970 - 3, accuracy: 0.1)
        XCTAssertEqual(store.find(meta.clientID), meta)

        // The tone survived the change of rate, channels and codec.
        let decoded = try Tone.decode(store.trackURL(meta, .mic))
        XCTAssertGreaterThan(Tone.strength(of: 660, in: decoded), 10 * Tone.strength(of: 1500, in: decoded))
    }

    func testImportingSomethingThatIsNotSoundFailsAndLeavesNothing() throws {
        let store = makeStore()
        let source = temporaryFolder(self).appendingPathComponent("notes.txt")
        try Data("not sound".utf8).write(to: source)
        XCTAssertThrowsError(try SoundImport.importFile(source, mode: .private, into: store, now: Date()))
        XCTAssertTrue(store.all().isEmpty)
        XCTAssertTrue(audioFiles(store).isEmpty)
    }
}
