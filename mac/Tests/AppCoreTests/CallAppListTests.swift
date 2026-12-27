// SPDX-License-Identifier: LicenseRef-Akroa
import XCTest
@testable import AppCore

final class CallAppListTests: XCTestCase {
    private let slack = RunningAppInfo(pid: 100, bundleID: "com.tinyspeck.slackmacgap", bundlePath: "/Applications/Slack.app")
    private let spotify = RunningAppInfo(pid: 200, bundleID: "com.spotify.client", bundlePath: "/Applications/Spotify.app")
    private let safari = RunningAppInfo(pid: 300, bundleID: "com.apple.Safari", bundlePath: "/Applications/Safari.app")

    func testDefaultList() {
        XCTAssertEqual(CallAppList().apps.map(\.name), ["Slack", "Zoom", "Microsoft Teams", "FaceTime", "WhatsApp", "Gather"])
    }

    func testAppMatchesByItsOwnBundleID() {
        let process = ProcessDescriptor(pid: 100, bundleID: "com.tinyspeck.slackmacgap")
        XCTAssertEqual(CallAppList().owner(of: process, running: [slack])?.name, "Slack")
    }

    func testElectronHelperMatchesByHelperBundleID() {
        let helper = ProcessDescriptor(pid: 101, bundleID: "com.tinyspeck.slackmacgap.helper")
        XCTAssertEqual(CallAppList().owner(of: helper, running: [slack])?.name, "Slack")
    }

    func testHelperWithNoBundleIDMatchesByItsPath() {
        let helper = ProcessDescriptor(
            pid: 102, bundleID: nil,
            executablePath: "/Applications/Slack.app/Contents/Frameworks/Slack Helper (Renderer).app/Contents/MacOS/Slack Helper (Renderer)")
        XCTAssertEqual(CallAppList().owner(of: helper, running: [slack])?.name, "Slack")
    }

    func testHelperMatchesByResponsibleProcess() {
        let helper = ProcessDescriptor(pid: 103, bundleID: "com.example.audio-service",
                                       executablePath: "/usr/libexec/something", responsiblePID: 100)
        XCTAssertEqual(CallAppList().owner(of: helper, running: [slack])?.name, "Slack")
    }

    func testFaceTimeCallDaemonCountsAsFaceTime() {
        let daemon = ProcessDescriptor(pid: 400, bundleID: "com.apple.avconferenced")
        XCTAssertEqual(CallAppList().owner(of: daemon, running: [])?.name, "FaceTime")
    }

    func testAppWithASimilarNameIsNotMatched() {
        // "slackmacgapX" is not a helper of Slack: the next character must be a dot.
        let other = ProcessDescriptor(pid: 500, bundleID: "com.tinyspeck.slackmacgapx")
        XCTAssertNil(CallAppList().owner(of: other, running: [slack]))
        let pathTrick = ProcessDescriptor(pid: 501, executablePath: "/Applications/Slack.app.evil/tool")
        XCTAssertNil(CallAppList().owner(of: pathTrick, running: [slack]))
    }

    func testUnlistedAppIsNotMatched() {
        let process = ProcessDescriptor(pid: 600, bundleID: "com.example.notes")
        XCTAssertNil(CallAppList().owner(of: process, running: [slack]))
    }

    func testMusicAppsCannotBeAdded() {
        var list = CallAppList()
        let before = list.apps.count
        XCTAssertThrowsError(try list.add(AppRef(bundleID: "com.spotify.client", name: "Spotify"), ownBundleID: "x")) {
            XCTAssertEqual($0 as? AppListError, .musicApp("Spotify"))
        }
        XCTAssertThrowsError(try list.add(AppRef(bundleID: "com.apple.Music", name: "Music"), ownBundleID: "x"))
        // An unknown player is caught by the category it declares.
        XCTAssertThrowsError(try list.add(AppRef(bundleID: "com.example.player", name: "Player"),
                                          traits: AppTraits(category: "public.app-category.music"), ownBundleID: "x"))
        XCTAssertEqual(list.apps.count, before)
    }

