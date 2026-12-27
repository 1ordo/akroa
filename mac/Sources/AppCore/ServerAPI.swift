// SPDX-License-Identifier: LicenseRef-Akroa
import Foundation

public struct ServerConfig: Equatable, Sendable {
    public let baseURL: URL
    public let token: String

    public init?(address: String, token: String) {
        var trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        guard !trimmed.isEmpty, !token.isEmpty,
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              url.host != nil else { return nil }
        self.baseURL = url
        self.token = token
    }
}

/// An answer from the server that was not a success.
public struct ServerError: Error, Equatable, LocalizedError, Sendable {
    public let status: Int
    public let code: String
    public let message: String
    /// Seconds the server asked to wait, from Retry-After.
    public var retryAfter: Double?

    /// The contract: retry on 408, 429 and 5xx. Other 4xx are shown, not retried.
    public var isRetryable: Bool { status == 408 || status == 429 || (500...599).contains(status) }
    public var isAuth: Bool { status == 401 || status == 403 }
    /// The server's exact word that this id was deleted and stays dead.
    public var isDeleted: Bool { status == 410 && code == "deleted" }
    /// The bytes that arrived were not the ones announced.
    public var isHashMismatch: Bool { status == 422 }

    public var errorDescription: String? {
        message.isEmpty ? "The server answered \(status)" : "\(message) (\(status))"
    }
}

/// The request never got an answer: offline, timed out, connection dropped.
public struct TransportError: Error, LocalizedError, Sendable {
    public let underlying: String
    public var errorDescription: String? { underlying }
}

/// Server API, version 1.
public final class ServerAPI: @unchecked Sendable {
    public struct Health: Decodable, Equatable, Sendable {
        public let status: String
        public let api: Int
    }

    public struct Registered: Decodable, Equatable, Sendable {
        public let clientID: String
        public let status: String
        public let missingTracks: [String]

        enum CodingKeys: String, CodingKey {
            case clientID = "client_id"
            case status
            case missingTracks = "missing_tracks"
        }
    }

    public struct TrackReceipt: Decodable, Equatable, Sendable {
        public let name: String
        public let bytes: Int64
        public let sha256: String
    }

    public struct Completion: Decodable, Equatable, Sendable {
        public let confirmed: Bool
        public let status: String?
        public let missingTracks: [String]?
        /// True when the whole recording fell inside a stretch that was
        /// forgotten before it arrived: the server kept nothing.
        public let gone: Bool?

        enum CodingKeys: String, CodingKey {
            case confirmed, status, gone
            case missingTracks = "missing_tracks"
        }
    }

    public struct RecordingStatus: Decodable, Equatable, Sendable {
        public let clientID: String
        public let status: String
        public let mode: String?
        public let title: String?
        public let error: String?
        /// Why it waits for the owner: "personal" or "unsure". Nil otherwise.
        public let reason: String?

        enum CodingKeys: String, CodingKey {
            case clientID = "client_id"
            case status, mode, title, error, reason
        }
    }

    /// One recording as a row of the list of everything on the server. None of its words.
    public struct RecordingSummary: Decodable, Equatable, Sendable, Identifiable {
        public let clientID: String
        public let status: String
        public let mode: String?
        public let title: String?
        public let error: String?
        public let reason: String?
        public let startedAt: String
        public let endedAt: String
        public let lengthMs: Int64
        public let source: String
        public let apps: [String]
        public let speakers: Int
        public let points: Int
        public let companies: [Company]?

        public var id: String { clientID }
        public var uuid: UUID? { UUID(uuidString: clientID) }
        public var started: Date? { RFC3339.date(startedAt) }
        public var ended: Date? { RFC3339.date(endedAt) }

        /// The record an app keeps for a recording it holds no sound of: finished, and with the server.
        public var meta: RecordingMeta? {
            guard let uuid, let started else { return nil }
            var meta = RecordingMeta(clientID: uuid, startedAt: started,
                                     mode: RecordingMode(rawValue: mode ?? "") ?? .private,
                                     source: RecordingSource(rawValue: source) ?? .room)
            meta.endedAt = ended ?? started.addingTimeInterval(Double(lengthMs) / 1000)
            meta.state = .finished
            meta.upload.phase = .confirmed
            meta.upload.serverStatus = status
            return meta
        }

