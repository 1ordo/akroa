// SPDX-License-Identifier: LicenseRef-Akroa
import AppCore
import LocalAuthentication
import SwiftUI

/// The one thing SwiftUI has no word for: iOS waking the app for an upload it finished.
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        BackgroundUploads.shared.woke(then: completionHandler)
    }
}

@main
struct AkroaApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = Model()
    @Environment(\.scenePhase) private var phase
    @State private var locked = UserDefaults.standard.bool(forKey: "app_lock")

    var body: some Scene {
        WindowGroup {
            ZStack {
                Ink.paper.ignoresSafeArea()
                if !model.settings.finishedFirstLaunch {
                    OnboardingView()
                } else {
                    HomeView()
                }
                if locked && model.appLock { LockView { locked = false } }
            }
            .environmentObject(model)
            .tint(Ink.ink)
            .onOpenURL { _ = model.open($0.absoluteString) }
            .onChange(of: phase) { _, new in
                switch new {
                case .active: model.cameToFront()
                case .background:
                    model.wentToBack()
                    // A recording that is running keeps going. Only the screens are locked.
                    if model.appLock { locked = true }
                default: break
                }
            }
        }
    }
}

/// Shown over everything while the app lock is on and nobody has unlocked.
struct LockView: View {
    let unlocked: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Mark().frame(width: 44)
            Text(L("lock_title")).font(.system(size: 24, weight: .semibold))
            Text(L("lock_body")).foregroundStyle(Ink.soft).multilineTextAlignment(.center)
            Button(L("lock_unlock"), action: ask).buttonStyle(Solid()).padding(.top, 10)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Ink.paper)
        .onAppear(perform: ask)
    }

    private func ask() {
        let context = LAContext()
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) else {
            // No passcode on the phone any more: there is nothing to ask with.
            unlocked()
            return
        }
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: L("lock_reason")) { ok, _ in
            if ok { DispatchQueue.main.async(execute: unlocked) }
        }
    }
}

/// One line that tells what just happened. It stays until it is closed or replaced.
struct NoticeBar: View {
    @EnvironmentObject private var model: Model

    var body: some View {
        if let text = model.notice {
            HStack(alignment: .top, spacing: 10) {
                Text(text).font(.system(size: 14)).frame(maxWidth: .infinity, alignment: .leading)
                Button { model.notice = nil } label: {
                    Image(systemName: "xmark").font(.system(size: 12, weight: .bold)).foregroundStyle(Ink.soft).frame(width: 28, height: 28)
                }
                .accessibilityLabel(L("close"))
            }
            .padding(.leading, 14).padding(.trailing, 6).padding(.vertical, 8)
            .background(Ink.amberBack, in: RoundedRectangle(cornerRadius: 10))
            .foregroundStyle(Ink.amber)
            .padding(.horizontal, 16)
            .transition(.opacity)
        }
    }
}
