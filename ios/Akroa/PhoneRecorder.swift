// SPDX-License-Identifier: LicenseRef-Akroa
import AppCore
import AVFoundation
import CallKit
import Foundation

/// Records the microphone to AAC files, the same files the Mac app writes.
///
/// One press starts a session. A session is one recording, or several when a
/// long silence splits it: after five quiet minutes the recording is closed a
/// little after the last sound, and the next sound opens a new one linked to
/// it. Nothing here starts by itself, and a call or another app taking the
/// microphone ends the session for good.
final class PhoneRecorder {
    enum State: Equatable { case idle, recording, waiting }
    enum Stopped: Equatable { case call, micTaken, failed(String) }

    struct Config {
        var mode: RecordingMode = .private
        /// The microphone to ask iOS for, by its id. Nil: the one the iPhone picks.
        var microphone: String?
        var microphoneIsBluetooth = false
        /// A recording that ends its session shorter than this is not kept. 0 keeps all.
        var minimumSeconds: Double = 15
        /// A Private recording is held on the phone when it is finished.
        var holdPrivate = true
        var splitter = SilenceSplitter.Config()
    }

    /// All four are called on the main queue.
    var onState: ((State) -> Void)?
    var onFinished: ((RecordingMeta) -> Void)?
    var onDropped: ((Double) -> Void)?
    var onStopped: ((Stopped) -> Void)?

    private final class Part {
        var meta: RecordingMeta
        let start: Int64
        let writer: TrackWriter
        var hadSound = false
        init(meta: RecordingMeta, start: Int64, writer: TrackWriter) {
            self.meta = meta
            self.start = start
            self.writer = writer
        }
    }

