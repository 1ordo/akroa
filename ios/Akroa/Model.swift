// SPDX-License-Identifier: LicenseRef-Akroa
import AppCore
import Network
import SwiftUI
import UserNotifications

/// The server in use now. The upload queue reads it from its own thread.
final class ServerBox: @unchecked Sendable {
    private let lock = NSLock()
    private var held: ServerAPI?

    func set(_ config: ServerConfig?) {
        lock.lock()
        // The sound goes up through a session iOS keeps running after the app has left the screen.
        held = config.map { ServerAPI(config: $0, uploader: { try await BackgroundUploads.shared.upload($0, file: $1) }) }
        lock.unlock()
    }

    var api: ServerAPI? {
        lock.lock()
        defer { lock.unlock() }
        return held
    }

    var isSet: Bool { api != nil }
}

/// Everything the screens show, and everything a button does.
@MainActor
final class Model: ObservableObject {
    enum RecState: Equatable { case idle, starting, recording, waiting }

    @Published var settings: AppSettings {
        didSet {
            guard settings != oldValue else { return }
            settings.save()
            if settings.serverURL != oldValue.serverURL { reloadServer() }
        }
    }
    /// Recordings wait for Wi-Fi before they are sent.
    @Published var wifiOnly: Bool { didSet { UserDefaults.standard.set(wifiOnly, forKey: "wifi_only"); kickQueue() } }
    @Published var appLock: Bool { didSet { UserDefaults.standard.set(appLock, forKey: "app_lock") } }

    @Published private(set) var recState = RecState.idle { didSet { showLive() } }
    @Published private(set) var startedAt: Date? { didSet { showLive() } }
    /// The chosen microphone, by the id iOS gives it. Empty: the one the iPhone picks.
    @Published var microphone: String { didSet { UserDefaults.standard.set(microphone, forKey: "mic_id") } }
    /// Its name and kind, kept so the choice can be shown and used while it is not connected.
    @Published private(set) var microphoneName: String
    private var microphoneIsBluetooth: Bool
    private let live = LiveStatus()
    /// The mode of the next recording. Every recording starts as Private.
    @Published private(set) var mode = RecordingMode.private { didSet { showLive() } }
    @Published private(set) var recordings: [RecordingMeta] = []
    @Published private(set) var results: [UUID: ServerAPI.RecordingResult] = [:]
    /// What the server's list says about each recording it holds, whichever device made it.
    @Published private(set) var summaries: [UUID: ServerAPI.RecordingSummary] = [:]
    /// How many recordings the server holds. Nil until it answered.
    @Published private(set) var serverTotal: Int?
    @Published private(set) var loadingServerList = false
    /// The recordings being cut, put back or run again right now.
    @Published private(set) var editing: Set<UUID> = []
    @Published private(set) var companies: [ServerAPI.Company] = []
    @Published private(set) var people: [ServerAPI.Person] = []
    @Published private(set) var found: ServerAPI.Found?
    @Published private(set) var searching = false
    @Published private(set) var uploads = UploadQueue.Summary()
    @Published private(set) var serverSet = false
    @Published private(set) var onWifi = true
    @Published private(set) var micState = Permissions.microphone()
    @Published var notice: String?
    /// An address and a token that came from a setup link or a scanned code. Nothing is saved until Save.
    @Published var pairing: Pairing?
    @Published var showSettings = false
    /// The screens on top of the main one.
    @Published var path: [Route] = []

    let store: RecordingStore
    private let ops: PendingOpsStore
    private let tokens = KeychainTokenStore()
    private let server = ServerBox()
    private let queue: UploadQueue
    private let recorder: PhoneRecorder
    private let network = NWPathMonitor()
    private var queueTimer: Timer?
    private var deciding: Set<UUID> = []
    /// Recordings the server holds that were not made on this phone: another phone's, the Mac's.
    private var elsewhere: [RecordingMeta] = []
    private var serverNext: String?
    /// The recordings whose pages were opened, so their results are asked for wherever they are in the list.
    private var opened: Set<UUID> = []
    private var searchRun = 0
    private var loadingResults = false
    private var background = UIBackgroundTaskIdentifier.invalid

