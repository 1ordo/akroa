// SPDX-License-Identifier: LicenseRef-Akroa
import Foundation

/// A global shortcut: a virtual key code with Carbon modifier flags.
public struct Shortcut: Codable, Equatable, Sendable {
    public var keyCode: UInt32
    public var modifiers: UInt32
    /// What to show, such as "⌃⌥R".
    public var display: String

    public init(keyCode: UInt32, modifiers: UInt32, display: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.display = display
    }
}

/// Everything in the Settings window. The server token is not here: it lives
/// in the Keychain.
public struct AppSettings: Codable, Equatable, Sendable {
    public var callApps: [AppRef] = CallAppList.defaults
    /// nil follows the system default microphone.
    public var microphoneUID: String?
    public var callMode: RecordingMode = .work
    public var roomMode: RecordingMode = .private
    public var shortcut: Shortcut?
    public var showPill = false
    public var cancelEcho = true
    public var serverURL = ""
    public var launchAtLogin = false
    public var finishedFirstLaunch = false
    /// Off until asked for: while on, the app listens on this Mac for the
    /// browser extension.
    public var browserLink = false
    /// A recording shorter than this is not kept. 0 keeps every recording.
    public var minimumSeconds = 15
    /// Private recordings stay on this Mac and are not sent to the server.
    public var privateStaysHere = true

    public init() {}

    public init(from decoder: Decoder) throws {
        // Every field is optional on disk so an older file still loads.
        let c = try decoder.container(keyedBy: CodingKeys.self)
        callApps = try c.decodeIfPresent([AppRef].self, forKey: .callApps) ?? CallAppList.defaults
        microphoneUID = try c.decodeIfPresent(String.self, forKey: .microphoneUID)
        callMode = try c.decodeIfPresent(RecordingMode.self, forKey: .callMode) ?? .work
        roomMode = try c.decodeIfPresent(RecordingMode.self, forKey: .roomMode) ?? .private
        shortcut = try c.decodeIfPresent(Shortcut.self, forKey: .shortcut)
        showPill = try c.decodeIfPresent(Bool.self, forKey: .showPill) ?? false
        cancelEcho = try c.decodeIfPresent(Bool.self, forKey: .cancelEcho) ?? true
        serverURL = try c.decodeIfPresent(String.self, forKey: .serverURL) ?? ""
        launchAtLogin = try c.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? false
        finishedFirstLaunch = try c.decodeIfPresent(Bool.self, forKey: .finishedFirstLaunch) ?? false
        browserLink = try c.decodeIfPresent(Bool.self, forKey: .browserLink) ?? false
        minimumSeconds = try c.decodeIfPresent(Int.self, forKey: .minimumSeconds) ?? 15
        privateStaysHere = try c.decodeIfPresent(Bool.self, forKey: .privateStaysHere) ?? true
    }

    public var appList: CallAppList { CallAppList(apps: callApps) }

    private static let key = "settings.v1"

    public static func load(from defaults: UserDefaults = .standard) -> AppSettings {
        guard let data = defaults.data(forKey: key),
              let settings = try? JSONDecoder().decode(AppSettings.self, from: data) else { return AppSettings() }
        return settings
    }

    public func save(to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: AppSettings.key) }
    }
}
