// SPDX-License-Identifier: LicenseRef-Akroa
// Mac only: the iPhone app records through AVAudioSession, in ios/.
#if os(macOS)
import CoreAudio
import Foundation

/// Something the user must be told while recording.
public enum RecordingWarning: Equatable, Hashable, Sendable {
    case appAudioPermissionMissing
    case appSilent(app: String, seconds: Int)
    case appTapFailed(String)
    case microphoneSilent
    case microphoneFailed(String)
    case tabStalled(String)
    case diskError(String)

    public var message: String {
        switch self {
        case .appAudioPermissionMissing:
            return "Not allowed to hear call apps. Only your microphone is being recorded."
        case .appSilent(let app, let seconds):
            return "No sound from \(app) for \(seconds) s. If people are talking, check the permission."
        case .appTapFailed(let why):
            return "Can't hear the call app: \(why)"
        case .microphoneSilent:
            return "The microphone is sending no sound."
        case .microphoneFailed(let why):
            return "Microphone problem: \(why)"
        case .tabStalled(let name):
            return "Nothing is arriving from the \(name) tab."
        case .diskError(let why):
            return "Can't write the recording: \(why)"
        }
    }
}

/// One press of the button: from start to stop. It may produce several linked
/// recordings when long silences split it.
public final class RecordingSession {
    public struct Config {
        public var mode: RecordingMode
        public var microphoneUID: String?
        public var appList: CallAppList
        /// Cancel the call's sound out of the microphone on call recordings.
        public var cancelEcho = true
        public var splitter = SilenceSplitter.Config()
        /// Seconds of app silence, while the app plays, before warning.
        public var appSilenceWarning: Double = 30
        /// A room recording never opens a tap.
        public var allowAppTrack = true
        /// False leaves the microphone closed and writes silence on its track.
        /// Used by the sound check, which must not record anyone.
        public var recordMicrophone = true
        /// Set when the browser extension hands in the sound of one meeting
        /// tab. No process is tapped then, so nothing else the browser or any
        /// other app plays can get in.
        public var tab: AppRef?
        /// A recording shorter than this many seconds is not kept. 0 keeps all.
        /// Only a recording that ends the session counts: a part closed by a
        /// long silence is the first piece of a longer meeting.
        public var minimumSeconds: Double = 0
        /// A recording that ends as Private is marked held, so the upload
        /// queue never sees it as waiting.
        public var holdPrivate = false

        public init(mode: RecordingMode, microphoneUID: String? = nil, appList: CallAppList = CallAppList()) {
            self.mode = mode
            self.microphoneUID = microphoneUID
            self.appList = appList
        }
    }

    public struct Status: Equatable, Sendable {
        public var startedAt: Date
        public var mode: RecordingMode
        public var source: RecordingSource
        public var apps: [AppRef] = []
        /// False while a long silence has closed the recording and the next sound is awaited.
        public var isWriting = true
        public var warnings: [RecordingWarning] = []
        public var micLevel: Float = -120
        public var appLevel: Float = -120
        public var microphoneName: String?
        public var echoCancelling = false
    }

    /// How far behind real time the mixer works, so late buffers still land.
    private static let latency = AudioSpec.samples(0.25)

    private let queue = DispatchQueue(label: "session.mixer", qos: .userInitiated)
    private let store: RecordingStore
    private var config: Config
    private let onStatus: (Status) -> Void
    private let onFinished: (RecordingMeta) -> Void
    /// Called on the main queue with the length of a recording that was too
    /// short to keep. Set it before `start()`.
    public var onDropped: ((Double) -> Void)?
    /// The host clock. Tests step their own.
    private let clock: () -> Double
    /// False in tests: no devices are opened and sound is fed in by hand.
    private let live: Bool
    private let resolveTargets: (CallAppList) -> TapTargets

    private var mic: MicCapture?
    private var tap: AppAudioTap?
    private var micResampler: MonoResampler?
    private var appResampler: MonoResampler?
    private var micTimeline = SampleTimeline()
    private var appTimeline = SampleTimeline()
    private var echo: EchoCanceller?

    private var t0Host: Double = 0
    private var t0Wall = Date()
    private var processed: Int64 = 0
    private var splitter: SilenceSplitter
    private var timer: DispatchSourceTimer?
    private var processListener: AudioObjectPropertyListenerBlock?
    private var running = false
    private var ticks = 0