        enum CodingKeys: String, CodingKey {
            case clientID = "client_id"
            case startedAt = "started_at"
            case endedAt = "ended_at"
            case lengthMs = "length_ms"
            case status, mode, title, error, reason, source, apps, speakers, points, companies
        }
    }

    public struct RecordingPage: Decodable, Equatable, Sendable {
        public let recordings: [RecordingSummary]
        /// What to pass as `before` for the page after this one. Nil on the last page.
        public let next: String?
        public let total: Int
    }

    /// What a search found: recordings by title, and lines by what was said.
    public struct Found: Decodable, Equatable, Sendable {
        public struct Line: Decodable, Equatable, Sendable, Identifiable {
            public let clientID: String
            public let n: Int
            public let startMs: Int64
            public let speaker: String
            public let text: String
            public let title: String?
            public let startedAt: String
            public let mode: String?

            public var id: String { "\(clientID)#\(n)" }
            public var uuid: UUID? { UUID(uuidString: clientID) }

            enum CodingKeys: String, CodingKey {
                case clientID = "client_id"
                case startMs = "start_ms"
                case startedAt = "started_at"
                case n, speaker, text, title, mode
            }
        }

        public let recordings: [RecordingSummary]
        public let lines: [Line]
        /// A row for every recording a line was found in.
        public let from: [RecordingSummary]?

        public init(recordings: [RecordingSummary] = [], lines: [Line] = [], from: [RecordingSummary]? = nil) {
            self.recordings = recordings
            self.lines = lines
            self.from = from
        }
    }

    /// The owner's answer for a recording the server did not process.
    public enum Decision: String, Sendable {
        /// It is work: process it, and never ask about it again.
        case work
        /// It is Private: keep it, unprocessed.
        case `private`
        /// Private, but transcribe it for the owner's eyes only.
        case transcribe
        /// Remove it from the server.
        case delete
    }

    /// One company from the owner's own list on the server.
    public struct Company: Decodable, Equatable, Sendable, Identifiable {
        public let id: Int
        public let name: String

        public init(id: Int, name: String) {
            self.id = id
            self.name = name
        }
    }

    private struct CompanyList: Decodable {
        let companies: [Company]
    }

    /// One voice in one recording, and what the server knows about whose it is.
    public struct Speaker: Decodable, Equatable, Sendable, Identifiable {
        /// The server's own key for this voice in this recording.
        public let label: String
        /// What the transcript calls it: a person's name, "Me", or "Speaker 2".
        public let name: String
        public let personID: Int?
        /// True when this voice is the owner's.
        public let me: Bool?
        /// How it got its name: "owner" said so, or the "voice" matched a remembered one. Nil when unnamed.
        public let match: String?
        /// A weak match the server asks about instead of using.
        public let guess: Guess?
        /// True when this recording gave a sample to that person's remembered voice.
        public let remembered: Bool?

        public var id: String { label }

        public struct Guess: Decodable, Equatable, Sendable {
            public let personID: Int
            public let name: String

            public init(personID: Int, name: String) {
                self.personID = personID
                self.name = name
            }

            enum CodingKeys: String, CodingKey {
                case personID = "person_id"
                case name
            }
        }

        public init(label: String, name: String, personID: Int? = nil, me: Bool? = nil, match: String? = nil,
                    guess: Guess? = nil, remembered: Bool? = nil) {
            self.label = label
            self.name = name
            self.personID = personID
            self.me = me
            self.match = match
            self.guess = guess
            self.remembered = remembered
        }

        enum CodingKeys: String, CodingKey {
            case personID = "person_id"
            case label, name, me, match, guess, remembered
        }
    }

    /// One person the owner keeps on the server.
    public struct Person: Decodable, Equatable, Sendable, Identifiable {
        public let id: Int
        public let name: String
        public let me: Bool?
        /// How many samples of this person's voice are remembered. Zero means none.
        public let voiceSamples: Int?

