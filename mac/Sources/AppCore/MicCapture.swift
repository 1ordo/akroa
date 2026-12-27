// SPDX-License-Identifier: LicenseRef-Akroa
// Mac only: the iPhone app records through AVAudioSession, in ios/.
#if os(macOS)
import AVFoundation
import CoreAudio
import Foundation

/// The microphone, read straight from the device. Follows the system default
/// input unless a device is picked, and rebuilds itself when the device goes
/// away, the default changes, or the sample rate changes.
public final class MicCapture {
    public typealias AudioHandler = (_ mono: [Float], _ sampleRate: Double, _ hostSeconds: Double) -> Void

    public struct Health: Sendable {
        public var lastBuffer: Double = 0
        public var lastSignal: Double = 0
        public var deviceName: String?
        public var lastError: String?
    }

    private let audioQueue = DispatchQueue(label: "mic.audio", qos: .userInteractive)
    private let control = DispatchQueue(label: "mic.control")
    private let onAudio: AudioHandler
    /// nil follows the system default input.
    private let preferredUID: String?

    // `control` only.
    private var deviceID = unknownObject
    private var procID: AudioDeviceIOProcID?
    private var builtRate: Double = 0
    private var running = false
    private var defaultListener: AudioObjectPropertyListenerBlock?
    private var deviceListener: AudioObjectPropertyListenerBlock?
    private var poll: DispatchSourceTimer?

    private let healthLock = NSLock()
    private var _health = Health()

    public var health: Health {
        healthLock.lock()
        defer { healthLock.unlock() }
        return _health
    }

    public init(deviceUID: String?, onAudio: @escaping AudioHandler) {
        self.preferredUID = deviceUID
        self.onAudio = onAudio
    }

    deinit {
        teardown()
    }

    public func start() throws {
        try control.sync {
            running = true
            try build()
            watch()
        }
    }

    public func stop() {
        control.sync {
            running = false
            unwatch()
            teardown()
        }
        audioQueue.sync {}
    }

    // MARK: `control` only

    private func resolveDevice() -> AudioObjectID? {
        if let uid = preferredUID, let device = CA.device(uid: uid), CA.inputChannels(device) > 0 {
            return device
        }
        // The picked microphone is gone: fall back to the default instead of going deaf.
        return CA.defaultDevice(input: true)
    }

    private func build() throws {
        guard let device = resolveDevice() else {
            setHealth { $0.lastError = "No microphone found" }
            throw CoreAudioError(what: "Finding a microphone", status: -1)
        }
        guard let rate = CA.nominalRate(device),
              let asbd = CA.value(device, kAudioDevicePropertyStreamFormat, scope: kAudioObjectPropertyScopeInput,
                                  initial: AudioStreamBasicDescription()) else {
            throw CoreAudioError(what: "Reading the microphone format", status: -1)
        }
        let extractor = MonoExtractor(format: asbd)
        guard extractor.isSupported else { throw CoreAudioError(what: "Using the microphone format", status: -1) }

        var proc: AudioDeviceIOProcID?
        var status = AudioDeviceCreateIOProcIDWithBlock(&proc, device, audioQueue) { [weak self] _, input, inputTime, _, _ in
            guard let self else { return }
            let all = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
            guard all.count > 0 else { return }
            let interleaved = asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0
            let samples = extractor.mono(interleaved ? [all[0]] : Array(all))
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
        guard status == noErr, let proc else { throw CoreAudioError(what: "Creating the microphone reader", status: status) }
        status = AudioDeviceStart(device, proc)
        guard status == noErr else {
            AudioDeviceDestroyIOProcID(device, proc)
            throw CoreAudioError(what: "Starting the microphone", status: status)
        }
        deviceID = device
        procID = proc
        builtRate = rate
        let name = CA.name(device)
        setHealth { $0.deviceName = name; $0.lastError = nil }

        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.rebuildSoon() }
        var rateAddr = propertyAddress(kAudioDevicePropertyNominalSampleRate)
        AudioObjectAddPropertyListenerBlock(device, &rateAddr, control, listener)
        var aliveAddr = propertyAddress(kAudioDevicePropertyDeviceIsAlive)
        AudioObjectAddPropertyListenerBlock(device, &aliveAddr, control, listener)
        deviceListener = listener
    }

    private func teardown() {
        if deviceID != unknownObject {
            if let listener = deviceListener {
                var rateAddr = propertyAddress(kAudioDevicePropertyNominalSampleRate)
                AudioObjectRemovePropertyListenerBlock(deviceID, &rateAddr, control, listener)
                var aliveAddr = propertyAddress(kAudioDevicePropertyDeviceIsAlive)
                AudioObjectRemovePropertyListenerBlock(deviceID, &aliveAddr, control, listener)
                deviceListener = nil
            }
            if let proc = procID {
                AudioDeviceStop(deviceID, proc)
                AudioDeviceDestroyIOProcID(deviceID, proc)
            }
        }
        procID = nil
        deviceID = unknownObject
    }

    private func rebuildSoon() {
        control.async { [self] in
            guard running else { return }
            teardown()
            do {
                try build()
            } catch {
                setHealth { $0.lastError = error.localizedDescription }
            }
        }
    }

    private func watch() {
        guard defaultListener == nil else { return }
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.rebuildSoon() }
        var addr = propertyAddress(kAudioHardwarePropertyDefaultInputDevice)
        AudioObjectAddPropertyListenerBlock(systemObject, &addr, control, listener)
        // A picked device that was unplugged shows up again in the device list.
        var devices = propertyAddress(kAudioHardwarePropertyDevices)
        AudioObjectAddPropertyListenerBlock(systemObject, &devices, control, listener)
        defaultListener = listener

        let timer = DispatchSource.makeTimerSource(queue: control)
        timer.schedule(deadline: .now() + 2, repeating: 2)
        timer.setEventHandler { [weak self] in
            guard let self, self.running else { return }
            if self.deviceID == unknownObject {
                self.rebuildSoon()
            } else if let rate = CA.nominalRate(self.deviceID), rate != self.builtRate {
                self.rebuildSoon()
            }
        }
        timer.resume()
        poll = timer
    }

    private func unwatch() {
        poll?.cancel()
        poll = nil
        if let listener = defaultListener {
            var addr = propertyAddress(kAudioHardwarePropertyDefaultInputDevice)
            AudioObjectRemovePropertyListenerBlock(systemObject, &addr, control, listener)
            var devices = propertyAddress(kAudioHardwarePropertyDevices)
            AudioObjectRemovePropertyListenerBlock(systemObject, &devices, control, listener)
            defaultListener = nil
        }
    }

    private func setHealth(_ change: (inout Health) -> Void) {
        healthLock.lock()
        change(&_health)
        healthLock.unlock()
    }
}
#endif
