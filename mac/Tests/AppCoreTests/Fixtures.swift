// SPDX-License-Identifier: LicenseRef-Akroa
import XCTest
@testable import AppCore
import MockServer

final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Date

    init(_ start: Date = Date(timeIntervalSince1970: 1_800_000_000)) {
        value = start
    }

    var now: Date {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func advance(_ seconds: TimeInterval) {
        lock.lock()
        value = value.addingTimeInterval(seconds)
        lock.unlock()
    }
}

extension XCTestCase {
    func makeStore() -> RecordingStore {
        RecordingStore(paths: AppPaths(root: temporaryFolder(self)))
    }

    /// A finished recording on disk, made of generated tones.
    @discardableResult
    func makeRecording(in store: RecordingStore, startedAt: Date, seconds: Double = 2,
                       tracks: [TrackName] = [.mic, .app], appOffsetMs: Int64 = 0,
                       mode: RecordingMode = .work, sound: ((TrackName) -> [Float])? = nil) throws -> RecordingMeta {
        var meta = RecordingMeta(startedAt: startedAt, mode: mode, source: tracks.contains(.app) ? .call : .room)
        if tracks.contains(.app) { meta.apps = [AppRef(bundleID: "us.zoom.xos", name: "Zoom")] }
        for name in tracks {
            var track = TrackInfo(name: name, file: RecordingStore.trackFileName(meta, name))
            if name == .app { track.offsetMs = appOffsetMs }
            meta.tracks.append(track)
            let length = seconds - (name == .app ? Double(appOffsetMs) / 1000 : 0)
            let samples = sound?(name) ?? Tone.sine(name == .mic ? 440 : 1000, seconds: length)
            try writeTrack(store.trackURL(meta, name), samples)
        }
        store.measure(&meta)
        meta.endedAt = startedAt.addingTimeInterval(seconds)
        meta.state = .finished
        meta.endReason = .user
        try store.save(meta)
        return meta
    }

    func startServer(token: String = "test-token") throws -> MockServer {
        let server = MockServer(token: token)
        try server.start()
        addTeardownBlock { server.stop() }
        return server
    }

    func api(_ server: MockServer, token: String? = nil) -> ServerAPI {
        ServerAPI(config: ServerConfig(address: server.baseURL, token: token ?? server.token)!)
    }

    func audioFiles(_ store: RecordingStore) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: store.folder.path)) ?? [])
            .filter { $0.hasSuffix(".aac") }.sorted()
    }
}