    private let store: RecordingStore
    private let queue = DispatchQueue(label: "phone-recorder")
    private let engine = AVAudioEngine()
    private let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: AudioSpec.sampleRate, channels: 1, interleaved: false)!
    private var converter: AVAudioConverter?
    private var observers: [NSObjectProtocol] = []
    #if DEBUG
    private var tonePosition = 0.0
    #endif

    // Everything below is touched on `queue` only.
    private var config = Config()
    private var running = false
    private var t0 = Date()
    /// Samples taken since the session began, at the track rate.
    private var position: Int64 = 0
    private var part: Part?
    private var lastPartID: UUID?
    private var splitter = SilenceSplitter()
    private var preroll: [Float] = []
    private var state = State.idle

    init(store: RecordingStore) {
        self.store = store
    }

    var isRunning: Bool { queue.sync { running } }

    static var callIsActive: Bool { CXCallObserver().calls.contains { !$0.hasEnded } }

    // MARK: start and stop

    func start(_ config: Config) throws {
        let session = AVAudioSession.sharedInstance()
        // A Bluetooth microphone is let in only when it was chosen. Otherwise a headset that happens
        // to be on would take over with its phone-call sound.
        try session.setCategory(.record, mode: .default, options: config.microphone != nil && config.microphoneIsBluetooth ? [.allowBluetoothHFP] : [])
        // A chosen microphone that is not connected leaves the choice to the iPhone.
        let wanted = config.microphone.flatMap { id in session.availableInputs?.first { $0.uid == id } }
        try? session.setPreferredInput(wanted)
        try session.setActive(true)
        do {
            try openMicrophone()
        } catch {
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            throw error
        }
        queue.sync {
            self.config = config
            running = true
            t0 = Date()
            position = 0
            lastPartID = nil
            preroll = []
            splitter = SilenceSplitter(config: config.splitter)
            openPart(at: 0, linkedTo: nil)
            publish(.recording)
        }
        watch()
    }

    func stop(reason: EndReason = .user) {
        unwatch()
        closeMicrophone()
        queue.sync {
            guard running else { return }
            running = false
            closePart(at: position, reason: reason)
            publish(.idle)
        }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// The mode of the recording being made now, and of the ones that follow in this session.
    func setMode(_ mode: RecordingMode) {
        queue.sync {
            config.mode = mode
            guard let part else { return }
            part.meta.mode = mode
            try? store.save(part.meta)
        }
    }

    /// Removes the last `seconds` of this session from the phone and goes on recording.
    /// Returns the stretch of time that was removed, for the server to forget too.
    func forget(seconds: Double) -> ClosedRange<Date> {
        queue.sync {
            let now = position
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
            preroll = []
            splitter.reset(at: now)
            if running {
                openPart(at: now, linkedTo: link)
                publish(.recording)
            }
            return wall(cut)...wall(now)
        }
    }

    // MARK: the microphone

    private func openMicrophone() throws {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0, let converter = AVAudioConverter(from: format, to: target) else {
            throw CoreAudioError(what: "Opening the microphone", status: -1)
        }
        self.converter = converter
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, _ in
            self?.take(buffer, with: converter)
        }
        engine.prepare()
        try engine.start()
    }

    private func closeMicrophone() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        converter = nil
    }

    /// On the audio thread: to mono at the track rate, then on to `queue`.
    private func take(_ buffer: AVAudioPCMBuffer, with converter: AVAudioConverter) {
        let ratio = target.sampleRate / buffer.format.sampleRate
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64) else { return }
        var fed = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if fed {
                status.pointee = .noDataNow
                return nil
            }
            fed = true
            status.pointee = .haveData
            return buffer
        }
        guard error == nil, out.frameLength > 0, let channel = out.floatChannelData?[0] else { return }
        var samples = Array(UnsafeBufferPointer(start: channel, count: Int(out.frameLength)))
        #if DEBUG
        if TestSwitches.tone { TestSwitches.addTone(to: &samples, at: &tonePosition) }
        #endif
        queue.async { [weak self] in self?.ingest(samples) }
    }

    private func ingest(_ samples: [Float]) {
        guard running else { return }
        let start = position
        position += Int64(samples.count)
        let loud = Level.rms(samples) > Level.micThreshold
        switch splitter.feed(position: start, length: Int64(samples.count), loud: loud) {
        case .none:
            break
        case .closePart(let end):
            closePart(at: end, reason: .silence)
            publish(.waiting)
        case .openPart(let from):
            openPart(at: from, linkedTo: lastPartID)
            // The second before the sound that woke it, so the first syllable is whole.
            let kept = min(preroll.count, Int(max(0, start - from)))
            if kept > 0 { try? part?.writer.append(Array(preroll.suffix(kept))) }
            preroll = []
            publish(.recording)
        }
        if let part {
            if loud { part.hadSound = true }
            do {
                try part.writer.append(samples)
            } catch {
                fail("\(error.localizedDescription)")
            }
        } else {
            preroll.append(contentsOf: samples)
            let most = Int(config.splitter.preroll)
            if preroll.count > most { preroll.removeFirst(preroll.count - most) }
        }
    }

    // MARK: recordings, on `queue`

    private func wall(_ position: Int64) -> Date {
        t0.addingTimeInterval(AudioSpec.seconds(position))
    }

    private func openPart(at start: Int64, linkedTo previous: UUID?) {
        var meta = RecordingMeta(startedAt: wall(start), mode: config.mode, source: .room)
        meta.previousClientID = previous
        meta.tracks = [TrackInfo(name: .mic, file: RecordingStore.trackFileName(meta, .mic))]
        do {
            let writer = try TrackWriter(url: store.trackURL(meta, .mic))
            part = Part(meta: meta, start: start, writer: writer)
            try store.save(meta)
        } catch {
            fail("\(error.localizedDescription)")
        }
    }

    /// Closes the current recording so that it ends at `end`.
    private func closePart(at end: Int64, reason: EndReason) {
        guard let part else { return }
        self.part = nil
        do {
            try part.writer.finish()
            let frames = Int((Double(max(0, end - part.start)) / Double(AudioSpec.framesPerPacket)).rounded(.up))
            _ = try ADTS.truncate(part.writer.url, keepingFrames: frames)
        } catch {
            // What was written stays. The next launch repairs a torn end.
        }
        var meta = part.meta
        store.measure(&meta)
        // A recording that never held a sound is not worth keeping.
        guard part.hadSound, meta.track(.mic) != nil else {
            store.delete(part.meta)
            return
        }
        let seconds = AudioSpec.seconds(max(0, end - part.start))
        // Only the recording that ends a session is measured: not a part closed by silence,
        // not one that continues an earlier part, and not what Forget left.
        if config.minimumSeconds > 0, reason != .silence, reason != .forget, meta.previousClientID == nil, seconds < config.minimumSeconds {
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
        DispatchQueue.main.async { [onFinished] in onFinished?(finished) }
    }

    private func discard(_ part: Part) {
        self.part = nil
        part.writer.abandon()
        store.delete(part.meta)
    }

    private func publish(_ new: State) {
        guard new != state else { return }
        state = new
        DispatchQueue.main.async { [onState] in onState?(new) }
    }

    /// The disk or the encoder gave up. What is written stays, and the session ends.
    private func fail(_ message: String) {
        DispatchQueue.main.async { [weak self] in self?.end(.failed(message), reason: .error) }
    }

    // MARK: what ends a session from outside

    private func watch() {
        let center = NotificationCenter.default
        observers = [
            // A call, an alarm, or another app that records: the microphone is no longer ours.
            center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
                guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                      AVAudioSession.InterruptionType(rawValue: raw) == .began else { return }
                self?.end(PhoneRecorder.callIsActive ? .call : .micTaken, reason: .user)
            },
            // The services behind all sound were restarted: nothing is arriving any more.
            center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
                self?.end(.failed("The iPhone's sound service restarted"), reason: .error)
            },
            // Headphones in or out: the microphone changed, so it is opened again and the session goes on.
            center.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
                guard let self, self.isRunning else { return }
                self.engine.inputNode.removeTap(onBus: 0)
                do {
                    try self.openMicrophone()
                } catch {
                    self.end(.failed(error.localizedDescription), reason: .error)
                }
            },
        ]
    }

    private func unwatch() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
    }

    private func end(_ why: Stopped, reason: EndReason) {
        guard isRunning else { return }
        stop(reason: reason)
        onStopped?(why)
    }
}
