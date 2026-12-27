// SPDX-License-Identifier: LicenseRef-Akroa
import AppCore
import LocalAuthentication
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var model: Model
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var token = ""
    @State private var showToken = false
    @State private var scanning = false
    @State private var testing = false
    @State private var answer: (ok: Bool, text: String)?
    @State private var askRemove = false

    private let lengths = [0, 5, 10, 15, 30, 60]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(L("set_server")).groupTitle()
                    server.card()
                    Text(L("set_upload")).groupTitle().padding(.top, 10)
                    Toggle(isOn: $model.wifiOnly) { label("set_wifi_only", "set_wifi_only_desc") }.tint(Ink.work).card()
                    Text(L("set_mic")).groupTitle().padding(.top, 10)
                    microphone.card()
                    Text(L("set_keep")).groupTitle().padding(.top, 10)
                    VStack(alignment: .leading, spacing: 16) {
                        Toggle(isOn: $model.settings.privateStaysHere) { label("set_private_here", "set_private_here_desc") }.tint(Ink.work)
                        Divider().overlay(Ink.line)
                        label("set_minimum", "set_minimum_desc")
                        Picker(L("set_minimum"), selection: $model.settings.minimumSeconds) {
                            ForEach(lengths, id: \.self) { Text($0 == 0 ? L("set_minimum_all") : L("set_minimum_short", $0)).tag($0) }
                        }
                        .pickerStyle(.segmented)
                    }
                    .card()
                    Text(L("set_lock")).groupTitle().padding(.top, 10)
                    Toggle(isOn: lock) { label("set_lock_title", "set_lock_desc") }.tint(Ink.work).card()
                    Text(L("set_about")).groupTitle().padding(.top, 10)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L("set_version", AppInfo.current.version))
                        Text(L("set_privacy")).foregroundStyle(Ink.soft)
                        Text(L("set_licence")).foregroundStyle(Ink.soft)
                    }
                    .font(.system(size: 14))
                    .card()
                }
                .padding(16)
            }
            .background(Ink.paper)
            .navigationTitle(L("settings"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Ink.paper, for: .navigationBar)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button(L("close")) { dismiss() } } }
            .sheet(isPresented: $scanning) { QRScanView { text in take(text) } }
            .confirmationDialog(L("set_remove_title"), isPresented: $askRemove, titleVisibility: .visible) {
                Button(L("set_remove"), role: .destructive) {
                    model.removeServer()
                    (address, token, answer) = ("", "", (true, L("set_removed")))
                }
                Button(L("cancel"), role: .cancel) {}
            } message: {
                Text(L("set_remove_body"))
            }
            .onAppear {
                address = model.serverAddress
                if let pairing = model.pairing { fill(pairing) }
            }
            .onChange(of: model.pairing) { _, new in if let new { fill(new) } }
        }
    }

    private var server: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("set_server_intro")).font(.system(size: 14)).foregroundStyle(Ink.soft)
            field(L("set_address")) {
                TextField("https://", text: $address)
                    .keyboardType(.URL).textContentType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
            }
            field(L("set_token")) {
                HStack {
                    Group {
                        if showToken { TextField("", text: $token) } else { SecureField("", text: $token) }
                    }
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button { showToken.toggle() } label: { Image(systemName: showToken ? "eye.slash" : "eye").foregroundStyle(Ink.soft) }
                        .accessibilityLabel(L(showToken ? "set_token_hide" : "set_token_show"))
                }
            }
            if model.hasToken && token.isEmpty { Text(L("set_token_saved")).font(.system(size: 13)).foregroundStyle(Ink.soft) }
            if let answer {
                Text(answer.text).font(.system(size: 14, weight: .medium)).foregroundStyle(answer.ok ? Ink.work : Ink.red)
            }
            HStack(spacing: 10) {
                Button { scanning = true } label: { Label(L("set_scan"), systemImage: "qrcode.viewfinder") }.buttonStyle(Outline())
                Button { paste() } label: { Label(L("set_paste"), systemImage: "doc.on.clipboard") }.buttonStyle(Outline())
            }
            HStack(spacing: 10) {
                Button(L("save"), action: save).buttonStyle(Solid())
                Button(testing ? L("set_testing") : L("set_test"), action: test).buttonStyle(Outline()).disabled(testing)
                Spacer()
            }
            if model.serverSet {
                Button(L("set_remove")) { askRemove = true }.font(.system(size: 15)).foregroundStyle(Ink.red).padding(.top, 2)
            }
        }
    }

    private func label(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(L(title)).font(.system(size: 16, weight: .medium))
            Text(L(text)).font(.system(size: 13)).foregroundStyle(Ink.soft)
        }
    }

    private func field<Content: View>(_ name: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(name).font(.system(size: 13, weight: .medium)).foregroundStyle(Ink.soft)
            content()
                .font(.system(size: 16))
                .padding(.horizontal, 12).frame(minHeight: 46)
                .background(Ink.paper, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Ink.line))
        }
    }

    /// Which microphone records. iOS only tells an app about the ones that are connected right now.
    private var microphone: some View {
        let offered = model.microphones()
        let away = !model.microphone.isEmpty && !offered.contains { $0.id == model.microphone }
        return VStack(alignment: .leading, spacing: 12) {
            Menu {
                Button(L("set_mic_auto")) { model.choose(nil) }
                ForEach(offered) { mic in
                    Button(mic.name) { model.choose(mic) }
                }
            } label: {
                HStack {
                    Text(model.microphone.isEmpty ? L("set_mic_auto") : model.microphoneName)
                        .foregroundStyle(Ink.ink).lineLimit(1)
                    Spacer()
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 12, weight: .semibold)).foregroundStyle(Ink.soft)
                }
                .font(.system(size: 16))
                .padding(.horizontal, 12).frame(minHeight: 46)
                .background(Ink.paper, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Ink.line))
            }
            if away { Text(L("set_mic_away", model.microphoneName)).font(.system(size: 14)).foregroundStyle(Ink.amber) }
            Text(L("set_mic_desc") + " " + L("set_mic_next")).font(.system(size: 14)).foregroundStyle(Ink.soft)
        }
    }

    /// The app lock can only be turned on when the phone has a passcode to ask for.
    private var lock: Binding<Bool> {
        Binding(get: { model.appLock }, set: { on in
            if on, !LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) {
                answer = nil
                model.notice = L("set_lock_unavailable")
                return
            }
            model.appLock = on
            model.notice = L(on ? "set_lock_on" : "set_lock_off")
        })
    }

    private func fill(_ pairing: Pairing) {
        (address, token, showToken) = (pairing.address, pairing.token, false)
        answer = (true, L("qr_scanned"))
        model.pairing = nil
    }

    private func take(_ text: String) {
        scanning = false
        if let pairing = Pairing(text) { fill(pairing) } else { answer = (false, L("qr_not_ours")) }
    }

    private func paste() {
        guard let text = UIPasteboard.general.string, let pairing = Pairing(text) else {
            answer = (false, L("qr_not_ours"))
            return
        }
        fill(pairing)
    }

    /// What is wrong with the two fields, or nil.
    private func problem() -> String? {
        let trimmed = address.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return L("set_err_empty") }
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(), url.host != nil else { return L("set_err_not_address") }
        // Plain http is for a server on the same network only. iOS refuses it anywhere else.
        let local = url.host.map { $0.hasSuffix(".local") || $0 == "localhost" || $0.range(of: #"^\d+\.\d+\.\d+\.\d+$"#, options: .regularExpression) != nil } ?? false
        if scheme != "https", !(scheme == "http" && local) { return L("set_err_https") }
        if token.isEmpty, !model.hasToken { return L("set_err_token") }
        return nil
    }

    private func save() {
        if let problem = problem() {
            answer = (false, problem)
            return
        }
        model.setServer(address: address.trimmingCharacters(in: .whitespaces), token: token)
        token = ""
        answer = (true, L("set_saved"))
    }

    private func test() {
        if let problem = problem() {
            answer = (false, problem)
            return
        }
        testing = true
        answer = nil
        Task {
            answer = await model.testServer(address: address, token: token)
            testing = false
        }
    }
}
