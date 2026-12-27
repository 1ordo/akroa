// SPDX-License-Identifier: LicenseRef-Akroa
import ActivityKit
import AppIntents
import SwiftUI

/// What the lock screen, the Dynamic Island and the widget are told about a recording.
/// This file is in the app and in the widget extension: both have to agree on it.
struct RecordingActivity: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var work: Bool
        /// False while the recorder waits for sound after a long silence.
        var hearing: Bool
    }

    var startedAt: Date
}

/// What the Stop and Record buttons outside the app do. The app fills these in when it starts.
/// In the widget's own process they stay empty, and the buttons run in the app's process anyway.
@MainActor
enum RecordingControl {
    static var start: (() -> Void)?
    static var stop: (() -> Void)?
    /// Record was pressed before the app had finished starting.
    static var wantsStart = false
}

/// Stop, from the lock screen, the Dynamic Island or the widget. iOS runs it inside the app,
/// which is already running because it is recording. The phone does not have to be unlocked.
struct StopRecording: LiveActivityIntent {
    static var title: LocalizedStringResource = "Stop recording"
    static var isDiscoverable = false

    func perform() async throws -> some IntentResult {
        await MainActor.run { RecordingControl.stop?() }
        return .result()
    }
}

/// Record, from the widget. iOS does not let a widget open the microphone behind the owner's back:
/// the app comes to the front and starts there, so the phone has to be unlocked.
struct StartRecording: AppIntent {
    static var title: LocalizedStringResource = "Record"
    static var isDiscoverable = false
    static var openAppWhenRun = true

    func perform() async throws -> some IntentResult {
        await MainActor.run {
            if let start = RecordingControl.start { start() } else { RecordingControl.wantsStart = true }
        }
        return .result()
    }
}

/// The little the widget needs to know, kept where both the app and the widget can read it.
enum SharedState {
    static let group = "group.dev.akroa.ios"
    private static var box: UserDefaults? { UserDefaults(suiteName: group) }

    static var startedAt: Date? {
        get { (box?.object(forKey: "started_at") as? Double).map(Date.init(timeIntervalSince1970:)) }
        set { box?.set(newValue?.timeIntervalSince1970, forKey: "started_at") }
    }

    static var work: Bool {
        get { box?.bool(forKey: "work") ?? false }
        set { box?.set(newValue, forKey: "work") }
    }
}

/// The app's colours, for the two places that are drawn outside the app. Always the dark set:
/// the lock screen strip and the widget are black, like the app.
enum Plate {
    static let ground = Color(red: 0, green: 0, blue: 0)
    static let ink = Color(red: 0.96, green: 0.96, blue: 0.965)
    static let soft = Color(red: 0.553, green: 0.553, blue: 0.584)
    static let line = Color(red: 0.118, green: 0.118, blue: 0.129)
    static let accent = Color(red: 1, green: 0.353, blue: 0.235)
    static let work = Color(red: 0.239, green: 0.859, blue: 0.706)
    static let `private` = Color(red: 0.655, green: 0.545, blue: 0.98)

    static func mode(_ work: Bool) -> Color { work ? Plate.work : Plate.private }
}
