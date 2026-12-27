// SPDX-License-Identifier: LicenseRef-Akroa
import Foundation

/// The meeting sites whose tab the browser extension may hand over.
public enum TabService: String, Codable, Sendable, CaseIterable {
    case meet
    case teams

    /// How the meeting shows up in a recording's list of apps. No address and
    /// no meeting name: only which site it was.
    public var app: AppRef {
        switch self {
        case .meet: return AppRef(bundleID: "browser-tab.meet", name: "Google Meet")
        case .teams: return AppRef(bundleID: "browser-tab.teams", name: "Microsoft Teams")
        }
    }
}

/// Why the app said no to the extension.
public enum TabRefusal: String, Sendable {
    /// The pairing code is missing or wrong.
    case code
    /// A recording is already running.
    case busy
    /// macOS has not allowed the microphone.
    case microphone
    /// The message made no sense.
    case message
    /// The recording could not start.
    case failed
}

/// The pairing code the extension must show before the app listens to it.
public enum TabCode {
    /// Letters and digits that are hard to mix up when read aloud or typed.
    private static let alphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")

    /// Twenty characters in groups of five: 100 bits from the system's generator.
    public static func make() -> String {
        var generator = SystemRandomNumberGenerator()
        let characters = (0..<20).map { _ in alphabet[Int.random(in: 0..<alphabet.count, using: &generator)] }
        return stride(from: 0, to: 20, by: 5).map { String(characters[$0..<$0 + 5]) }.joined(separator: "-")
    }

    /// Dashes, spaces and case don't count when a code is typed in.
    public static func normalized(_ code: String) -> String {
        code.uppercased().filter { $0.isLetter || $0.isNumber }
    }

    /// Compares every character, so the time taken says nothing about where
    /// two codes differ.
    public static func matches(_ offered: String, _ expected: String) -> Bool {
        let a = Array(normalized(offered).utf8)
        let b = Array(normalized(expected).utf8)
        guard !b.isEmpty, a.count == b.count else { return false }
        var difference: UInt8 = 0
        for index in a.indices { difference |= a[index] ^ b[index] }
        return difference == 0
    }