        public init(id: Int, name: String, me: Bool? = nil, voiceSamples: Int? = nil) {
            self.id = id
            self.name = name
            self.me = me
            self.voiceSamples = voiceSamples
        }

        enum CodingKeys: String, CodingKey {
            case voiceSamples = "voice_samples"
            case id, name, me
        }
    }

    private struct PeopleList: Decodable {
        let people: [Person]
    }

    /// What the owner says about one voice in one recording.
    public enum SpeakerChange: Equatable, Sendable {
        /// A name typed for this recording only, or nil to clear it.
        case name(String?)
        /// It is this person. `remember` also keeps a sample of the voice.
        case person(Int, remember: Bool)
        /// It is the owner.
        case me(remember: Bool)
        /// The answer to the server's guess.
        case confirm(Bool)

        var body: [String: Any] {
            switch self {
            case .name(let name): return ["name": name.map { $0 as Any } ?? NSNull()]
            case .person(let id, let remember): return ["person_id": id, "remember": remember]
            case .me(let remember): return ["me": true, "remember": remember]
            case .confirm(let yes): return ["confirm": yes]
            }
        }
    }

    /// What the server made of a recording: its lines and its points.
    public struct RecordingResult: Decodable, Equatable, Sendable {
        public struct Line: Decodable, Equatable, Sendable, Identifiable {
            public let n: Int
            public let startMs: Int64
            /// Where the line ends. Nil from a server that cannot cut.
            public let endMs: Int64?
            public let speaker: String
            public let text: String
            public let failed: Bool
            public var id: Int { n }

            public init(n: Int, startMs: Int64, endMs: Int64? = nil, speaker: String, text: String, failed: Bool) {
                self.n = n
                self.startMs = startMs
                self.endMs = endMs
                self.speaker = speaker
                self.text = text
                self.failed = failed
            }

            enum CodingKeys: String, CodingKey {
                case n, speaker, text, failed
                case startMs = "start_ms"
                case endMs = "end_ms"
            }
        }

        /// A part the owner cut out. Its lines are not in `lines`, and the
        /// sound on the server is whole: a cut hides, and can be put back.
        public struct Cut: Decodable, Equatable, Sendable, Identifiable {
            public let id: Int
            public let startMs: Int64
            public let endMs: Int64
            /// How many lines it hides.
            public let lines: Int

            public init(id: Int, startMs: Int64, endMs: Int64, lines: Int) {
                self.id = id
                self.startMs = startMs
                self.endMs = endMs
                self.lines = lines
            }

            enum CodingKeys: String, CodingKey {
                case id, lines
                case startMs = "start_ms"
                case endMs = "end_ms"
            }
        }

        public struct Point: Decodable, Equatable, Sendable {
            /// Changes each time the points are made again, so read it from the latest answer.
            public let id: Int?
            public let text: String
            public let lines: [Int]
            /// The company this point is about, from the owner's own list. Nil when none or unsure.
            public let companyID: Int?
            public let company: String?
            /// True when the owner set the company, false when the model proposed it.
            public let companyManual: Bool?

            public init(id: Int? = nil, text: String, lines: [Int], companyID: Int? = nil, company: String? = nil,
                        companyManual: Bool? = nil) {
                self.id = id
                self.text = text
                self.lines = lines
                self.companyID = companyID
                self.company = company
                self.companyManual = companyManual
            }

            enum CodingKeys: String, CodingKey {
                case id, text, lines, company
                case companyID = "company_id"
                case companyManual = "company_manual"
            }
        }

        public let clientID: String
        public let status: String
        public let mode: String?
        public let title: String?
        public let error: String?
        /// Why it waits for the owner: "personal" or "unsure". Nil otherwise.
        public let reason: String?
        public let lines: [Line]
        public let points: [Point]
        /// The companies its points are about. Nil from a server that has no companies.
        public let companies: [Company]?
        /// The voices in it. Nil from a server that does not tell voices apart.
        public let speakers: [Speaker]?
        /// The parts cut out of it. Nil from a server that cannot cut.
        public let cuts: [Cut]?
        /// True when a part was cut or put back after the title and the points were written.
        public let pointsStale: Bool?
        /// The one language it is heard in, as a code like "ar". Nil when the server takes whatever is spoken.
        public let language: String?

