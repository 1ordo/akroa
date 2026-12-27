// SPDX-License-Identifier: LicenseRef-Akroa
import Foundation

/// Growing waits between tries: 5 s, 10 s, 20 s and so on, up to half an hour.
public enum Backoff {
    public static let first: Double = 5
    public static let ceiling: Double = 1800

    public static func delay(attempt: Int, jitter: Double = 0) -> Double {
        let base = min(ceiling, first * pow(2, Double(max(0, attempt - 1))))
        return base * (1 + jitter)
    }
}

/// A server call that must happen even if the Mac is offline now.
public struct PendingOp: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case forget
        case delete
        case setMode
    }

    public var id = UUID()
    public var kind: Kind
    public var from: Date?
    public var to: Date?
    public var clientID: UUID?
    public var mode: RecordingMode?
    public var attempts = 0
    public var nextAttemptAt: Date?
    public var lastError: String?
    /// True once the server refused it with an error that retrying won't fix.
    public var failed = false

    public static func forget(from: Date, to: Date) -> PendingOp {
        PendingOp(kind: .forget, from: from, to: to)
    }

    public static func delete(_ clientID: UUID) -> PendingOp {
        PendingOp(kind: .delete, clientID: clientID)
    }

    public static func setMode(_ clientID: UUID, _ mode: RecordingMode) -> PendingOp {
        PendingOp(kind: .setMode, clientID: clientID, mode: mode)
    }
}

/// The list of pending server calls, kept in one small file.
public final class PendingOpsStore: @unchecked Sendable {
    private let url: URL
    private let lock = NSLock()

    public init(url: URL) {
        self.url = url
    }

    public func all() -> [PendingOp] {
        lock.lock()
        defer { lock.unlock() }
        return read()
    }

    public func add(_ op: PendingOp) {
        mutate { $0.append(op) }
    }

    public func update(_ op: PendingOp) {
        mutate { ops in
            if let i = ops.firstIndex(where: { $0.id == op.id }) { ops[i] = op }
        }
    }

    public func remove(_ id: UUID) {
        mutate { $0.removeAll { $0.id == id } }
    }

    private func read() -> [PendingOp] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? RFC3339.decoder().decode([PendingOp].self, from: data)) ?? []
    }

    private func mutate(_ change: (inout [PendingOp]) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        var ops = read()
        change(&ops)
        if let data = try? RFC3339.encoder().encode(ops) {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
    }
}

