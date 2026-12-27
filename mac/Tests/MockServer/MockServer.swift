// SPDX-License-Identifier: LicenseRef-Akroa
import CryptoKit
import Foundation
import Network

/// A tiny in-memory server that follows the version 1 contract, for tests and
/// for trying the app by hand. It keeps nothing on disk.
public final class MockServer: @unchecked Sendable {
    public struct Recording {
        public var body: [String: Any]
        public var declared: [String: (bytes: Int, sha256: String)]
        public var tracks: [String: Data] = [:]
        public var status = "receiving"
        public var reason: String?
        public var mode: String
        public var forgotten = false
        public var title: String?
        public var lines: [[String: Any]] = []
        public var points: [[String: Any]] = []
        /// The company of each point, by its place in `points`. Missing means none.
        public var pointCompanies: [Int: Int] = [:]
        /// The voices, as the real server lists them, by label.
        public var speakers: [[String: Any]] = []

        public var missing: [String] { declared.keys.filter { tracks[$0] == nil }.sorted() }
    }

    public let token: String
    public private(set) var port: UInt16 = 0
    public var baseURL: String { "http://127.0.0.1:\(port)" }

    private let lock = NSLock()
    private var _recordings: [String: Recording] = [:]
    private var _companies: [Int: String] = [:]
    private var _people: [Int: (name: String, me: Bool, samples: Int)] = [:]
    private var _forgets: [(from: String, to: String)] = []
    /// Ids that were deleted. Like the real server, they stay dead.
    private var _deleted: Set<String> = []
    private var _goneOnComplete = false
    private var _log: [String] = []
    private var _failNext: [Int] = []
    private var _failWhere: (@Sendable (String, String) -> Int?)?
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "mock-server")

    public init(token: String = "test-token") {
        self.token = token
    }

    // MARK: what tests look at

    public var recordings: [String: Recording] { locked { _recordings } }
    public var forgets: [(from: String, to: String)] { locked { _forgets } }
    /// Every request seen, as "METHOD /path".
    public var log: [String] { locked { _log } }

    /// Makes a recording look worked on: done, with a title, lines and points.
    /// Puts a recording into a state the server does not leave by itself.
    public func rest(_ id: String, status: String, reason: String?) {
        locked {
            guard var recording = _recordings[id] else { return }
            recording.status = status
            recording.reason = reason
            _recordings[id] = recording
        }
    }

    /// Adds a company to the owner's list.
    public func add(person id: Int, name: String, me: Bool = false) {
        locked { _people[id] = (name, me, 0) }
    }

    /// Gives a finished recording its voices: (label, name, guessed person or nil).
    public func voices(_ id: String, _ list: [(label: String, name: String, guess: Int?)]) {
        locked {
            guard var recording = _recordings[id] else { return }
            recording.speakers = list.map { item in
                var out: [String: Any] = ["label": item.label, "name": item.name, "person_id": NSNull(), "me": false,
                                          "match": NSNull(), "guess": NSNull(), "remembered": false]
                if let guess = item.guess, let person = _people[guess] { out["guess"] = ["person_id": guess, "name": person.name] }
                return out
            }
            _recordings[id] = recording
        }
    }

    public func add(company id: Int, name: String) {
        locked { _companies[id] = name }
    }

    public func finish(_ id: String, title: String, lines: [[String: Any]], points: [[String: Any]]) {
        locked {
            guard var recording = _recordings[id] else { return }
            recording.status = "done"
            recording.title = title
            recording.lines = lines
            recording.points = points
            _recordings[id] = recording
        }
    }

    /// Answer the next requests with these statuses instead of handling them.
    public func failNext(_ statuses: [Int]) { locked { _failNext.append(contentsOf: statuses) } }
    /// Makes `complete` answer as the real server does when the whole recording
    /// fell inside a forgotten stretch: confirmed, gone, and the id dead.
    public func goneOnComplete(_ on: Bool) { locked { _goneOnComplete = on } }

    /// Answer matching requests with a status until cleared. Return nil to handle normally.
    public func failWhere(_ rule: (@Sendable (_ method: String, _ path: String) -> Int?)?) { locked { _failWhere = rule } }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    // MARK: running

    public func start(port: UInt16 = 0) throws {
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port) ?? .any)
        let listener = try NWListener(using: parameters)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready, .failed, .cancelled: ready.signal()
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            connection.start(queue: self.queue)
            self.read(connection, buffer: Data())
        }
        listener.start(queue: queue)
        _ = ready.wait(timeout: .now() + 5)
        guard let bound = listener.port?.rawValue else {
            throw NSError(domain: "MockServer", code: 1, userInfo: [NSLocalizedDescriptionKey: "could not bind a port"])
        }
        self.port = bound
        self.listener = listener
    }

    public func stop() {
        listener?.cancel()
        listener = nil
    }

    // MARK: HTTP

    private func read(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            if let request = Request(buffer) {
                let response = self.respond(to: request)
                connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
                return
            }
            if isComplete || error != nil {
                connection.cancel()
                return
            }
            self.read(connection, buffer: buffer)
        }
    }

    private struct Request {
        let method: String
        let path: String
        let headers: [String: String]
        let body: Data

        /// nil until the whole request has arrived.
        init?(_ data: Data) {
            guard let split = data.range(of: Data("\r\n\r\n".utf8)),
                  let head = String(data: data[data.startIndex..<split.lowerBound], encoding: .utf8) else { return nil }
            var lines = head.components(separatedBy: "\r\n")
            let first = lines.removeFirst().split(separator: " ")
            guard first.count >= 2 else { return nil }
            var headers: [String: String] = [:]
            for line in lines {
                guard let colon = line.firstIndex(of: ":") else { continue }
                headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            }
            let length = Int(headers["content-length"] ?? "0") ?? 0
            let bodyStart = split.upperBound
            guard data.endIndex - bodyStart >= length else { return nil }
            method = String(first[0])
            path = String(first[1])
            self.headers = headers
            body = data.subdata(in: bodyStart..<bodyStart + length)
        }
    }

    private func respond(to request: Request) -> Data {
        lock.lock()
        defer { lock.unlock() }
        _log.append("\(request.method) \(request.path)")
        if !_failNext.isEmpty {
            let status = _failNext.removeFirst()
            return error(status, "injected", "Injected failure")
        }
        if let status = _failWhere?(request.method, request.path) {
            return error(status, "injected", "Injected failure")
        }
        guard request.headers["authorization"] == "Bearer \(token)" else {
            return error(401, "unauthorized", "Missing or wrong token")
        }
        let parts = request.path.split(separator: "/").map(String.init)
        guard parts.count >= 3, parts[0] == "api", parts[1] == "v1" else { return error(404, "not_found", "No such route") }
        let rest = Array(parts.dropFirst(2))

        switch (request.method, rest.count) {
        case ("GET", 1) where rest[0] == "health":
            return json(200, ["status": "ok", "api": 1])
        case ("POST", 1) where rest[0] == "recordings":
            return register(request)
        case ("POST", 1) where rest[0] == "forget":
            return forget(request)
        case ("PUT", 4) where rest[0] == "recordings" && rest[2] == "tracks":
            return putTrack(id: rest[1], name: rest[3], request)
        case ("POST", 3) where rest[0] == "recordings" && rest[2] == "complete":
            return complete(id: rest[1])
        case ("GET", 2) where rest[0] == "recordings":
            guard let recording = _recordings[rest[1]] else { return error(404, "not_found", "No such recording") }
            return json(200, view(rest[1], recording))
        case ("GET", 3) where rest[0] == "recordings" && rest[2] == "result":
            guard let recording = _recordings[rest[1]] else { return error(404, "not_found", "No such recording") }
            return json(200, result(rest[1], recording))
        case ("GET", 1) where rest[0] == "companies":
            return json(200, ["companies": _companies.keys.sorted().map { ["id": $0, "name": _companies[$0]!, "aliases": [String](), "note": ""] as [String: Any] }])
        case ("PUT", 3) where rest[0] == "recordings" && rest[2] == "company",
             ("PUT", 5) where rest[0] == "recordings" && rest[2] == "points" && rest[4] == "company":
            guard var recording = _recordings[rest[1]] else { return error(404, "not_found", "No such recording") }
            guard let body = object(request.body), body.keys.contains("company_id") else {
                return error(400, "bad_request", "company_id is missing")
            }
            let company = body["company_id"] as? Int
            if !(body["company_id"] is NSNull), company.flatMap({ _companies[$0] }) == nil {
                return error(400, "bad_request", "company_id is not one of the companies")
            }
            if recording.mode != "work" || recording.status != "done" {
                return error(409, "not_work", "Only a processed Work recording has companies")
            }
            let places: [Int]
            if rest.count == 5 {
                guard let place = Int(rest[3]).map({ $0 - 1 }), recording.points.indices.contains(place) else {
                    return error(404, "not_found", "No such point")
                }
                places = [place]
            } else {
                places = Array(recording.points.indices)
            }
            for place in places { recording.pointCompanies[place] = company }
            _recordings[rest[1]] = recording
            return json(200, result(rest[1], recording))
        case ("GET", 1) where rest[0] == "people":
            return json(200, ["people": _people.keys.sorted().map {
                ["id": $0, "name": _people[$0]!.name, "me": _people[$0]!.me, "voice_samples": _people[$0]!.samples] as [String: Any] }])
        case ("PUT", 4) where rest[0] == "recordings" && rest[2] == "speakers":
            guard var recording = _recordings[rest[1]] else { return error(404, "not_found", "No such recording") }
            let label = rest[3].removingPercentEncoding ?? rest[3]
            guard let place = recording.speakers.firstIndex(where: { $0["label"] as? String == label }) else {
                return error(404, "not_found", "No such speaker")
            }
            guard let body = object(request.body) else { return error(400, "bad_request", "The body is not an object") }
            var speaker = recording.speakers[place]
            let number = "Speaker \(place + 1)"
            var person: Int?
            if body.keys.contains("name") {
                let name = body["name"] as? String
                speaker["name"] = name ?? number
                speaker["person_id"] = NSNull(); speaker["me"] = false; speaker["guess"] = NSNull(); speaker["remembered"] = false
                speaker["match"] = name == nil ? NSNull() as Any : "owner"
            } else if let yes = body["confirm"] as? Bool {
                guard let guess = speaker["guess"] as? [String: Any], let id = guess["person_id"] as? Int else {
                    return error(409, "no_guess", "There is nothing to confirm")
                }
                speaker["guess"] = NSNull()
                if yes { person = id }
            } else if body["me"] as? Bool == true {
                guard let me = _people.first(where: { $0.value.me })?.key else { return error(400, "bad_request", "Nobody is marked as me") }
                person = me
            } else if let id = body["person_id"] as? Int {
                guard _people[id] != nil else { return error(400, "bad_request", "person_id is not one of the people") }
                person = id
            } else {
                return error(400, "bad_request", "Say name, person_id, me or confirm")
            }
            if let person, let found = _people[person] {
                let remember = body["remember"] as? Bool ?? (body["confirm"] as? Bool == true)
                if remember, recording.mode != "work" { return error(409, "not_work", "Only a Work recording can give a voice sample") }
                if remember, recording.forgotten { return error(409, "no_sound", "The sound of this recording is gone") }
                speaker["name"] = found.me ? "Me" : found.name
                speaker["person_id"] = person; speaker["me"] = found.me; speaker["match"] = "owner"; speaker["guess"] = NSNull()
                speaker["remembered"] = remember
                if remember { _people[person]!.samples += 1 }
            }
            recording.speakers[place] = speaker
            _recordings[rest[1]] = recording
            return json(200, result(rest[1], recording))
        case ("PATCH", 2) where rest[0] == "recordings":
            guard var recording = _recordings[rest[1]] else { return error(404, "not_found", "No such recording") }
            guard let body = object(request.body), let mode = body["mode"] as? String, ["work", "private"].contains(mode) else {
                return error(400, "bad_request", "mode must be work or private")
            }
            // As the real server: saying Work is an answer, so a recording it
            // kept unprocessed or held for an answer goes to the queue.
            if mode == "work", ["unprocessed", "waiting"].contains(recording.status) {
                recording.status = "queued"
                recording.reason = nil
            }
            recording.mode = mode
            _recordings[rest[1]] = recording
            return json(200, view(rest[1], recording))
        case ("POST", 3) where rest[0] == "recordings" && rest[2] == "decision":
            guard var recording = _recordings[rest[1]] else { return error(404, "not_found", "No such recording") }
            guard let body = object(request.body), let decision = body["decision"] as? String,
                  ["work", "private", "transcribe", "delete"].contains(decision) else {
                return error(400, "bad_request", "decision must be work, private, transcribe or delete")
            }
            if decision == "delete" {
                _recordings.removeValue(forKey: rest[1])
                _deleted.insert(rest[1].lowercased())
                return raw(204, Data(), contentType: nil)
            }
            if decision == "transcribe", recording.mode != "private" {
                return error(409, "not_private", "Only a Private recording can be transcribed for your eyes only")
            }
            recording.reason = nil
            recording.mode = decision == "work" ? "work" : "private"
            recording.status = decision == "private" ? "unprocessed" : "queued"
            _recordings[rest[1]] = recording
            return json(200, view(rest[1], recording))
        case ("DELETE", 2) where rest[0] == "recordings":
            guard _recordings.removeValue(forKey: rest[1]) != nil else { return error(404, "not_found", "No such recording") }
            _deleted.insert(rest[1].lowercased())
            return raw(204, Data(), contentType: nil)
        default:
            return error(404, "not_found", "No such route")
        }
    }

    private func register(_ request: Request) -> Data {
        guard let body = object(request.body),
              let id = body["client_id"] as? String, UUID(uuidString: id) != nil,
              body["started_at"] is String, body["ended_at"] is String,
              let mode = body["mode"] as? String, ["work", "private"].contains(mode),
              let source = body["source"] as? String, ["call", "room"].contains(source),
              body["apps"] is [[String: Any]],
              body.keys.contains("previous_client_id"),
              let tracks = body["tracks"] as? [[String: Any]] else {
            return error(400, "bad_request", "The recording is missing a field")
        }
        var declared: [String: (bytes: Int, sha256: String)] = [:]
        for track in tracks {
            guard let name = track["name"] as? String, ["mic", "app"].contains(name),
                  track["format"] as? String == "aac",
                  track["sample_rate"] is Int, track["channels"] is Int,
                  track["duration_ms"] is Int, track["offset_ms"] is Int,
                  let bytes = track["bytes"] as? Int, let sha = track["sha256"] as? String else {
                return error(400, "bad_request", "A track is missing a field")
            }
            declared[name] = (bytes, sha)
        }
        if _deleted.contains(id.lowercased()) {
            return error(410, "deleted", "This recording was deleted and cannot be sent again")
        }
        if let existing = _recordings[id] {
            return json(200, ["client_id": id, "status": existing.status, "missing_tracks": existing.missing])
        }
        let recording = Recording(body: body, declared: declared, mode: mode)
        _recordings[id] = recording
        return json(201, ["client_id": id, "status": recording.status, "missing_tracks": recording.missing])
    }

    private func putTrack(id: String, name: String, _ request: Request) -> Data {
        guard var recording = _recordings[id] else { return error(404, "not_found", "No such recording") }
        guard let declared = recording.declared[name] else { return error(404, "not_found", "No such track") }
        let sha = SHA256.hash(data: request.body).map { String(format: "%02x", $0) }.joined()
        guard sha == request.headers["x-content-sha256"]?.lowercased(), sha == declared.sha256.lowercased() else {
            return error(422, "hash_mismatch", "The bytes do not match the hash")
        }
        recording.tracks[name] = request.body
        _recordings[id] = recording
        return json(200, ["name": name, "bytes": request.body.count, "sha256": sha])
    }

    private func complete(id: String) -> Data {
        guard var recording = _recordings[id] else { return error(404, "not_found", "No such recording") }
        let missing = recording.missing
        guard missing.isEmpty else { return json(409, ["confirmed": false, "missing_tracks": missing]) }
        if _goneOnComplete {
            _recordings.removeValue(forKey: id)
            _deleted.insert(id.lowercased())
            return json(200, ["confirmed": true, "status": "done", "gone": true])
        }
        if recording.status == "receiving" { recording.status = "queued" }
        _recordings[id] = recording
        return json(200, ["confirmed": true, "status": recording.status])
    }

    private func forget(_ request: Request) -> Data {
        guard let body = object(request.body), let from = body["from"] as? String, let to = body["to"] as? String,
              let fromDate = MockServer.date(from), let toDate = MockServer.date(to) else {
            return error(400, "bad_request", "from and to must be RFC 3339 times")
        }
        _forgets.append((from, to))
        var changed = 0
        for (id, var recording) in _recordings {
            guard let s = (recording.body["started_at"] as? String).flatMap(MockServer.date),
                  let e = (recording.body["ended_at"] as? String).flatMap(MockServer.date),
                  e > fromDate, s < toDate else { continue }
            recording.forgotten = true
            _recordings[id] = recording
            changed += 1
        }
        return json(200, ["recordings_changed": changed])
    }

    /// The result shape: a point's id is its place, counted from 1.
    private func result(_ id: String, _ recording: Recording) -> [String: Any] {
        var body = view(id, recording)
        body["lines"] = recording.lines
        var used: [Int] = []
        body["points"] = recording.points.enumerated().map { place, point -> [String: Any] in
            var out = point
            let company = recording.pointCompanies[place]
            out["id"] = place + 1
            out["company_id"] = company.map { $0 as Any } ?? NSNull()
            out["company"] = company.flatMap { _companies[$0] }.map { $0 as Any } ?? NSNull()
            out["company_manual"] = company != nil
            if let company, !used.contains(company) { used.append(company) }
            return out
        }
        body["companies"] = used.sorted().map { ["id": $0, "name": _companies[$0] ?? ""] as [String: Any] }
        body["speakers"] = recording.speakers
        return body
    }

    private func view(_ id: String, _ recording: Recording) -> [String: Any] {
        ["client_id": id, "status": recording.status, "mode": recording.mode,
         "title": recording.title.map { $0 as Any } ?? NSNull(), "error": NSNull(),
         "reason": recording.reason.map { $0 as Any } ?? NSNull()]
    }

    private static func date(_ string: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: string) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: string)
    }

    private func object(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private func error(_ status: Int, _ code: String, _ message: String) -> Data {
        json(status, ["error": ["code": code, "message": message]])
    }

    private func json(_ status: Int, _ object: [String: Any]) -> Data {
        let body = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
        return raw(status, body, contentType: "application/json")
    }

    private func raw(_ status: Int, _ body: Data, contentType: String?) -> Data {
        var head = "HTTP/1.1 \(status) \(HTTPURLResponse.localizedString(forStatusCode: status))\r\n"
        if let contentType { head += "Content-Type: \(contentType)\r\n" }
        head += "Content-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        return Data(head.utf8) + body
    }
}
