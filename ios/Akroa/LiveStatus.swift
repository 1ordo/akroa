// SPDX-License-Identifier: LicenseRef-Akroa
import ActivityKit
import AppCore
import AVFoundation
import WidgetKit

/// Keeps the lock screen timer and the widget in step with the recorder.
@MainActor
final class LiveStatus {
    private var activity: Activity<RecordingActivity>?
    private var shown: (startedAt: Date, state: RecordingActivity.ContentState)?

    /// What an earlier run of the app left on the lock screen is taken down: nothing is recording now.
    func clearLeftovers() {
        for old in Activity<RecordingActivity>.activities {
            Task { await old.end(nil, dismissalPolicy: .immediate) }
        }
        if SharedState.startedAt != nil {
            SharedState.startedAt = nil
            WidgetCenter.shared.reloadAllTimelines()
        }
    }

    func show(startedAt: Date?, mode: RecordingMode, hearing: Bool) {
        guard let startedAt else {
            guard shown != nil || activity != nil else { return }
            shown = nil
            let ending = activity
            activity = nil
            Task { await ending?.end(nil, dismissalPolicy: .immediate) }
            SharedState.startedAt = nil
            WidgetCenter.shared.reloadAllTimelines()
            return
        }
        let state = RecordingActivity.ContentState(work: mode == .work, hearing: hearing)
        if let shown, shown.startedAt == startedAt, shown.state == state { return }
        let fresh = shown?.startedAt != startedAt
        shown = (startedAt, state)
        SharedState.work = state.work
        SharedState.startedAt = startedAt
        WidgetCenter.shared.reloadAllTimelines()
        let content = ActivityContent(state: state, staleDate: nil)
        if fresh || activity == nil {
            let ending = activity
            activity = nil
            Task { await ending?.end(nil, dismissalPolicy: .immediate) }
            // The owner can turn Live Activities off for the app. Recording does not depend on it.
            guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
            activity = try? Activity.request(attributes: RecordingActivity(startedAt: startedAt), content: content)
        } else if let activity {
            Task { await activity.update(content) }
        }
    }
}

/// The microphones the iPhone offers right now.
struct Microphone: Identifiable, Equatable {
    let id: String
    let name: String
    let bluetooth: Bool

    static func connected(recording: Bool) -> [Microphone] {
        let session = AVAudioSession.sharedInstance()
        // Bluetooth microphones are only listed when the session is told they are welcome. While a
        // recording runs the session is left alone.
        if !recording { try? session.setCategory(.record, mode: .default, options: [.allowBluetoothHFP]) }
        return (session.availableInputs ?? []).map {
            Microphone(id: $0.uid, name: $0.portName, bluetooth: $0.portType == .bluetoothHFP || $0.portType == .bluetoothLE)
        }
    }
}
