// SPDX-License-Identifier: LicenseRef-Akroa
import AppCore
import AppKit
import Combine
import Foundation
import Network
import ServiceManagement

/// The server the queue should talk to right now. Read from any thread.
final class ServerBox: @unchecked Sendable {
    private let lock = NSLock()
    private var config: ServerConfig?

    func set(_ new: ServerConfig?) {
        lock.lock()
        config = new
        lock.unlock()
    }

    var api: ServerAPI? {
        lock.lock()
        defer { lock.unlock() }
        return config.map { ServerAPI(config: $0) }
    }

    var isSet: Bool {
        lock.lock()
        defer { lock.unlock() }
        return config != nil
    }
}

/// What the browser link needs to know from its own thread: whether the app is
/// recording, in which mode, and where a tab's sound goes.
final class TabFeed: @unchecked Sendable {
    private let lock = NSLock()
    private var session: RecordingSession?
    private var recording = false
    private var mode = RecordingMode.work

    func set(recording: Bool, mode: RecordingMode) {
        lock.lock()
        self.recording = recording
        self.mode = mode
        lock.unlock()
    }

    func set(session: RecordingSession?) {
        lock.lock()
        self.session = session
        lock.unlock()
    }

    var state: (recording: Bool, mode: RecordingMode) {
        lock.lock()
        defer { lock.unlock() }
        return (recording, mode)
    }

    func feed(_ samples: [Float], rate: Double) {
        lock.lock()
        let target = session
        lock.unlock()
        target?.feedTab(samples, rate: rate)
    }
}

