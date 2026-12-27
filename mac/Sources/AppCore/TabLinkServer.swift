// SPDX-License-Identifier: LicenseRef-Akroa
import Foundation
import Network

/// Listens on this Mac only for the browser extension, and passes what it
/// sends to the app. One WebSocket per extension page, at most one of them
/// feeding sound at a time.
///
/// It never listens on the network: the port is bound to 127.0.0.1, a
/// connection must come from an extension page, and nothing is heard before
/// the pairing code.
public final class TabLinkServer: @unchecked Sendable {
    public struct Handlers: Sendable {
        /// Whether the app is recording, and in which mode.
        public var state: @Sendable () -> (recording: Bool, mode: RecordingMode)
        /// The extension asks to record a tab. Call `reply` once, from any thread.
        public var start: @Sendable (TabService, RecordingMode?, @escaping @Sendable (Result<RecordingMode, TabRefusalError>) -> Void) -> Void
        public var audio: @Sendable ([Float], Double) -> Void
        public var setMode: @Sendable (RecordingMode) -> Void
        /// The recording must end. `lost` is true when the tab or the browser went away.
        public var stop: @Sendable (_ lost: Bool) -> Void
        /// How many paired extension pages are connected.
        public var connected: @Sendable (Int) -> Void

        public init(state: @escaping @Sendable () -> (recording: Bool, mode: RecordingMode),
                    start: @escaping @Sendable (TabService, RecordingMode?, @escaping @Sendable (Result<RecordingMode, TabRefusalError>) -> Void) -> Void,
                    audio: @escaping @Sendable ([Float], Double) -> Void,
                    setMode: @escaping @Sendable (RecordingMode) -> Void,
                    stop: @escaping @Sendable (Bool) -> Void,
                    connected: @escaping @Sendable (Int) -> Void) {
            self.state = state
            self.start = start
            self.audio = audio
            self.setMode = setMode
            self.stop = stop
            self.connected = connected
        }
    }

    public struct TabRefusalError: Error, Sendable {
        public let why: TabRefusal
        public init(_ why: TabRefusal) { self.why = why }
    }

    /// The port the extension looks for. Chosen from the range no service registers.
    public static let defaultPort: UInt16 = 49_517

    private final class Client {
        let connection: NWConnection
        var peer: TabLinkPeer
        init(connection: NWConnection, peer: TabLinkPeer) {
            self.connection = connection
            self.peer = peer
        }
    }

    private let queue = DispatchQueue(label: "tab.link")
    private let port: UInt16
    private let code: String
    private let handlers: Handlers
    private var listener: NWListener?
    /// The page whose recording just ended and has not heard what became of it.
    private var lastFeeder: ObjectIdentifier?
    private var clients: [ObjectIdentifier: Client] = [:]
    /// The connection whose tab is being recorded.
    private var feeder: ObjectIdentifier?

    public init(port: UInt16 = TabLinkServer.defaultPort, code: String, handlers: Handlers) {
        self.port = port
        self.code = code
        self.handlers = handlers
    }

