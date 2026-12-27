// SPDX-License-Identifier: LicenseRef-Akroa
import XCTest
@testable import AppCore

/// Drives a recording session with generated sound on a stepped clock.
/// No microphone and no tap are opened.
final class SessionHarness {
    let store: RecordingStore
    private(set) var session: RecordingSession!
    private var now: Double = 5000
    private let start: Double = 5000
    var apps: [AppRef] = []

    init(_ test: XCTestCase, apps: [AppRef] = [], configure: (inout RecordingSession.Config) -> Void = { _ in }) {
        store = RecordingStore(paths: AppPaths(root: temporaryFolder(test)))
        self.apps = apps
        var config = RecordingSession.Config(mode: .private)
        config.cancelEcho = false
        configure(&config)
        session = RecordingSession(
            config: config, store: store, clock: { [unowned self] in self.now }, live: false,
            resolveTargets: { [unowned self] _ in
                var targets = TapTargets()
                targets.apps = self.apps
                return targets
            },
            onStatus: { _ in }, onFinished: { _ in })
    }

    func begin() throws { try session.start() }

    typealias Source = (_ firstSample: Int, _ count: Int) -> [Float]

    static func tone(_ frequency: Double, amplitude: Float = 0.3) -> Source {
        { first, count in
            (first..<first + count).map { amplitude * Float(sin(2 * Double.pi * frequency * Double($0) / 48_000)) }
        }
    }

    /// Runs `seconds` of time in 100 ms steps, feeding each source that is given.
    func run(_ seconds: Double, mic: Source? = nil, app: Source? = nil, tab: Source? = nil) {
        let steps = Int((seconds * 10).rounded())
        for _ in 0..<steps {
            let first = Int(((now - start) * 48_000).rounded())
            if let mic { session.feedMic(mic(first, 4800), at: now) }
            if let app { session.feedApp(app(first, 4800), at: now) }
            now += 0.1
            // The extension's chunk arrives once it has been played.
            if let tab { session.feedTab(tab(first, 4800), rate: 48_000) }
            session.step()
        }
    }

    func end(_ reason: EndReason = .user) -> [RecordingMeta] {
        session.stop(reason: reason)
        return store.all()
    }
}

final class SessionTests: XCTestCase {
    private let slack = AppRef(bundleID: "com.tinyspeck.slackmacgap", name: "Slack")

    func testRoomRecordingHasOneMicTrack() throws {
        let h = SessionHarness(self)
        try h.begin()
        h.run(3, mic: SessionHarness.tone(440))
        let all = h.end()

        XCTAssertEqual(all.count, 1)
        let meta = try XCTUnwrap(all.first)
        XCTAssertEqual(meta.source, .room)
        XCTAssertEqual(meta.state, .finished)
        XCTAssertEqual(meta.endReason, .user)
        XCTAssertEqual(meta.tracks.map(\.name), [.mic])
        let track = try XCTUnwrap(meta.track(.mic))
        XCTAssertEqual(Double(track.durationMs), 3000, accuracy: 150)
        XCTAssertEqual(track.offsetMs, 0)
        XCTAssertEqual(track.sha256.count, 64)
        XCTAssertEqual(track.bytes, FileHash.size(h.store.trackURL(meta, .mic)))
        let ended = try XCTUnwrap(meta.endedAt)
        XCTAssertEqual(ended.timeIntervalSince(meta.startedAt), 3, accuracy: 0.2)

        let sound = try Tone.decode(h.store.trackURL(meta, .mic))
        XCTAssertGreaterThan(Tone.strength(of: 440, in: Array(sound[24_000..<96_000])), 0.2)
    }