    init() {
        settings = AppSettings.load()
        let defaults = UserDefaults.standard
        wifiOnly = defaults.object(forKey: "wifi_only") as? Bool ?? true
        appLock = defaults.bool(forKey: "app_lock")
        microphone = defaults.string(forKey: "mic_id") ?? ""
        microphoneName = defaults.string(forKey: "mic_name") ?? ""
        microphoneIsBluetooth = defaults.bool(forKey: "mic_bluetooth")

        var paths = AppPaths.standard()
        try? paths.ensure()
        // Recordings are not for iCloud or a computer's backup: they leave the phone only for the owner's server.
        var root = paths.root
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? root.setResourceValues(values)
        paths = AppPaths(root: root)

        let store = RecordingStore(paths: paths)
        self.store = store
        ops = PendingOpsStore(url: paths.pendingOps)
        queue = UploadQueue(store: store, ops: ops, api: { [server] in server.api })
        recorder = PhoneRecorder(store: store)

        // What a kill or an empty battery left behind is kept, and said.
        let recovery = store.recoverUnfinished()
        if !recovery.kept.isEmpty { notice = LN("recovered", recovery.kept.count) + ". " + L("recovered_text") }

        recorder.onState = { [weak self] state in self?.recorderState(state) }
        recorder.onFinished = { [weak self] _ in self?.recordingFinished() }
        recorder.onDropped = { [weak self] seconds in self?.recordingDropped(seconds) }
        recorder.onStopped = { [weak self] why in self?.recordingStopped(why) }
        startQueue()
        refreshRecordings()
        // Uploads iOS carried on while the app was closed report here.
        BackgroundUploads.shared.onWake = { [weak self] done in
            if let self { self.uploadsWoke(done: done) } else { done() }
        }
        BackgroundUploads.shared.attach()
        // The buttons on the lock screen and in the widget.
        live.clearLeftovers()
        RecordingControl.stop = { [weak self] in self?.stop() }
        RecordingControl.start = { [weak self] in self?.start() }
        if RecordingControl.wantsStart {
            RecordingControl.wantsStart = false
            start()
        }
        #if DEBUG
        TestSwitches.apply(to: self)
        #endif
    }

    // MARK: recording

    var isRecording: Bool { recState == .recording || recState == .waiting }

    func toggle() {
        if isRecording { stop() } else { start() }
    }

    func start() {
        guard recState == .idle else { return }
        switch Permissions.microphone() {
        case .granted:
            begin()
        case .denied:
            micState = .denied
            notice = L("onb_mic_denied")
        default:
            Permissions.requestMicrophone { [weak self] allowed in
                Task { @MainActor in
                    guard let self else { return }
                    self.micState = Permissions.microphone()
                    if allowed { self.begin() } else { self.notice = L("onb_mic_denied") }
                }
            }
        }
    }

    private func begin() {
        guard !PhoneRecorder.callIsActive else {
            notice = L("cant_start_call_title") + ". " + L("cant_start_call_text")
            return
        }
        recState = .starting
        notice = nil
        var config = PhoneRecorder.Config()
        config.mode = mode
        config.minimumSeconds = Double(settings.minimumSeconds)
        // With no server, everything stays on the phone anyway, and `holdWhileNoServer` marks it.
        config.holdPrivate = settings.privateStaysHere
        config.microphone = microphone.isEmpty ? nil : microphone
        config.microphoneIsBluetooth = microphoneIsBluetooth
        do {
            try recorder.start(config)
            startedAt = Date()
        } catch {
            recState = .idle
            notice = L("cant_start_mic_title") + ". " + L("cant_start_mic_text")
        }
    }

