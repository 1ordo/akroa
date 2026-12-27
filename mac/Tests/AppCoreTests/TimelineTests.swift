// SPDX-License-Identifier: LicenseRef-Akroa
import XCTest
@testable import AppCore

final class TimelineTests: XCTestCase {
    func testAGapReadsBackAsSilence() {
        var timeline = SampleTimeline()
        timeline.place([1, 1, 1, 1], at: 0)
        // The next chunk arrives a full second later: the source was quiet.
        timeline.place([2, 2], at: 48_000)
        let first = timeline.read(from: 0, count: 8)
        XCTAssertEqual(first, [1, 1, 1, 1, 0, 0, 0, 0])
        let later = timeline.read(from: 47_998, count: 4)
        XCTAssertEqual(later, [0, 0, 2, 2])
    }

    func testSmallJitterIsAppendedWithoutHoles() {
        var timeline = SampleTimeline()
        timeline.place([Float](repeating: 1, count: 480), at: 0)
        // 3 samples late: clock jitter, not a gap.
        timeline.place([Float](repeating: 2, count: 480), at: 483)
        let out = timeline.read(from: 0, count: 960)
        XCTAssertEqual(out[479], 1)
        XCTAssertEqual(out[480], 2)
        XCTAssertEqual(out[959], 2)
    }

    func testFirstPositionGivesTheTrackOffset() {
        var timeline = SampleTimeline()
        timeline.place([1, 1], at: 96_000)
        XCTAssertEqual(timeline.firstPosition, 96_000)
    }

    func testChunkBeforeTheReadPointIsDropped() {
        var timeline = SampleTimeline()
        _ = timeline.read(from: 0, count: 1000)
        timeline.place([5, 5, 5, 5], at: 998)
        XCTAssertEqual(timeline.read(from: 1000, count: 4), [5, 5, 0, 0])
    }
}

final class SilenceSplitterTests: XCTestCase {
    private func config(silence: Int64 = 3000, tail: Int64 = 500, preroll: Int64 = 200) -> SilenceSplitter.Config {
        var c = SilenceSplitter.Config()
        c.silence = silence
        c.tail = tail
        c.preroll = preroll
        return c
    }

    /// Feeds blocks of 100 samples and collects the events with their block start.
    private func run(_ splitter: inout SilenceSplitter, loud: (Int64) -> Bool, until end: Int64) -> [(Int64, SilenceSplitter.Event)] {
        var events: [(Int64, SilenceSplitter.Event)] = []
        var position: Int64 = 0
        while position < end {
            let event = splitter.feed(position: position, length: 100, loud: loud(position))
            if event != .none { events.append((position, event)) }
            position += 100
        }
        return events
    }

    func testDefaultIsFiveMinutes() {
        XCTAssertEqual(SilenceSplitter.Config().silence, 300 * 48_000)
    }

    func testShortSilenceDoesNotSplit() {
        var splitter = SilenceSplitter(config: config())
        // Sound, 2900 samples of silence, sound again.
        let events = run(&splitter, loud: { $0 < 1000 || $0 >= 3900 }, until: 6000)
        XCTAssertTrue(events.isEmpty)
    }

    func testLongSilenceClosesThenNextSoundOpensALinkedPart() {
        var splitter = SilenceSplitter(config: config())
        // Sound until 1000, silence until 9000, then sound.
        let events = run(&splitter, loud: { $0 < 1000 || $0 >= 9000 }, until: 10_000)
        XCTAssertEqual(events.count, 2)
        // Closed once 3000 samples of silence passed, ending 500 after the last sound.
        XCTAssertEqual(events[0].0, 3900)
        XCTAssertEqual(events[0].1, .closePart(end: 1500))
        // Reopened at the block that held sound, 200 samples early.
        XCTAssertEqual(events[1].0, 9000)
        XCTAssertEqual(events[1].1, .openPart(start: 8800))
    }

    func testNothingIsWrittenWhileWaiting() {
        var splitter = SilenceSplitter(config: config())
        _ = run(&splitter, loud: { $0 < 1000 }, until: 5000)
        XCTAssertFalse(splitter.isOpen)
        // More silence produces no further events.
        XCTAssertEqual(splitter.feed(position: 5000, length: 100, loud: false), .none)
        XCTAssertFalse(splitter.isOpen)
    }

    func testPrerollNeverReachesBackIntoTheClosedPart() {
        var splitter = SilenceSplitter(config: config(silence: 300, tail: 250, preroll: 1000))
        // Closes at 1300 with end 1250; sound returns at 1400.
        let events = run(&splitter, loud: { $0 < 1000 || $0 >= 1400 }, until: 2000)
        XCTAssertEqual(events.last?.1, .openPart(start: 1250))
    }

    func testSilenceFromTheStartAlsoCloses() {
        var splitter = SilenceSplitter(config: config())
        let events = run(&splitter, loud: { _ in false }, until: 4000)
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events[0].1, .closePart(end: 500))
    }

    func testSplitsRepeat() {
        var splitter = SilenceSplitter(config: config())
        let loud: (Int64) -> Bool = { p in p < 1000 || (9000..<10_000).contains(p) || p >= 20_000 }
        let events = run(&splitter, loud: loud, until: 21_000)
        XCTAssertEqual(events.map(\.1), [
            .closePart(end: 1500), .openPart(start: 8800),
            .closePart(end: 10_500), .openPart(start: 19_800),
        ])
    }
}
