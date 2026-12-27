// SPDX-License-Identifier: LicenseRef-Akroa
import Foundation

/// An audio call that failed, with the system's own number. Both apps use it.
public struct CoreAudioError: Error, LocalizedError, Equatable {
    public let what: String
    public let status: OSStatus

    public init(what: String, status: OSStatus) {
        self.what = what
        self.status = status
    }

    public var errorDescription: String? { "\(what) failed (\(status))" }
}

// Mac only: the iPhone app records through AVAudioSession, in ios/.
#if os(macOS)
import AVFoundation
import CoreAudio
import Darwin
import Foundation

func propertyAddress(
    _ selector: AudioObjectPropertySelector,
    scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
}

let systemObject = AudioObjectID(kAudioObjectSystemObject)
let unknownObject = AudioObjectID(kAudioObjectUnknown)

enum CA {
    static func value<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                         scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, initial: T) -> T? {
        var addr = propertyAddress(selector, scope: scope)
        var value = initial
        var size = UInt32(MemoryLayout<T>.size)
        guard AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                       scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> String? {
        var addr = propertyAddress(selector, scope: scope)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &value) == noErr, let v = value else { return nil }
        return v.takeRetainedValue() as String
    }

    static func objects(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> [AudioObjectID] {
        var addr = propertyAddress(selector, scope: scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var list = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &list) == noErr else { return [] }
        return list
    }

    static func defaultDevice(input: Bool) -> AudioObjectID? {
        let selector = input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice
        guard let id = value(systemObject, selector, initial: unknownObject), id != unknownObject else { return nil }
        return id
    }

    static func uid(_ device: AudioObjectID) -> String? { string(device, kAudioDevicePropertyDeviceUID) }
    static func name(_ device: AudioObjectID) -> String? { string(device, kAudioObjectPropertyName) }

    static func nominalRate(_ device: AudioObjectID) -> Double? {
        guard let rate = value(device, kAudioDevicePropertyNominalSampleRate, initial: Float64(0)), rate > 0 else { return nil }
        return rate
    }

    static func inputChannels(_ device: AudioObjectID) -> Int {
        var addr = propertyAddress(kAudioDevicePropertyStreamConfiguration, scope: kAudioObjectPropertyScopeInput)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &addr, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    static func device(uid: String) -> AudioObjectID? {
        objects(systemObject, kAudioHardwarePropertyDevices).first { CA.uid($0) == uid }
    }
}

/// Seconds on the host clock, the one Core Audio stamps its buffers with.
public enum HostClock {
    private static let timebase: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return info
    }()

    public static func seconds(_ hostTime: UInt64) -> Double {
        Double(hostTime) * Double(timebase.numer) / Double(timebase.denom) / 1_000_000_000
    }

    public static func now() -> Double { seconds(mach_absolute_time()) }
}

/// A microphone the user can pick.
public struct InputDevice: Equatable, Identifiable, Sendable {
    public let uid: String
    public let name: String
    public var id: String { uid }

    public static func all() -> [InputDevice] {
        CA.objects(systemObject, kAudioHardwarePropertyDevices).compactMap { device in
            guard CA.inputChannels(device) > 0, let uid = CA.uid(device), let name = CA.name(device) else { return nil }
            // Skip this app's own private aggregate devices.
            if CA.value(device, kAudioObjectPropertyClass, initial: AudioClassID(0)) == kAudioAggregateDeviceClassID,
               name.hasPrefix(TapNaming.prefix) { return nil }
            return InputDevice(uid: uid, name: name)
        }
    }

    public static func defaultName() -> String? {
        CA.defaultDevice(input: true).flatMap(CA.name)
    }
}

public enum TapNaming {
    public static let prefix = "\(AppInfo.current.name) app audio"
}

/// Turns whatever a device delivers into mono Float32 at the device's rate.
struct MonoExtractor {
    let format: AudioStreamBasicDescription

    var isSupported: Bool {
        format.mFormatID == kAudioFormatLinearPCM
            && format.mFormatFlags & kAudioFormatFlagIsFloat != 0
            && format.mBitsPerChannel == 32
    }

    /// `buffers` are the stream buffers that belong to this source.
    func mono(_ buffers: [AudioBuffer]) -> [Float] {
        guard isSupported, let first = buffers.first, first.mData != nil else { return [] }
        let interleaved = format.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0
        if interleaved {
            let channels = max(1, Int(first.mNumberChannels))
            let frames = Int(first.mDataByteSize) / (4 * channels)
            guard frames > 0, let p = first.mData?.assumingMemoryBound(to: Float.self) else { return [] }
            if channels == 1 { return Array(UnsafeBufferPointer(start: p, count: frames)) }
            // Mix the first two channels. More than two is usually a multi-input
            // interface, where averaging everything would bury the one live mic.
            var out = [Float](repeating: 0, count: frames)
            for i in 0..<frames {
                out[i] = (p[i * channels] + p[i * channels + 1]) * 0.5
            }
            return out
        }
        let used = buffers.prefix(2).filter { $0.mData != nil }
        guard let lead = used.first else { return [] }
        let frames = Int(lead.mDataByteSize) / 4
        guard frames > 0 else { return [] }
        var out = [Float](repeating: 0, count: frames)
        let gain = 1 / Float(used.count)
        for buffer in used {
            guard let p = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
            let n = min(frames, Int(buffer.mDataByteSize) / 4)
            for i in 0..<n { out[i] += p[i] * gain }
        }
        return out
    }

    /// True when any sample is not an exact zero. A tap that was refused
    /// permission delivers exact zeros.
    static func carriesSignal(_ samples: [Float]) -> Bool {
        samples.contains { $0 != 0 }
    }
}

/// Mono sample rate conversion to the track rate, a chunk at a time.
final class MonoResampler {
    private let converter: AVAudioConverter?
    private let inFormat: AVAudioFormat
    private let outFormat: AVAudioFormat
    let inputRate: Double

    init(inputRate: Double) {
        self.inputRate = inputRate
        inFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: inputRate, channels: 1, interleaved: false)!
        outFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: AudioSpec.sampleRate, channels: 1, interleaved: false)!
        converter = inputRate == AudioSpec.sampleRate ? nil : AVAudioConverter(from: inFormat, to: outFormat)
    }

    func convert(_ samples: [Float]) -> [Float] {
        guard let converter, !samples.isEmpty else { return samples }
        guard let input = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: AVAudioFrameCount(samples.count)) else { return [] }
        input.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { src in
            input.floatChannelData![0].update(from: src.baseAddress!, count: samples.count)
        }
        let capacity = AVAudioFrameCount(Double(samples.count) * AudioSpec.sampleRate / inputRate) + 64
        guard let output = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: capacity) else { return [] }
        var given = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, outStatus in
            if given {
                outStatus.pointee = .noDataNow
                return nil
            }
            given = true
            outStatus.pointee = .haveData
            return input
        }
        guard status != .error, output.frameLength > 0 else { return [] }
        return Array(UnsafeBufferPointer(start: output.floatChannelData![0], count: Int(output.frameLength)))
    }
}
#endif