    func stop() {
        guard isRecording else { return }
        recorder.stop()
        startedAt = nil
        recState = .idle
    }

    /// The lock screen timer and the widget follow the recorder.
    private func showLive() {
        live.show(startedAt: isRecording ? startedAt : nil, mode: mode, hearing: recState != .waiting)
    }

    /// The microphones the iPhone offers now.
    func microphones() -> [Microphone] { Microphone.connected(recording: isRecording) }

    func choose(_ mic: Microphone?) {
        microphone = mic?.id ?? ""
        microphoneName = mic?.name ?? ""
        microphoneIsBluetooth = mic?.bluetooth ?? false
        UserDefaults.standard.set(microphoneName, forKey: "mic_name")
        UserDefaults.standard.set(microphoneIsBluetooth, forKey: "mic_bluetooth")
    }

    /// Before a press it sets the next recording's mode. While recording it changes the one being made.
    func setMode(_ new: RecordingMode) {
        mode = new
        if isRecording { recorder.setMode(new) }
    }

    func forgetLastTenMinutes() {
        let from: Date
        let to: Date
        if isRecording {
            let range = recorder.forget(seconds: Forgetter.window)
            (from, to) = (range.lowerBound, range.upperBound)
        } else if let window = Forgetter.idleWindow(recordings: store.all()) {
            (from, to) = window
        } else {
            notice = L("forget_nothing")
            return
        }
        let plan = Forgetter.plan(recordings: store.all(), from: from, to: to)
        let outcome = Forgetter.apply(plan, store: store, ops: ops, serverSet: server.isSet)
        refreshRecordings()
        notice = L(outcome.removed + outcome.trimmed > 0 || isRecording ? "forget_done" : "forget_nothing")
        kickQueue()
    }

    private func recorderState(_ state: PhoneRecorder.State) {
        switch state {
        case .idle: recState = .idle
        case .recording: recState = .recording
        case .waiting: recState = .waiting
        }
        if state == .idle { startedAt = nil }
    }

    private func recordingFinished() {
        holdWhileNoServer()
        refreshRecordings()
        kickQueue()
    }

    private func recordingDropped(_ seconds: Double) {
        let text = LN("dropped_short", Int(seconds), Int(seconds), settings.minimumSeconds)
        notice = text
        Notify.post(title: L("dropped_title"), body: text)
    }

    private func recordingStopped(_ why: PhoneRecorder.Stopped) {
        startedAt = nil
        recState = .idle
        let (title, body): (String, String)
        switch why {
        case .call: (title, body) = (L("stopped_call_title"), L("stopped_call_text"))
        case .micTaken: (title, body) = (L("stopped_mic_taken_title"), L("stopped_mic_taken_text"))
        case .failed: (title, body) = (L("stopped_error_title"), L("stopped_error_text"))
        }
        notice = title + ". " + body
        Notify.post(title: title, body: body)
    }

    // MARK: the list of recordings

    func refreshRecordings() {
        let mine = store.all().filter { $0.state == .finished }
        let here = Set(mine.map(\.clientID))
        // What this phone made comes first for the same moment, so its own state shows.
        let all = (Array(mine.reversed()) + elsewhere.filter { !here.contains($0.clientID) })
            .sorted { $0.startedAt > $1.startedAt }
        if all != recordings { recordings = all }
    }

    /// True for a recording this phone holds a record of: it made it, and may still have its sound.
    func isHere(_ id: UUID) -> Bool { store.find(id) != nil }

    var moreOnServer: Bool { serverNext != nil }

