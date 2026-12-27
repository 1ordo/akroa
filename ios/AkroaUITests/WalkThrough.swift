// SPDX-License-Identifier: LicenseRef-Akroa
import XCTest

/// Walks the app by hand, the way a person would, and keeps a picture of each screen.
/// Run it in a simulator against a server that answers, see the README.
/// The pictures go to the folder named by TEST_RUNNER_SHOTS, when that is set.
final class WalkThrough: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() {
        continueAfterFailure = false
    }

    private func shot(_ name: String) {
        guard let folder = ProcessInfo.processInfo.environment["SHOTS"] else { return }
        let url = URL(fileURLWithPath: folder).appendingPathComponent("walk-\(name).png")
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: url)
    }

    private func press(_ label: String, file: StaticString = #filePath, line: UInt = #line) {
        let button = app.buttons[label].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 8), "no button \"\(label)\"", file: file, line: line)
        button.tap()
    }

    /// First launch: the three steps, then the main screen with nothing set up.
    func testFirstRun() {
        // An empty stored-settings value makes the app start as if it were new.
        app.launchArguments = ["-settings.v1", "", "-AppleLanguages", "(en)"]
        app.launch()
        XCTAssertTrue(app.staticTexts["One button. It records only while it's on."].waitForExistence(timeout: 10))
        press("Continue")
        shot("first-2-microphone")
        if app.buttons["Allow microphone"].exists {
            press("Allow microphone")
            let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Allow"]
            if allow.waitForExistence(timeout: 5) { allow.tap() }
        }
        press("Continue")
        shot("first-3-notifications")
        press("Not now")
        XCTAssertTrue(app.staticTexts["Ready"].waitForExistence(timeout: 8))
        shot("first-4-home")
    }

    /// The main screen, settings, the list, one recording and its export.
    func testAround() {
        app.launchArguments = ["-test_skip_onboarding", "YES", "-AppleLanguages", "(en)"]
        // The page of a recording needs a server. Name one with TEST_RUNNER_SERVER and TEST_RUNNER_TOKEN,
        // such as the demo server with its made-up recordings. Without one the walk ends at the list.
        let env = ProcessInfo.processInfo.environment
        let server = env["SERVER"].flatMap { $0.isEmpty ? nil : $0 }
        if let server, let token = env["TOKEN"] {
            app.launchArguments += ["-test_server", server, "-test_token", token]
        }
        app.launch()
        XCTAssertTrue(app.staticTexts["Ready"].waitForExistence(timeout: 10))
        press("Private")
        shot("home-private")
        press("Work")

        press("Settings")
        XCTAssertTrue(app.staticTexts["Settings"].waitForExistence(timeout: 8))
        shot("settings-1")
        app.swipeUp()
        shot("settings-2")
        press("Close")

        press("Recordings")
        shot("recordings")
        guard server != nil else { return }                         // no server, so no page to open
        // The made-up call with points and a transcript in two languages.
        let first = app.scrollViews.buttons.containing(NSPredicate(format: "label CONTAINS 'Weekly call'")).firstMatch
        guard first.waitForExistence(timeout: 15) else { return XCTFail("the server's recordings are not in the list") }
        first.tap()
        XCTAssertTrue(app.staticTexts["POINTS"].waitForExistence(timeout: 15) || app.staticTexts["Points"].exists)
        shot("recording-1")
        app.swipeUp()
        shot("recording-2")
        press("Copy")
        XCTAssertTrue(app.buttons["Copied"].waitForExistence(timeout: 5))
        shot("recording-copied")
        press("Save as PDF")
        sleep(3)
        shot("recording-pdf-sheet")
    }
}