    func testCallRecordingKeepsTheTwoTracksApart() throws {
        let h = SessionHarness(self, apps: [slack])
        try h.begin()
        h.run(3, mic: SessionHarness.tone(440), app: SessionHarness.tone(1000))
        let meta = try XCTUnwrap(h.end().first)

        XCTAssertEqual(meta.source, .call)
        XCTAssertEqual(meta.apps, [slack])
        XCTAssertEqual(meta.tracks.map(\.name), [.mic, .app])
        let mic = Array(try Tone.decode(h.store.trackURL(meta, .mic))[24_000..<96_000])
        let app = Array(try Tone.decode(h.store.trackURL(meta, .app))[24_000..<96_000])
        XCTAssertGreaterThan(Tone.strength(of: 440, in: mic), 0.2)
        XCTAssertLessThan(Tone.strength(of: 1000, in: mic), 0.01)
        XCTAssertGreaterThan(Tone.strength(of: 1000, in: app), 0.2)
        XCTAssertLessThan(Tone.strength(of: 440, in: app), 0.01)
        XCTAssertEqual(meta.track(.app)?.offsetMs, 0)
    }

    func testCallAppOpeningMidRecordingStartsTheAppTrackThere() throws {
        let h = SessionHarness(self)
        try h.begin()
        h.run(2, mic: SessionHarness.tone(440))
        h.apps = [slack]
        h.run(2, mic: SessionHarness.tone(440), app: SessionHarness.tone(1000))
        let meta = try XCTUnwrap(h.end().first)

        XCTAssertEqual(meta.source, .call)
        XCTAssertEqual(meta.apps, [slack])
        let app = try XCTUnwrap(meta.track(.app))
        XCTAssertEqual(Double(app.offsetMs), 2000, accuracy: 1100)
        XCTAssertGreaterThan(app.offsetMs, 0)
        let mic = try XCTUnwrap(meta.track(.mic))
        XCTAssertEqual(Double(app.offsetMs + app.durationMs), Double(mic.durationMs), accuracy: 100)
    }

    func testAppTrackWithNoSoundIsSilenceNotMissingTime() throws {
        // A tap delivers nothing while nobody speaks. The track must still
        // cover the time, so both tracks stay lined up.
        let h = SessionHarness(self, apps: [slack])
        try h.begin()
        h.run(1, mic: SessionHarness.tone(440))
        h.run(1, mic: SessionHarness.tone(440), app: SessionHarness.tone(1000))
        h.run(1, mic: SessionHarness.tone(440))
        let meta = try XCTUnwrap(h.end().first)
        let app = try Tone.decode(h.store.trackURL(meta, .app))
        XCTAssertEqual(Double(try XCTUnwrap(meta.track(.app)).durationMs), 3000, accuracy: 150)
        XCTAssertLessThan(Tone.strength(of: 1000, in: Array(app[9600..<38_400])), 0.02)
        XCTAssertGreaterThan(Tone.strength(of: 1000, in: Array(app[62_400..<86_400])), 0.2)
    }

    func testLongSilenceSplitsIntoLinkedRecordings() throws {
        let h = SessionHarness(self) { config in
            config.splitter.silence = AudioSpec.samples(2)
            config.splitter.tail = AudioSpec.samples(0.5)
            config.splitter.preroll = AudioSpec.samples(0.2)
        }
        try h.begin()
        h.run(1.5, mic: SessionHarness.tone(440))
        h.run(4, mic: { _, count in [Float](repeating: 0, count: count) })
        h.run(1.5, mic: SessionHarness.tone(880))
        let all = h.end()

        XCTAssertEqual(all.count, 2)
        let (first, second) = (all[0], all[1])
        XCTAssertEqual(first.endReason, .silence)
        XCTAssertNil(first.previousClientID)
        XCTAssertEqual(second.previousClientID, first.clientID)
        // The first ends half a second after its last sound, not after the silence.
        XCTAssertEqual(Double(try XCTUnwrap(first.track(.mic)).durationMs), 2000, accuracy: 200)
        // The second starts where sound came back, a little early.
        XCTAssertEqual(second.startedAt.timeIntervalSince(first.startedAt), 5.3, accuracy: 0.3)
        let sound = try Tone.decode(h.store.trackURL(second, .mic))
        XCTAssertGreaterThan(Tone.strength(of: 880, in: Array(sound[24_000..<60_000])), 0.2)
    }

