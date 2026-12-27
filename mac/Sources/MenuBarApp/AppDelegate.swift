// SPDX-License-Identifier: LicenseRef-Akroa
import AppCore
import AppKit
import Combine

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var model: AppModel!
    private var statusItem: StatusItemController!
    private var windows: Windows!
    private var pill: PillController!
    private var cancellables: Set<AnyCancellable> = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = mainMenu()
        model = AppModel()
        windows = Windows(model: model)
        pill = PillController(model: model)
        statusItem = StatusItemController(model: model)
        statusItem.openSettings = { [weak self] in self?.windows.showSettings() }
        statusItem.openRecordings = { [weak self] in self?.windows.showRecordings() }
        for url in waitingFiles { bringIn(url) }
        waitingFiles = []

        model.$settings
            .map(\.showPill)
            .removeDuplicates()
            .sink { [weak self] show in self?.pill.setVisible(show) }
            .store(in: &cancellables)

        if !model.settings.finishedFirstLaunch { windows.showOnboarding() }
        takePictureIfAsked()
    }

    /// `--picture <file>`: opens the Recordings window on the newest recording
    /// the server has, waits for its points, and saves a picture of the window.
    private func takePictureIfAsked() {
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(of: "--picture"), index + 1 < arguments.count else { return }
        let file = URL(fileURLWithPath: arguments[index + 1])
        let newest = model.recordings.first { $0.upload.phase == .confirmed }?.clientID
        windows.showRecordings(select: newest)
        Task {
            for _ in 0..<60 {
                try? await Task.sleep(for: .milliseconds(500))
                model.loadResults()
                guard let newest else { continue }
                if model.results[newest]?.isSettled == true, model.connection == .connected { break }
            }
            try? await Task.sleep(for: .milliseconds(700))
            windows.writePicture(to: file)
        }
    }

    /// Opening the app again while it runs shows its window, so there is
    /// something to see besides the menu bar button.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        windows.showRecordings()
        return false
    }

    /// Files that arrived before the app finished launching.
    private var waitingFiles: [URL] = []

    /// A sound file opened with the app, or dropped on its icon, is brought in
    /// as a Private recording. Nothing is recorded.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.isFileURL {
            if model == nil { waitingFiles.append(url) } else { bringIn(url) }
        }
    }

    private func bringIn(_ url: URL) {
        windows.showRecordings()
        Task {
            if let id = await model.importSound(url) { windows.showRecordings(select: id) }
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Quitting mid-recording closes the files properly first.
        model.stopAndWait(reason: .user)
        return .terminateNow
    }

    /// There is no menu bar of its own to see, but without these items the
    /// usual keys (paste a token, close a window, quit) do nothing.
    private func mainMenu() -> NSMenu {
        let main = NSMenu()

        let app = NSMenu()
        app.addItem(withTitle: "Quit \(AppInfo.current.name)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        main.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = app

        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        main.addItem(withTitle: "Edit", action: nil, keyEquivalent: "").submenu = edit

        let window = NSMenu(title: "Window")
        window.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        main.addItem(withTitle: "Window", action: nil, keyEquivalent: "").submenu = window
        return main
    }
}