/// Sends finished recordings to the server.
///
/// - Works offline: with no server, or no network, recordings stay on the Mac.
/// - Retries with growing waits, and the wait survives a restart because it
///   is saved in the recording's own JSON.
/// - The local sound is deleted only after the server answers
///   `"confirmed": true` for that recording.
public actor UploadQueue {
    public struct Summary: Equatable, Sendable {
        public var serverSet = false
        /// Recordings on the Mac that still have to go up.
        public var waiting = 0
        /// Recordings kept back until the owner sends them.
        public var held = 0
        public var uploading: String?
        public var failed = 0
        public var pendingOps = 0
        /// Forget, delete or mode requests the server refused for good.
        public var failedOps = 0
        /// A problem that stops the whole queue, such as a refused token.
        public var blocked: String?
        public var lastError: String?
        public var nextTry: Date?

        public init() {}
    }

    private let store: RecordingStore
    private let ops: PendingOpsStore
    private let api: () -> ServerAPI?
    private let now: () -> Date
    private let jitter: () -> Double
    private var blocked: String?
    private var uploading: String?
    private var uploadingID: UUID?
    private var running = false
    private var onChange: (@Sendable (Summary) -> Void)?

    /// - Parameter api: the server to talk to now, or nil when none is set.
    public init(store: RecordingStore, ops: PendingOpsStore,
                api: @escaping @Sendable () -> ServerAPI?,
                now: @escaping @Sendable () -> Date = { Date() },
                jitter: @escaping @Sendable () -> Double = { Double.random(in: -0.2...0.2) }) {
        self.store = store
        self.ops = ops
        self.api = api
        self.now = now
        self.jitter = jitter
    }

    public func setOnChange(_ handler: @escaping @Sendable (Summary) -> Void) {
        onChange = handler
    }

    /// Clears a block and every wait, so the next run tries everything again.
    /// Called when the server settings change or the user asks to retry.
    public func retryEverything() {
        blocked = nil
        for var meta in store.all() where meta.state == .finished {
            guard meta.upload.phase != .confirmed, !meta.upload.isHeld else { continue }
            if meta.upload.phase == .failed { meta.upload.phase = .pending }
            meta.upload.hashRetries = nil
            meta.upload.nextAttemptAt = nil
            meta.upload.lastError = nil
            try? store.save(meta)
        }
        for var op in ops.all() {
            op.failed = false
            op.nextAttemptAt = nil
            ops.update(op)
        }
        notify()
    }

    public func summary() -> Summary {
        var s = Summary()
        s.serverSet = api() != nil
        s.blocked = blocked
        s.uploading = uploading
        var next: Date?
        for meta in store.all() where meta.state == .finished {
            if meta.upload.isHeld {
                s.held += 1
                continue
            }
            switch meta.upload.phase {
            case .pending, .registered:
                s.waiting += 1
                if let error = meta.upload.lastError { s.lastError = error }
                if let at = meta.upload.nextAttemptAt { next = min(next ?? at, at) }
            case .failed:
                s.failed += 1
                if let error = meta.upload.lastError { s.lastError = error }
            case .confirmed:
                break
            }
        }
        let pending = ops.all()
        s.pendingOps = pending.filter { !$0.failed }.count
        let refused = pending.filter { $0.failed }
        s.failedOps = refused.count
        if s.lastError == nil { s.lastError = refused.last?.lastError }
        s.nextTry = next
        return s
    }

    /// Does everything that is due now, then returns. Safe to call often.
    public func runOnce() async {
        guard !running else { return }
        running = true
        defer {
            running = false
            uploading = nil
            uploadingID = nil
            notify()
        }
        guard let api = api(), blocked == nil else { return }

        // Forget and delete calls go first: they remove things.
        for op in ops.all() where !op.failed && isDue(op.nextAttemptAt) {
            guard await run(op, api: api) else { return }
        }
        for meta in store.all() where meta.state == .finished {
            guard meta.upload.phase == .pending || meta.upload.phase == .registered,
                  !meta.upload.isHeld, isDue(meta.upload.nextAttemptAt) else { continue }
            guard await upload(meta, api: api) else { return }
        }
        pruneOldRecords()
    }

    // MARK: one recording

    /// Returns false when the whole queue should stop for now.
    private func upload(_ original: RecordingMeta, api: ServerAPI) async -> Bool {
        var meta = original
        uploading = meta.stem
        uploadingID = meta.clientID
        notify()
        var known = false
        do {
            let registered = try await api.register(meta)
            known = true
            meta.upload.phase = .registered
            meta.upload.serverStatus = registered.status
            save(&meta)

            var missing = registered.missingTracks
            // Two rounds: the server may still name a track as missing at the end.
            for _ in 0..<2 {
                for name in missing {
                    guard let track = meta.tracks.first(where: { $0.name.rawValue == name }) else { continue }
                    _ = try await api.putTrack(clientID: meta.clientID, track: track,
                                               file: store.folder.appendingPathComponent(track.file))
                }
                let done = try await api.complete(clientID: meta.clientID)
                if done.confirmed, done.gone == true {
                    // All of it fell inside a stretch that was forgotten. The
                    // server kept nothing, so nothing stays here either.
                    store.delete(meta)
                    return true
                }
                if done.confirmed {
                    // Only now is it safe to remove the sound from the Mac.
                    store.deleteAudio(meta)
                    meta.upload.phase = .confirmed
                    meta.upload.serverStatus = done.status
                    meta.upload.confirmedAt = now()
                    meta.upload.hashRetries = nil
                    meta.upload.lastError = nil
                    meta.upload.nextAttemptAt = nil
                    save(&meta)
                    return true
                }
                missing = done.missingTracks ?? []
            }
            throw ServerError(status: 409, code: "missing_tracks",
                              message: "The server still reports missing tracks: \(missing.joined(separator: ", "))")
        } catch {
            return handle(error, for: &meta, knownToServer: known)
        }
    }

    /// How often a track is sent again after the server said its bytes were wrong.
    public static let maxHashRetries = 3

    private func handle(_ error: Error, for meta: inout RecordingMeta, knownToServer: Bool) -> Bool {
        if let server = error as? ServerError {
            if server.isAuth {
                // A refused token is not this recording's fault. Stop and say so.
                blocked = "The server refused the token (\(server.status)). Check it in Settings."
                return false
            }
            if server.isDeleted {
                // Deleted on the server, and the id stays dead. The copy here
                // goes too. This is the only refusal that removes sound.
                store.delete(meta)
                return true
            }
            if server.status == 404, knownToServer {
                // The server knew it a moment ago: it was deleted in between.
                // Ask again from the start. A deleted id then answers 410.
                meta.upload.phase = .pending
                delay(&meta, error: server.localizedDescription, minimum: nil)
                return true
            }
            if server.isHashMismatch {
                // Usually damage on the way. Send it again, a few times.
                let tries = (meta.upload.hashRetries ?? 0) + 1
                meta.upload.hashRetries = tries
                if tries < UploadQueue.maxHashRetries {
                    delay(&meta, error: server.localizedDescription, minimum: nil)
                    return true
                }
            }
            // 409 from complete with tracks still missing is worth another try.
            if server.isRetryable || server.status == 409 {
                delay(&meta, error: server.localizedDescription, minimum: server.retryAfter)
                return true
            }
            meta.upload.phase = .failed
            meta.upload.lastError = server.localizedDescription
            save(&meta)
            return true
        }
        // No answer at all: most likely offline. Wait, and stop this run.
        delay(&meta, error: error.localizedDescription, minimum: nil)
        return false
    }

    private func delay(_ meta: inout RecordingMeta, error: String, minimum: Double?) {
        meta.upload.attempts += 1
        let wait = max(Backoff.delay(attempt: meta.upload.attempts, jitter: jitter()), minimum ?? 0)
        meta.upload.nextAttemptAt = now().addingTimeInterval(wait)
        meta.upload.lastError = error
        save(&meta)
    }

    /// Saves upload progress without undoing a mode change made meanwhile.
    private func save(_ meta: inout RecordingMeta) {
        if let onDisk = store.find(meta.clientID) {
            meta.mode = onDisk.mode
            meta.upload.held = onDisk.upload.held
        }
        try? store.save(meta)
    }

    /// Changes the mode of a finished recording, on the Mac and, when the
    /// server already has it, there too.
    /// Writes down a mode the server already knows, such as the one an answer
    /// to its question brought. Nothing is sent.
    public func noteMode(_ clientID: UUID, _ mode: RecordingMode) {
        guard var meta = store.find(clientID), meta.mode != mode else { return }
        meta.mode = mode
        try? store.save(meta)
        notify()
    }

    /// `privateStaysHere`: a recording that has not gone up yet is held when
    /// it becomes Private, and let go when it becomes Work again.
    public func setMode(_ clientID: UUID, _ mode: RecordingMode, privateStaysHere: Bool = false) {
        guard var meta = store.find(clientID), meta.mode != mode else { return }
        meta.mode = mode
        let onServer = meta.upload.phase == .registered || meta.upload.phase == .confirmed
        if !onServer, uploadingID != clientID {
            if mode == .private, privateStaysHere, !meta.upload.isHeld {
                meta.upload.held = true
                meta.upload.heldWhy = .privateMode
            } else if mode == .work, meta.upload.heldWhy == .privateMode {
                meta.upload.held = nil
                meta.upload.heldWhy = nil
                meta.upload.nextAttemptAt = nil
            }
        }
        try? store.save(meta)
        if onServer || uploadingID == clientID {
            ops.add(.setMode(clientID, mode))
        }
        notify()
    }

    // MARK: one pending call

    private func run(_ original: PendingOp, api: ServerAPI) async -> Bool {
        var op = original
        do {
            switch op.kind {
            case .forget:
                if let from = op.from, let to = op.to { _ = try await api.forget(from: from, to: to) }
            case .delete:
                if let id = op.clientID {
                    do {
                        try await api.delete(clientID: id)
                    } catch let error as ServerError where error.status == 404 {
                        // Already gone: that is what was wanted.
                    }
                }
            case .setMode:
                if let id = op.clientID, let mode = op.mode {
                    do {
                        _ = try await api.setMode(clientID: id, mode: mode)
                    } catch let error as ServerError where error.status == 404 {
                        // The recording is gone from the server. Nothing to change.
                    }
                }
            }
            ops.remove(op.id)
            return true
        } catch {
            if let server = error as? ServerError {
                if server.isAuth {
                    blocked = "The server refused the token (\(server.status)). Check it in Settings."
                    return false
                }
                if !server.isRetryable {
                    op.failed = true
                    op.lastError = server.localizedDescription
                    ops.update(op)
                    return true
                }
            }
            op.attempts += 1
            op.nextAttemptAt = now().addingTimeInterval(Backoff.delay(attempt: op.attempts, jitter: jitter()))
            op.lastError = error.localizedDescription
            ops.update(op)
            return error is ServerError
        }
    }

    // MARK: helpers

    private func isDue(_ date: Date?) -> Bool {
        guard let date else { return true }
        return date <= now()
    }

    /// The JSON of a confirmed recording is kept for a month, so its mode can
    /// still be changed and it can still be forgotten, then removed.
    private func pruneOldRecords() {
        let limit = now().addingTimeInterval(-30 * 24 * 3600)
        for meta in store.all() where meta.upload.phase == .confirmed {
            if let at = meta.upload.confirmedAt, at < limit { store.delete(meta) }
        }
    }

    private func notify() {
        onChange?(summary())
    }
}