    func testSessionWithNoSoundAtAllKeepsNothing() throws {
        let h = SessionHarness(self)
        try h.begin()
        h.run(2, mic: { _, count in [Float](repeating: 0, count: count) })
        XCTAssertTrue(h.end().isEmpty)
        let left = try FileManager.default.contentsOfDirectory(atPath: h.store.folder.path)
        XCTAssertTrue(left.isEmpty, "no empty files left behind: \(left)")
    }

    func testModeChangeDuringRecordingIsSaved() throws {
        let h = SessionHarness(self)
        try h.begin()
        h.run(1, mic: SessionHarness.tone(440))
        h.session.setMode(.work)
        h.run(1, mic: SessionHarness.tone(440))
        XCTAssertEqual(h.end().first?.mode, .work)
    }

    func testJSONIsOnDiskWhileRecording() throws {
        let h = SessionHarness(self)
        try h.begin()
        h.run(1, mic: SessionHarness.tone(440))
        let during = try XCTUnwrap(h.store.all().first)
        XCTAssertEqual(during.state, .recording)
        XCTAssertNil(during.endedAt)
        _ = h.end()
    }

    func testForgetDuringRecordingCutsTheTailAndCarriesOn() throws {
        let h = SessionHarness(self)
        try h.begin()
        h.run(6, mic: SessionHarness.tone(440))
        let removed = h.session.forget(seconds: 4)
        XCTAssertEqual(removed.upperBound.timeIntervalSince(removed.lowerBound), 4, accuracy: 0.05)
        h.run(2, mic: SessionHarness.tone(880))
        let all = h.end()

        XCTAssertEqual(all.count, 2)
        XCTAssertEqual(all[0].endReason, .forget)
        XCTAssertEqual(Double(try XCTUnwrap(all[0].track(.mic)).durationMs), 2000, accuracy: 60)
        XCTAssertEqual(all[1].previousClientID, all[0].clientID)
        // The new recording starts after the forgotten stretch and holds none of it.
        XCTAssertEqual(all[1].startedAt.timeIntervalSince(all[0].startedAt), 6, accuracy: 0.15)
        let sound = try Tone.decode(h.store.trackURL(all[1], .mic))
        XCTAssertLessThan(Tone.strength(of: 440, in: Array(sound[4800...])), 0.02)
        XCTAssertGreaterThan(Tone.strength(of: 880, in: Array(sound[24_000..<72_000])), 0.2)
    }

    func testForgetLongerThanTheRecordingRemovesItAll() throws {
        let h = SessionHarness(self)
        try h.begin()
        h.run(3, mic: SessionHarness.tone(440))
        _ = h.session.forget(seconds: 600)
        XCTAssertTrue(h.store.all().filter { $0.state == .finished }.isEmpty)
        h.run(2, mic: SessionHarness.tone(880))
        let all = h.end()
        XCTAssertEqual(all.count, 1)
        XCTAssertNil(all[0].previousClientID)
        let sound = try Tone.decode(h.store.trackURL(all[0], .mic))
        XCTAssertLessThan(Tone.strength(of: 440, in: sound), 0.02)
    }

    // MARK: echo cancelling

    /// The call: three tones that come and go, like talking.
    private static let call: SessionHarness.Source = { first, count in
        (first..<first + count).map { i in
            let t = Double(i) / 48_000
            let loud = Float(0.6 + 0.4 * sin(2 * Double.pi * 1.3 * t))
            let sum = sin(2 * Double.pi * 620 * t) + sin(2 * Double.pi * 1000 * t) + sin(2 * Double.pi * 1730 * t)
            return 0.1 * loud * Float(sum)
        }
    }

