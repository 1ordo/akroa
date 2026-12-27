// SPDX-License-Identifier: LicenseRef-Akroa
import Foundation

public enum RecordingMode: String, Codable, Sendable, CaseIterable {
    case work
    case `private`

    public var title: String { self == .work ? "Work" : "Private" }
}

public enum RecordingSource: String, Codable, Sendable {
    case call
    case room
}

public struct AppRef: Codable, Hashable, Sendable {
    public var bundleID: String
    public var name: String

    public init(bundleID: String, name: String) {
        self.bundleID = bundleID
        self.name = name
    }

    enum CodingKeys: String, CodingKey {
        case bundleID = "bundle_id"
        case name
    }
}

public enum TrackName: String, Codable, Sendable, CaseIterable {
    case mic
    case app
}

public struct TrackInfo: Codable, Equatable, Sendable {
    public var name: TrackName
    /// File name beside the JSON.
    public var file: String
    public var format = "aac"
    public var sampleRate = Int(AudioSpec.sampleRate)
    public var channels = AudioSpec.channels
    public var durationMs: Int64 = 0
    /// Where the track starts after the recording's `started_at`.
    public var offsetMs: Int64 = 0
    public var bytes: Int64 = 0
    public var sha256 = ""

    public init(name: TrackName, file: String, offsetMs: Int64 = 0) {
        self.name = name
        self.file = file
        self.offsetMs = offsetMs
    }

    enum CodingKeys: String, CodingKey {
        case name, file, format, channels, bytes, sha256
        case sampleRate = "sample_rate"
        case durationMs = "duration_ms"
        case offsetMs = "offset_ms"
    }
}

public enum RecordingState: String, Codable, Sendable {
    /// Being written. Found at launch, it means the app did not stop cleanly.
    case recording
    case finished
}

public enum EndReason: String, Codable, Sendable {
    case user
    case sleep
    case silence
    case forget
    case crash
    case error
}

public enum UploadPhase: String, Codable, Sendable {
    /// Waiting for a server, or for its turn.
    case pending
    /// The server knows the recording; some tracks may still be missing.
    case registered
    /// The server confirmed it. The local audio is gone.
    case confirmed
    /// The server refused it with an error that retrying will not fix.
    case failed
}

public enum HeldWhy: String, Codable, Sendable {
    /// It is Private, and Private recordings stay on this Mac.
    case privateMode = "private"
}

public struct UploadState: Codable, Equatable, Sendable {
    public var phase: UploadPhase = .pending
    public var attempts = 0
    public var nextAttemptAt: Date?
    public var lastError: String?
    public var serverStatus: String?
    public var confirmedAt: Date?
    /// How often the server said the bytes did not match (422). Optional, so
    /// records written before this field existed still load.
    public var hashRetries: Int?
    /// True while the owner has not said this recording may go to the server.
    /// The queue skips it and nothing removes it. Absent on every other record.
    public var held: Bool?
    /// Why it is held. Absent means it was recorded while no server was set.
    public var heldWhy: HeldWhy?

    public var isHeld: Bool { held == true }

    public init() {}

    enum CodingKeys: String, CodingKey {
        case phase, attempts, held
        case heldWhy = "held_why"
        case nextAttemptAt = "next_attempt_at"
        case lastError = "last_error"
        case serverStatus = "server_status"
        case confirmedAt = "confirmed_at"
        case hashRetries = "hash_retries"
    }
}

/// The small JSON file beside each recording.
public struct RecordingMeta: Codable, Equatable, Sendable {
    public var schema = 1
    public var clientID: UUID
    public var startedAt: Date
    public var endedAt: Date?
    public var mode: RecordingMode
    public var source: RecordingSource
    public var apps: [AppRef] = []
    public var previousClientID: UUID?
    public var tracks: [TrackInfo] = []
    public var state: RecordingState = .recording
    public var endReason: EndReason?
    /// True when the app found this recording unfinished at launch and kept it.
    public var recovered = false
    public var upload = UploadState()

    public init(clientID: UUID = UUID(), startedAt: Date, mode: RecordingMode, source: RecordingSource) {
        self.clientID = clientID
        self.startedAt = startedAt
        self.mode = mode
        self.source = source
    }

    enum CodingKeys: String, CodingKey {
        case schema, mode, source, apps, tracks, state, recovered, upload
        case clientID = "client_id"
        case startedAt = "started_at"
        case endedAt = "ended_at"
        case previousClientID = "previous_client_id"
        case endReason = "end_reason"
    }

    public func track(_ name: TrackName) -> TrackInfo? { tracks.first { $0.name == name } }

    /// File name stem shared by the JSON and the track files.
    public var stem: String { RecordingMeta.stem(startedAt: startedAt, clientID: clientID) }

    public static func stem(startedAt: Date, clientID: UUID) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        return "\(f.string(from: startedAt))_\(clientID.uuidString.lowercased().prefix(8))"
    }
}

/// RFC 3339 with the local offset, as the server contract asks.
public enum RFC3339 {
    private static func formatter(fraction: Bool) -> ISO8601DateFormatter {
        let f = ISO8601DateFormatter()
        f.timeZone = .current
        f.formatOptions = fraction
            ? [.withInternetDateTime, .withFractionalSeconds]
            : [.withInternetDateTime]
        return f
    }

    public static func string(_ date: Date) -> String {
        formatter(fraction: true).string(from: date)
    }

    public static func date(_ string: String) -> Date? {
        formatter(fraction: true).date(from: string) ?? formatter(fraction: false).date(from: string)
    }

    public static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        e.dateEncodingStrategy = .custom { date, encoder in
            var c = encoder.singleValueContainer()
            try c.encode(string(date))
        }
        return e
    }

    public static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .custom { decoder in
            let c = try decoder.singleValueContainer()
            let s = try c.decode(String.self)
            guard let date = date(s) else {
                throw DecodingError.dataCorruptedError(in: c, debugDescription: "not an RFC 3339 time: \(s)")
            }
            return date
        }
        return d
    }
}
