// SPDX-License-Identifier: LicenseRef-Akroa
import AppCore
import SwiftUI

/// The main screen: one button. What it says, where the button sits and what is under it follow the Android app.
struct HomeView: View {
    @EnvironmentObject private var model: Model
    @State private var askForget = false

    var body: some View {
        NavigationStack(path: $model.path) {
            VStack(spacing: 0) {
                NoticeBar().padding(.top, 8)
                Spacer(minLength: 12)
                status
                RecordButton(state: model.recState) { model.toggle() }.padding(.vertical, 22)
                ModeSwitch(mode: model.mode) { model.setMode($0) }
                Text(L(model.mode == .work ? "mode_work_hint" : "mode_private_hint"))
                    .font(.system(size: 14)).foregroundStyle(Ink.soft).multilineTextAlignment(.center)
                    .padding(.top, 10).padding(.horizontal, 28).frame(minHeight: 48, alignment: .top)
                Button { askForget = true } label: {
                    Label(L("forget_10"), systemImage: "arrow.counterclockwise")
                }
                .buttonStyle(Outline())
                .padding(.top, 14)
                .opacity(model.isRecording ? 1 : 0)
                .disabled(!model.isRecording)
                Spacer(minLength: 12)
                SyncLine().padding(.horizontal, 16).padding(.bottom, 12)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Ink.paper)
            .animation(.easeOut(duration: 0.2), value: model.notice)
            .toolbar {
                brand
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button { model.path = [.recordings] } label: { Image(systemName: "list.bullet") }.accessibilityLabel(L("recordings"))
                    Button { model.showSettings = true } label: { Image(systemName: "gearshape") }.accessibilityLabel(L("settings"))
                }
            }
            .toolbarBackground(Ink.paper, for: .navigationBar)
            .navigationDestination(for: Route.self) { route in
                switch route {
                case .recordings: RecordingsView()
                case .recording(let id): RecordingDetail(id: id)
                case .line(let id, let n): RecordingDetail(id: id, line: n)
                }
            }
            .sheet(isPresented: $model.showSettings) { SettingsView() }
            .confirmationDialog(L("forget_confirm_title"), isPresented: $askForget, titleVisibility: .visible) {
                Button(L("forget_yes"), role: .destructive) { model.forgetLastTenMinutes() }
                Button(L("forget_keep"), role: .cancel) {}
            } message: {
                Text(L("forget_confirm_body"))
            }
        }
    }

    /// The name, top left. It is not a button, so it gets no button background.
    @ToolbarContentBuilder
    private var brand: some ToolbarContent {
        if #available(iOS 26.0, *) {
            ToolbarItem(placement: .topBarLeading) { brandLabel }.sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .topBarLeading) { brandLabel }
        }
    }

    private var brandLabel: some View {
        HStack(spacing: 8) {
            Mark().frame(width: 22)
            Text(L("app_name")).font(.system(size: 18, weight: .semibold))
        }
        .fixedSize()
        .accessibilityElement(children: .combine)
    }

    private var status: some View {
        VStack(spacing: 4) {
            Text(L(model.recState == .waiting ? "state_waiting" : model.isRecording ? "state_recording" : model.recState == .starting ? "state_starting" : "state_ready"))
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(model.recState == .recording ? Ink.accent : Ink.soft)
            if let since = model.startedAt, model.isRecording {
                TimelineView(.periodic(from: since, by: 1)) { moment in
                    let elapsed = Clock.length(moment.date.timeIntervalSince(since))
                    Text(elapsed)
                        .font(.system(size: 52, weight: .semibold, design: .rounded)).monospacedDigit()
                        .accessibilityLabel(L("timer_cd", elapsed))
                }
                Text(model.recState == .waiting ? L("state_waiting_hint") : " ")
                    .font(.system(size: 14)).foregroundStyle(Ink.soft).multilineTextAlignment(.center).padding(.horizontal, 28)
            } else {
                Text("0:00").font(.system(size: 52, weight: .semibold, design: .rounded)).monospacedDigit().foregroundStyle(Ink.line)
                    .accessibilityHidden(true)
                Text(L("state_ready_hint")).font(.system(size: 14)).foregroundStyle(Ink.soft).multilineTextAlignment(.center).padding(.horizontal, 28)
            }
        }
    }
}

/// A ring with a dot that becomes a square while it records.
struct RecordButton: View {
    let state: Model.RecState
    let action: () -> Void

    var body: some View {
        let on = state == .recording || state == .waiting
        Button(action: action) {
            ZStack {
                Circle().stroke(on ? Ink.accent : Ink.line, lineWidth: 3)
                RoundedRectangle(cornerRadius: on ? 14 : 70)
                    .fill(Ink.accent.opacity(state == .waiting ? 0.45 : 1))
                    .frame(width: on ? 58 : 140, height: on ? 58 : 140)
            }
            .frame(width: 164, height: 164)
            .contentShape(Circle())
            .animation(.easeOut(duration: 0.2), value: on)
        }
        .buttonStyle(.plain)
        .disabled(state == .starting)
        .accessibilityLabel(L(on ? "action_stop" : "action_start"))
    }
}

/// Where the recordings are: on the phone, on their way, or all on the server.
struct SyncLine: View {
    @EnvironmentObject private var model: Model

    var body: some View {
        let waiting = model.uploads.waiting
        HStack(spacing: 10) {
            if !model.serverSet {
                Text(L("sync_no_server")).frame(maxWidth: .infinity, alignment: .leading)
                Button(L("sync_set_up")) { model.showSettings = true }.fontWeight(.semibold).foregroundStyle(Ink.ink)
            } else if model.uploads.uploading != nil {
                ProgressView().controlSize(.small)
                Text(L("sync_sending")).frame(maxWidth: .infinity, alignment: .leading)
            } else if model.uploads.failed > 0 {
                Text(LN("failed_count", model.uploads.failed)).frame(maxWidth: .infinity, alignment: .leading)
                Button(L("rec_retry")) { model.retryUploads() }.fontWeight(.semibold).foregroundStyle(Ink.ink)
            } else if waiting > 0 {
                VStack(alignment: .leading, spacing: 2) {
                    Text(LN("waiting_count", waiting))
                    Text(L(model.wifiOnly && !model.onWifi ? "sync_reason_wifi" : model.uploads.lastError != nil ? "sync_reason_unreachable" : "sync_reason_soon"))
                        .font(.system(size: 12))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Button(L("sync_now")) { model.kickQueue(now: true) }.fontWeight(.semibold).foregroundStyle(Ink.ink)
            } else {
                Text(L("sync_all_sent")).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .font(.system(size: 13))
        .foregroundStyle(Ink.soft)
        .padding(.horizontal, 14).padding(.vertical, 10)
        .frame(minHeight: 44)
        .background(Ink.card, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Ink.line))
    }
}
