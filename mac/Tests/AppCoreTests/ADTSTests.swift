// SPDX-License-Identifier: LicenseRef-Akroa
import XCTest
@testable import AppCore

final class ADTSTests: XCTestCase {
    func testHeaderDescribes48kMonoAACLC() {
        let h = ADTS.header(payloadSize: 200)
        XCTAssertEqual(h.count, 7)
        XCTAssertEqual(h[0], 0xFF)
        XCTAssertEqual(h[1], 0xF1)
        XCTAssertEqual((h[2] >> 6) & 0x3, 1, "AAC-LC")
        XCTAssertEqual((h[2] >> 2) & 0xF, 3, "48 kHz")
        XCTAssertEqual(((h[2] & 1) << 2) | (h[3] >> 6), 1, "mono")
        let length = (Int(h[3] & 3) << 11) | (Int(h[4]) << 3) | (Int(h[5]) >> 5)
        XCTAssertEqual(length, 207)
    }

    func testWrittenToneDecodesAtItsFrequency() throws {
        let url = temporaryFolder(self).appendingPathComponent("tone.aac")
        let writer = try writeTrack(url, Tone.sine(440, seconds: 3))
        let scan = try ADTS.scan(url)
        XCTAssertFalse(scan.isTorn)
        XCTAssertEqual(scan.frames, writer.framesWritten)
        XCTAssertEqual(Double(scan.durationMs), 3000, accuracy: 120)

        let decoded = try Tone.decode(url)
        let middle = Array(decoded[24_000..<120_000])
        XCTAssertGreaterThan(Tone.strength(of: 440, in: middle), 0.2)
        XCTAssertLessThan(Tone.strength(of: 1000, in: middle), 0.01)
    }

    func testBitRateIsNear64k() throws {
        let url = temporaryFolder(self).appendingPathComponent("tone.aac")
        // Noise is the hardest thing to compress, so this shows the ceiling.
        var noise = [Float](repeating: 0, count: 48_000 * 10)
        var generator = SystemRandomNumberGenerator()
        for i in noise.indices { noise[i] = Float.random(in: -0.3...0.3, using: &generator) }
        try writeTrack(url, noise)
        let scan = try ADTS.scan(url)
        let kbps = Double(scan.validBytes) * 8 / 10 / 1000
        XCTAssertEqual(kbps, 64, accuracy: 8)
    }

    func testTornFileKeepsWholeFrames() throws {
        let url = temporaryFolder(self).appendingPathComponent("torn.aac")
        try writeTrack(url, Tone.sine(440, seconds: 2))
        let whole = try ADTS.scan(url)
        // Cut the file in the middle of its last frame, as a power cut would.
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(whole.validBytes - 3))
        try handle.close()

        let torn = try ADTS.scan(url)
        XCTAssertTrue(torn.isTorn)
        XCTAssertEqual(torn.frames, whole.frames - 1)
        let repaired = try ADTS.repair(url)
        XCTAssertFalse(repaired.isTorn)
        XCTAssertEqual(repaired.frames, whole.frames - 1)
        XCTAssertNoThrow(try Tone.decode(url))
    }

    func testTruncateCutsAtAFrameBoundary() throws {
        let url = temporaryFolder(self).appendingPathComponent("cut.aac")
        try writeTrack(url, Tone.sine(440, seconds: 4))
        let keep = ADTS.frames(forMs: 1000)
        let cut = try ADTS.truncate(url, keepingFrames: keep)
        XCTAssertEqual(cut.frames, keep)
        XCTAssertEqual(Double(try ADTS.scan(url).durationMs), 1000, accuracy: 25)
    }
}