    func testKnownPlayersStayRefusedWhateverTheySayAboutThemselves() {
        // The list of known players wins over anything in the app's own Info.plist.
        // An Electron player such as YouTube Music asks for the microphone like a call app does.
        let callLike = AppTraits(category: "public.app-category.social-networking", asksForMicrophone: true)
        let players = [
            AppRef(bundleID: "com.spotify.client", name: "Spotify"),
            AppRef(bundleID: "com.apple.Music", name: "Music"),
            AppRef(bundleID: "com.apple.TV", name: "TV"),
            AppRef(bundleID: "com.github.th-ch.youtube-music", name: "YouTube Music"),
        ]
        for player in players {
            var list = CallAppList()
            XCTAssertThrowsError(try list.add(player, traits: callLike, ownBundleID: "x"), player.name) {
                XCTAssertEqual($0 as? AppListError, .musicApp(player.name))
            }
            XCTAssertThrowsError(try list.add(player, ownBundleID: "x"), player.name)
        }
    }

    func testMusicCategoryIsRefusedEvenWithAMicrophone() {
        var list = CallAppList()
        XCTAssertThrowsError(try list.add(AppRef(bundleID: "com.example.karaoke", name: "Karaoke"),
                                          traits: AppTraits(category: "public.app-category.music", asksForMicrophone: true),
                                          ownBundleID: "x"))
    }

    func testVideoCallAppCanBeAdded() throws {
        // Gather files itself under "video", the same category a film player uses.
        // What sets a call app apart is that it asks for the microphone.
        var list = CallAppList(apps: [])
        try list.add(AppRef(bundleID: "com.gather.GatherV2", name: "GatherV2"),
                     traits: AppTraits(category: "public.app-category.video", asksForMicrophone: true), ownBundleID: "x")
        try list.add(AppRef(bundleID: "com.example.meet", name: "Meet"),
                     traits: AppTraits(category: "public.app-category.entertainment", asksForMicrophone: true), ownBundleID: "x")
        // The category is compared without regard to case.
        try list.add(AppRef(bundleID: "com.example.rooms", name: "Rooms"),
                     traits: AppTraits(category: "Public.App-Category.Video", asksForMicrophone: true), ownBundleID: "x")
        XCTAssertEqual(list.apps.map(\.name), ["GatherV2", "Meet", "Rooms"])
    }

    func testVideoPlayerThatNeverAsksForTheMicrophoneIsRefused() {
        var list = CallAppList(apps: [])
        for category in ["public.app-category.video", "public.app-category.entertainment"] {
            XCTAssertThrowsError(try list.add(AppRef(bundleID: "com.example.films", name: "Films"),
                                              traits: AppTraits(category: category), ownBundleID: "x")) {
                XCTAssertEqual($0 as? AppListError, .musicApp("Films"))
            }
        }
        XCTAssertTrue(list.apps.isEmpty)
    }

    func testAppWithNoCategoryOrAnotherCategoryCanBeAdded() throws {
        var list = CallAppList(apps: [])
        try list.add(AppRef(bundleID: "com.example.plain", name: "Plain"), ownBundleID: "x")
        try list.add(AppRef(bundleID: "com.example.chat", name: "Chat"),
                     traits: AppTraits(category: "public.app-category.social-networking"), ownBundleID: "x")
        XCTAssertEqual(list.apps.count, 2)
    }

    func testTraitsAreReadFromAnAppBundle() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("traits-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        func makeApp(_ file: String, _ info: [String: Any]) throws -> URL {
            let app = folder.appendingPathComponent(file)
            try FileManager.default.createDirectory(at: app.appendingPathComponent("Contents"), withIntermediateDirectories: true)
            let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            try data.write(to: app.appendingPathComponent("Contents/Info.plist"))
            return app
        }
        let call = try makeApp("Rooms.app", [
            "CFBundleIdentifier": "com.example.rooms", "CFBundleName": "Rooms",
            "LSApplicationCategoryType": "public.app-category.video",
            "NSMicrophoneUsageDescription": "So that others can hear you",
        ])
        let found = try XCTUnwrap(CallAppCandidate(appURL: call))
        XCTAssertEqual(found.app, AppRef(bundleID: "com.example.rooms", name: "Rooms"))
        XCTAssertEqual(found.traits, AppTraits(category: "public.app-category.video", asksForMicrophone: true))

        let player = try makeApp("Films.app", [
            "CFBundleIdentifier": "com.example.films", "CFBundleDisplayName": "Films Pro", "CFBundleName": "Films",
            "LSApplicationCategoryType": "public.app-category.video",
        ])
        let films = try XCTUnwrap(CallAppCandidate(appURL: player))
        XCTAssertEqual(films.app.name, "Films Pro")
        XCTAssertEqual(films.traits, AppTraits(category: "public.app-category.video", asksForMicrophone: false))

