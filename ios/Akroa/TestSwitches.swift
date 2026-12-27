// SPDX-License-Identifier: LicenseRef-Akroa
#if DEBUG
import AppCore
import Foundation

/// Switches for checking the app in the simulator with no hands on it, like the Android debug build's.
/// They are launch arguments, for example `-test_record 6 -test_tone YES`. A release build has none of this.
///
///   -test_skip_onboarding YES        go straight to the main screen
///   -test_server URL -test_token T   use this server
///   -test_tone YES                   record a tone in place of the microphone, so nothing real is recorded and a silent simulator still has sound
///   -test_record N                   record N seconds as Work right after launch, then stop
///   -test_screen recordings|recording|settings   open that screen (recording: the newest one)
///   -test_export YES                 write the notes of the longest of the newest few recordings to Documents/test-export, as text and as PDF
enum TestSwitches {
    private static let given = UserDefaults.standard
    static let tone = given.bool(forKey: "test_tone")

    @MainActor
    static func apply(to model: Model) {
        if given.bool(forKey: "test_skip_onboarding") { model.settings.finishedFirstLaunch = true }
        if let server = given.string(forKey: "test_server"), let token = given.string(forKey: "test_token") {
            model.setServer(address: server, token: token)
        }
        let seconds = given.double(forKey: "test_record")
        if seconds > 0 {
            model.setMode(.work)
            model.start()
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { model.stop() }
        }
        let screen = given.string(forKey: "test_screen") ?? ""
        DispatchQueue.main.asyncAfter(deadline: .now() + (seconds > 0 ? seconds + 6 : 0.5)) {
            switch screen {
            case "recordings": model.path = [.recordings]
            case "recording": model.path = model.recordings.first.map { [.recordings, .recording($0.clientID)] } ?? [.recordings]
            case "settings": model.showSettings = true
            default: break
            }
            model.cameToFront()
        }
        if given.bool(forKey: "test_export") {
            Task { @MainActor in
                for _ in 0..<40 {
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    // The longest of the newest few that the server has finished, wherever it was made.
                    let near = model.recordings.prefix(6)
                    near.forEach { model.opening($0.clientID) }
                    let ready = near.compactMap { meta in model.current(meta).map { (meta, $0) } }.filter { !$0.1.lines.isEmpty }
                    guard ready.count >= min(2, near.count), let (meta, result) = ready.max(by: { $0.1.lines.count < $1.1.lines.count }) else { continue }
                    let notes = Notes(meta: meta, result: result, transcript: true)
                    let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("test-export")
                    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    try? Data(notes.text.utf8).write(to: folder.appendingPathComponent("notes.txt"))
                    try? notes.pdf().write(to: folder.appendingPathComponent("notes.pdf"))
                    return
                }
            }
        }
    }

    /// A quiet 440 Hz tone in place of what the microphone gave.
    static func addTone(to samples: inout [Float], at position: inout Double) {
        let step = 2 * Double.pi * 440 / AudioSpec.sampleRate
        for index in samples.indices {
            samples[index] = Float(sin(position)) * 0.2
            position += step
        }
    }
}
#endif
