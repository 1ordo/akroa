// SPDX-License-Identifier: LicenseRef-Akroa
import AppKit

// The sound check runs instead of the app when asked for on the command line.
if SoundCheck.requested { SoundCheck.run() }
// The same for the browser link: one tab's sound, microphone closed.
if TabCheck.requested { TabCheck.run() }
// Saves a server address and token without opening a window.
if Connect.requested { Connect.run() }

// A menu bar app: no Dock icon, no main window.
MainActor.assumeIsolated {
    let app = NSApplication.shared
    // Renders the windows to image files, for reviewing the interface.
    if Snapshots.requested { Snapshots.run() }
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    // The delegate must outlive this block: NSApplication holds it weakly.
    withExtendedLifetime(delegate) {
        app.run()
    }
}
