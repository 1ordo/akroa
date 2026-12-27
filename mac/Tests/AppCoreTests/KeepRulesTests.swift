// SPDX-License-Identifier: LicenseRef-Akroa
import XCTest
@testable import AppCore

/// What is kept and what is sent: recordings that are too short, and Private
/// recordings that stay on this Mac.
final class KeepRulesTests: XCTestCase {
    private let silence: SessionHarness.Source = { _, count in [Float](repeating: 0, count: count) }

    func testRecordingUnderTheShortestLengthIsNotKept() throws {
        let h = SessionHarness(self) { $0.minimumSeconds = 15 }
        var dropped: [Double] = []
        let told = expectation(description: "the app is told")
        h.session.onDropped = { dropped.append($0); told.fulfill() }
        try h.begin()
        h.run(6, mic: SessionHarness.tone(440))
        XCTAssertTrue(h.end().isEmpty)
        wait(for: [told], timeout: 2)
        XCTAssertEqual(try XCTUnwrap(dropped.first), 6, accuracy: 0.5)
        // Nothing is left on disk: no record and no sound.
        let left = (try? FileManager.default.contentsOfDirectory(atPath: h.store.folder.path)) ?? []
        XCTAssertEqual(left, [])
    }

    func testRecordingAtTheShortestLengthIsKept() throws {
        let h = SessionHarness(self) { $0.minimumSeconds = 5 }
        try h.begin()
        h.run(6, mic: SessionHarness.tone(440))
        XCTAssertEqual(h.end().count, 1)
    }

    func testZeroKeepsEveryRecording() throws {
        let h = SessionHarness(self) { $0.minimumSeconds = 0 }
        try h.begin()
        h.run(1, mic: SessionHarness.tone(440))
        XCTAssertEqual(h.end().count, 1)
    }

    func testShortLastPartOfALongMeetingIsKept() throws {
        // Talk, a long silence, then a few closing words. The closing words
        // belong to the meeting, however short that last piece is.
        let h = SessionHarness(self) { config in
            config.minimumSeconds = 5
            config.splitter.silence = AudioSpec.samples(2)
            config.splitter.tail = AudioSpec.samples(0.5)
            config.splitter.preroll = AudioSpec.samples(0.2)
        }
        try h.begin()
        h.run(7, mic: SessionHarness.tone(440))
        h.run(4, mic: silence)
        h.run(1.5, mic: SessionHarness.tone(880))
        let all = h.end()
        XCTAssertEqual(all.count, 2)
        XCTAssertEqual(all[1].previousClientID, all[0].clientID)
    }

    func testShortFirstPartClosedBySilenceIsKept() throws {
        // The session goes on after a silence, so the first piece is not judged
        // as a whole recording.
        let h = SessionHarness(self) { config in
            config.minimumSeconds = 5
            config.splitter.silence = AudioSpec.samples(2)
            config.splitter.tail = AudioSpec.samples(0.5)
            config.splitter.preroll = AudioSpec.samples(0.2)
        }
        try h.begin()
        h.run(1.5, mic: SessionHarness.tone(440))
        h.run(4, mic: silence)
        h.run(8, mic: SessionHarness.tone(880))
        XCTAssertEqual(h.end().count, 2)
    }

    func testPrivateRecordingIsHeldTheMomentItEnds() throws {
        let h = SessionHarness(self) { $0.holdPrivate = true }
        try h.begin()
        h.run(2, mic: SessionHarness.tone(440))
        let meta = try XCTUnwrap(h.end().first)
        XCTAssertEqual(meta.mode, .private)
        XCTAssertTrue(meta.upload.isHeld)
        XCTAssertEqual(meta.upload.heldWhy, .privateMode)
    }

    func testWorkRecordingIsNotHeld() throws {
        let h = SessionHarness(self) { $0.holdPrivate = true; $0.mode = .work }
        try h.begin()
        h.run(2, mic: SessionHarness.tone(440))
        let meta = try XCTUnwrap(h.end().first)
        XCTAssertFalse(meta.upload.isHeld)
    }

    func testSwitchingToPrivateWhileRecordingHoldsIt() throws {
        let h = SessionHarness(self) { $0.holdPrivate = true; $0.mode = .work }
        try h.begin()
        h.run(1, mic: SessionHarness.tone(440))
        h.session.setMode(.private)
        h.run(1, mic: SessionHarness.tone(440))
        XCTAssertTrue(try XCTUnwrap(h.end().first).upload.isHeld)
    }

    func testAnOlderRecordWithoutTheReasonStillLoads() throws {
        var state = UploadState()
        state.held = true
        let data = try JSONEncoder().encode(state)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("held_why"))
        XCTAssertNil(try JSONDecoder().decode(UploadState.self, from: data).heldWhy)
    }
}
