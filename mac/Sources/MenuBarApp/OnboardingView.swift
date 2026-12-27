// SPDX-License-Identifier: LicenseRef-Akroa
import AppCore
import SwiftUI

/// First launch: what the app does, then one permission at a time, each with
/// the reason it is needed.
struct OnboardingView: View {
    @ObservedObject var model: AppModel
    var finish: () -> Void
    @State var step = 0

    private var name: String { AppInfo.current.name }
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Group {
            switch step {
            case 0: intro
            case 1: microphone
            case 2: appAudio
            default: ready
            }
            }
            .animation(still ? nil : .easeOut(duration: 0.14), value: step)
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                // Where you are: four short bars, the current one in the accent.
                HStack(spacing: 4) {
                    ForEach(0..<4, id: \.self) { index in
                        Capsule().fill(index == step ? Brand.accent : Brand.line).frame(width: index == step ? 18 : 8, height: 4)
                    }
                }
                .animation(still ? nil : Brand.ease, value: step)
                .accessibilityElement()
                .accessibilityLabel("Step \(step + 1) of 4")
                Spacer()
                if step > 0 { Button("Back") { step -= 1 }.buttonStyle(QuietButton()) }
                Button(step == 3 ? "Done" : "Continue") {
                    if step == 3 { finish() } else { step += 1 }
                }
                .buttonStyle(FilledButton())
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 480, height: 340)
        .background(Brand.ground)
        .foregroundStyle(Brand.ink)
        .tint(Brand.accent)
        .onAppear { model.refreshPermissions() }
    }

    private func page(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                MarkTile(size: 34)
                Text(name).font(.system(size: 15, weight: .semibold))
            }
            .padding(.bottom, 8)
            Text(title).font(.system(size: 21, weight: .semibold)).kerning(-0.4).accessibilityAddTraits(.isHeader)
            content()
        }
        .font(.system(size: 13.5))
        .lineSpacing(2)
        .id(title)
        .transition(.opacity)
    }

    private var intro: some View {
        page("\(name) records only while the button is on") {
            Text("One click on the menu bar button starts a recording. One more click stops it. Nothing ever starts by itself, not even when a call begins.")
            Text("While it records, the dot in the button turns red and a timer runs beside it.")
                .foregroundStyle(Brand.soft)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var microphone: some View {
        page("Your microphone") {
            Text("\(name) needs the microphone to record your side of a call, or the room when no call app is open. It listens only while a recording is on.")
            PermissionRow(title: "Microphone", state: model.microphonePermission, ask: model.askForMicrophone)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var appAudio: some View {
        page("The other side of the call") {
            Text("To record what the others say, \(name) listens to the call apps on your list, such as Slack and Zoom, and to nothing else. Music apps are never recorded. macOS calls this permission System Audio Recording.")
            PermissionRow(title: "Sound from call apps", state: model.appAudioPermission, ask: model.askForAppAudio)
            Text("Without it, calls are recorded from your microphone only, and the menu says so.")
                .foregroundStyle(Brand.soft)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var ready: some View {
        page("Ready") {
            Text("Click the button in the menu bar to record. Right-click it for the mode, Forget Last 10 Minutes and Settings.")
            Text("In Settings you can set a keyboard shortcut, show a floating pill and add a server. Until a server is set, recordings stay on this Mac.")
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}