    /// Starts listening. `ready` is called with nil once the port is open, or
    /// with the reason it could not be.
    public func start(ready: @escaping @Sendable (String?) -> Void) {
        queue.async { [self] in
            let socket = NWProtocolWebSocket.Options()
            socket.autoReplyPing = true
            socket.maximumMessageSize = 1 << 20
            socket.setClientRequestHandler(queue) { _, headers in
                let origin = headers.first { $0.name.lowercased() == "origin" }?.value
                return NWProtocolWebSocket.Response(status: TabLinkPeer.originAllowed(origin) ? .accept : .reject, subprotocol: nil)
            }
            let parameters = NWParameters.tcp
            parameters.defaultProtocolStack.applicationProtocols.insert(socket, at: 0)
            parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port) ?? .any)
            parameters.acceptLocalOnly = true
            parameters.allowLocalEndpointReuse = true
            do {
                let listener = try NWListener(using: parameters)
                listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
                listener.stateUpdateHandler = { state in
                    switch state {
                    case .ready: ready(nil)
                    case .failed(let error): ready(error.localizedDescription)
                    default: break
                    }
                }
                listener.start(queue: queue)
                self.listener = listener
            } catch {
                ready(error.localizedDescription)
            }
        }
    }

    /// Stops listening and drops every connection. A recording that depended
    /// on one is not ended from here: the caller decides.
    public func stop() {
        queue.sync {
            listener?.cancel()
            listener = nil
            feeder = nil
            for client in clients.values { client.connection.cancel() }
            clients = [:]
        }
    }

    /// Tells the extension whose recording just ended what became of it. Said
    /// once: a part closed in the middle of a meeting has nobody to tell.
    public func recordingResult(kept: Bool, seconds: Double? = nil, minimum: Int? = nil) {
        queue.async { [self] in
            guard let id = lastFeeder else { return }
            lastFeeder = nil
            guard let client = clients[id] else { return }
            send(TabLinkPeer.result(kept: kept, seconds: seconds, minimum: minimum), to: client.connection)
        }
    }

    /// The app ended the recording: tell the extension to let go of the tab.
    public func recordingEnded() {
        queue.async { [self] in
            guard let id = feeder, let client = clients[id] else { return }
            feeder = nil
            lastFeeder = id
            run(client.peer.recordingEnded(), for: client)
        }
    }

    /// The app changed the mode of the running recording.
    public func modeChanged(_ mode: RecordingMode) {
        queue.async { [self] in
            guard let id = feeder, let client = clients[id] else { return }
            run(client.peer.modeChanged(mode), for: client)
        }
    }

    // MARK: connections, on `queue`

    private func accept(_ connection: NWConnection) {
        let client = Client(connection: connection, peer: TabLinkPeer(code: code))
        let id = ObjectIdentifier(client)
        clients[id] = client
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.drop(id)
            default: break
            }
        }
        connection.start(queue: queue)
        receive(client)
    }

    private func receive(_ client: Client) {
        client.connection.receiveMessage { [weak self] data, context, _, error in
            guard let self else { return }
            let id = ObjectIdentifier(client)
            guard error == nil, self.clients[id] != nil,
                  let meta = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata else {
                self.drop(id)
                return
            }
            switch meta.opcode {
            case .text:
                let now = self.handlers.state()
                let was = client.peer.state
                let text = String(decoding: data ?? Data(), as: UTF8.self)
                self.run(client.peer.text(text, recording: now.recording, mode: now.mode), for: client)
                if was == .new, client.peer.state == .ready { self.reportConnected() }
            case .binary:
                self.run(client.peer.binary(data ?? Data()), for: client)
            case .close:
                self.drop(id)
                return
            default:
                break
            }
            if self.clients[id] != nil { self.receive(client) }
        }
    }

    private func run(_ actions: [TabLinkPeer.Action], for client: Client) {
        let id = ObjectIdentifier(client)
        for action in actions {
            switch action {
            case .send(let text):
                send(text, to: client.connection)
            case .close:
                // Let the refusal leave before the connection goes.
                queue.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.drop(id) }
            case .start(let service, let mode):
                guard feeder == nil else {
                    run(client.peer.refuse(.busy), for: client)
                    continue
                }
                feeder = id
                lastFeeder = nil
                handlers.start(service, mode) { [weak self] result in
                    self?.queue.async {
                        guard let self, self.feeder == id, let client = self.clients[id] else {
                            // The tab went away while the recording was starting.
                            if case .success = result { self?.handlers.stop(true) }
                            return
                        }
                        switch result {
                        case .success(let mode):
                            self.run(client.peer.accept(mode: mode), for: client)
                        case .failure(let error):
                            self.feeder = nil
                            self.run(client.peer.refuse(error.why), for: client)
                        }
                    }
                }
            case .audio(let samples, let rate):
                if feeder == id { handlers.audio(samples, rate) }
            case .setMode(let mode):
                if feeder == id { handlers.setMode(mode) }
            case .stop:
                if feeder == id {
                    feeder = nil
                    lastFeeder = id
                    handlers.stop(false)
                }
            }
        }
    }

    private func send(_ text: String, to connection: NWConnection) {
        let meta = NWProtocolWebSocket.Metadata(opcode: .text)
        let context = NWConnection.ContentContext(identifier: "text", metadata: [meta])
        connection.send(content: Data(text.utf8), contentContext: context, isComplete: true, completion: .idempotent)
    }

    private func drop(_ id: ObjectIdentifier) {
        guard let client = clients.removeValue(forKey: id) else { return }
        let paired = client.peer.state != .new && client.peer.state != .closed
        let depended = client.peer.closed()
        client.connection.cancel()
        if feeder == id {
            feeder = nil
            if depended { handlers.stop(true) }
        }
        if paired { reportConnected() }
    }

    private func reportConnected() {
        handlers.connected(clients.values.filter { $0.peer.state != .new && $0.peer.state != .closed }.count)
    }
}
