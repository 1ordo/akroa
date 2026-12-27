// SPDX-License-Identifier: LicenseRef-Akroa
import Foundation

/// The recordings folder: track files with a JSON beside each recording.
/// Every JSON write is atomic, so a crash leaves either the old or the new one.
public final class RecordingStore: @unchecked Sendable {
    public let paths: AppPaths
    private let lock = NSLock()

    public init(paths: AppPaths) {
        self.paths = paths
        try? paths.ensure()
    }

    public var folder: URL { paths.recordings }

    public func jsonURL(_ meta: RecordingMeta) -> URL {
        folder.appendingPathComponent(meta.stem + ".json")
    }

    public func trackURL(_ meta: RecordingMeta, _ name: TrackName) -> URL {
        folder.appendingPathComponent(meta.track(name)?.file ?? RecordingStore.trackFileName(meta, name))
    }

    public static func trackFileName(_ meta: RecordingMeta, _ name: TrackName) -> String {
        "\(meta.stem).\(name.rawValue).aac"
    }

    public func save(_ meta: RecordingMeta) throws {
        lock.lock()
        defer { lock.unlock() }
        let data = try RFC3339.encoder().encode(meta)
        try data.write(to: jsonURL(meta), options: .atomic)
    }

    public func load(_ url: URL) -> RecordingMeta? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? RFC3339.decoder().decode(RecordingMeta.self, from: data)
    }

    /// Every recording with a readable JSON, oldest first.
    public func all() -> [RecordingMeta] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return urls.filter { $0.pathExtension == "json" }
            .compactMap(load)
            .sorted { $0.startedAt < $1.startedAt }
    }

    public func find(_ clientID: UUID) -> RecordingMeta? {
        all().first { $0.clientID == clientID }
    }

    /// Removes the sound. The JSON stays as a record when `keepRecord` is true.
    public func deleteAudio(_ meta: RecordingMeta) {
        for track in meta.tracks {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(track.file))
        }
    }

    public func delete(_ meta: RecordingMeta) {
        deleteAudio(meta)
        try? FileManager.default.removeItem(at: jsonURL(meta))
    }

    /// Fills in each track's size, length and hash from the file, and drops
    /// tracks that hold no sound.
    public func measure(_ meta: inout RecordingMeta) {
        var kept: [TrackInfo] = []
        for var track in meta.tracks {
            let url = folder.appendingPathComponent(track.file)
            guard let scan = try? ADTS.scan(url), scan.frames > 0 else {
                try? FileManager.default.removeItem(at: url)
                continue
            }
            track.durationMs = scan.durationMs
            track.bytes = scan.validBytes
            track.sha256 = (try? FileHash.sha256(url)) ?? ""
            kept.append(track)
        }
        meta.tracks = kept
    }

    public struct Recovery: Equatable, Sendable {
        public var kept: [RecordingMeta] = []
        /// Unfinished recordings that held no sound and were removed.
        public var emptyRemoved = 0
    }

    /// Run at launch, before anything records. A JSON still marked `recording`
    /// means the app was force quit, crashed, or lost power. The sound on disk
    /// is kept: torn last frames are cut off, lengths and hashes are measured,
    /// and the recording is marked finished and recovered.
    public func recoverUnfinished() -> Recovery {
        var result = Recovery()
        for var meta in all() where meta.state == .recording {
            for track in meta.tracks {
                let url = folder.appendingPathComponent(track.file)
                if FileManager.default.fileExists(atPath: url.path) { _ = try? ADTS.repair(url) }
            }
            measure(&meta)
            guard !meta.tracks.isEmpty else {
                delete(meta)
                result.emptyRemoved += 1
                continue
            }
            let end = meta.tracks.map { $0.offsetMs + $0.durationMs }.max() ?? 0
            meta.endedAt = meta.startedAt.addingTimeInterval(Double(end) / 1000)
            meta.state = .finished
            meta.endReason = .crash
            meta.recovered = true
            try? save(meta)
            result.kept.append(meta)
        }
        return result
    }
}