    /// Position at which the app track began, nil for a room recording so far.
    private var appTrackStart: Int64?
    private var targets = TapTargets()
    private var playingSince: Double?
    /// When sound last arrived from the browser tab, on the host clock.
    private var lastTabSound: Double = 0
    private var status: Status
    private var lastPartID: UUID?

    private final class Part {
        var meta: RecordingMeta
        let start: Int64
        let micWriter: TrackWriter
        var appWriter: TrackWriter?
        var appStart: Int64?
        var hadSound = false

        init(meta: RecordingMeta, start: Int64, micWriter: TrackWriter) {
            self.meta = meta
            self.start = start
            self.micWriter = micWriter
        }
    }

    private var part: Part?
    private var micPreroll: [Float] = []
    private var appPreroll: [Float] = []
    private var diskError: String?

    public convenience init(config: Config, store: RecordingStore,
                            onStatus: @escaping (Status) -> Void,
                            onFinished: @escaping (RecordingMeta) -> Void) {
        self.init(config: config, store: store, clock: HostClock.now, live: true,
                  resolveTargets: { TapTargets.resolve(list: $0) }, onStatus: onStatus, onFinished: onFinished)
    }

    init(config: Config, store: RecordingStore, clock: @escaping () -> Double, live: Bool,
         resolveTargets: @escaping (CallAppList) -> TapTargets,
         onStatus: @escaping (Status) -> Void,
         onFinished: @escaping (RecordingMeta) -> Void) {
        self.config = config
        self.store = store
        self.clock = clock
        self.live = live
        self.resolveTargets = resolveTargets
        self.onStatus = onStatus
        self.onFinished = onFinished
        self.splitter = SilenceSplitter(config: config.splitter)
        self.status = Status(startedAt: Date(), mode: config.mode, source: .room)
    }

    // MARK: start and stop

