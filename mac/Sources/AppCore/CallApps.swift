// SPDX-License-Identifier: LicenseRef-Akroa
import Foundation

/// A process as the app list sees it. Plain data, so the matching rules can be
/// tested without Core Audio.
public struct ProcessDescriptor: Equatable, Sendable {
    public var pid: Int32
    public var bundleID: String?
    public var executablePath: String?
    /// The process macOS holds responsible for this one (an app for its helpers).
    public var responsiblePID: Int32?

    public init(pid: Int32, bundleID: String? = nil, executablePath: String? = nil, responsiblePID: Int32? = nil) {
        self.pid = pid
        self.bundleID = bundleID
        self.executablePath = executablePath
        self.responsiblePID = responsiblePID
    }
}

/// A running app, as NSWorkspace reports it.
public struct RunningAppInfo: Equatable, Sendable {
    public var pid: Int32
    public var bundleID: String
    public var bundlePath: String?

    public init(pid: Int32, bundleID: String, bundlePath: String? = nil) {
        self.pid = pid
        self.bundleID = bundleID
        self.bundlePath = bundlePath
    }
}

/// What an app says about itself in its Info.plist.
public struct AppTraits: Equatable, Sendable {
    /// LSApplicationCategoryType, when the app declares one.
    public var category: String?
    /// True when the app has a text for the microphone prompt. An app cannot
    /// open the microphone without one, so every call app has it.
    public var asksForMicrophone: Bool

    public init(category: String? = nil, asksForMicrophone: Bool = false) {
        self.category = category
        self.asksForMicrophone = asksForMicrophone
    }

    public init(infoDictionary info: [String: Any]?) {
        let category = (info?["LSApplicationCategoryType"] as? String)?.trimmingCharacters(in: .whitespaces)
        let usage = (info?["NSMicrophoneUsageDescription"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.category = (category?.isEmpty ?? true) ? nil : category
        self.asksForMicrophone = !(usage?.isEmpty ?? true)
    }
}

/// An app picked in Settings, read from its bundle on disk.
public struct CallAppCandidate: Equatable, Sendable {
    public var app: AppRef
    public var traits: AppTraits

    /// nil when `appURL` is not an app with a bundle id.
    public init?(appURL: URL) {
        let plist = appURL.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plist),
              let info = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
              let id = info["CFBundleIdentifier"] as? String, !id.isEmpty else { return nil }
        let name = (info["CFBundleDisplayName"] as? String) ?? (info["CFBundleName"] as? String)
            ?? appURL.deletingPathExtension().lastPathComponent
        self.app = AppRef(bundleID: id, name: name)
        self.traits = AppTraits(infoDictionary: info)
    }
}

public enum AppListError: Error, Equatable, LocalizedError {
    case musicApp(String)
    case browserNotAllowedHere(String)
    case ownApp

    public var errorDescription: String? {
        switch self {
        case .musicApp(let name):
            return "\(name) is a music or video app, so it can't be recorded."
        case .browserNotAllowedHere(let name):
            return "\(name) is a browser. Browsers are turned on for one recording at a time, from the menu."
        case .ownApp:
            return "This app can't record itself."
        }
    }
}

/// Which apps may be heard, and which processes belong to them.
public struct CallAppList: Equatable, Sendable {
    public static let defaults: [AppRef] = [
        AppRef(bundleID: "com.tinyspeck.slackmacgap", name: "Slack"),
        AppRef(bundleID: "us.zoom.xos", name: "Zoom"),
        AppRef(bundleID: "com.microsoft.teams2", name: "Microsoft Teams"),
        AppRef(bundleID: "com.apple.FaceTime", name: "FaceTime"),
        AppRef(bundleID: "net.whatsapp.WhatsApp", name: "WhatsApp"),
        AppRef(bundleID: "com.gather.GatherV2", name: "Gather"),
    ]

    /// Other bundle ids that are the same app: older releases, and system
    /// daemons that play an app's call sound for it.
    /// The FaceTime daemon id is adapted from humla's MeetingApps (MIT).
    static let aliases: [String: [String]] = [
        "com.microsoft.teams2": ["com.microsoft.teams"],
        "com.apple.FaceTime": ["com.apple.avconferenced"],
        "net.whatsapp.WhatsApp": ["desktop.WhatsApp"],
    ]

    /// Never recordable, whatever the stored list says.
    static let musicBundleIDs: Set<String> = [
        "com.spotify.client", "com.apple.Music", "com.apple.podcasts", "com.apple.TV",
        "com.apple.iTunes", "com.tidal.desktop", "com.deezer.deezer-desktop", "com.amazon.music",
        "com.soundcloud.desktop", "com.pandora.desktop", "com.qobuz.QobuzDesktop",
        "com.apple.QuickTimePlayerX", "org.videolan.vlc", "com.colliderli.iina", "io.mpv",
        "com.plexamp.plexamp", "tv.plex.desktop", "com.swinsian.Swinsian", "com.coppertino.Vox",
        "com.roon.Roon", "com.audirvana.Audirvana", "com.netflix.Netflix", "com.apple.garageband10",
        "com.apple.logic10", "com.ableton.live", "com.github.th-ch.youtube-music",
    ]

    /// A category only players use. Refused whatever else the app declares.
    static let musicCategories: Set<String> = ["public.app-category.music"]

    /// Categories that players and video-call apps share: Apple TV and Gather
    /// are both "video". Here the app is a player only when it never asks for
    /// the microphone.
    static let sharedCategories: Set<String> = [
        "public.app-category.video", "public.app-category.entertainment",
    ]

