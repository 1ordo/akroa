// SPDX-License-Identifier: LicenseRef-Akroa
import XCTest
@testable import AppCore

final class TabLinkTests: XCTestCase {
    private let code = "ABCDE-FGHJK-LMNPQ-RSTUV"

    private func paired() -> TabLinkPeer {
        var peer = TabLinkPeer(code: code)
        _ = peer.text(#"{"type":"hello","code":"abcde fghjk lmnpq rstuv"}"#, recording: false, mode: .work)
        return peer
    }

    private func type(_ actions: [TabLinkPeer.Action]) -> [String] {
        actions.map { action in
            guard case .send(let text) = action,
                  let object = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] else { return "\(action)" }
            return [object["type"] as? String, object["why"] as? String].compactMap { $0 }.joined(separator: ":")
        }
    }

    func testNothingIsHeardBeforeTheRightCode() {
        var peer = TabLinkPeer(code: code)
        XCTAssertEqual(peer.binary(Data([1, 2, 3, 4])), [])
        XCTAssertEqual(type(peer.text(#"{"type":"start","service":"meet"}"#, recording: false, mode: .work)), ["refused:code", "close"])
        XCTAssertEqual(peer.state, .closed)

        var wrong = TabLinkPeer(code: code)
        XCTAssertEqual(type(wrong.text(#"{"type":"hello","code":"ABCDE-FGHJK-LMNPQ-RSTUW"}"#, recording: false, mode: .work)), ["refused:code", "close"])
        XCTAssertEqual(wrong.text(#"{"type":"hello","code":"ABCDE-FGHJK-LMNPQ-RSTUV"}"#, recording: false, mode: .work), [])
    }

    func testTheCodeIgnoresCaseSpacesAndDashes() {
        XCTAssertTrue(TabCode.matches("abcde fghjk-lmnpq rstuv", code))
        XCTAssertFalse(TabCode.matches("", code))
        XCTAssertFalse(TabCode.matches(code, ""))
        XCTAssertFalse(TabCode.matches("ABCDE-FGHJK-LMNPQ-RSTU", code))
        let made = TabCode.make()
        XCTAssertEqual(TabCode.normalized(made).count, 20)
        XCTAssertNotEqual(made, TabCode.make())
    }

    func testOnlyAnExtensionPageMayConnect() {
        XCTAssertTrue(TabLinkPeer.originAllowed("chrome-extension://" + String(repeating: "a", count: 32)))
        XCTAssertFalse(TabLinkPeer.originAllowed("https://meet.google.com"))
        XCTAssertFalse(TabLinkPeer.originAllowed("http://127.0.0.1:8000"))
        XCTAssertFalse(TabLinkPeer.originAllowed("chrome-extension://short"))
        XCTAssertFalse(TabLinkPeer.originAllowed("null"))
        XCTAssertFalse(TabLinkPeer.originAllowed(nil))
    }

    func testSoundIsTakenOnlyBetweenStartAndStop() {
        var peer = paired()
        XCTAssertEqual(peer.state, .ready)
        let sound = Data([0x00, 0x40, 0x00, 0xC0])   // +0.5 and -0.5
        XCTAssertEqual(peer.binary(sound), [], "sound before a start is dropped")

        XCTAssertEqual(peer.text(#"{"type":"start","service":"meet","mode":"private","rate":44100}"#, recording: false, mode: .work),
                       [.start(.meet, .private)])
        XCTAssertEqual(peer.binary(sound), [], "and while the app has not answered")
        XCTAssertEqual(type(peer.accept(mode: .private)), ["started"])
        XCTAssertEqual(peer.binary(sound), [.audio([0.5, -0.5], rate: 44_100)])

        XCTAssertEqual(peer.text(#"{"type":"mode","mode":"work"}"#, recording: true, mode: .private), [.setMode(.work)])
        let stopped = peer.text(#"{"type":"stop"}"#, recording: true, mode: .work)
        XCTAssertEqual(stopped.first, .stop)
        XCTAssertEqual(peer.binary(sound), [], "sound after the stop is dropped")
    }

    func testARunningRecordingRefusesASecondOne() {
        var peer = paired()
        XCTAssertEqual(type(peer.text(#"{"type":"start","service":"teams"}"#, recording: true, mode: .work)), ["refused:busy"])
        XCTAssertEqual(peer.state, .ready)
        XCTAssertEqual(type(peer.text(#"{"type":"start","service":"zoom"}"#, recording: false, mode: .work)), ["refused:message"])
    }

    func testStoppingInTheAppTellsTheExtensionToLetGo() {
        var peer = paired()
        _ = peer.text(#"{"type":"start","service":"teams"}"#, recording: false, mode: .work)
        _ = peer.accept(mode: .work)
        XCTAssertEqual(type(peer.recordingEnded()), ["stopped:app"])
        XCTAssertEqual(peer.binary(Data([0, 0])), [])
        XCTAssertFalse(peer.closed(), "nothing depends on the connection any more")
    }

    func testALostConnectionEndsTheRecordingItFed() {
        var peer = paired()
        _ = peer.text(#"{"type":"start","service":"meet"}"#, recording: false, mode: .work)
        _ = peer.accept(mode: .work)
        XCTAssertTrue(peer.closed())
    }

    // MARK: the recording made from a tab

    func testATabRecordingHoldsTheTabAndNoOtherApp() throws {
        let slack = AppRef(bundleID: "com.tinyspeck.slackmacgap", name: "Slack")
        // Slack is playing sound, and would be tapped in an ordinary recording.
        let h = SessionHarness(self, apps: [slack]) { $0.tab = TabService.meet.app }
        try h.begin()
        h.run(3, mic: SessionHarness.tone(440), tab: SessionHarness.tone(880))
        let meta = try XCTUnwrap(h.end().first)

        XCTAssertEqual(meta.source, .call)
        XCTAssertEqual(meta.apps, [TabService.meet.app])
        XCTAssertEqual(meta.tracks.map(\.name), [.mic, .app])
        let track = try XCTUnwrap(meta.track(.app))
        XCTAssertEqual(track.offsetMs, 0)
        XCTAssertEqual(Double(track.durationMs), 3000, accuracy: 150)
        let sound = try Tone.decode(h.store.trackURL(meta, .app))
        XCTAssertGreaterThan(Tone.strength(of: 880, in: sound), 0.2, "the tab's tone is on the app track")
        XCTAssertLessThan(Tone.strength(of: 440, in: sound), 0.01, "the microphone's tone is not")
    }

    func testAnOrdinaryRecordingIgnoresTabSound() throws {
        let h = SessionHarness(self)
        try h.begin()
        h.run(2, mic: SessionHarness.tone(440), tab: SessionHarness.tone(880))
        let meta = try XCTUnwrap(h.end().first)
        XCTAssertEqual(meta.source, .room)
        XCTAssertEqual(meta.tracks.map(\.name), [.mic])
    }
}

/// The real listener, spoken to over a real WebSocket on this Mac.
final class TabLinkServerTests: XCTestCase {
    private let code = "ABCDE-FGHJK-LMNPQ-RSTUV"
    private let extensionOrigin = "chrome-extension://" + String(repeating: "b", count: 32)

    private final class Seen: @unchecked Sendable {
        private let lock = NSLock()
        private var samples = 0
        private var stops: [Bool] = []
        private var starts: [TabService] = []
        func add(samples count: Int) { lock.lock(); samples += count; lock.unlock() }
        func add(stop lost: Bool) { lock.lock(); stops.append(lost); lock.unlock() }
        func add(start service: TabService) { lock.lock(); starts.append(service); lock.unlock() }
        var sampleCount: Int { lock.lock(); defer { lock.unlock() }; return samples }
        var stopList: [Bool] { lock.lock(); defer { lock.unlock() }; return stops }
        var startList: [TabService] { lock.lock(); defer { lock.unlock() }; return starts }
    }

    private func startServer(_ seen: Seen) throws -> (TabLinkServer, UInt16) {
        let port = UInt16.random(in: 50_000...60_000)
        let server = TabLinkServer(port: port, code: code, handlers: .init(
            state: { (false, .work) },
            start: { service, mode, reply in
                seen.add(start: service)
                reply(.success(mode ?? .work))
            },
            audio: { samples, _ in seen.add(samples: samples.count) },
            setMode: { _ in },
            stop: { lost in seen.add(stop: lost) },
            connected: { _ in }))
        let ready = expectation(description: "listening")
        server.start { problem in
            XCTAssertNil(problem)
            ready.fulfill()
        }
        wait(for: [ready], timeout: 5)
        return (server, port)
    }

    private func connect(_ port: UInt16, origin: String) -> URLSessionWebSocketTask {
        var request = URLRequest(url: URL(string: "ws://127.0.0.1:\(port)/")!)
        request.setValue(origin, forHTTPHeaderField: "Origin")
        request.timeoutInterval = 3
        let task = URLSession(configuration: .ephemeral).webSocketTask(with: request)
        task.resume()
        return task
    }

    private func type(_ message: URLSessionWebSocketTask.Message) -> String {
        guard case .string(let text) = message,
              let object = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] else { return "" }
        return [object["type"] as? String, object["why"] as? String].compactMap { $0 }.joined(separator: ":")
    }

    func testAnExtensionPairsStartsFeedsAndIsMissedWhenItGoes() async throws {
        let seen = Seen()
        let (server, port) = try startServer(seen)
        defer { server.stop() }

        let socket = connect(port, origin: extensionOrigin)
        try await socket.send(.string(#"{"type":"hello","code":"\#(code)"}"#))
        let ready = try await socket.receive()
        XCTAssertEqual(type(ready), "ready")
        try await socket.send(.string(#"{"type":"start","service":"meet","rate":48000}"#))
        let started = try await socket.receive()
        XCTAssertEqual(type(started), "started")
        XCTAssertEqual(seen.startList, [.meet])

        try await socket.send(.data(Data(count: 9600)))
        try await socket.send(.data(Data(count: 9600)))
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(seen.sampleCount, 9600)

        // The tab closes without a word.
        socket.cancel(with: .goingAway, reason: nil)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(seen.stopList, [true])
    }

    /// After a stop the extension hears once what became of the recording.
    /// A part that finishes with no stop before it tells nobody.
    func testTheExtensionHearsOnceWhetherTheRecordingWasKept() async throws {
        let seen = Seen()
        let (server, port) = try startServer(seen)
        defer { server.stop() }

        let socket = connect(port, origin: extensionOrigin)
        try await socket.send(.string(#"{"type":"hello","code":"\#(code)"}"#))
        _ = try await socket.receive()
        try await socket.send(.string(#"{"type":"start","service":"meet","rate":48000}"#))
        _ = try await socket.receive()

        // A part closed in the middle of the meeting: nothing is said.
        server.recordingResult(kept: true)
        try await socket.send(.string(#"{"type":"stop"}"#))
        let stopped = try await socket.receive()
        XCTAssertEqual(type(stopped), "stopped:extension", "the earlier result was not sent")

        server.recordingResult(kept: false, seconds: 3.24, minimum: 15)
        server.recordingResult(kept: true)
        guard case .string(let text) = try await socket.receive(),
              let result = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] else {
            return XCTFail("no result")
        }
        XCTAssertEqual(result["type"] as? String, "result")
        XCTAssertEqual(result["kept"] as? Bool, false)
        XCTAssertEqual(result["seconds"] as? Double, 3.2)
        XCTAssertEqual(result["minimum"] as? Int, 15)

        // Said once: the second call above sent nothing, so the next answer is to this.
        try await socket.send(.string(#"{"type":"state"}"#))
        let next = try await socket.receive()
        XCTAssertEqual(type(next), "state")
    }

    func testAWebPageIsTurnedAwayAtTheDoor() async throws {
        let seen = Seen()
        let (server, port) = try startServer(seen)
        defer { server.stop() }

        let socket = connect(port, origin: "https://meet.google.com")
        do {
            try await socket.send(.string(#"{"type":"hello","code":"\#(code)"}"#))
            _ = try await socket.receive()
            XCTFail("a web page got an answer")
        } catch {
            // Refused during the handshake.
        }
        XCTAssertEqual(seen.startList, [])
    }

    func testTheWrongCodeGetsARefusalAndNothingElse() async throws {
        let seen = Seen()
        let (server, port) = try startServer(seen)
        defer { server.stop() }

        let socket = connect(port, origin: extensionOrigin)
        try await socket.send(.string(#"{"type":"hello","code":"AAAAA-AAAAA-AAAAA-AAAAA"}"#))
        let answer = try await socket.receive()
        XCTAssertEqual(type(answer), "refused:code")
        try? await socket.send(.string(#"{"type":"start","service":"meet"}"#))
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(seen.startList, [])
        XCTAssertEqual(seen.sampleCount, 0)
    }
}