        /// The server can cut parts out and run the work again.
        public var canCut: Bool { cuts != nil }

        /// Nothing more will come: the server finished, or gave up.
        public var isSettled: Bool { status == "done" || status == "failed" }
        /// The server did not process it and waits for the owner's answer.
        public var needsAnswer: Bool { status == "waiting" }
        /// Private: the server keeps the sound and has not processed it.
        public var isUnprocessed: Bool { status == "unprocessed" }
        /// The server will not change it by itself, so asking again is pointless.
        public var isResting: Bool { isSettled || needsAnswer || isUnprocessed }

        /// Whether this answer is about the recording as this Mac holds it
        /// now. A switch between Work and Private changes what the server
        /// does with a recording, also one that was at rest, so an answer
        /// given for the other mode is out of date. A server that does not
        /// say the mode is taken at its word.
        public func isAbout(_ mode: RecordingMode) -> Bool { self.mode == nil || self.mode == mode.rawValue }

        /// Nothing more to ask: the server is at rest, and its answer is for
        /// the mode this Mac holds.
        public func settles(_ mode: RecordingMode) -> Bool { isResting && isAbout(mode) }

        public init(clientID: String, status: String, mode: String?, title: String?, error: String?,
                    reason: String? = nil, lines: [Line], points: [Point], companies: [Company]? = nil,
                    speakers: [Speaker]? = nil, cuts: [Cut]? = nil, pointsStale: Bool? = nil, language: String? = nil) {
            self.clientID = clientID
            self.status = status
            self.mode = mode
            self.title = title
            self.error = error
            self.reason = reason
            self.lines = lines
            self.points = points
            self.companies = companies
            self.speakers = speakers
            self.cuts = cuts
            self.pointsStale = pointsStale
            self.language = language
        }

        enum CodingKeys: String, CodingKey {
            case clientID = "client_id"
            case status, mode, title, error, reason, lines, points, companies, speakers, cuts, language
            case pointsStale = "points_stale"
        }
    }

    public struct Forgotten: Decodable, Equatable, Sendable {
        public let recordingsChanged: Int

        enum CodingKeys: String, CodingKey {
            case recordingsChanged = "recordings_changed"
        }
    }

    private struct ErrorBody: Decodable {
        struct Detail: Decodable {
            let code: String?
            let message: String?
        }
        let error: Detail
    }

    /// Sends one file and gives back the answer. The iPhone app passes one that iOS keeps
    /// going while the app is not running. Without one, the file goes through `session`.
    public typealias Uploader = @Sendable (URLRequest, URL) async throws -> (Data, URLResponse)

    public let config: ServerConfig
    private let session: URLSession
    private let uploader: Uploader?

    public init(config: ServerConfig, session: URLSession? = nil, uploader: Uploader? = nil) {
        self.config = config
        self.uploader = uploader
        if let session {
            self.session = session
        } else {
            let c = URLSessionConfiguration.ephemeral
            c.timeoutIntervalForRequest = 60
            c.timeoutIntervalForResource = 3600
            c.waitsForConnectivity = false
            self.session = URLSession(configuration: c)
        }
    }

    // MARK: calls

    public func health() async throws -> Health {
        try await send("GET", "/api/v1/health", ok: [200])
    }

    /// 201 for a new recording, 200 when this client_id is already there.
    public func register(_ meta: RecordingMeta) async throws -> Registered {
        try await send("POST", "/api/v1/recordings", json: ServerAPI.registrationBody(meta), ok: [200, 201])
    }