    public static let browsers: [AppRef] = [
        AppRef(bundleID: "com.apple.Safari", name: "Safari"),
        AppRef(bundleID: "com.google.Chrome", name: "Google Chrome"),
        AppRef(bundleID: "com.microsoft.edgemac", name: "Microsoft Edge"),
        AppRef(bundleID: "company.thebrowser.Browser", name: "Arc"),
        AppRef(bundleID: "company.thebrowser.dia", name: "Dia"),
        AppRef(bundleID: "org.mozilla.firefox", name: "Firefox"),
        AppRef(bundleID: "com.brave.Browser", name: "Brave"),
        AppRef(bundleID: "com.operasoftware.Opera", name: "Opera"),
        AppRef(bundleID: "com.vivaldi.Vivaldi", name: "Vivaldi"),
        AppRef(bundleID: "org.chromium.Chromium", name: "Chromium"),
        AppRef(bundleID: "com.kagi.kagimacOS", name: "Orion"),
    ]

    /// The one line shown when a browser is turned on for a recording.
    public static func browserWarning(_ name: String) -> String {
        "Music or video playing in \(name) will be heard too."
    }

    /// The saved list from Settings.
    public private(set) var apps: [AppRef]
    /// Browsers turned on for the current recording only.
    public private(set) var browsersForThisRecording: [AppRef] = []

    public init(apps: [AppRef] = CallAppList.defaults) {
        // A stored list is never trusted to be free of music apps or browsers.
        self.apps = apps.filter { !CallAppList.isMusic(bundleID: $0.bundleID) && !CallAppList.isBrowser(bundleID: $0.bundleID) }
    }

    /// True for a music or video player. Three checks, in this order:
    /// 1. a known player's bundle id, which nothing in the app's Info.plist can undo;
    /// 2. the music category;
    /// 3. the video or entertainment category without a microphone request.
    public static func isMusic(bundleID: String, traits: AppTraits = AppTraits()) -> Bool {
        let id = bundleID.lowercased()
        if musicBundleIDs.contains(where: { id == $0.lowercased() || id.hasPrefix($0.lowercased() + ".") }) { return true }
        guard let category = traits.category?.lowercased() else { return false }
        if musicCategories.contains(category) { return true }
        if sharedCategories.contains(category) { return !traits.asksForMicrophone }
        return false
    }

    public static func isBrowser(bundleID: String) -> Bool {
        let id = bundleID.lowercased()
        return browsers.contains { id == $0.bundleID.lowercased() }
    }

    /// Adds an app to the saved list. `traits` is what the app's Info.plist
    /// says about it, see `CallAppCandidate`.
    public mutating func add(_ app: AppRef, traits: AppTraits = AppTraits(), ownBundleID: String = AppInfo.current.bundleID) throws {
        if app.bundleID.lowercased() == ownBundleID.lowercased() { throw AppListError.ownApp }
        if CallAppList.isMusic(bundleID: app.bundleID, traits: traits) { throw AppListError.musicApp(app.name) }
        if CallAppList.isBrowser(bundleID: app.bundleID) { throw AppListError.browserNotAllowedHere(app.name) }
        guard !apps.contains(where: { $0.bundleID.lowercased() == app.bundleID.lowercased() }) else { return }
        apps.append(app)
    }

    public mutating func remove(bundleID: String) {
        apps.removeAll { $0.bundleID.lowercased() == bundleID.lowercased() }
    }

    /// Turns a browser on or off for the current recording.
    public mutating func setBrowser(_ browser: AppRef, on: Bool) {
        guard CallAppList.isBrowser(bundleID: browser.bundleID) else { return }
        browsersForThisRecording.removeAll { $0.bundleID == browser.bundleID }
        if on { browsersForThisRecording.append(browser) }
    }

    public mutating func clearBrowsers() {
        browsersForThisRecording = []
    }

    /// Everything that may be heard right now.
    public var allowed: [AppRef] { apps + browsersForThisRecording }

    /// The allowed app a process belongs to, or nil. A helper counts as its app:
    /// Electron and browser apps play sound from a helper process.
    public func owner(of process: ProcessDescriptor, running: [RunningAppInfo]) -> AppRef? {
        // A music app is never matched, whoever is held responsible for it.
        if let id = process.bundleID, CallAppList.isMusic(bundleID: id) { return nil }
        let allowed = self.allowed
        func ids(_ app: AppRef) -> [String] {
            ([app.bundleID] + (CallAppList.aliases[app.bundleID] ?? [])).map { $0.lowercased() }
        }
        // 1. Its own bundle id, or a helper id under it ("<app id>.helper").
        if let id = process.bundleID?.lowercased() {
            for app in allowed where ids(app).contains(where: { id == $0 || id.hasPrefix($0 + ".") }) {
                return app
            }
        }
        let runningAllowed: [(app: AppRef, info: RunningAppInfo)] = running.compactMap { info in
            let id = info.bundleID.lowercased()
            guard let app = allowed.first(where: { ids($0).contains(id) }) else { return nil }
            return (app, info)
        }
        // 2. Its executable sits inside a running allowed app's bundle.
        if let path = process.executablePath {
            for (app, info) in runningAllowed {
                if let bundle = info.bundlePath, path.hasPrefix(bundle.hasSuffix("/") ? bundle : bundle + "/") {
                    return app
                }
            }
        }
        // 3. macOS holds a running allowed app responsible for it.
        if let responsible = process.responsiblePID {
            for (app, info) in runningAllowed where info.pid == responsible || info.pid == process.pid {
                return app
            }
        }
        return nil
    }

    /// The allowed apps that are running, in list order.
    public func runningApps(_ running: [RunningAppInfo]) -> [AppRef] {
        let allowed = self.allowed
        return allowed.filter { app in
            let ids = ([app.bundleID] + (CallAppList.aliases[app.bundleID] ?? [])).map { $0.lowercased() }
            return running.contains { ids.contains($0.bundleID.lowercased()) }
        }
    }
}