    /// Asks the server for every recording it holds, a hundred at a time. Without a connection the
    /// list keeps what it had.
    func loadServerList(more: Bool = false) {
        guard !loadingServerList, let api = server.api else { return }
        if more, serverNext == nil { return }
        loadingServerList = true
        let before = more ? serverNext : nil
        Task {
            defer { loadingServerList = false }
            guard let page = try? await api.recordings(before: before, limit: 100) else { return }
            var metas = more ? elsewhere : []
            var known = more ? summaries : [:]
            for row in page.recordings {
                guard let id = row.uuid else { continue }
                known[id] = row
                if let meta = row.meta, !metas.contains(where: { $0.clientID == id }) { metas.append(meta) }
            }
            elsewhere = metas
            summaries = known
            serverNext = page.next
            serverTotal = page.total
            refreshRecordings()
        }
    }

    /// The title the server gave a recording, from its result or from the list.
    func title(_ meta: RecordingMeta) -> String {
        current(meta)?.title ?? summaries[meta.clientID]?.title ?? ""
    }

    /// Where the server says a recording stands, from its result or from the list.
    func serverStatus(_ meta: RecordingMeta) -> String? {
        current(meta)?.status ?? summaries[meta.clientID]?.status
    }

    /// A recording's page was opened: its result is wanted now.
    func opening(_ id: UUID) {
        opened.insert(id)
        loadResults()
    }

    private func forget(_ id: UUID) {
        elsewhere.removeAll { $0.clientID == id }
        summaries[id] = nil
        results[id] = nil
        opened.remove(id)
    }

    /// With no server set, what is waiting stays on this phone until its owner sends it.
    private func holdWhileNoServer() {
        guard !server.isSet else { return }
        if Hold.holdWaiting(in: store) > 0 { refreshRecordings() }
    }

    /// Changes the mode of a finished recording, here and on the server.
    func setRecordingMode(_ id: UUID, _ new: RecordingMode) {
        guard let index = recordings.firstIndex(where: { $0.clientID == id }), recordings[index].mode != new else { return }
        recordings[index].mode = new
        guard isHere(id) else {
            // Made on another device: there is no record here to change, the server is told at once.
            guard let api = server.api else { return }
            if let at = elsewhere.firstIndex(where: { $0.clientID == id }) { elsewhere[at].mode = new }
            results[id] = nil
            Task {
                do {
                    _ = try await api.setMode(clientID: id, mode: new)
                } catch {
                    notice = L("ask_refused", (error as? ServerError)?.message ?? error.localizedDescription)
                }
                loadServerList()
                loadResults()
            }
            return
        }
        Task {
            await queue.setMode(id, new, privateStaysHere: settings.privateStaysHere)
            refreshRecordings()
            kickQueue(now: true)
            loadResults()
        }
    }

    /// Lets one held recording go to the server.
    func sendHeld(_ id: UUID) {
        guard server.isSet else {
            showSettings = true
            return
        }
        Hold.release(id, in: store)
        refreshRecordings()
        kickQueue(now: true)
    }

    func retryUploads() {
        Task {
            await queue.retryEverything()
            kickQueue(now: true)
        }
    }

    /// Removes a recording from the phone, and from the server when it has it. Works with no connection:
    /// the server is told when it can be reached.
    func delete(_ id: UUID) {
        guard let meta = store.find(id) else {
            // Made on another device: only the server holds it.
            guard server.isSet else { return }
            ops.add(.delete(id))
            forget(id)
            refreshRecordings()
            kickQueue(now: true)
            return
        }
        if server.isSet, meta.upload.phase == .registered || meta.upload.phase == .confirmed {
            ops.add(.delete(id))
        }
        store.delete(meta)
        results[id] = nil
        refreshRecordings()
        kickQueue(now: true)
    }

    func webPage(for id: UUID) -> URL? {
        server.api?.config.baseURL.appendingPathComponent("recordings/\(id.uuidString.lowercased())")
    }

    // MARK: what the server says

    /// What the server last said about a recording, when that is still about the recording as it is held
    /// here. After a switch between Work and Private the old answer is not shown: the server is asked again.
    func current(_ meta: RecordingMeta) -> ServerAPI.RecordingResult? {
        guard let result = results[meta.clientID], result.isAbout(meta.mode) else { return nil }
        return result
    }

