// SPDX-License-Identifier: LicenseRef-Akroa
import AppCore
import AppKit
import SwiftUI

/// A button that records the next key combination as the shortcut.
struct ShortcutField: NSViewRepresentable {
    @Binding var shortcut: Shortcut?
    /// Called with true while it is listening, so the live shortcut can be
    /// switched off and pressing it does not start a recording.
    var onCapturing: (Bool) -> Void

    func makeNSView(context: Context) -> ShortcutButton {
        let button = ShortcutButton()
        button.onChange = { shortcut = $0 }
        button.onCapturing = onCapturing
        button.shortcut = shortcut
        return button
    }

    func updateNSView(_ button: ShortcutButton, context: Context) {
        button.onChange = { shortcut = $0 }
        button.onCapturing = onCapturing
        if button.shortcut != shortcut { button.shortcut = shortcut }
    }
}

final class ShortcutButton: NSButton {
    var shortcut: Shortcut? { didSet { refresh() } }
    var onChange: (Shortcut?) -> Void = { _ in }
    var onCapturing: (Bool) -> Void = { _ in }
    private var monitor: Any?
    private var capturing = false { didSet { refresh() } }

    init() {
        super.init(frame: .zero)
        bezelStyle = .rounded
        setButtonType(.momentaryPushIn)
        target = self
        action = #selector(pressed)
        setAccessibilityLabel("Shortcut to start and stop recording")
        refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    private func refresh() {
        if capturing {
            title = "Press keys…"
            setAccessibilityValue("Listening. Press the keys for the shortcut, or Escape to cancel.")
        } else {
            title = shortcut?.display ?? "Record Shortcut"
            setAccessibilityValue(shortcut?.spoken ?? "None")
        }
    }

    @objc private func pressed() {
        capturing ? end() : begin()
    }

    private func begin() {
        capturing = true
        onCapturing(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.capturing else { return event }
            if event.keyCode == 53 { // Escape
                self.end()
            } else if let new = Shortcut(event: event) {
                self.shortcut = new
                self.onChange(new)
                self.end()
            } else {
                NSSound.beep()
            }
            return nil
        }
    }

    private func end() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        capturing = false
        onCapturing(false)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil, capturing { end() }
    }
}