    public func putTrack(clientID: UUID, track: TrackInfo, file: URL) async throws -> TrackReceipt {
        var request = self.request("PUT", "/api/v1/recordings/\(id(clientID))/tracks/\(track.name.rawValue)")
        request.setValue(track.sha256, forHTTPHeaderField: "X-Content-SHA256")
        request.setValue("audio/aac", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await transport {
            if let uploader = self.uploader { return try await uploader(request, file) }
            return try await self.session.upload(for: request, fromFile: file)
        }
        return try decode(data, response, ok: [200])
    }

    /// 200 with confirmed true, or 409 with confirmed false and what is missing.
    /// Both are answers, not errors.
    public func complete(clientID: UUID) async throws -> Completion {
        try await send("POST", "/api/v1/recordings/\(id(clientID))/complete", ok: [200, 409])
    }

    /// Every recording on the server, newest first, whichever device sent it. `before` is the
    /// `next` of the page before.
    public func recordings(before: String? = nil, limit: Int = 50) async throws -> RecordingPage {
        var path = "/api/v1/recordings?limit=\(limit)"
        if let before, let cursor = before.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
            path += "&before=\(cursor)"
        }
        return try await send("GET", path, ok: [200])
    }

    /// Recordings by a word in the title, and lines by what was said. The words go in the body.
    public func search(_ words: String) async throws -> Found {
        try await send("POST", "/api/v1/search", json: ["q": words], ok: [200])
    }

    public func status(clientID: UUID) async throws -> RecordingStatus {
        try await send("GET", "/api/v1/recordings/\(id(clientID))", ok: [200])
    }

    /// The lines and points of a recording this app sent. Empty until it is done.
    public func result(clientID: UUID) async throws -> RecordingResult {
        try await send("GET", "/api/v1/recordings/\(id(clientID))/result", ok: [200])
    }

    public func setMode(clientID: UUID, mode: RecordingMode) async throws -> RecordingStatus {
        try await send("PATCH", "/api/v1/recordings/\(id(clientID))", json: ["mode": mode.rawValue], ok: [200])
    }

    /// The owner's list of companies. They are added and changed on the web page.
    public func companies() async throws -> [Company] {
        let list: CompanyList = try await send("GET", "/api/v1/companies", ok: [200])
        return list.companies
    }

    /// Says which company a whole recording is about, or none. Answers the new result.
    public func setCompany(clientID: UUID, company: Int?) async throws -> RecordingResult {
        try await send("PUT", "/api/v1/recordings/\(id(clientID))/company",
                       json: ["company_id": company.map { $0 as Any } ?? NSNull()], ok: [200])
    }

    /// Says which company one point is about, or none. Answers the new result.
    public func setCompany(clientID: UUID, point: Int, company: Int?) async throws -> RecordingResult {
        try await send("PUT", "/api/v1/recordings/\(id(clientID))/points/\(point)/company",
                       json: ["company_id": company.map { $0 as Any } ?? NSNull()], ok: [200])
    }

    /// The people the owner keeps on the server, for naming a voice.
    public func people() async throws -> [Person] {
        let list: PeopleList = try await send("GET", "/api/v1/people", ok: [200])
        return list.people
    }

    /// Says whose voice one speaker of a recording is. Answers the new result.
    public func setSpeaker(clientID: UUID, label: String, _ change: SpeakerChange) async throws -> RecordingResult {
        let key = label.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? label
        return try await send("PUT", "/api/v1/recordings/\(id(clientID))/speakers/\(key)", json: change.body, ok: [200])
    }