        // An empty usage text is not a request for the microphone.
        let blank = try makeApp("Blank.app", ["CFBundleIdentifier": "com.example.blank", "NSMicrophoneUsageDescription": " "])
        let blankFound = try XCTUnwrap(CallAppCandidate(appURL: blank))
        XCTAssertEqual(blankFound.app.name, "Blank")
        XCTAssertFalse(blankFound.traits.asksForMicrophone)

        XCTAssertNil(CallAppCandidate(appURL: folder.appendingPathComponent("Missing.app")))
    }

    /// The same rules against the apps installed on this Mac. Each one is
    /// skipped where the app is not installed.
    func testInstalledAppsOnThisMac() throws {
        let expected: [(path: String, allowed: Bool)] = [
            ("/Applications/GatherV2.app", true),
            ("/Applications/Discord.app", true),
            ("/Applications/Signal.app", true),
            ("/Applications/Spotify.app", false),
            ("/System/Applications/Music.app", false),
            ("/System/Applications/TV.app", false),
            ("/System/Applications/Podcasts.app", false),
            ("/Applications/VLC.app", false),
            ("/System/Applications/QuickTime Player.app", false),
            ("/Applications/YouTube Music.app", false),
        ]
        var checked = 0
        for (path, allowed) in expected {
            guard let candidate = CallAppCandidate(appURL: URL(fileURLWithPath: path)) else { continue }
            checked += 1
            var list = CallAppList(apps: [])
            if allowed {
                XCTAssertNoThrow(try list.add(candidate.app, traits: candidate.traits, ownBundleID: "x"), path)
            } else {
                XCTAssertThrowsError(try list.add(candidate.app, traits: candidate.traits, ownBundleID: "x"), path) {
                    XCTAssertEqual($0 as? AppListError, .musicApp(candidate.app.name), path)
                }
            }
        }
        try XCTSkipIf(checked == 0, "none of the apps is installed here")
        print("checked \(checked) installed apps")
    }

    func testMusicAppInAStoredListIsDropped() {
        let list = CallAppList(apps: [AppRef(bundleID: "com.spotify.client", name: "Spotify"),
                                      AppRef(bundleID: "us.zoom.xos", name: "Zoom")])
        XCTAssertEqual(list.apps.map(\.name), ["Zoom"])
    }

    func testMusicProcessIsNeverMatchedEvenUnderAnAllowedApp() {
        // A music process that macOS holds an allowed app responsible for.
        let process = ProcessDescriptor(pid: 201, bundleID: "com.spotify.client.helper", responsiblePID: 100)
        XCTAssertNil(CallAppList().owner(of: process, running: [slack, spotify]))
    }

    func testBrowsersAreOffByDefault() {
        let process = ProcessDescriptor(pid: 300, bundleID: "com.apple.Safari")
        XCTAssertNil(CallAppList().owner(of: process, running: [safari]))
    }

    func testBrowserCannotBeAddedToTheSavedList() {
        var list = CallAppList()
        XCTAssertThrowsError(try list.add(CallAppList.browsers[0], ownBundleID: "x")) {
            XCTAssertEqual($0 as? AppListError, .browserNotAllowedHere("Safari"))
        }
    }

    func testBrowserTurnedOnForOneRecordingMatchesIncludingItsHelpers() {
        var list = CallAppList()
        list.setBrowser(CallAppList.browsers[0], on: true)
        XCTAssertEqual(list.owner(of: ProcessDescriptor(pid: 300, bundleID: "com.apple.Safari"), running: [safari])?.name, "Safari")
        let webkit = ProcessDescriptor(pid: 301, bundleID: "com.apple.WebKit.GPU", responsiblePID: 300)
        XCTAssertEqual(list.owner(of: webkit, running: [safari])?.name, "Safari")
        list.clearBrowsers()
        XCTAssertNil(list.owner(of: webkit, running: [safari]))
        XCTAssertEqual(CallAppList.browserWarning("Safari"), "Music or video playing in Safari will be heard too.")
    }

    func testOwnAppCannotBeAdded() {
        var list = CallAppList()
        XCTAssertThrowsError(try list.add(AppRef(bundleID: "dev.example.me", name: "Me"), ownBundleID: "dev.example.me"))
    }

    func testRunningAppsKeepsListOrder() {
        let zoom = RunningAppInfo(pid: 700, bundleID: "us.zoom.xos")
        XCTAssertEqual(CallAppList().runningApps([zoom, spotify, slack]).map(\.name), ["Slack", "Zoom"])
    }
}
