// SPDX-License-Identifier: LicenseRef-Akroa
import Foundation

/// Keeping recordings back from the server until the owner sends them.
///
/// A recording made while no server was set was made on the understanding that
/// it stays on this Mac. Adding a server later must not sweep it up, so the
/// app holds whatever is waiting at that moment. A held recording is not sent
/// and not removed. It stays as it is until the owner releases it.
public enum Hold {
    /// Holds every finished recording that has not started going up.
    /// Returns how many were newly held.
    @discardableResult
    public static func holdWaiting(in store: RecordingStore) -> Int {
        var count = 0
        for var meta in store.all() where meta.state == .finished {
            guard meta.upload.phase == .pending, !meta.upload.isHeld else { continue }
            meta.upload.held = true
            guard (try? store.save(meta)) != nil else { continue }
            count += 1
        }
        return count
    }

    /// Lets one held recording go up at the queue's next run.
    public static func release(_ clientID: UUID, in store: RecordingStore) {
        guard var meta = store.find(clientID), meta.upload.isHeld else { return }
        meta.upload.held = nil
        meta.upload.heldWhy = nil
        meta.upload.nextAttemptAt = nil
        try? store.save(meta)
    }

    /// How many recordings are held right now.
    public static func count(in store: RecordingStore) -> Int {
        store.all().filter { $0.state == .finished && $0.upload.isHeld }.count
    }
}
