// SPDX-License-Identifier: LicenseRef-Akroa
import AppCore
import AppKit
import Combine
import SwiftUI

/// The small floating control that stays on top: the same button as the menu
/// bar, the timer and the mode.
struct PillView: View {
    @ObservedObject var model: AppModel

    private var warning: String? {
        if let first = model.status?.warnings.first { return first.message }
        return model.isRecording ? nil : model.notices.first
    }

    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        HStack(spacing: 9) {
            Button(action: model.toggle) {
                // A dot to start, a square to stop.
                RoundedRectangle(cornerRadius: model.isRecording ? 2.5 : 6)
                    .fill(Brand.accent)
                    .frame(width: model.isRecording ? 11 : 12, height: model.isRecording ? 11 : 12)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(model.isRecording ? "Stop recording" : "Start recording")
            .help(model.isRecording ? "Stop recording" : "Start recording")

            if model.isRecording, let started = model.startedAt {
                TimelineView(.periodic(from: started, by: 1)) { context in
                    Text(StatusItemController.clock(context.date.timeIntervalSince(started)))
                        .font(.system(size: 13, weight: .medium).monospacedDigit())
                        .accessibilityLabel("Recording for \(StatusItemController.spoken(context.date.timeIntervalSince(started)))")
                }
            }

            Menu {
                ForEach(RecordingMode.allCases, id: \.self) { mode in
                    Button {
                        model.setMode(mode)
                    } label: {
                        if model.mode == mode { Label(mode.title, systemImage: "checkmark") } else { Text(mode.title) }
                    }
                }
            } label: {
                Text(model.mode.title).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(model.mode.tint)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityLabel("Mode")
            .accessibilityValue(model.mode.title)

            if let warning {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(Brand.accent)
                    .help(warning)
                    .accessibilityLabel("Warning: \(warning)")
            }
        }
        .padding(.leading, 9)
        .padding(.trailing, 12)
        .padding(.vertical, 6)
        .background(Brand.card, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Brand.line))
        .padding(6) // room for the shadow
        .animation(still ? nil : .easeOut(duration: 0.12), value: model.isRecording)
    }
}

private final class PillPanel: NSPanel {
    // A borderless panel refuses the keyboard unless told otherwise, and then
    // the button could not be reached with Tab or VoiceOver.
    override var canBecomeKey: Bool { true }
}

@MainActor
final class PillController {
    private let model: AppModel
    private var panel: NSPanel?

    init(model: AppModel) {
        self.model = model
    }

    func setVisible(_ visible: Bool) {
        if visible {
            show()
        } else {
            panel?.orderOut(nil)
        }
    }

    private func show() {
        if panel == nil {
            let host = NSHostingController(rootView: PillView(model: model))
            host.sizingOptions = [.preferredContentSize]
            let new = PillPanel(contentRect: NSRect(x: 0, y: 0, width: 150, height: 44),
                                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            new.contentViewController = host
            new.isFloatingPanel = true
            new.level = .floating
            new.hidesOnDeactivate = false
            new.becomesKeyOnlyIfNeeded = true
            new.isOpaque = false
            new.backgroundColor = .clear
            new.hasShadow = true
            new.isMovableByWindowBackground = true
            new.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            new.title = "\(AppInfo.current.name) pill"
            new.setAccessibilityLabel("\(AppInfo.current.name) floating control")
            // Top right, under the menu bar, until the user drags it somewhere.
            if !new.setFrameUsingName("pill"), let screen = NSScreen.main {
                let area = screen.visibleFrame
                new.setFrameTopLeftPoint(NSPoint(x: area.maxX - 190, y: area.maxY - 12))
            }
            new.setFrameAutosaveName("pill")
            panel = new
        }
        panel?.orderFrontRegardless()
    }
}
