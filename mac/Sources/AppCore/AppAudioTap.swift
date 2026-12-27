// SPDX-License-Identifier: LicenseRef-Akroa
// Mac only: the iPhone app records through AVAudioSession, in ios/.
#if os(macOS)
import AVFoundation
import CoreAudio
import Foundation

/// Sound from named processes only, through a Core Audio process tap.
///
/// The tap is always built from an include list (`stereoMixdownOfProcesses`).
/// This file has no code path that creates a tap of the whole system: with no
/// processes to listen to, there is no tap at all.
///
/// Structure adapted from humla's ProcessTap.swift and Recap's ProcessTap.swift
/// (both MIT): a private tap, wrapped in a private aggregate device, read by an
/// IOProc, and rebuilt when the output device or its rate changes.
public final class AppAudioTap {
    public typealias AudioHandler = (_ mono: [Float], _ sampleRate: Double, _ hostSeconds: Double) -> Void

    public struct Health: Sendable {
        /// Host seconds of the latest buffer, 0 if none yet.
        public var lastBuffer: Double = 0
        /// Host seconds of the latest buffer holding a non-zero sample.
        public var lastSignal: Double = 0
        public var isBuilt = false
        public var lastError: String?
    }

    private let audioQueue = DispatchQueue(label: "app-tap.audio", qos: .userInteractive)
    private let control = DispatchQueue(label: "app-tap.control")
    private let onAudio: AudioHandler
    private let name: String

    // `control` only.
    private var tapID = unknownObject
    private var aggregateID = unknownObject
    private var procID: AudioDeviceIOProcID?
    private var tapDescription: CATapDescription?
    private var objects: [AudioObjectID] = []
    private var builtRate: Double = 0
    private var builtChannels: UInt32 = 0
    private var running = false
    private var outputListener: AudioObjectPropertyListenerBlock?
    private var rateListener: AudioObjectPropertyListenerBlock?
    private var poll: DispatchSourceTimer?
    private var failedBuilds = 0

    private let healthLock = NSLock()
    private var _health = Health()

    public var health: Health {
        healthLock.lock()
        defer { healthLock.unlock() }
        return _health
    }

    public init(name: String = TapNaming.prefix, onAudio: @escaping AudioHandler) {
        self.name = name
        self.onAudio = onAudio
    }

    deinit {
        teardown()
    }

    /// Listen to exactly these process objects. An empty list removes the tap.
    public func setProcesses(_ newObjects: [AudioObjectID]) {
        control.async { [self] in
            let sorted = newObjects.sorted()
            guard sorted != objects || (tapID == unknownObject && !sorted.isEmpty) else { return }
            objects = sorted
            running = true
            startWatching()
            if sorted.isEmpty {
                teardown()
                return
            }
            if tapID != unknownObject, let description = tapDescription, update(description, to: sorted) {
                return
            }
            rebuild()
        }
    }

    public func stop() {
        control.sync {
            running = false
            objects = []
            stopWatching()
            teardown()
        }
        // Let a buffer already on its way finish before the caller moves on.
        audioQueue.sync {}
    }

    // MARK: build and teardown, `control` only

    /// Changes the process list of a live tap in place.
    private func update(_ description: CATapDescription, to objects: [AudioObjectID]) -> Bool {
        description.processes = objects
        var ref = Unmanaged.passUnretained(description).toOpaque()
        var addr = propertyAddress(kAudioTapPropertyDescription)
        let status = AudioObjectSetPropertyData(tapID, &addr, 0, nil, UInt32(MemoryLayout<UnsafeMutableRawPointer>.size), &ref)
        return status == noErr
    }

    private func rebuild() {
        teardown()
        guard running, !objects.isEmpty else { return }
        do {
            try build()
            failedBuilds = 0
            setHealth { $0.isBuilt = true; $0.lastError = nil }
        } catch {
            failedBuilds += 1
            teardown()
            setHealth { $0.isBuilt = false; $0.lastError = error.localizedDescription }
        }
    }

