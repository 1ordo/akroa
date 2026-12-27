// SPDX-License-Identifier: LicenseRef-Akroa
import AppCore
import AVFoundation
import Foundation

/// A check with real sound, run from scripts/sound-check.sh:
///
///     Akroa --sound-check --allow <bundle id> --seconds 8 \
///              --frequencies 880,1320 --out result.json --ready ready
///
/// It records the app track for the one allowed app, measures how strong each
/// frequency is in it, writes the answer as JSON and quits. The microphone
/// stays closed, so nobody is recorded, and the sound it captured is deleted
/// before it exits. It runs inside the app so macOS asks for, and remembers,
/// the permission under the app's own name.
enum SoundCheck {
    static var requested: Bool { CommandLine.arguments.contains("--sound-check") }

    private static func value(_ flag: String) -> String? {
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }

    static func run() -> Never {
        let allow = value("--allow") ?? ""
        let seconds = Double(value("--seconds") ?? "") ?? 8
        let wait = Double(value("--wait") ?? "") ?? 120
        let frequencies = (value("--frequencies") ?? "880,1320").split(separator: ",").compactMap { Double($0) }
        let out = URL(fileURLWithPath: value("--out") ?? "/dev/stdout")
        let ready = value("--ready").map { URL(fileURLWithPath: $0) }

        var result: [String: Any] = ["allowed": allow]
        func finish() -> Never {
            if let data = try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: out)
            }
            exit(0)
        }

        // The permission, asked once, with time for the person to answer.
        if Permissions.appAudio() == .notDetermined {
            var answered = false
            Permissions.requestAppAudio { _ in answered = true }
            let deadline = Date().addingTimeInterval(wait)
            while !answered, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.2)) }
        }
        let permission = Permissions.appAudio()
        result["permission"] = permission.rawValue
        guard permission == .granted || permission == .unknown else { finish() }

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("sound-check-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = RecordingStore(paths: AppPaths(root: root))

        var config = RecordingSession.Config(mode: .private, appList: CallAppList(apps: [AppRef(bundleID: allow, name: allow)]))
        config.recordMicrophone = false
        config.cancelEcho = false
        var heard: Set<String> = []
        var warnings: Set<String> = []
        let session = RecordingSession(config: config, store: store) { status in
            DispatchQueue.main.async {
                status.apps.forEach { heard.insert($0.bundleID) }
                status.warnings.forEach { warnings.insert($0.message) }
            }
        } onFinished: { _ in }

        do {
            try session.start()
        } catch {
            result["error"] = error.localizedDescription
            finish()
        }
        if let ready { try? Data("ready\n".utf8).write(to: ready) }
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
        session.stop(reason: .user)
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))

        result["apps_heard"] = heard.sorted()
        result["warnings"] = warnings.sorted()
        if let meta = store.all().last, meta.track(.app) != nil,
           let samples = try? decode(store.trackURL(meta, .app)), !samples.isEmpty {
            result["app_track_seconds"] = (Double(samples.count) / AudioSpec.sampleRate * 10).rounded() / 10
            let spectrum = ToneSpectrum(samples)
            var tones: [String: Double] = [:]
            for frequency in frequencies {
                tones[String(Int(frequency))] = decibels(spectrum.loudest(near: frequency))
            }
            // Peak level of each tone, in its loudest moment.
            result["tone_dbfs"] = tones
            // Everything in the track that is not one of the tones, averaged
            // over the track, as the level of a sine with the same power.
            result["everything_else_dbfs"] = decibels(spectrum.remainder(excluding: frequencies))
        } else {
            result["app_track_seconds"] = 0
        }
        try? FileManager.default.removeItem(at: root)
        finish()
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