    /// The room: the call from the speakers, 40 ms late and at half strength,
    /// and your own voice at 440 Hz, louder than the echo, from second 2 to 4
    /// and again from second 6 on.
    private static let roomWithSpeakers: SessionHarness.Source = { first, count in
        let echo = call(first - 1920, count)
        return (0..<count).map { k in
            let i = first + k
            let t = Double(i) / 48_000
            let talking = (t >= 2 && t < 4) || t >= 6
            let own = talking ? 0.2 * Float(sin(2 * Double.pi * 440 * t)) : 0
            return own + 0.5 * echo[k]
        }
    }

    private func record(cancelEcho: Bool) throws -> (mic: [Float], app: [Float], meta: RecordingMeta) {
        let h = SessionHarness(self, apps: [slack]) { $0.cancelEcho = cancelEcho }
        try h.begin()
        h.run(10, mic: Self.roomWithSpeakers, app: Self.call)
        let meta = try XCTUnwrap(h.end().first)
        let mic = try Tone.decode(h.store.trackURL(meta, .mic))
        let app = try Tone.decode(h.store.trackURL(meta, .app))
        return (mic, app, meta)
    }

    func testEchoOfTheCallIsTakenOutOfTheMicrophone() throws {
        let plain = try record(cancelEcho: false)
        let clean = try record(cancelEcho: true)

        func removed(_ frequency: Double, _ window: Range<Int>) -> Double {
            let before = Tone.strength(of: frequency, in: Array(plain.mic[window]))
            let after = Tone.strength(of: frequency, in: Array(clean.mic[window]))
            XCTAssertGreaterThan(before, 0.02, "the echo should be there without cancelling")
            return 20 * log10(before / max(after, 1e-9))
        }

        // Only the call is sounding here, after a first stretch of talking.
        let callOnly = (48_000 * 9 / 2)..<(48_000 * 6)
        // Both are talking here. The voice is a steady tone 12 dB above the
        // echo, which is harder on the canceller than speech.
        let both = (48_000 * 7)..<(48_000 * 9)
        for frequency in [620.0, 1000, 1730] {
            let alone = removed(frequency, callOnly)
            let under = removed(frequency, both)
            print("measured: \(Int(frequency)) Hz from the call reduced by \(alone) dB alone, \(under) dB under the voice")
            XCTAssertGreaterThan(alone, 20)
            XCTAssertGreaterThan(under, 6)
        }
        let voiceBefore = Tone.strength(of: 440, in: Array(plain.mic[both]))
        let voiceAfter = Tone.strength(of: 440, in: Array(clean.mic[both]))
        print("measured: own voice changed by \(20 * log10(voiceAfter / voiceBefore)) dB")
        XCTAssertEqual(20 * log10(voiceAfter / voiceBefore), 0, accuracy: 0.5)
    }

    func testEchoCancellingNeverChangesTheAppTrack() throws {
        let plain = try record(cancelEcho: false)
        let clean = try record(cancelEcho: true)
        XCTAssertEqual(plain.meta.track(.app)?.sha256, clean.meta.track(.app)?.sha256)
        XCTAssertEqual(plain.meta.track(.app)?.bytes, clean.meta.track(.app)?.bytes)
        XCTAssertNotEqual(plain.meta.track(.mic)?.sha256, clean.meta.track(.mic)?.sha256)
    }

    func testRoomRecordingIsNotEchoCancelled() throws {
        // No call app, so there is no reference and the mic is written as is.
        let on = SessionHarness(self) { $0.cancelEcho = true }
        try on.begin()
        on.run(3, mic: SessionHarness.tone(440))
        let off = SessionHarness(self) { $0.cancelEcho = false }
        try off.begin()
        off.run(3, mic: SessionHarness.tone(440))
        XCTAssertEqual(on.end().first?.track(.mic)?.sha256, off.end().first?.track(.mic)?.sha256)
    }
}
