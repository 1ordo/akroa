// SPDX-License-Identifier: LicenseRef-Akroa
import AppCore
import SwiftUI

/// Three steps before the first recording: what the app is, the microphone, notifications.
struct OnboardingView: View {
    @EnvironmentObject private var model: Model
    @State private var step = 0
    @State private var mic = Permissions.microphone()
    @State private var notifications = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Mark().frame(width: 40).padding(.top, 48)
            if step > 0 { Text(L("onb_step", step, 2)).font(.system(size: 13, weight: .semibold)).foregroundStyle(Ink.soft) }
            switch step {
            case 0:
                page("onb_welcome_title", "onb_welcome_body")
                Spacer()
                Button(L("onb_continue")) { step = 1 }.buttonStyle(Solid())
            case 1:
                page("onb_mic_title", "onb_mic_body")
                if mic == .granted { good("onb_mic_granted") }
                if mic == .denied { Text(L("onb_mic_denied")).foregroundStyle(Ink.red) }
                Spacer()
                if mic == .granted {
                    Button(L("onb_continue")) { step = 2 }.buttonStyle(Solid())
                } else if mic == .denied {
                    Button(L("open_settings")) { openSettings() }.buttonStyle(Solid())
                    Button(L("not_now")) { step = 2 }.buttonStyle(Outline())
                } else {
                    Button(L("onb_mic_allow")) {
                        Permissions.requestMicrophone { _ in DispatchQueue.main.async { mic = Permissions.microphone() } }
                    }
                    .buttonStyle(Solid())
                }
            default:
                page("onb_notif_title", "onb_notif_body")
                if notifications { good("onb_notif_granted") }
                Spacer()
                if notifications {
                    Button(L("onb_done"), action: finish).buttonStyle(Solid())
                } else {
                    Button(L("onb_notif_allow")) { Notify.ask { allowed in if allowed { notifications = true } else { finish() } } }.buttonStyle(Solid())
                    Button(L("not_now"), action: finish).buttonStyle(Outline())
                }
            }
        }
        .padding(.horizontal, 28).padding(.bottom, 28)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(Ink.paper)
        .onAppear { Notify.allowed { notifications = $0 } }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in mic = Permissions.microphone() }
    }

    private func page(_ title: String, _ body: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L(title)).font(.system(size: 30, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
            Text(L(body)).font(.system(size: 17)).foregroundStyle(Ink.soft).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func good(_ key: String) -> some View {
        Label(L(key), systemImage: "checkmark").font(.system(size: 15, weight: .medium)).foregroundStyle(Ink.work)
    }

    private func finish() {
        model.settings.finishedFirstLaunch = true
    }

    private func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
    }
}