    func loadResults() {
        guard !loadingResults, let api = server.api else { return }
        // The newest that this phone made, and any whose page is open. The rest have their row from the list.
        let near = Set(recordings.prefix(30).map(\.clientID))
        let wanted = recordings.filter {
            $0.upload.phase == .confirmed && results[$0.clientID]?.settles($0.mode) != true
                && (opened.contains($0.clientID) || (near.contains($0.clientID) && isHere($0.clientID)))
        }
        guard !wanted.isEmpty else { return }
        loadingResults = true
        Task {
            defer { loadingResults = false }
            for meta in wanted {
                do {
                    let result = try await api.result(clientID: meta.clientID)
                    if results[meta.clientID] != result { results[meta.clientID] = result }
                } catch let error as ServerError where error.status == 404 || error.isDeleted {
                    // Deleted on the web page. The record here goes too.
                    if isHere(meta.clientID) { store.delete(meta) }
                    forget(meta.clientID)
                    refreshRecordings()
                } catch {
                    return
                }
            }
        }
    }

    /// The owner's answer to the server's question. It goes at once and is not queued.
    func decide(_ id: UUID, _ decision: ServerAPI.Decision) {
        guard let api = server.api, !deciding.contains(id) else { return }
        deciding.insert(id)
        Task {
            defer { deciding.remove(id) }
            do {
                try await api.decide(clientID: id, decision)
            } catch let error as ServerError where error.status == 404 || error.isDeleted {
                notice = L("ask_gone")
            } catch let error as ServerError {
                // Refused: what this screen shows may be behind the server, so it is read again.
                notice = L("ask_refused", error.message)
                results[id] = nil
                loadResults()
                return
            } catch {
                notice = L("ask_offline")
                return
            }
            switch decision {
            case .delete:
                if let meta = store.find(id) { store.delete(meta) }
                forget(id)
            case .work:
                await queue.noteMode(id, .work)
                notice = L("ask_done_work")
            case .private:
                await queue.noteMode(id, .private)
                notice = L("ask_done_private")
            case .transcribe:
                await queue.noteMode(id, .private)
                notice = L("ask_done_transcribe")
            }
            results[id] = nil
            refreshRecordings()
            loadServerList()
            loadResults()
        }
    }

    func isDeciding(_ id: UUID) -> Bool { deciding.contains(id) }

    // MARK: changing what the server made of a recording

    private func refused(_ error: Error) {
        notice = L("ask_refused", (error as? ServerError)?.message ?? L("ask_offline"))
    }

    /// One change that answers the new result: a cut, a name, a company.
    private func edit(_ id: UUID, _ change: @escaping (ServerAPI) async throws -> ServerAPI.RecordingResult) {
        guard let api = server.api, !editing.contains(id) else { return }
        editing.insert(id)
        Task {
            defer { editing.remove(id) }
            do {
                results[id] = try await change(api)
            } catch {
                refused(error)
            }
        }
    }

    /// Cuts a run of lines out. The server hides them and keeps the sound.
    func cut(_ id: UUID, from: Int, to: Int) {
        edit(id) { try await $0.cut(clientID: id, fromLine: min(from, to), toLine: max(from, to)) }
    }

    func restoreCut(_ id: UUID, cut: Int) {
        edit(id) { try await $0.restore(clientID: id, cut: cut) }
    }

    func setCompany(_ id: UUID, point: Int? = nil, company: Int?) {
        edit(id) { api in
            if let point { return try await api.setCompany(clientID: id, point: point, company: company) }
            return try await api.setCompany(clientID: id, company: company)
        }
    }

    func setSpeaker(_ id: UUID, label: String, _ change: ServerAPI.SpeakerChange) {
        edit(id) { try await $0.setSpeaker(clientID: id, label: label, change) }
    }

