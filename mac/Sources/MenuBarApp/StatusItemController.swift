// SPDX-License-Identifier: LicenseRef-Akroa
import AppCore
import AppKit
import Combine

/// The one button in the menu bar. A click starts or stops; a right click (or
/// Control-click) opens the menu.
@MainActor
final class StatusItemController: NSObject, NSMenuDelegate {
    private let model: AppModel
    private let statusItem: NSStatusItem
    private let menu = NSMenu()
    private var timer: Timer?
    private var cancellables: Set<AnyCancellable> = []
    var openSettings: () -> Void = {}
    var openRecordings: () -> Void = {}

    init(model: AppModel) {
        self.model = model
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()
        menu.delegate = self
        menu.autoenablesItems = false

        if let button = statusItem.button {
            button.target = self
            button.action = #selector(clicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.imagePosition = .imageLeading
            button.setAccessibilityRole(.button)
        }

        // Redraw on any change. The model publishes before it changes, so wait a turn.
        model.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &cancellables)
        refresh()
    }

    // MARK: clicks

    @objc private func clicked(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        let wantsMenu = event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true
        if wantsMenu {
            showMenu()
        } else {
            model.toggle()
            refresh()
        }
    }

    func showMenu() {
        model.refreshPredictedMode()
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    // MARK: the button's look

    private func refresh() {
        guard let button = statusItem.button else { return }
        let name = AppInfo.current.name
        if model.isRecording {
            let warning = !(model.status?.warnings.isEmpty ?? true)
            if warning {
                let config = NSImage.SymbolConfiguration(paletteColors: [.white, Brand.accentNS])
                button.image = NSImage(systemSymbolName: "exclamationmark.circle.fill", accessibilityDescription: nil)?
                    .withSymbolConfiguration(config)
                button.image?.isTemplate = false
            } else {
                button.image = Brand.menuBarImage(recording: true)
            }
            updateTitle()
            if timer == nil {
                let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
                    Task { @MainActor in self?.updateTitle() }
                }
                RunLoop.main.add(t, forMode: .common)
                timer = t
            }
            button.toolTip = "\(name) is recording. Click to stop."
        } else {
            timer?.invalidate()
            timer = nil
            let attention = !model.notices.isEmpty || model.uploadNeedsAttention
            if attention, let sign = NSImage(systemSymbolName: "exclamationmark.circle", accessibilityDescription: nil) {
                sign.isTemplate = true
                button.image = sign
            } else {
                button.image = Brand.menuBarImage(recording: false)
            }
            button.attributedTitle = NSAttributedString(string: "")
            button.toolTip = "\(name). Click to record, right-click for the menu."
            button.setAccessibilityLabel("\(name), not recording")
            button.setAccessibilityHelp("Press to start recording in \(model.mode.title) mode.")
        }
        button.setAccessibilityCustomActions([
            NSAccessibilityCustomAction(name: "Show menu") { [weak self] in
                self?.showMenu()
                return true
            },
        ])
    }

    private func updateTitle() {
        guard let button = statusItem.button, model.isRecording, let started = model.startedAt else { return }
        let elapsed = Self.clock(Date().timeIntervalSince(started))
        let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize(for: .regular), weight: .medium)
        button.attributedTitle = NSAttributedString(string: " \(elapsed)", attributes: [.font: font])
        let warnings = model.status?.warnings.count ?? 0
        button.setAccessibilityLabel("\(AppInfo.current.name), recording, \(model.mode.title) mode, \(Self.spoken(Date().timeIntervalSince(started)))"
            + (warnings > 0 ? ", \(warnings) warning\(warnings == 1 ? "" : "s")" : ""))
        button.setAccessibilityHelp("Press to stop recording.")
    }

    static func clock(_ interval: TimeInterval) -> String {
        let total = max(0, Int(interval))
        let (h, m, s) = (total / 3600, (total / 60) % 60, total % 60)
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    static func spoken(_ interval: TimeInterval) -> String {
        let f = DateComponentsFormatter()
        f.unitsStyle = .full
        f.allowedUnits = interval >= 3600 ? [.hour, .minute] : [.minute, .second]
        return f.string(from: max(0, interval)) ?? ""
    }

    // MARK: the menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        let toggle = item(model.isRecording ? "Stop Recording" : "Start Recording", #selector(toggleRecording))
        if let shortcut = model.settings.shortcut { toggle.title += "    \(shortcut.display)" }
        menu.addItem(toggle)

        menu.addItem(header("Mode"))
        for mode in RecordingMode.allCases {
            let entry = item(mode.title, #selector(pickMode(_:)))
            entry.representedObject = mode.rawValue
            entry.state = model.mode == mode ? .on : .off
            entry.indentationLevel = 1
            menu.addItem(entry)
        }

        menu.addItem(.separator())
        for line in statusLines() { menu.addItem(info(line.text, warning: line.warning)) }

        if model.isRecording {
            let browsers = model.runningBrowsers
            if !browsers.isEmpty {
                let parent = NSMenuItem(title: "Include a Browser for This Recording", action: nil, keyEquivalent: "")
                let sub = NSMenu()
                for browser in browsers {
                    let entry = item(browser.name, #selector(toggleBrowser(_:)))
                    entry.representedObject = browser.bundleID
                    entry.state = model.browsersOn.contains(browser) ? .on : .off
                    sub.addItem(entry)
                }
                parent.submenu = sub
                menu.addItem(parent)
                for browser in model.browsersOn {
                    menu.addItem(info(CallAppList.browserWarning(browser.name), warning: true))
                }
            }
        }

        if !model.notices.isEmpty {
            menu.addItem(.separator())
            for notice in model.notices { menu.addItem(info(notice, warning: true)) }
            menu.addItem(item("Dismiss", #selector(dismissNotices)))
        }

        menu.addItem(.separator())
        if !model.isRecording, let last = model.lastRecording {
            let length = Self.clock((last.endedAt ?? last.startedAt).timeIntervalSince(last.startedAt))
            let parent = NSMenuItem(title: "Last Recording: \(AppModel.time(last.startedAt)), \(length), \(last.mode.title)",
                                    action: nil, keyEquivalent: "")
            let sub = NSMenu()
            sub.addItem(header("Change Its Mode"))
            for mode in RecordingMode.allCases {
                let entry = item(mode.title, #selector(pickLastMode(_:)))
                entry.representedObject = mode.rawValue
                entry.state = last.mode == mode ? .on : .off
                sub.addItem(entry)
            }
            parent.submenu = sub
            menu.addItem(parent)
        }
        let forgetItem = item("Forget Last 10 Minutes", #selector(forgetLast))
        forgetItem.isEnabled = model.forgetDescription != nil
        menu.addItem(forgetItem)

        menu.addItem(.separator())
        if let line = model.uploadLine { menu.addItem(info(line, warning: model.uploadNeedsAttention)) }
        if model.uploads.serverSet, model.uploads.waiting + model.uploads.failed + model.uploads.pendingOps + model.uploads.failedOps > 0 {
            menu.addItem(item("Try Uploading Now", #selector(retryUploads)))
        }
        menu.addItem(item("Recordings…", #selector(showRecordings)))
        menu.addItem(item("Open Recordings Folder", #selector(openFolder)))
        let settings = item("Settings…", #selector(showSettings))
        settings.keyEquivalent = ","
        menu.addItem(settings)
        menu.addItem(.separator())
        let quit = item("Quit \(AppInfo.current.name)", #selector(quit))
        quit.keyEquivalent = "q"
        menu.addItem(quit)
    }

    private func statusLines() -> [(text: String, warning: Bool)] {
        guard model.isRecording else {
            let apps = model.callAppsRunning
            let what = apps.isEmpty
                ? "Next recording: the room, through the microphone"
                : "Next recording: \(apps.map(\.name).joined(separator: ", ")) and the microphone"
            return [(what, false)]
        }
        guard let status = model.status else { return [("Starting…", false)] }
        var lines: [(String, Bool)] = []
        let mic = status.microphoneName ?? "microphone"
        if status.source == .call {
            let apps = status.apps.isEmpty ? "call apps" : status.apps.map(\.name).joined(separator: ", ")
            lines.append(("Recording \(apps) and \(mic)", false))
        } else {
            lines.append(("Recording the room through \(mic)", false))
        }
        if !status.isWriting { lines.append(("Quiet for a while. Waiting for the next sound.", false)) }
        if status.echoCancelling { lines.append(("Echo cancelling is on", false)) }
        for warning in status.warnings { lines.append((warning.message, true)) }
        return lines
    }

    private func item(_ title: String, _ action: Selector) -> NSMenuItem {
        let entry = NSMenuItem(title: title, action: action, keyEquivalent: "")
        entry.target = self
        return entry
    }

    private func header(_ title: String) -> NSMenuItem {
        let entry = NSMenuItem.sectionHeader(title: title)
        return entry
    }

    /// A line of text in the menu. Disabled items are still read by VoiceOver.
    private func info(_ text: String, warning: Bool) -> NSMenuItem {
        let entry = NSMenuItem(title: text, action: nil, keyEquivalent: "")
        entry.isEnabled = false
        if warning {
            entry.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: "Warning")
            entry.image?.isTemplate = true
        }
        return entry
    }

    @objc private func toggleRecording() { model.toggle() }
    @objc private func pickMode(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let mode = RecordingMode(rawValue: raw) { model.setMode(mode) }
    }
    @objc private func toggleBrowser(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String,
              let browser = CallAppList.browsers.first(where: { $0.bundleID == id }) else { return }
        model.setBrowser(browser, on: sender.state != .on)
    }
    @objc private func dismissNotices() { model.dismissNotices() }
    @objc private func pickLastMode(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let mode = RecordingMode(rawValue: raw) { model.setLastRecordingMode(mode) }
    }
    @objc private func retryUploads() { model.retryUploads() }
    @objc private func forgetLast() { Self.confirmAndForget(model) }

    /// While recording, forgetting is instant: it is the panic button. With
    /// nothing recording it asks first, because it reaches back into a
    /// finished recording and can't be undone.
    static func confirmAndForget(_ model: AppModel) {
        guard let what = model.forgetDescription else { return }
        if model.isRecording {
            model.forgetLastTenMinutes()
            return
        }
        let alert = NSAlert()
        alert.messageText = "Forget \(what)?"
        alert.informativeText = "That sound is removed from this Mac, and from the server if it was already uploaded. This can't be undone."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Forget")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn { model.forgetLastTenMinutes() }
    }
    @objc private func openFolder() { model.openRecordingsFolder() }
    @objc private func showSettings() { openSettings() }
    @objc private func showRecordings() { openRecordings() }
    @objc private func quit() { NSApp.terminate(nil) }
}
