// SPDX-License-Identifier: LicenseRef-Akroa
// Mac only: the iPhone app records through AVAudioSession, in ios/.
#if os(macOS)
import AppKit
import CoreAudio
import Darwin
import Foundation

/// A process Core Audio knows as a client.
public struct AudioProcessInfo: Equatable, Sendable {
    public let objectID: AudioObjectID
    public let descriptor: ProcessDescriptor
    public let isPlaying: Bool
}

/// Reads the processes Core Audio knows about.
/// The responsible-process lookup is adapted from humla's Processes.swift (MIT).
public enum AudioProcesses {
    static let listAddress = propertyAddress(kAudioHardwarePropertyProcessObjectList)

    private typealias ResponsiblePID = @convention(c) (pid_t) -> pid_t
    private static let responsiblePID: ResponsiblePID? = {
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else { return nil }
        return unsafeBitCast(sym, to: ResponsiblePID.self)
    }()

    public static func responsible(for pid: pid_t) -> pid_t? {
        guard let responsible = responsiblePID?(pid), responsible > 0 else { return nil }
        return responsible
    }

    public static func executablePath(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4096)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(cString: buffer)
    }

    public static func all() -> [AudioProcessInfo] {
        CA.objects(systemObject, kAudioHardwarePropertyProcessObjectList).compactMap { object in
            guard let pid = CA.value(object, kAudioProcessPropertyPID, initial: pid_t(0)), pid > 0 else { return nil }
            let playing = (CA.value(object, kAudioProcessPropertyIsRunningOutput, initial: UInt32(0)) ?? 0) != 0
            let descriptor = ProcessDescriptor(
                pid: pid,
                bundleID: CA.string(object, kAudioProcessPropertyBundleID),
                executablePath: executablePath(of: pid),
                responsiblePID: responsible(for: pid)
            )
            return AudioProcessInfo(objectID: object, descriptor: descriptor, isPlaying: playing)
        }
    }

    public static func runningApps() -> [RunningAppInfo] {
        NSWorkspace.shared.runningApplications.compactMap { app in
            guard let id = app.bundleIdentifier else { return nil }
            return RunningAppInfo(pid: app.processIdentifier, bundleID: id, bundlePath: app.bundleURL?.path)
        }
    }
}

/// What the app list resolves to at one moment.
public struct TapTargets: Equatable, Sendable {
    /// Allowed apps that are running, whether or not they hold audio yet.
    public var apps: [AppRef] = []
    /// Core Audio process objects that belong to those apps.
    public var objects: [AudioObjectID] = []
    /// Apps with at least one process playing sound now.
    public var playing: [AppRef] = []

    public init() {}

    public static func resolve(list: CallAppList, ownPID: pid_t = getpid()) -> TapTargets {
        let running = AudioProcesses.runningApps()
        var targets = TapTargets()
        targets.apps = list.runningApps(running)
        var playing: [AppRef] = []
        for process in AudioProcesses.all() where process.descriptor.pid != ownPID {
            guard let owner = list.owner(of: process.descriptor, running: running) else { continue }
            targets.objects.append(process.objectID)
            if !targets.apps.contains(owner) { targets.apps.append(owner) }
            if process.isPlaying, !playing.contains(owner) { playing.append(owner) }
        }
        targets.objects.sort()
        targets.playing = playing
        return targets
    }
}
#endif
