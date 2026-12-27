// SPDX-License-Identifier: LicenseRef-Akroa
import AppCore
import AppKit
import SwiftUI

/// The Settings and first-launch windows. A menu bar app has no Dock icon, so
/// it has to bring itself forward when it shows one.
@MainActor
final class Windows: NSObject, NSWindowDelegate {
    private let model: AppModel
    private var settings: NSWindow?
    private var onboarding: NSWindow?
    private var recordings: NSWindow?

    init(model: AppModel) {
        self.model = model
    }

    func showSettings() {
        if settings == nil {
            settings = window(titled: "\(AppInfo.current.name) Settings", SettingsView(model: model))
        }
        present(settings)
    }

    /// The list of recordings, with the one named picked.
    func showRecordings(select id: UUID? = nil) {
        if recordings == nil || id != nil {
            let view = RecordingsView(model: model, selection: id)
            if let recordings {
                recordings.contentViewController = NSHostingController(rootView: view)
            } else {
                let new = window(titled: AppInfo.current.name, view)
                new.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
                new.titlebarAppearsTransparent = true
                new.titleVisibility = .hidden
                new.setContentSize(NSSize(width: 940, height: 620))
                new.contentMinSize = NSSize(width: 860, height: 560)
                new.setFrameAutosaveName("recordings")
                new.center()
                recordings = new
            }
        }
        present(recordings)
    }

    /// Draws the Recordings window, as it is now, into a PNG file. The app
    /// draws itself, so this needs no screen recording permission.
    func writePicture(to url: URL) {
        guard let content = recordings?.contentView,
              let bitmap = content.bitmapImageRepForCachingDisplay(in: content.bounds) else { return }
        content.cacheDisplay(in: content.bounds, to: bitmap)
        try? bitmap.representation(using: .png, properties: [:])?.write(to: url)
    }

    func showOnboarding() {
        if onboarding == nil {
            onboarding = window(titled: "Welcome to \(AppInfo.current.name)", OnboardingView(model: model) { [weak self] in
                self?.onboarding?.close()
            })
        }
        present(onboarding)
    }

    private func window(titled title: String, _ view: some View) -> NSWindow {
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.title = title
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.backgroundColor = Brand.groundNS
        window.delegate = self
        window.center()
        return window
    }

    private func present(_ window: NSWindow?) {
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow else { return }
        if closing === onboarding {
            // Closing it any way counts: it should not come back at every launch.
            model.settings.finishedFirstLaunch = true
            onboarding = nil
        }
    }
}
