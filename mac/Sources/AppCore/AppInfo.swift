// SPDX-License-Identifier: LicenseRef-Akroa
import Foundation

/// The app's name and bundle id, read from the bundle that app.config filled in.
public struct AppInfo: Sendable {
    public let name: String
    public let bundleID: String
    public let version: String

    public init(name: String, bundleID: String, version: String = "0") {
        self.name = name
        self.bundleID = bundleID
        self.version = version
    }

    public static let current: AppInfo = {
        let bundle = Bundle.main
        let name = (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? ProcessInfo.processInfo.processName
        let id = bundle.bundleIdentifier ?? "local.\(name.lowercased())"
        let version = (bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0"
        return AppInfo(name: name, bundleID: id, version: version)
    }()
}

/// Where the app keeps its files. Tests pass their own root.
public struct AppPaths: Sendable {
    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    public static func standard(for info: AppInfo = .current) -> AppPaths {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return AppPaths(root: base.appendingPathComponent(info.bundleID, isDirectory: true))
    }

    /// Finished and in-progress recordings, each with its JSON beside it.
    public var recordings: URL { root.appendingPathComponent("Recordings", isDirectory: true) }
    /// Server calls that still have to be made (forget, delete).
    public var pendingOps: URL { root.appendingPathComponent("pending-server-ops.json") }
    /// The pairing code for the browser extension.
    public var browserCode: URL { root.appendingPathComponent("browser-link-code") }

    public func ensure() throws {
        try FileManager.default.createDirectory(at: recordings, withIntermediateDirectories: true)
    }
}

/// Fixed audio settings for every track file.
public enum AudioSpec {
    public static let sampleRate: Double = 48_000
    public static let channels = 1
    public static let bitRate = 64_000
    public static let framesPerPacket = 1024
    /// Samples the mixer works on at a time.
    public static let blockSize = 512

    public static func samples(_ seconds: Double) -> Int64 { Int64((seconds * sampleRate).rounded()) }
    public static func seconds(_ samples: Int64) -> Double { Double(samples) / sampleRate }
}