    private func build() throws {
        let description = CATapDescription(stereoMixdownOfProcesses: objects)
        description.uuid = UUID()
        description.name = name
        description.isPrivate = true
        description.muteBehavior = .unmuted

        var tap = unknownObject
        var status = AudioHardwareCreateProcessTap(description, &tap)
        guard status == noErr else { throw CoreAudioError(what: "Creating the app tap", status: status) }
        tapID = tap
        tapDescription = description

        guard var asbd = CA.value(tapID, kAudioTapPropertyFormat, initial: AudioStreamBasicDescription()) else {
            throw CoreAudioError(what: "Reading the tap format", status: -1)
        }
        guard let output = CA.defaultDevice(input: false), let outputUID = CA.uid(output) else {
            throw CoreAudioError(what: "Finding the output device", status: -1)
        }
        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: name,
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapDriftCompensationKey: true,
                kAudioSubTapUIDKey: description.uuid.uuidString,
            ]],
        ]
        var device = unknownObject
        status = AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &device)
        guard status == noErr else { throw CoreAudioError(what: "Creating the tap device", status: status) }
        aggregateID = device

        // The aggregate delivers the tap at the output device's rate, which the
        // tap's own format does not report (a headset in call mode runs slower).
        guard let rate = CA.nominalRate(aggregateID) else {
            throw CoreAudioError(what: "Reading the tap device rate", status: -1)
        }
        asbd.mSampleRate = rate
        builtRate = rate
        builtChannels = asbd.mChannelsPerFrame
        let extractor = MonoExtractor(format: asbd)
        guard extractor.isSupported else { throw CoreAudioError(what: "Using the tap format", status: -1) }
        let interleaved = asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0
        let tapBuffers = interleaved ? 1 : Int(asbd.mChannelsPerFrame)

        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.rebuildIfRunning() }
        var rateAddr = propertyAddress(kAudioDevicePropertyNominalSampleRate)
        AudioObjectAddPropertyListenerBlock(aggregateID, &rateAddr, control, listener)
        rateListener = listener

        var proc: AudioDeviceIOProcID?
        status = AudioDeviceCreateIOProcIDWithBlock(&proc, aggregateID, audioQueue) { [weak self] _, input, inputTime, _, _ in
            guard let self else { return }
            let all = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
            // The aggregate lists its sub-device's input streams before the tap's.
            guard all.count >= tapBuffers else { return }
            let samples = extractor.mono(Array(all.suffix(tapBuffers)))
            guard !samples.isEmpty else { return }
            let now = HostClock.now()
            let stamp = inputTime.pointee.mFlags.contains(.hostTimeValid)
                ? HostClock.seconds(inputTime.pointee.mHostTime) : now
            let signal = MonoExtractor.carriesSignal(samples)
            self.setHealth {
                $0.lastBuffer = now
                if signal { $0.lastSignal = now }
            }
            self.onAudio(samples, rate, stamp)
        }
        guard status == noErr, let proc else { throw CoreAudioError(what: "Creating the tap reader", status: status) }
        procID = proc

        status = AudioDeviceStart(aggregateID, procID)
        guard status == noErr else { throw CoreAudioError(what: "Starting the tap device", status: status) }
    }

    private func teardown() {
        if aggregateID != unknownObject {
            if let listener = rateListener {
                var rateAddr = propertyAddress(kAudioDevicePropertyNominalSampleRate)
                AudioObjectRemovePropertyListenerBlock(aggregateID, &rateAddr, control, listener)
                rateListener = nil
            }
            if let proc = procID {
                AudioDeviceStop(aggregateID, proc)
                AudioDeviceDestroyIOProcID(aggregateID, proc)
            }
            AudioHardwareDestroyAggregateDevice(aggregateID)
        }
        if tapID != unknownObject {
            AudioHardwareDestroyProcessTap(tapID)
        }
        procID = nil
        aggregateID = unknownObject
        tapID = unknownObject
        tapDescription = nil
        setHealth { $0.isBuilt = false }
    }

    private func rebuildIfRunning() {
        control.async { [self] in
            guard running, !objects.isEmpty else { return }
            rebuild()
        }
    }

    // MARK: watching the output device, `control` only

    private func startWatching() {
        guard outputListener == nil else { return }
        // Headphones going in or out change the default output device.
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.rebuildIfRunning() }
        var addr = propertyAddress(kAudioHardwarePropertyDefaultOutputDevice)
        AudioObjectAddPropertyListenerBlock(systemObject, &addr, control, listener)
        outputListener = listener

        // A device can change rate without the default changing (AirPods
        // entering call mode), and a failed build is worth another try.
        let timer = DispatchSource.makeTimerSource(queue: control)
        timer.schedule(deadline: .now() + 2, repeating: 2)
        timer.setEventHandler { [weak self] in
            guard let self, self.running, !self.objects.isEmpty else { return }
            if self.tapID == unknownObject {
                // Back off so a tap that can't be built isn't retried forever at full speed.
                if self.failedBuilds < 5 || Int(HostClock.now()) % 30 < 2 { self.rebuild() }
                return
            }
            if let rate = CA.nominalRate(self.aggregateID), rate != self.builtRate {
                self.rebuild()
                return
            }
            if let asbd = CA.value(self.tapID, kAudioTapPropertyFormat, initial: AudioStreamBasicDescription()),
               asbd.mChannelsPerFrame != self.builtChannels {
                self.rebuild()
            }
        }
        timer.resume()
        poll = timer
    }

    private func stopWatching() {
        poll?.cancel()
        poll = nil
        if let listener = outputListener {
            var addr = propertyAddress(kAudioHardwarePropertyDefaultOutputDevice)
            AudioObjectRemovePropertyListenerBlock(systemObject, &addr, control, listener)
            outputListener = nil
        }
    }

    private func setHealth(_ change: (inout Health) -> Void) {
        healthLock.lock()
        change(&_health)
        healthLock.unlock()
    }
}
#endif