    /// Runs the points, the speakers or the transcript again. The old result is dropped, so the page
    /// asks the server until the new one is there.
    func runAgain(_ id: UUID, _ what: ServerAPI.Again) {
        guard let api = server.api, !editing.contains(id) else { return }
        editing.insert(id)
        Task {
            defer { editing.remove(id) }
            do {
                _ = try await api.again(clientID: id, what)
                results[id] = nil
                loadResults()
            } catch {
                refused(error)
            }
        }
    }

    /// The owner's companies and people, for the menus on a recording's page.
    func loadLists() {
        guard let api = server.api else { return }
        Task {
            if let list = try? await api.companies(), list != companies { companies = list }
            if let list = try? await api.people(), list != people { people = list }
        }
    }

    /// Looks through every recording on the server for these words. An empty box ends the search.
    func search(_ words: String) {
        searchRun += 1
        let run = searchRun
        let words = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty, let api = server.api else {
            found = nil
            searching = false
            return
        }
        searching = true
        Task {
            // Not on every letter: the server is asked when the typing rests.
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard run == searchRun else { return }
            let answer = try? await api.search(words)
            guard run == searchRun else { return }
            // What was found can be opened even when the list has not reached it yet.
            for row in (answer?.recordings ?? []) + (answer?.from ?? []) {
                guard let id = row.uuid, summaries[id] == nil, let meta = row.meta else { continue }
                summaries[id] = row
                elsewhere.append(meta)
            }
            refreshRecordings()
            found = answer ?? ServerAPI.Found()
            searching = false
        }
    }

    // MARK: server and uploads

    var serverAddress: String { settings.serverURL }
    var hasToken: Bool { !(tokens.token() ?? "").isEmpty }

    func setServer(address: String, token: String) {
        // Before a server appears: what was recorded without one stays here.
        holdWhileNoServer()
        if !token.isEmpty { try? tokens.setToken(token) }
        if settings.serverURL != address {
            settings.serverURL = address
        } else {
            reloadServer()
        }
    }

    func removeServer() {
        try? tokens.setToken(nil)
        if settings.serverURL.isEmpty { reloadServer() } else { settings.serverURL = "" }
    }

    /// The Test button. The answer is a line to show and whether it is good news.
    func testServer(address: String, token: String) async -> (ok: Bool, text: String) {
        let secret = token.isEmpty ? (tokens.token() ?? "") : token
        guard let config = ServerConfig(address: address, token: secret) else { return (false, L("set_err_not_address")) }
        let api = ServerAPI(config: config)
        do {
            guard try await api.health().api == 1 else { return (false, L("set_test_wrong")) }
            // The health route answers anyone. This one needs the token.
            _ = try await api.companies()
            return (true, L("set_test_ok"))
        } catch let error as ServerError {
            return (false, L(error.isAuth ? "set_test_unauthorized" : "set_test_wrong"))
        } catch is DecodingError {
            return (false, L("set_test_wrong"))
        } catch {
            return (false, L("set_test_unreachable"))
        }
    }

    private func reloadServer() {
        server.set(ServerConfig(address: settings.serverURL, token: tokens.token() ?? ""))
        serverSet = server.isSet
        holdWhileNoServer()
        results = [:]
        elsewhere = []
        summaries = [:]
        serverNext = nil
        serverTotal = nil
        refreshRecordings()
        Task {
            await queue.retryEverything()
            kickQueue(now: true)
            loadServerList()
            loadResults()
        }
    }

    /// Looks for anything that is due. With "Only on Wi-Fi" on, nothing goes up over mobile data
    /// unless the owner asked for it right now.
    func kickQueue(now: Bool = false) {
        guard onWifi || !wifiOnly || now else { return }
        // An upload that iOS carries on by itself must keep to the same rule after the app is gone.
        BackgroundUploads.shared.mobileDataAllowed = !wifiOnly || now
        Task { await queue.runOnce() }
    }