    /// Starts capture. Throws when the microphone can't be opened.
    public func start() throws {
        t0Host = clock()
        t0Wall = Date()
        status.startedAt = t0Wall
        running = true

        if live {
            if config.recordMicrophone {
                let mic = MicCapture(deviceUID: config.microphoneUID) { [weak self] samples, rate, stamp in
                    self?.queue.async { self?.ingestMic(samples, rate: rate, stamp: stamp) }
                }
                do {
                    try mic.start()
                } catch {
                    running = false
                    throw error
                }
                self.mic = mic
            }

            if config.allowAppTrack, config.tab == nil {
                tap = AppAudioTap { [weak self] samples, rate, stamp in
                    self?.queue.async { self?.ingestApp(samples, rate: rate, stamp: stamp) }
                }
            }
        }

        queue.sync {
            if let tab = config.tab { beginTabTrack(tab) }
            refreshTargets()
            openPart(at: 0, linkedTo: nil)
            publish()
        }
        guard live else { return }

        // A call app opening mid-recording shows up as a new audio process.
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.refreshTargets() }
        var addr = AudioProcesses.listAddress
        AudioObjectAddPropertyListenerBlock(systemObject, &addr, queue, listener)
        processListener = listener

        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.1, repeating: 0.1)
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
        self.timer = timer
    }

    /// Stops capture and closes the current recording. Returns once the files
    /// are complete on disk.
    public func stop(reason: EndReason = .user) {
        let stopHost = clock()
        timer?.cancel()
        timer = nil
        if let listener = processListener {
            var addr = AudioProcesses.listAddress
            AudioObjectRemovePropertyListenerBlock(systemObject, &addr, queue, listener)
            processListener = nil
        }
        mic?.stop()
        tap?.stop()
        queue.sync {
            guard running else { return }
            running = false
            let end = max(processed, AudioSpec.samples(stopHost - t0Host))
            pump(upTo: end)
            closePart(at: end, reason: reason)
        }
        mic = nil
        tap = nil
    }

    // MARK: changes while recording

    public func setMode(_ mode: RecordingMode) {
        queue.async { [self] in
            config.mode = mode
            status.mode = mode
            if let part {
                part.meta.mode = mode
                save(part)
            }
            publish()
        }
    }

    /// Turns a browser on or off for this recording only.
    public func setBrowser(_ browser: AppRef, on: Bool) {
        queue.async { [self] in
            config.appList.setBrowser(browser, on: on)
            refreshTargets()
        }
    }

    public var appList: CallAppList { queue.sync { config.appList } }

    /// Removes the last `seconds` of sound from this session and carries on in
    /// a new recording. Returns the stretch of time that was removed.
    public func forget(seconds: Double) -> ClosedRange<Date> {
        queue.sync {
            let now = AudioSpec.samples(clock() - t0Host)
            let cut = max(0, now - AudioSpec.samples(seconds))
            var link = lastPartID
            if let part {
                if part.start >= cut {
                    link = part.meta.previousClientID
                    discard(part)
                } else {
                    closePart(at: cut, reason: .forget)
                    link = lastPartID
                }
            }
            // Sound still on its way through the mixer is from before now: drop it.
            let restart = (now / Int64(AudioSpec.blockSize) + 1) * Int64(AudioSpec.blockSize)
            micTimeline.discard(before: restart)
            appTimeline.discard(before: restart)
            micPreroll = []
            appPreroll = []
            processed = max(processed, restart)
            echo?.reset()
            splitter.reset(at: restart)
            if running {
                if appTrackStart != nil { appTrackStart = restart }
                openPart(at: restart, linkedTo: link)
            }
            publish()
            return wall(cut)...wall(now)
        }
    }

    /// Sound of the meeting tab, handed in by the browser extension. It is
    /// stamped as it arrives: the chunk ended now, so it began its own length ago.
    public func feedTab(_ samples: [Float], rate: Double) {
        guard config.tab != nil, !samples.isEmpty, rate > 0 else { return }
        let now = clock()
        let stamp = now - Double(samples.count) / rate
        queue.async { [self] in
            lastTabSound = now
            ingestApp(samples, rate: rate, stamp: stamp)
        }
    }

    // MARK: for tests: feed sound by hand and step time

    func feedMic(_ samples: [Float], rate: Double = AudioSpec.sampleRate, at stamp: Double) {
        queue.sync { ingestMic(samples, rate: rate, stamp: stamp) }
    }

    func feedApp(_ samples: [Float], rate: Double = AudioSpec.sampleRate, at stamp: Double) {
        queue.sync { ingestApp(samples, rate: rate, stamp: stamp) }
    }

    func step() {
        queue.sync { tick() }
    }

    /// Asks the tap to build again, after the permission was granted.
    public func permissionChanged() {
        queue.async { [self] in
            tap?.setProcesses([])
            targets = TapTargets()
            refreshTargets()
        }
    }

    // MARK: audio in, on `queue`

    private func ingestMic(_ samples: [Float], rate: Double, stamp: Double) {
        guard running else { return }
        if micResampler?.inputRate != rate { micResampler = MonoResampler(inputRate: rate) }
        let converted = micResampler?.convert(samples) ?? samples
        micTimeline.place(converted, at: AudioSpec.samples(stamp - t0Host))
    }

    private func ingestApp(_ samples: [Float], rate: Double, stamp: Double) {
        guard running, appTrackStart != nil else { return }
        if appResampler?.inputRate != rate { appResampler = MonoResampler(inputRate: rate) }
        let converted = appResampler?.convert(samples) ?? samples
        appTimeline.place(converted, at: AudioSpec.samples(stamp - t0Host))
    }

    private func tick() {
        guard running else { return }
        ticks += 1
        pump(upTo: AudioSpec.samples(clock() - t0Host) - RecordingSession.latency)
        if ticks % 10 == 0 {
            refreshTargets()
            updateWarnings()
        }
        if ticks % 3 == 0 { publish() }
    }

    /// Processes whole blocks up to `limit`. On the last call it also takes the
    /// final partial block.
    private func pump(upTo limit: Int64) {
        let block = Int64(AudioSpec.blockSize)
        while processed + block <= limit {
            process(position: processed, count: Int(block))
            processed += block
        }
        if !running, limit > processed {
            let rest = Int(limit - processed)
            process(position: processed, count: rest)
            processed = limit
        }
    }

    private func process(position: Int64, count: Int) {
        var micBlock = micTimeline.read(from: position, count: count)
        var appBlock: [Float]?
        if let start = appTrackStart, position + Int64(count) > start {
            appBlock = appTimeline.read(from: position, count: count)
        }
        if let echo, appBlock != nil, count == AudioSpec.blockSize {
            // The reference is read a little ahead of the microphone. The
            // mixer runs 250 ms behind real time, so that sound has arrived.
            let reference = appTimeline.peek(from: position + Int64(EchoCanceller.lookahead), count: count)
            micBlock = echo.process(mic: micBlock, reference: reference)
        }
        let micRMS = Level.rms(micBlock)
        let appRMS = appBlock.map(Level.rms) ?? 0
        status.micLevel = max(Level.decibels(micRMS), status.micLevel - 1.5)
        status.appLevel = max(Level.decibels(appRMS), status.appLevel - 1.5)
        let loud = micRMS > Level.micThreshold || appRMS > Level.appThreshold

        switch splitter.feed(position: position, length: Int64(count), loud: loud) {
        case .none:
            break
        case .closePart(let end):
            closePart(at: end, reason: .silence)
        case .openPart(let start):
            openPart(at: start, linkedTo: lastPartID)
            // Sound from just before the block that woke the recorder.
            let keep = Int(position - start)
            write(mic: padded(micPreroll, to: keep), app: appBlock == nil ? nil : padded(appPreroll, to: keep), at: start)
        }

        if let part {
            if loud { part.hadSound = true }
            write(mic: micBlock, app: appBlock, at: position)
        } else {
            let limit = Int(config.splitter.preroll)
            micPreroll = Array((micPreroll + micBlock).suffix(limit))
            appPreroll = Array((appPreroll + (appBlock ?? [Float](repeating: 0, count: count))).suffix(limit))
        }
    }

    /// The last `count` samples, with silence in front when there are fewer.
    private func padded(_ samples: [Float], to count: Int) -> [Float] {
        let tail = Array(samples.suffix(count))
        return [Float](repeating: 0, count: count - tail.count) + tail
    }

    // MARK: parts, on `queue`

    private func wall(_ position: Int64) -> Date {
        t0Wall.addingTimeInterval(AudioSpec.seconds(position))
    }

    private func openPart(at start: Int64, linkedTo previous: UUID?) {
        var meta = RecordingMeta(startedAt: wall(start), mode: config.mode, source: appTrackStart == nil ? .room : .call)
        meta.previousClientID = previous
        meta.apps = config.tab.map { [$0] } ?? targets.apps
        meta.tracks = [TrackInfo(name: .mic, file: RecordingStore.trackFileName(meta, .mic))]
        do {
            let writer = try TrackWriter(url: store.trackURL(meta, .mic))
            let new = Part(meta: meta, start: start, micWriter: writer)
            part = new
            if appTrackStart != nil { addAppTrack(to: new, at: start) }
            save(new)
            micPreroll = []
            appPreroll = []
            status.isWriting = true
        } catch {
            diskError = error.localizedDescription
        }
    }

    private func addAppTrack(to part: Part, at position: Int64) {
        guard part.appWriter == nil else { return }
        let start = max(position, part.start)
        let offset = Int64((AudioSpec.seconds(start - part.start) * 1000).rounded())
        let track = TrackInfo(name: .app, file: RecordingStore.trackFileName(part.meta, .app), offsetMs: offset)
        do {
            part.appWriter = try TrackWriter(url: store.folder.appendingPathComponent(track.file))
            part.appStart = start
            part.meta.tracks.append(track)
            part.meta.source = .call
        } catch {
            diskError = error.localizedDescription
        }
    }

    private func write(mic: [Float], app: [Float]?, at position: Int64) {
        guard let part else { return }
        do {
            try part.micWriter.append(mic)
            if let app, let start = appTrackStart {
                if part.appWriter == nil { addAppTrack(to: part, at: max(start, position)); save(part) }
                if let writer = part.appWriter, let appStart = part.appStart {
                    // Skip the samples of this block from before the track began.
                    let skip = Int(max(0, min(Int64(app.count), appStart - position)))
                    try writer.append(skip == 0 ? app : Array(app.dropFirst(skip)))
                }
            }
        } catch {
            diskError = error.localizedDescription
        }
    }

    private func save(_ part: Part) {
        do {
            try store.save(part.meta)
        } catch {
            diskError = error.localizedDescription
        }
    }

    /// Closes the current recording so that it ends at `end`.
    private func closePart(at end: Int64, reason: EndReason) {
        guard let part else { return }
        self.part = nil
        status.isWriting = false
        do {
            try part.micWriter.finish()
            try part.appWriter?.finish()
            let packet = Double(AudioSpec.framesPerPacket)
            let micFrames = Int((Double(max(0, end - part.start)) / packet).rounded(.up))
            try ADTS.truncate(part.micWriter.url, keepingFrames: micFrames)
            if let writer = part.appWriter, let appStart = part.appStart {
                let appFrames = Int((Double(max(0, end - appStart)) / packet).rounded(.up))
                try ADTS.truncate(writer.url, keepingFrames: appFrames)
            }
        } catch {
            diskError = error.localizedDescription
        }
        var meta = part.meta
        store.measure(&meta)
        // A recording that never held a sound is not worth keeping.
        guard part.hadSound, meta.track(.mic) != nil || meta.track(.app) != nil else {
            store.delete(part.meta)
            return
        }
        let seconds = AudioSpec.seconds(max(0, end - part.start))
        if config.minimumSeconds > 0, reason != .silence, part.meta.previousClientID == nil, seconds < config.minimumSeconds {
            store.delete(part.meta)
            DispatchQueue.main.async { [onDropped] in onDropped?(seconds) }
            return
        }
        if config.holdPrivate, meta.mode == .private {
            meta.upload.held = true
            meta.upload.heldWhy = .privateMode
        }
        meta.endedAt = wall(max(end, part.start))
        meta.state = .finished
        meta.endReason = reason
        try? store.save(meta)
        lastPartID = meta.clientID
        let finished = meta
        DispatchQueue.main.async { [onFinished] in onFinished(finished) }
    }

    private func discard(_ part: Part) {
        self.part = nil
        part.micWriter.abandon()
        part.appWriter?.abandon()
        store.delete(part.meta)
    }

    // MARK: apps and warnings, on `queue`

    /// The app track of a tab recording starts with the recording and has one
    /// source, named after the meeting site.
    private func beginTabTrack(_ tab: AppRef) {
        appTrackStart = 0
        lastTabSound = t0Host
        status.source = .call
        status.apps = [tab]
        if config.cancelEcho {
            echo = EchoCanceller()
            status.echoCancelling = EchoCanceller.isImplemented
        }
    }

    private func refreshTargets() {
        guard running, config.allowAppTrack, config.tab == nil else { return }
        let new = resolveTargets(config.appList)
        let changed = new != targets
        targets = new
        tap?.setProcesses(new.objects)
        if !new.apps.isEmpty, appTrackStart == nil {
            // First call app of the session: the app track starts here.
            appTrackStart = max(processed, 0)
            status.source = .call
            if config.cancelEcho {
                echo = EchoCanceller()
                status.echoCancelling = EchoCanceller.isImplemented
            }
        }
        if let part {
            var apps = part.meta.apps
            for app in new.apps where !apps.contains(app) { apps.append(app) }
            if apps != part.meta.apps || (appTrackStart != nil && part.meta.source == .room) {
                part.meta.apps = apps
                if appTrackStart != nil { part.meta.source = .call }
                save(part)
            }
        }
        status.apps = new.apps
        if changed { publish() }
    }

    private func updateWarnings() {
        var warnings: [RecordingWarning] = []
        let now = clock()
        if let error = diskError { warnings.append(.diskError(error)) }

        if let mic {
            let health = mic.health
            if let error = health.lastError {
                warnings.append(.microphoneFailed(error))
            } else if now - t0Host > 5, now - max(health.lastSignal, t0Host) > 10 {
                warnings.append(.microphoneSilent)
            }
            status.microphoneName = health.deviceName
        }

        if appTrackStart != nil, let tap {
            let health = tap.health
            if Permissions.appAudio() == .denied {
                warnings.append(.appAudioPermissionMissing)
            } else if let error = health.lastError, !targets.objects.isEmpty {
                warnings.append(.appTapFailed(error))
            }
            if targets.playing.isEmpty {
                playingSince = nil
            } else {
                if playingSince == nil { playingSince = now }
                let quiet = now - max(health.lastSignal, playingSince ?? now)
                if quiet >= config.appSilenceWarning, !warnings.contains(.appAudioPermissionMissing) {
                    let names = targets.playing.map(\.name).joined(separator: ", ")
                    // Rounded down to ten seconds so the line does not flicker.
                    warnings.append(.appSilent(app: names, seconds: Int(quiet / 10) * 10))
                }
            }
        }
        if let tab = config.tab, now - lastTabSound > 5 {
            warnings.append(.tabStalled(tab.name))
        }
        if warnings != status.warnings {
            status.warnings = warnings
            publish()
        }
    }

    private func publish() {
        let snapshot = status
        DispatchQueue.main.async { [onStatus] in onStatus(snapshot) }
    }
}
#endif