    /// Reads the code kept beside the app's other files, making one the first time.
    public static func load(from url: URL) -> String {
        if let saved = try? String(contentsOf: url, encoding: .utf8), normalized(saved).count == 20 {
            return saved.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let code = make()
        save(code, to: url)
        return code
    }

    public static func save(_ code: String, to url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(code.utf8).write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

/// One connection from the browser extension, as a set of rules with no socket
/// in it. Messages go in, and what to do about them comes out.
///
/// The extension speaks first with `hello` and the pairing code. Nothing else
/// is heard before that. Sound is taken only between `start` and `stop`.
public struct TabLinkPeer {
    public enum Action: Equatable {
        /// A JSON message for the extension.
        case send(String)
        case close
        /// The extension asks to record this site's tab. Answer with `accept` or `refuse`.
        case start(TabService, RecordingMode?)
        case audio([Float], rate: Double)
        case setMode(RecordingMode)
        /// The extension ended the recording.
        case stop
    }

    public enum State: Equatable {
        case new, ready, asking, feeding, closed
    }

    public private(set) var state = State.new
    private let code: String
    private var rate = AudioSpec.sampleRate

    public init(code: String) {
        self.code = code
    }

    /// Only an extension page may connect. A web page's origin starts with
    /// http or https, so no site can reach the link, whatever it sends.
    public static func originAllowed(_ origin: String?) -> Bool {
        guard let origin, origin.hasPrefix("chrome-extension://") else { return false }
        let id = origin.dropFirst("chrome-extension://".count)
        return id.count == 32 && id.allSatisfy { ("a"..."p").contains($0) }
    }

    /// A text message from the extension. `recording` and `mode` describe the app right now.
    public mutating func text(_ text: String, recording: Bool, mode: RecordingMode) -> [Action] {
        guard state != .closed else { return [] }
        guard let object = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any],
              let type = object["type"] as? String else {
            return refuseAndClose(.message)
        }
        if state == .new {
            guard type == "hello", let offered = object["code"] as? String, TabCode.matches(offered, code) else {
                return refuseAndClose(.code)
            }
            state = .ready
            return [.send(TabLinkPeer.json(["type": "ready", "recording": recording, "mode": mode.rawValue]))]
        }
        switch type {
        case "state":
            return [.send(TabLinkPeer.json(["type": "state", "recording": recording, "mode": mode.rawValue,
                                            "feeding": state == .feeding]))]
        case "start":
            guard state == .ready else { return [.send(TabLinkPeer.refusal(.busy))] }
            guard let service = (object["service"] as? String).flatMap(TabService.init(rawValue:)) else {
                return [.send(TabLinkPeer.refusal(.message))]
            }
            if recording { return [.send(TabLinkPeer.refusal(.busy))] }
            if let offered = object["rate"] as? Double, (8_000...192_000).contains(offered) { rate = offered }
            state = .asking
            return [.start(service, (object["mode"] as? String).flatMap(RecordingMode.init(rawValue:)))]
        case "mode":
            guard state == .feeding, let new = (object["mode"] as? String).flatMap(RecordingMode.init(rawValue:)) else { return [] }
            return [.setMode(new)]
        case "stop":
            guard state == .feeding || state == .asking else { return [] }
            state = .ready
            return [.stop, .send(TabLinkPeer.json(["type": "stopped", "why": "extension"]))]
        default:
            return []
        }
    }

    /// Sound from the tab: 16-bit samples, one channel, low byte first.
    public func binary(_ data: Data) -> [Action] {
        guard state == .feeding, data.count >= 2 else { return [] }
        let count = data.count / 2
        var samples = [Float](repeating: 0, count: count)
        data.withUnsafeBytes { raw in
            for index in 0..<count {
                let value = Int16(littleEndian: raw.loadUnaligned(fromByteOffset: index * 2, as: Int16.self))
                samples[index] = Float(value) / 32768
            }
        }
        return [.audio(samples, rate: rate)]
    }

    /// The app started the recording the extension asked for.
    public mutating func accept(mode: RecordingMode) -> [Action] {
        guard state == .asking else { return [] }
        state = .feeding
        return [.send(TabLinkPeer.json(["type": "started", "mode": mode.rawValue]))]
    }

    public mutating func refuse(_ why: TabRefusal) -> [Action] {
        guard state == .asking else { return [] }
        state = .ready
        return [.send(TabLinkPeer.refusal(why))]
    }

    /// The recording ended on the app's side, so the extension must let go of the tab.
    public mutating func recordingEnded() -> [Action] {
        guard state == .feeding || state == .asking else { return [] }
        state = .ready
        return [.send(TabLinkPeer.json(["type": "stopped", "why": "app"]))]
    }

    /// What became of the recording that just ended: kept, or removed for
    /// being shorter than the shortest length.
    public static func result(kept: Bool, seconds: Double? = nil, minimum: Int? = nil) -> String {
        var object: [String: Any] = ["type": "result", "kept": kept]
        if let seconds { object["seconds"] = (seconds * 10).rounded() / 10 }
        if let minimum { object["minimum"] = minimum }
        return json(object)
    }

    /// The mode changed on the app's side.
    public func modeChanged(_ mode: RecordingMode) -> [Action] {
        guard state == .feeding else { return [] }
        return [.send(TabLinkPeer.json(["type": "mode", "mode": mode.rawValue]))]
    }

    /// The connection is gone. True when a recording was depending on it.
    public mutating func closed() -> Bool {
        let was = state
        state = .closed
        return was == .feeding || was == .asking
    }

    private mutating func refuseAndClose(_ why: TabRefusal) -> [Action] {
        state = .closed
        return [.send(TabLinkPeer.refusal(why)), .close]
    }

    private static func refusal(_ why: TabRefusal) -> String {
        json(["type": "refused", "why": why.rawValue])
    }

    static func json(_ object: [String: Any]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }
}