    /// iOS woke the app because an upload it was carrying ended. The queue confirms it with the
    /// server and hands iOS the next one, then iOS is told the app is done.
    func uploadsWoke(done: @escaping () -> Void) {
        BackgroundUploads.shared.mobileDataAllowed = !wifiOnly
        Task { await queue.runOnce() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: done)
    }

    private func startQueue() {
        server.set(ServerConfig(address: settings.serverURL, token: settings.serverURL.isEmpty ? "" : (tokens.token() ?? "")))
        serverSet = server.isSet
        holdWhileNoServer()
        Task { [weak self] in
            guard let self else { return }
            await queue.setOnChange { [weak self] summary in
                Task { @MainActor in
                    guard let self else { return }
                    self.uploads = summary
                    self.refreshRecordings()
                }
            }
            uploads = await queue.summary()
            kickQueue()
        }
        let timer = Timer(timeInterval: 20, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.kickQueue() }
        }
        RunLoop.main.add(timer, forMode: .common)
        queueTimer = timer
        network.pathUpdateHandler = { [weak self] path in
            let wifi = path.status == .satisfied && !path.isExpensive
            Task { @MainActor in
                guard let self else { return }
                self.onWifi = wifi
                if path.status == .satisfied { self.kickQueue() }
            }
        }
        network.start(queue: DispatchQueue(label: "network-path"))
    }

    // MARK: the app coming and going

    func cameToFront() {
        micState = Permissions.microphone()
        refreshRecordings()
        kickQueue()
        loadServerList()
        loadResults()
    }

    /// A few more seconds after the app leaves the screen, so an upload that was running can finish.
    func wentToBack() {
        guard background == .invalid, uploads.waiting > 0 || uploads.uploading != nil else { return }
        background = UIApplication.shared.beginBackgroundTask { [weak self] in
            Task { @MainActor [weak self] in self?.endBackground() }
        }
        Task {
            await queue.runOnce()
            endBackground()
        }
    }

    private func endBackground() {
        guard background != .invalid else { return }
        UIApplication.shared.endBackgroundTask(background)
        background = .invalid
    }

    /// `akroa://pair?url=...&token=...`, from a link or a scanned code. Also the JSON form of the code.
    func open(_ text: String) -> Bool {
        guard let found = Pairing(text) else { return false }
        pairing = found
        showSettings = true
        return true
    }
}

enum Route: Hashable {
    case recordings
    case recording(UUID)
    /// A recording, opened at one of its lines: from a search.
    case line(UUID, Int)
}

/// The address and token of a server, as its setup page hands them over.
struct Pairing: Equatable, Identifiable {
    let address: String
    let token: String
    var id: String { address + token }

    init?(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let data = text.data(using: .utf8), let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let url = object["url"] as? String, let token = object["token"] as? String, !url.isEmpty, !token.isEmpty {
            (address, self.token) = (url, token)
            return
        }
        guard let parts = URLComponents(string: text), parts.scheme == "akroa", parts.host == "pair",
              let url = parts.queryItems?.first(where: { $0.name == "url" })?.value,
              let token = parts.queryItems?.first(where: { $0.name == "token" })?.value, !url.isEmpty, !token.isEmpty else { return nil }
        (address, self.token) = (url, token)
    }
}

/// Notifications for what happens while the app is not in front: a recording that stopped by itself,
/// or a short one that was not kept.
enum Notify {
    static func ask(_ done: @escaping (Bool) -> Void) {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { allowed, _ in
            DispatchQueue.main.async { done(allowed) }
        }
    }

    static func allowed(_ done: @escaping (Bool) -> Void) {
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            DispatchQueue.main.async { done(settings.authorizationStatus == .authorized) }
        }
    }

    static func post(title: String, body: String) {
        guard UIApplication.shared.applicationState != .active else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }
}
