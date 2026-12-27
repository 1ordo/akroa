// SPDX-License-Identifier: LicenseRef-Akroa
import Foundation

/// "Forget last 10 minutes": what to remove on the Mac and what to ask the
/// server to remove, for finished recordings. The running session cuts its own
/// current recording first (`RecordingSession.forget`).
public enum Forgetter {
    public static let window: TimeInterval = 600

    public struct Step: Equatable, Sendable {
        public enum Action: Equatable, Sendable {
            /// The whole recording falls inside the stretch: remove it.
            case remove
            /// It began before the stretch: keep this many milliseconds from its start.
            case trim(keepMs: Int64)
            /// The sound is no longer on the Mac. The server holds it.
            case serverOnly
        }

        public var recording: RecordingMeta
        public var action: Action
    }

    public struct Plan: Equatable, Sendable {
        public var from: Date
        public var to: Date
        public var steps: [Step] = []
        /// True when any touched recording has reached the server, so the
        /// server's forget route must be called.
        public var callServer = false

        public var isEmpty: Bool { steps.isEmpty }
    }

    public struct Outcome: Equatable, Sendable {
        public var removed = 0
        public var trimmed = 0
        public var serverAsked = false
        public var from: Date
        public var to: Date
    }

    /// Works out what the stretch `from...to` touches. Pure: changes nothing.
    public static func plan(recordings: [RecordingMeta], from: Date, to: Date) -> Plan {
        var plan = Plan(from: from, to: to)
        for meta in recordings where meta.state == .finished {
            let end = meta.endedAt ?? meta.startedAt
            guard end > from, meta.startedAt < to else { continue }
            let reachedServer = meta.upload.phase == .registered || meta.upload.phase == .confirmed
            if reachedServer { plan.callServer = true }
            if meta.upload.phase == .confirmed {
                plan.steps.append(Step(recording: meta, action: .serverOnly))
            } else if meta.startedAt >= from {
                plan.steps.append(Step(recording: meta, action: .remove))
            } else {
                let keep = Int64((from.timeIntervalSince(meta.startedAt) * 1000).rounded(.down))
                plan.steps.append(Step(recording: meta, action: .trim(keepMs: keep)))
            }
        }
        return plan
    }

    /// The stretch to forget when nothing is recording: the last ten minutes of
    /// the most recent recording, ending where that recording ended.
    public static func idleWindow(recordings: [RecordingMeta], length: TimeInterval = window) -> (from: Date, to: Date)? {
        guard let last = recordings.filter({ $0.state == .finished }).max(by: {
            ($0.endedAt ?? $0.startedAt) < ($1.endedAt ?? $1.startedAt)
        }) else { return nil }
        let end = last.endedAt ?? last.startedAt
        return (end.addingTimeInterval(-length), end)
    }

    /// Removes the sound on the Mac now, and queues the server calls so they
    /// happen even if the Mac is offline.
    @discardableResult
    public static func apply(_ plan: Plan, store: RecordingStore, ops: PendingOpsStore, serverSet: Bool) -> Outcome {
        var outcome = Outcome(from: plan.from, to: plan.to)
        for step in plan.steps {
            var meta = step.recording
            let onServer = meta.upload.phase == .registered
            switch step.action {
            case .serverOnly:
                break
            case .remove:
                store.delete(meta)
                if onServer { ops.add(.delete(meta.clientID)) }
                outcome.removed += 1
            case .trim(let keepMs):
                let old = meta
                for track in meta.tracks {
                    let url = store.folder.appendingPathComponent(track.file)
                    let keep = max(0, keepMs - track.offsetMs)
                    if keep <= 0 {
                        try? FileManager.default.removeItem(at: url)
                    } else {
                        _ = try? ADTS.truncate(url, keepingFrames: ADTS.frames(forMs: keep))
                    }
                }
                store.measure(&meta)
                guard !meta.tracks.isEmpty else {
                    store.delete(old)
                    if onServer { ops.add(.delete(old.clientID)) }
                    outcome.removed += 1
                    continue
                }
                meta.endedAt = plan.from
                if onServer {
                    // The server holds this recording under hashes that no longer
                    // match. Remove it there and send the shorter one as new.
                    ops.add(.delete(old.clientID))
                    try? FileManager.default.removeItem(at: store.jsonURL(old))
                    meta.clientID = UUID()
                }
                meta.upload = UploadState()
                try? store.save(meta)
                outcome.trimmed += 1
            }
        }
        if plan.callServer, serverSet {
            ops.add(.forget(from: plan.from, to: plan.to))
            outcome.serverAsked = true
        }
        return outcome
    }
}
