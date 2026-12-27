// SPDX-License-Identifier: LicenseRef-Akroa
import AppCore
import AVFoundation
import Foundation

/// A check of the browser link with real sound from a real browser tab, run by
/// extension/tests/e2e.py:
///
///     Akroa --tab-check --port 49610 --code <code> --seconds 40 \
///              --frequencies 880,1320 --out result.json --ready ready
///
/// It listens for the extension the way the app does, records the one tab the
/// extension hands over, measures how strong each frequency is on the app
/// track, writes the answer as JSON and quits. The microphone stays closed, so
/// nobody is recorded, and the sound is deleted before it exits unless
/// `--keep <folder>` asks for the recording to be left there.
enum TabCheck {
    static var requested: Bool { CommandLine.arguments.contains("--tab-check") }

    private static func value(_ flag: String) -> String? {
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }

    private final class Run: @unchecked Sendable {
        var dropped: [Double] = []
        var server: TabLinkServer?
        let lock = NSLock()
        var session: RecordingSession?
        var services: [String] = []
        var stops: [String] = []
        var chunks = 0
        var done = false
    }

    static func run() -> Never {
        let port = UInt16(value("--port") ?? "") ?? TabLinkServer.defaultPort
        let code = value("--code") ?? TabCode.make()
        let seconds = Double(value("--seconds") ?? "") ?? 40
        let frequencies = (value("--frequencies") ?? "880,1320").split(separator: ",").compactMap { Double($0) }
        let out = URL(fileURLWithPath: value("--out") ?? "/dev/stdout")
        let ready = value("--ready").map { URL(fileURLWithPath: $0) }
        let minimum = Double(value("--minimum") ?? "") ?? 0
        let keep = value("--keep").map { URL(fileURLWithPath: $0, isDirectory: true) }

        let root = keep ?? FileManager.default.temporaryDirectory.appendingPathComponent("tab-check-\(UUID().uuidString)")
        let store = RecordingStore(paths: AppPaths(root: root))
        let run = Run()

        let server = TabLinkServer(port: port, code: code, handlers: .init(
            state: {
                run.lock.lock()
                defer { run.lock.unlock() }
                return (run.session != nil, .private)
            },
            start: { service, mode, reply in
                var config = RecordingSession.Config(mode: mode ?? .private)
                config.recordMicrophone = false
                config.cancelEcho = false
                config.tab = service.app
                config.minimumSeconds = minimum
                config.holdPrivate = true
                let session = RecordingSession(config: config, store: store, onStatus: { _ in }, onFinished: { _ in
                    run.lock.lock()
                    let server = run.server
                    run.lock.unlock()
                    server?.recordingResult(kept: true)
                })
                session.onDropped = { seconds in
                    run.lock.lock()
                    run.dropped.append((seconds * 10).rounded() / 10)
                    let server = run.server
                    run.lock.unlock()
                    server?.recordingResult(kept: false, seconds: seconds, minimum: Int(minimum))
                }
                do {
                    try session.start()
                    run.lock.lock()
                    run.session = session
                    run.services.append(service.rawValue)
                    run.lock.unlock()
                    reply(.success(config.mode))
                } catch {
                    reply(.failure(.init(.failed)))
                }
            },
            audio: { samples, rate in
                run.lock.lock()
                let session = run.session
                run.chunks += 1
                run.lock.unlock()
                session?.feedTab(samples, rate: rate)
            },
            setMode: { mode in
                run.lock.lock()
                let session = run.session
                run.lock.unlock()
                session?.setMode(mode)
            },
            stop: { lost in
                run.lock.lock()
                let session = run.session
                run.session = nil
                run.stops.append(lost ? "lost" : "extension")
                run.lock.unlock()
                session?.stop(reason: .user)
                run.lock.lock()
                run.done = true
                run.lock.unlock()
            },
            connected: { _ in }))

        run.lock.lock()
        run.server = server
        run.lock.unlock()

        var result: [String: Any] = ["port": Int(port)]
        var problem: String?
        var listening = false
        server.start { why in
            DispatchQueue.main.async {
                problem = why
                listening = true
            }
        }
        while !listening { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        if let problem {
            result["error"] = problem
        } else {
            if let ready { try? Data("ready\n".utf8).write(to: ready) }
            let deadline = Date().addingTimeInterval(seconds)
            while Date() < deadline {
                run.lock.lock()
                let done = run.done
                run.lock.unlock()
                if done { break }
                RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            }
            // What became of the recording is said after its files close.
            RunLoop.main.run(until: Date().addingTimeInterval(0.4))
            run.lock.lock()
            let unfinished = run.session
            run.session = nil
            run.lock.unlock()
            unfinished?.stop(reason: .user)
            server.stop()
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))

            result["services"] = run.services
            result["stops"] = run.stops
            result["chunks"] = run.chunks
            result["dropped_seconds"] = run.dropped
            let all = store.all()
            result["recordings"] = all.count
            if let meta = all.last {
                result["source"] = meta.source.rawValue
                result["mode"] = meta.mode.rawValue
                result["held"] = meta.upload.isHeld
                result["apps"] = meta.apps.map(\.name)
                result["tracks"] = meta.tracks.map(\.name.rawValue)
                if meta.track(.app) != nil, let samples = try? decode(store.trackURL(meta, .app)), !samples.isEmpty {
                    result["app_track_seconds"] = (Double(samples.count) / AudioSpec.sampleRate * 10).rounded() / 10
                    let spectrum = ToneSpectrum(samples)
                    var tones: [String: Double] = [:]
                    for frequency in frequencies {
                        tones[String(Int(frequency))] = decibels(spectrum.loudest(near: frequency))
                    }
                    result["tone_dbfs"] = tones
                    result["everything_else_dbfs"] = decibels(spectrum.remainder(excluding: frequencies))
                }
                if meta.track(.mic) != nil, let samples = try? decode(store.trackURL(meta, .mic)) {
                    // The microphone was never opened, so its track is silence.
                    result["mic_track_peak"] = Double(samples.map { abs($0) }.max() ?? 0)
                }
            }
        }
        if keep == nil { try? FileManager.default.removeItem(at: root) }
        if let data = try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: out)
        }
        exit(0)
    }

    private static func decibels(_ amplitude: Double) -> Double {
        ((20 * log10(max(amplitude, 1e-9))) * 10).rounded() / 10
    }

    private static func decode(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else { return [] }
        try file.read(into: buffer)
        guard let data = buffer.floatChannelData else { return [] }
        return Array(UnsafeBufferPointer(start: data[0], count: Int(buffer.frameLength)))
    }
}