/// The app's state, on the main thread. The menu, the pill and Settings all
/// read from here.
@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var isRecording = false {
        didSet { tabFeed.set(recording: isRecording, mode: mode) }
    }
    @Published private(set) var startedAt: Date?
    @Published private(set) var status: RecordingSession.Status?
    /// The mode next to the button: for the next recording, or the one running.
    @Published private(set) var mode: RecordingMode {
        didSet { tabFeed.set(recording: isRecording, mode: mode) }
    }
    /// Lines that stay in the menu until dismissed, newest first.
    @Published private(set) var notices: [String] = []
    @Published private(set) var lastRecording: RecordingMeta?
    /// Every finished recording this Mac still has a record of, newest first.
    @Published private(set) var recordings: [RecordingMeta] = []
    /// What the server's list says about each recording: its title, where it stands, what is in it.
    @Published private(set) var summaries: [UUID: ServerAPI.RecordingSummary] = [:]
    /// How many recordings the server holds, once it has said.
    @Published private(set) var serverTotal: Int?
    @Published private(set) var loadingServerList = false
    /// Recordings the server holds that this Mac did not make: from the phone, the browser, another Mac.
    private var elsewhere: [RecordingMeta] = []
    private var serverNext: String?
    /// The recordings that were opened, so their results are asked for wherever they are in the list.
    private var opened: Set<UUID> = []
    /// What the server made of them, kept in memory only.
    @Published private(set) var results: [UUID: ServerAPI.RecordingResult] = [:]
    @Published private(set) var connection = Connection.unknown

    enum Connection: Equatable {
        case none, unknown, connected, failed(String)
    }

    /// The link to the browser extension.
    enum BrowserLink: Equatable {
        case off, starting, waiting, connected, failed(String)
    }
    @Published private(set) var browserLink = BrowserLink.off
    /// The meeting site whose tab the running recording comes from.
    @Published private(set) var tabService: TabService?
    @Published private(set) var browserCode = ""
    @Published private(set) var uploads = UploadQueue.Summary()
    @Published var settings: AppSettings {
        didSet {
            guard settings != oldValue else { return }
            settings.save()
            settingsChanged(from: oldValue)
        }
    }
    /// Browsers turned on for the current recording.
    @Published private(set) var browsersOn: [AppRef] = []
    @Published private(set) var microphonePermission = Permissions.microphone()
    @Published private(set) var appAudioPermission = Permissions.appAudio()
    /// Set when macOS refused the shortcut or the login item.
    @Published private(set) var shortcutProblem: String?
    @Published private(set) var loginProblem: String?

    let store: RecordingStore
    let tokens: TokenStore
    private let ops: PendingOpsStore
    private let server = ServerBox()
    private let queue: UploadQueue
    private var session: RecordingSession?
    private let tabFeed = TabFeed()
    private var sampleBrowser = false
    private var tabServer: TabLinkServer?
    /// True once the user picked a mode by hand for the next recording.
    private var modePicked = false
    private var workspaceObservers: [NSObjectProtocol] = []
    private var queueTimer: Timer?
    private let hotkey = Hotkey()
    private let pathMonitor = NWPathMonitor()

    init() {
        let loaded = AppSettings.load()
        settings = loaded
        store = RecordingStore(paths: .standard())
        tokens = KeychainTokenStore()
        ops = PendingOpsStore(url: store.paths.pendingOps)
        mode = loaded.roomMode
        let box = server
        queue = UploadQueue(store: store, ops: ops, api: { box.api })

        // A recording still marked as running means the app did not stop
        // cleanly last time. Keep what is on disk and say so.
        let recovery = store.recoverUnfinished()
        for meta in recovery.kept {
            let length = StatusItemController.clock(Double(meta.tracks.map { $0.offsetMs + $0.durationMs }.max() ?? 0) / 1000)
            addNotice("Kept a recording from \(AppModel.time(meta.startedAt)) (\(length)) that was cut off when the app quit unexpectedly.")
        }
        refreshRecordings()

        refreshPredictedMode()
        watchWorkspace()
        startQueue()
        hotkey.action = { [weak self] in
            Task { @MainActor in self?.toggle() }
        }
        applyShortcut()
        applyBrowserLink()
    }

    static func time(_ date: Date) -> String {
        date.formatted(date: Calendar.current.isDateInToday(date) ? .omitted : .abbreviated, time: .shortened)
    }

    // MARK: the button

    func toggle() {
        isRecording ? stop(reason: .user) : start()
    }

    func start() {
        begin(tab: nil)
    }

    /// One way in for every recording. `tab` is set when the browser extension
    /// asked, and the call's sound then comes from that tab alone.
    private func begin(tab: TabService?) {
        guard !isRecording else { return }
        switch Permissions.microphone() {
        case .denied:
            addNotice("The microphone is not allowed. Turn it on in System Settings, Privacy & Security, Microphone.")
            NSWorkspace.shared.open(Permissions.microphoneSettingsURL)
            return
        case .notDetermined:
            Permissions.requestMicrophone { [weak self] granted in
                Task { @MainActor in
                    if granted { self?.begin(tab: tab) } else { self?.addNotice("The microphone is not allowed, so nothing was recorded.") }
                }
            }
            return
        case .granted, .unknown:
            break
        }

        // Show the recording state at once; opening the devices follows.
        if !modePicked { refreshPredictedMode() }
        isRecording = true
        startedAt = Date()
        status = nil
        notices.removeAll { $0 == AppModel.sleepNotice }

        var config = RecordingSession.Config(mode: mode, microphoneUID: settings.microphoneUID, appList: settings.appList)
        config.cancelEcho = settings.cancelEcho
        config.tab = tab?.app
        config.minimumSeconds = Double(settings.minimumSeconds)
        config.holdPrivate = settings.privateStaysHere
        tabService = tab
        let new = RecordingSession(config: config, store: store) { [weak self] status in
            Task { @MainActor in self?.sessionStatus(status) }
        } onFinished: { [weak self] meta in
            Task { @MainActor in self?.recordingFinished(meta) }
        }
        new.onDropped = { [weak self] seconds in
            Task { @MainActor in self?.recordingDropped(seconds) }
        }
        session = new
        tabFeed.set(session: tab == nil ? nil : new)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                try new.start()
                // A tab recording taps no app, so it needs no permission for that.
                if tab == nil, Permissions.appAudio() == .notDetermined {
                    Permissions.requestAppAudio { granted in
                        if granted { new.permissionChanged() }
                        Task { @MainActor in self?.refreshPermissions() }
                    }
                }
            } catch {
                Task { @MainActor in self?.startFailed(error) }
            }
        }
    }

    func stop(reason: EndReason) {
        guard let session = endSession() else { return }
        // Closing the files takes a moment; the button must not wait for it.
        DispatchQueue.global(qos: .userInitiated).async {
            session.stop(reason: reason)
        }
        refreshPredictedMode()
    }

    /// Stops and waits for the files to be complete. For sleep and quit.
    func stopAndWait(reason: EndReason) {
        endSession()?.stop(reason: reason)
    }

    private func endSession() -> RecordingSession? {
        guard isRecording, let session else { return nil }
        isRecording = false
        startedAt = nil
        status = nil
        self.session = nil
        modePicked = false
        browsersOn = []
        releaseTab()
        return session
    }

    private func startFailed(_ error: Error) {
        isRecording = false
        startedAt = nil
        session = nil
        releaseTab()
        addNotice("Recording could not start: \(error.localizedDescription)")
    }

    // MARK: modes

    func setMode(_ new: RecordingMode) {
        mode = new
        if isRecording {
            session?.setMode(new)
            if tabService != nil { tabServer?.modeChanged(new) }
        } else {
            modePicked = true
        }
    }

    /// Changes the mode of the recording that just ended, here and on the server.
    func setLastRecordingMode(_ new: RecordingMode) {
        guard let last = lastRecording else { return }
        setRecordingMode(last.clientID, new)
    }

    /// Changes the mode of a finished recording, here and on the server.
    func setRecordingMode(_ id: UUID, _ new: RecordingMode) {
        guard let index = recordings.firstIndex(where: { $0.clientID == id }), recordings[index].mode != new else { return }
        recordings[index].mode = new
        if lastRecording?.clientID == id { lastRecording?.mode = new }
        guard isHere(id) else {
            // Made on another device: there is no record here to change, the server is told at once.
            guard let api = server.api else { return }
            if let at = elsewhere.firstIndex(where: { $0.clientID == id }) { elsewhere[at].mode = new }
            results[id] = nil
            Task {
                do {
                    _ = try await api.setMode(clientID: id, mode: new)
                } catch {
                    addNotice("The server did not take that: \(error.localizedDescription)")
                }
                loadServerList()
                loadResults()
            }
            return
        }
        Task {
            await queue.setMode(id, new, privateStaysHere: settings.privateStaysHere)
            refreshRecordings()
            kickQueue()
        }
    }

    // MARK: the list of recordings

    func refreshRecordings() {
        guard !showingSamples else { return }
        let mine = Array(store.all().filter { $0.state == .finished }.reversed())
        let here = Set(mine.map(\.clientID))
        // What this Mac made comes first for the same moment, so its own state shows.
        let all = (mine + elsewhere.filter { !here.contains($0.clientID) }).sorted { $0.startedAt > $1.startedAt }
        if all != recordings { recordings = all }
        lastRecording = mine.first
    }

    /// True for a recording this Mac holds a record of: it made it, and may still have its sound.
    func isHere(_ id: UUID) -> Bool { store.find(id) != nil }

    var moreOnServer: Bool { serverNext != nil }

    /// Asks the server for every recording it holds, a hundred at a time. Without a connection the
    /// list keeps what it had.
    func loadServerList(more: Bool = false) {
        guard !showingSamples, !loadingServerList, let api = server.api else { return }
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
            if known != summaries { summaries = known }
            serverNext = page.next
            serverTotal = page.total
            refreshRecordings()
        }
    }

    /// A recording was opened: its result is wanted now.
    func opening(_ id: UUID?) {
        guard let id, !opened.contains(id) else { return }
        opened.insert(id)
        loadResults()
    }

    private func forget(_ id: UUID) {
        elsewhere.removeAll { $0.clientID == id }
        summaries[id] = nil
        results[id] = nil
        opened.remove(id)
    }

    /// With no server set, what is waiting stays on this Mac until its owner
    /// sends it. Marked here, so that adding a server later does not take it.
    private func holdWhileNoServer() {
        guard !server.isSet else { return }
        if Hold.holdWaiting(in: store) > 0 { refreshRecordings() }
    }

    /// Lets one held recording go to the server.
    func sendHeld(_ id: UUID) {
        guard server.isSet else { return }
        Hold.release(id, in: store)
        refreshRecordings()
        kickQueue()
    }

    /// Brings a sound file in as a finished recording. It starts as Private.
    func importSound(_ url: URL, mode: RecordingMode = .private) async -> UUID? {
        let store = self.store
        let result = await Task.detached(priority: .userInitiated) {
            Result { try SoundImport.importFile(url, mode: mode, into: store) }
        }.value
        switch result {
        case .success(let meta):
            holdWhileNoServer()
            refreshRecordings()
            kickQueue()
            return meta.clientID
        case .failure(let error):
            addNotice(error.localizedDescription)
            return nil
        }
    }

    /// The owner's companies, as the server lists them. Empty until they add one there.
    @Published private(set) var companies: [ServerAPI.Company] = []

    /// Reads the owner's list of companies. A server without companies leaves it empty.
    func loadCompanies() {
        guard !showingSamples, let api = server.api else { return }
        Task {
            if let list = try? await api.companies(), list != companies { companies = list }
        }
    }

    /// Says which company a recording is about, or one of its points when
    /// `point` is given. Nil means no company. The server answers the new result.
    func setCompany(_ id: UUID, point: Int? = nil, company: Int?) {
        guard let api = server.api else { return }
        Task {
            do {
                if let point {
                    results[id] = try await api.setCompany(clientID: id, point: point, company: company)
                } else {
                    results[id] = try await api.setCompany(clientID: id, company: company)
                }
            } catch {
                addNotice("The server did not take that company: \(error.localizedDescription)")
                results[id] = nil
                loadResults()
            }
        }
    }

    /// Recordings whose cut or new run is on its way to the server.
    @Published private(set) var editing: Set<UUID> = []

    /// Cuts a run of lines out of a recording. The server hides them, keeps
    /// the sound, and answers the new result.
    func cut(_ id: UUID, from: Int, to: Int) {
        guard let api = server.api, !editing.contains(id) else { return }
        editing.insert(id)
        Task {
            defer { editing.remove(id) }
            do {
                results[id] = try await api.cut(clientID: id, fromLine: from, toLine: to)
            } catch {
                addNotice("The server did not cut that part: \((error as? ServerError)?.message ?? error.localizedDescription)")
            }
        }
    }

    /// Puts a cut part back.
    func restoreCut(_ id: UUID, cut: Int) {
        guard let api = server.api, !editing.contains(id) else { return }
        editing.insert(id)
        Task {
            defer { editing.remove(id) }
            do {
                results[id] = try await api.restore(clientID: id, cut: cut)
            } catch {
                addNotice("The server did not put that part back: \((error as? ServerError)?.message ?? error.localizedDescription)")
            }
        }
    }

    /// Runs the points, the speakers or the transcript again. The old result
    /// is dropped, so the window asks the server until the new one is there.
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
                addNotice("The server did not run it again: \((error as? ServerError)?.message ?? error.localizedDescription)")
            }
        }
    }

    /// The people the owner keeps on the server, for naming a voice.
    @Published private(set) var people: [ServerAPI.Person] = []
    /// Voices whose change is on its way to the server: "recording id/label".
    @Published private(set) var naming: Set<String> = []

    /// Reads the owner's people. A server that does not tell voices apart leaves it empty.
    func loadPeople() {
        guard !showingSamples, let api = server.api else { return }
        Task {
            if let list = try? await api.people(), list != people { people = list }
        }
    }

    /// Says whose voice one speaker of a recording is, or answers the
    /// server's guess. The server's new result replaces the old one.
    func setSpeaker(_ id: UUID, label: String, _ change: ServerAPI.SpeakerChange) {
        guard let api = server.api else { return }
        let key = "\(id.uuidString)/\(label)"
        naming.insert(key)
        Task {
            defer { naming.remove(key) }
            do {
                results[id] = try await api.setSpeaker(clientID: id, label: label, change)
                loadPeople()
            } catch let error as ServerError where error.status == 409 {
                // The server says why in plain words: too little of the voice,
                // it sounds like two people, or the sound is gone. The name
                // itself may have been kept, so the result is read again.
                addNotice(error.message)
                results[id] = nil
                loadResults()
            } catch {
                addNotice("The server did not take that name: \(error.localizedDescription)")
                results[id] = nil
                loadResults()
            }
        }
    }

    /// Recordings whose answer is on its way to the server.
    @Published private(set) var deciding: Set<UUID> = []

    /// The owner's answer for a recording the server did not process: it is
    /// work, it is Private, transcribe it for me only, or delete it.
    func decide(_ id: UUID, _ decision: ServerAPI.Decision) {
        guard let api = server.api, !deciding.contains(id) else { return }
        deciding.insert(id)
        Task {
            defer { deciding.remove(id) }
            do {
                try await api.decide(clientID: id, decision)
            } catch let error as ServerError where error.status == 404 || error.isDeleted {
                // Already gone on the server: the record here goes too.
            } catch {
                // Refused: what this window shows may be behind the server, so
                // it is read again and the buttons follow what the server holds.
                addNotice("The server did not take that answer: \(error.localizedDescription)")
                results[id] = nil
                loadResults()
                return
            }
            switch decision {
            case .delete:
                if let meta = store.find(id) { store.delete(meta) } else { forget(id) }
            case .work:
                await queue.noteMode(id, .work)
            case .private, .transcribe:
                await queue.noteMode(id, .private)
            }
            results[id] = nil
            refreshRecordings()
            loadResults()
        }
    }

    /// What the server last said about a recording, when that is still about
    /// the recording as it is held here. After a switch between Work and
    /// Private the old answer is not shown: the server is asked again.
    func current(_ meta: RecordingMeta) -> ServerAPI.RecordingResult? {
        guard let result = results[meta.clientID], result.isAbout(meta.mode) else { return nil }
        return result
    }

    private var loadingResults = false

    /// Asks the server about the newest recordings it has confirmed and has
    /// not finished yet. The Recordings window calls this while it is open.
    func loadResults() {
        guard !showingSamples, !loadingResults, let api = server.api else { return }
        // An answer given for the other mode is out of date: switching a
        // recording between Work and Private wakes it on the server.
        // The newest ones this Mac made, and whichever one is open: the rest of the list shows what
        // the server's list said, so a long history is not asked for one recording at a time.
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
                    connection = .connected
                } catch let error as ServerError where error.status == 404 || error.isDeleted {
                    // Deleted on the web page. The contract says the record here goes too.
                    if isHere(meta.clientID) { store.delete(meta) }
                    forget(meta.clientID)
                    refreshRecordings()
                } catch let error as ServerError where error.isAuth {
                    connection = .failed("The server refused the token.")
                    return
                } catch {
                    connection = .failed(error.localizedDescription)
                    return
                }
            }
        }
    }

    /// Asks the server's health route and remembers the answer for the window.
    func checkConnection() {
        guard !showingSamples else { return }
        guard let api = server.api else {
            connection = .none
            return
        }
        Task {
            do {
                _ = try await api.health()
                connection = .connected
            } catch let error as ServerError where error.isAuth {
                connection = .failed("The server refused the token.")
            } catch {
                connection = .failed(error.localizedDescription)
            }
        }
    }

    /// The server's host, for showing where recordings go.
    var serverHost: String? { sampleHost ?? server.api?.config.baseURL.host }
    private var sampleHost: String?
    private var showingSamples = false

    /// The web page of one recording, when a server is set.
    func webPage(for id: UUID) -> URL? {
        server.api?.config.baseURL.appendingPathComponent("recordings/\(id.uuidString.lowercased())")
    }

    /// With no recording running, the mode shown is the one a recording would
    /// start in: a call app is open, or it is a room recording.
    func refreshPredictedMode() {
        guard !isRecording, !modePicked else { return }
        let predicted = callAppsRunning.isEmpty ? settings.roomMode : settings.callMode
        if predicted != mode { mode = predicted }
    }

    var callAppsRunning: [AppRef] {
        settings.appList.runningApps(AudioProcesses.runningApps())
    }

    // MARK: browsers, for one recording

    var runningBrowsers: [AppRef] {
        let ids = Set(AudioProcesses.runningApps().map { $0.bundleID.lowercased() })
        return CallAppList.browsers.filter { ids.contains($0.bundleID.lowercased()) }
    }

    func setBrowser(_ browser: AppRef, on: Bool) {
        guard isRecording else { return }
        browsersOn.removeAll { $0 == browser }
        if on { browsersOn.append(browser) }
        session?.setBrowser(browser, on: on)
    }

    // MARK: forget

    /// What "Forget Last 10 Minutes" would remove right now, for the menu and
    /// the question asked when nothing is recording.
    var forgetDescription: String? {
        if isRecording { return "the last 10 minutes" }
        guard let window = Forgetter.idleWindow(recordings: store.all()) else { return nil }
        return "the 10 minutes up to \(AppModel.time(window.to))"
    }

    /// Removes the last ten minutes of sound. While recording that is the ten
    /// minutes up to now; otherwise the last ten minutes of the latest recording.
    func forgetLastTenMinutes() {
        let from: Date
        let to: Date
        if isRecording, let session {
            let range = session.forget(seconds: Forgetter.window)
            (from, to) = (range.lowerBound, range.upperBound)
        } else if let window = Forgetter.idleWindow(recordings: store.all()) {
            (from, to) = window
        } else {
            return
        }
        let plan = Forgetter.plan(recordings: store.all(), from: from, to: to)
        let outcome = Forgetter.apply(plan, store: store, ops: ops, serverSet: server.isSet)
        refreshRecordings()
        var text = "Forgot \(AppModel.time(from)) to \(AppModel.time(to))."
        if outcome.serverAsked { text += " The server is being told to forget it too." }
        addNotice(text)
        kickQueue()
    }

    // MARK: server and uploads

    func serverToken() -> String { tokens.token() ?? "" }

    /// Saves the server address in settings and the token in the Keychain.
    func setServer(address: String, token: String) {
        // Before a server appears: what was recorded without one stays here.
        holdWhileNoServer()
        do {
            try tokens.setToken(token.isEmpty ? nil : token)
        } catch {
            addNotice("The token could not be saved in the Keychain: \(error.localizedDescription)")
        }
        if settings.serverURL != address {
            settings.serverURL = address // didSet reloads the server
        } else {
            reloadServer()
        }
    }

    private func reloadServer() {
        server.set(ServerConfig(address: settings.serverURL, token: tokens.token() ?? ""))
        holdWhileNoServer()
        results = [:]
        connection = server.isSet ? .unknown : .none
        checkConnection()
        Task {
            await queue.retryEverything()
            kickQueue()
        }
    }

    /// Asks the server's health route, for the Test button in Settings.
    func testServer(address: String, token: String) async -> String {
        guard let config = ServerConfig(address: address, token: token) else {
            return "Enter an address starting with https:// and a token."
        }
        do {
            let health = try await ServerAPI(config: config).health()
            return health.api == 1 ? "Connected. The server speaks API version 1." : "Connected, but the server reports API version \(health.api)."
        } catch {
            return "Could not connect: \(error.localizedDescription)"
        }
    }

    func retryUploads() {
        Task {
            await queue.retryEverything()
            kickQueue()
        }
    }

    func kickQueue() {
        Task { await queue.runOnce() }
    }

    private func startQueue() {
        server.set(ServerConfig(address: settings.serverURL, token: settings.serverURL.isEmpty ? "" : (tokens.token() ?? "")))
        // Synchronously, before the queue's first run.
        holdWhileNoServer()
        connection = server.isSet ? .unknown : .none
        Task {
            await queue.setOnChange { [weak self] summary in
                Task { @MainActor in
                    guard let self, !self.showingSamples else { return }
                    self.uploads = summary
                    self.refreshRecordings()
                }
            }
            if !showingSamples { uploads = await queue.summary() }
            await queue.runOnce()
        }
        // Waits end on their own schedule; this just looks for anything due.
        let timer = Timer(timeInterval: 20, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.kickQueue() }
        }
        RunLoop.main.add(timer, forMode: .common)
        queueTimer = timer
        // Back online: try now, don't sit out the rest of a wait.
        pathMonitor.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor in self?.retryUploadsAfterReconnect() }
        }
        pathMonitor.start(queue: DispatchQueue(label: "network-path"))
    }

    private var lastReconnectKick = Date.distantPast

    private func retryUploadsAfterReconnect() {
        guard uploads.waiting > 0 || uploads.pendingOps > 0, Date().timeIntervalSince(lastReconnectKick) > 5 else { return }
        lastReconnectKick = Date()
        retryUploads()
    }

    /// One line for the menu about what is waiting to go up.
    var uploadLine: String? {
        let waiting = uploads.waiting
        let held = uploads.held
        if !uploads.serverSet {
            let here = waiting + held
            return here == 0 ? "No server set. Recordings stay on this Mac."
                : "\(here) recording\(here == 1 ? "" : "s") on this Mac. No server set."
        }
        if let blocked = uploads.blocked { return blocked }
        if uploads.uploading != nil { return "Uploading…" }
        var parts: [String] = []
        if waiting > 0 { parts.append("\(waiting) waiting to upload") }
        if uploads.failed > 0 { parts.append("\(uploads.failed) refused by the server") }
        if uploads.failedOps > 0 {
            parts.append("\(uploads.failedOps) request\(uploads.failedOps == 1 ? "" : "s") refused by the server")
        }
        if held > 0 { parts.append("\(held) kept on this Mac until you send \(held == 1 ? "it" : "them")") }
        if parts.isEmpty { return "Everything is uploaded" }
        var line = parts.joined(separator: ", ")
        if let error = uploads.lastError { line += ": \(error)" }
        return line
    }

    var uploadNeedsAttention: Bool {
        uploads.serverSet && (uploads.blocked != nil || uploads.failed > 0 || uploads.failedOps > 0)
    }

    // MARK: notices

    static let sleepNotice = "Recording stopped when the Mac slept"

    func addNotice(_ text: String) {
        notices.removeAll { $0 == text }
        notices.insert(text, at: 0)
        if notices.count > 6 { notices.removeLast() }
    }

    func dismissNotices() {
        notices = []
    }

    // MARK: session callbacks

    private func sessionStatus(_ new: RecordingSession.Status) {
        guard isRecording else { return }
        status = new
    }

    /// A recording under the shortest length was not kept. Said once, so a
    /// drop is never silent.
    private func recordingDropped(_ seconds: Double) {
        let was = max(1, Int(seconds.rounded()))
        tabServer?.recordingResult(kept: false, seconds: seconds, minimum: settings.minimumSeconds)
        addNotice("Not kept: that recording was \(was) second\(was == 1 ? "" : "s") long, shorter than \(settings.minimumSeconds).")
    }

    /// Removes a recording that never left this Mac: its sound and its record.
    func deleteHeld(_ id: UUID) {
        guard let meta = store.find(id), meta.upload.isHeld, meta.upload.phase == .pending else { return }
        store.delete(meta)
        refreshRecordings()
        kickQueue()
    }

    private func recordingFinished(_ meta: RecordingMeta) {
        tabServer?.recordingResult(kept: true)
        holdWhileNoServer()
        refreshRecordings()
        kickQueue()
    }

    /// Fills the list with made-up recordings, for the snapshot pictures only.
    func showSamples(_ samples: [RecordingMeta], results sampleResults: [UUID: ServerAPI.RecordingResult], host: Bool,
                     people samplePeople: [ServerAPI.Person] = []) {
        showingSamples = true
        recordings = samples
        results = sampleResults
        var seen: [ServerAPI.Company] = []
        for company in sampleResults.values.flatMap({ $0.companies ?? [] }) where !seen.contains(company) { seen.append(company) }
        companies = host ? seen.sorted { $0.id < $1.id } : []
        people = host ? samplePeople : []
        connection = host ? .connected : .none
        uploads.serverSet = host
        uploads.held = samples.filter { $0.upload.isHeld }.count
        sampleHost = host ? "akroa.example.com" : nil
    }

    /// The Browser page of Settings as it looks with an extension connected,
    /// for the pictures. Nothing listens.
    func showBrowserSample() {
        showingSamples = true
        sampleBrowser = true
        browserCode = "K7M2Q-XH4TP-9WBNC-E3RVD"
        browserLink = .connected
    }

    /// Whether Settings shows the browser link's details.
    var browserLinkShown: Bool { settings.browserLink || sampleBrowser }

    // MARK: system events

    private func watchWorkspace() {
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            workspaceObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.refreshPredictedMode() }
            })
        }
        // The Mac is going to sleep (lid closed, or the Sleep command). End the
        // recording cleanly now, and stay stopped after waking.
        workspaceObservers.append(center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isRecording else { return }
                self.stopAndWait(reason: .sleep)
                self.addNotice(AppModel.sleepNotice)
            }
        })
        workspaceObservers.append(center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.kickQueue() }
        })
    }

    private func settingsChanged(from old: AppSettings) {
        refreshPredictedMode()
        if settings.browserLink != old.browserLink { applyBrowserLink() }
        if settings.serverURL != old.serverURL { reloadServer() }
        if settings.shortcut != old.shortcut { applyShortcut() }
        if settings.launchAtLogin != old.launchAtLogin { applyLaunchAtLogin() }
    }

    // MARK: the browser extension

    /// Starts or stops listening for the extension, to match the setting.
    private func applyBrowserLink() {
        tabServer?.stop()
        tabServer = nil
        guard settings.browserLink else {
            // The tab's sound can no longer arrive, so the recording ends here.
            if tabService != nil { stop(reason: .user) }
            browserLink = .off
            return
        }
        if browserCode.isEmpty { browserCode = TabCode.load(from: store.paths.browserCode) }
        browserLink = .starting
        let feed = tabFeed
        let server = TabLinkServer(code: browserCode, handlers: .init(
            state: { feed.state },
            start: { [weak self] service, mode, reply in
                Task { @MainActor in
                    guard let self else { return reply(.failure(.init(.failed))) }
                    reply(self.startFromTab(service, mode: mode))
                }
            },
            audio: { samples, rate in feed.feed(samples, rate: rate) },
            setMode: { [weak self] mode in
                Task { @MainActor in
                    guard let self, self.tabService != nil, self.mode != mode else { return }
                    self.setMode(mode)
                }
            },
            stop: { [weak self] lost in
                Task { @MainActor in
                    guard let self, self.isRecording, self.tabService != nil else { return }
                    self.stop(reason: .user)
                    if lost { self.addNotice("The meeting tab closed, so the recording ended.") }
                }
            },
            connected: { [weak self] count in
                Task { @MainActor in
                    guard let self, self.tabServer != nil, self.browserLink != .off else { return }
                    if case .failed = self.browserLink { return }
                    self.browserLink = count > 0 ? .connected : .waiting
                }
            }))
        tabServer = server
        server.start { [weak self] problem in
            Task { @MainActor in
                guard let self, self.tabServer === server else { return }
                self.browserLink = problem.map { .failed($0) } ?? .waiting
            }
        }
    }

    /// The extension's Record button, pressed on a meeting tab.
    private func startFromTab(_ service: TabService, mode requested: RecordingMode?) -> Result<RecordingMode, TabLinkServer.TabRefusalError> {
        guard !isRecording else { return .failure(.init(.busy)) }
        switch Permissions.microphone() {
        case .granted, .unknown:
            break
        default:
            addNotice("The browser asked to record, but the microphone is not allowed yet. Press Record here once, allow it, then start again from the browser.")
            return .failure(.init(.microphone))
        }
        mode = requested ?? settings.callMode
        modePicked = true
        begin(tab: service)
        return isRecording ? .success(mode) : .failure(.init(.failed))
    }

    /// The recording is over on this side: the extension lets go of the tab.
    private func releaseTab() {
        tabFeed.set(session: nil)
        guard tabService != nil else { return }
        tabService = nil
        tabServer?.recordingEnded()
    }

    /// A new pairing code. The extension has to be given it again.
    func newBrowserCode() {
        browserCode = TabCode.make()
        TabCode.save(browserCode, to: store.paths.browserCode)
        if settings.browserLink { applyBrowserLink() }
    }

    // MARK: shortcut and login item

    private func applyShortcut() {
        if hotkey.set(settings.shortcut) {
            shortcutProblem = nil
        } else {
            shortcutProblem = "macOS would not accept \(settings.shortcut?.display ?? "that shortcut"). Another app may be using it."
        }
    }

    /// Switches the live shortcut off while Settings is listening for a new one.
    func pauseShortcut(_ paused: Bool) {
        if paused { hotkey.set(nil) } else { applyShortcut() }
    }

    /// Runs only when the switch in Settings is flipped, never at launch.
    private func applyLaunchAtLogin() {
        do {
            if settings.launchAtLogin {
                try SMAppService.mainApp.register()
            } else if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            }
            loginProblem = nil
        } catch {
            loginProblem = "macOS would not change the login item: \(error.localizedDescription)"
        }
    }

    // MARK: permissions

    func refreshPermissions() {
        let mic = Permissions.microphone()
        let app = Permissions.appAudio()
        if mic != microphonePermission { microphonePermission = mic }
        if app != appAudioPermission { appAudioPermission = app }
    }

    func askForMicrophone() {
        if Permissions.microphone() == .denied {
            NSWorkspace.shared.open(Permissions.microphoneSettingsURL)
            return
        }
        Permissions.requestMicrophone { [weak self] _ in
            Task { @MainActor in self?.refreshPermissions() }
        }
    }

    func askForAppAudio() {
        if Permissions.appAudio() == .denied {
            NSWorkspace.shared.open(Permissions.appAudioSettingsURL)
            return
        }
        Permissions.requestAppAudio { [weak self] granted in
            Task { @MainActor in
                self?.refreshPermissions()
                if granted { self?.session?.permissionChanged() }
            }
        }
    }

    // MARK: the call app list

    /// Adds the app at `url` to the list. Returns the reason when it can't.
    func addCallApp(at url: URL) -> String? {
        guard let candidate = CallAppCandidate(appURL: url) else {
            return "\(url.lastPathComponent) is not an app."
        }
        var list = settings.appList
        do {
            try list.add(candidate.app, traits: candidate.traits)
            settings.callApps = list.apps
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func removeCallApp(_ app: AppRef) {
        settings.callApps.removeAll { $0.bundleID == app.bundleID }
    }

    func restoreDefaultCallApps() {
        settings.callApps = CallAppList.defaults
    }

    func openRecordingsFolder() {
        try? store.paths.ensure()
        NSWorkspace.shared.open(store.folder)
    }
}