    /// Sends the owner's answer for a recording that is waiting or unprocessed.
    public func decide(clientID: UUID, _ decision: Decision) async throws {
        var request = self.request("POST", "/api/v1/recordings/\(id(clientID))/decision")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["decision": decision.rawValue], options: [.sortedKeys])
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await transport { try await self.session.data(for: request) }
        try check(data, response, ok: decision == .delete ? [204] : [200])
    }

    public func delete(clientID: UUID) async throws {
        let request = self.request("DELETE", "/api/v1/recordings/\(id(clientID))")
        let (data, response) = try await transport { try await self.session.data(for: request) }
        try check(data, response, ok: [204])
    }

    public func forget(from: Date, to: Date) async throws -> Forgotten {
        try await send("POST", "/api/v1/forget", json: ["from": RFC3339.string(from), "to": RFC3339.string(to)], ok: [200])
    }

    // MARK: request building

    /// Cuts a run of lines out of a recording. The server hides them and keeps the sound.
    public func cut(clientID: UUID, fromLine: Int, toLine: Int) async throws -> RecordingResult {
        try await send("POST", "/api/v1/recordings/\(id(clientID))/cuts",
                       json: ["from_line": min(fromLine, toLine), "to_line": max(fromLine, toLine)], ok: [200])
    }

    /// Puts a cut part back.
    public func restore(clientID: UUID, cut: Int) async throws -> RecordingResult {
        try await send("DELETE", "/api/v1/recordings/\(id(clientID))/cuts/\(cut)", ok: [200])
    }

    /// One part of the server's work, to run again.
    public enum Again: Equatable, Sendable {
        /// The title and the points, from the transcript as it stands.
        case points
        /// Compares the voices with the remembered ones again. Nothing is heard again.
        case speakers
        /// Hears the sound again. `language` is a code like "ar", or nil for whatever is spoken.
        case transcript(language: String?)

        public var body: [String: Any] {
            switch self {
            case .points: return ["what": "points"]
            case .speakers: return ["what": "speakers"]
            case .transcript(let language): return ["what": "transcript", "language": language ?? "auto"]
            }
        }
    }

    public func again(clientID: UUID, _ what: Again) async throws -> RecordingStatus {
        try await send("POST", "/api/v1/recordings/\(id(clientID))/again", json: what.body, ok: [200])
    }

    /// The body of POST /api/v1/recordings, exactly the fields the contract names.
    public static func registrationBody(_ meta: RecordingMeta) -> [String: Any] {
        [
            "client_id": meta.clientID.uuidString.lowercased(),
            "started_at": RFC3339.string(meta.startedAt),
            "ended_at": RFC3339.string(meta.endedAt ?? meta.startedAt),
            "mode": meta.mode.rawValue,
            "source": meta.source.rawValue,
            "apps": meta.apps.map { ["bundle_id": $0.bundleID, "name": $0.name] },
            "previous_client_id": meta.previousClientID.map { $0.uuidString.lowercased() as Any } ?? NSNull(),
            "tracks": meta.tracks.map { track -> [String: Any] in
                [
                    "name": track.name.rawValue,
                    "format": track.format,
                    "sample_rate": track.sampleRate,
                    "channels": track.channels,
                    "duration_ms": track.durationMs,
                    "offset_ms": track.offsetMs,
                    "bytes": track.bytes,
                    "sha256": track.sha256,
                ]
            },
        ]
    }

    private func id(_ clientID: UUID) -> String { clientID.uuidString.lowercased() }

    private func request(_ method: String, _ path: String) -> URLRequest {
        var request = URLRequest(url: URL(string: config.baseURL.absoluteString + path)!)
        request.httpMethod = method
        request.setValue("Bearer \(config.token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    private func send<T: Decodable>(_ method: String, _ path: String, json: [String: Any]? = nil, ok: Set<Int>) async throws -> T {
        var request = self.request(method, path)
        if let json {
            request.httpBody = try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await transport { try await self.session.data(for: request) }
        return try decode(data, response, ok: ok)
    }

    private func transport<T>(_ work: () async throws -> T) async throws -> T {
        do {
            return try await work()
        } catch let error as URLError {
            throw TransportError(underlying: error.localizedDescription)
        }
    }

    private func decode<T: Decodable>(_ data: Data, _ response: URLResponse, ok: Set<Int>) throws -> T {
        try check(data, response, ok: ok)
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            throw ServerError(status: status, code: "bad_response", message: "The server's answer could not be read")
        }
    }

    private func check(_ data: Data, _ response: URLResponse, ok: Set<Int>) throws {
        guard let http = response as? HTTPURLResponse else {
            throw TransportError(underlying: "No HTTP response")
        }
        guard !ok.contains(http.statusCode) else { return }
        let body = try? JSONDecoder().decode(ErrorBody.self, from: data)
        var error = ServerError(status: http.statusCode, code: body?.error.code ?? "http_\(http.statusCode)",
                                message: body?.error.message ?? "")
        if let after = http.value(forHTTPHeaderField: "Retry-After"), let seconds = Double(after) {
            error.retryAfter = seconds
        }
        throw error
    }
}
