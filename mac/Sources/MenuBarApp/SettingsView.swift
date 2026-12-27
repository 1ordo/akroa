// SPDX-License-Identifier: LicenseRef-Akroa
import AppCore
import AppKit
import SwiftUI

struct SettingsView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        TabView {
            GeneralSettings(model: model)
                .tabItem { Label("General", systemImage: "gearshape") }
            CallAppSettings(model: model)
                .tabItem { Label("Call Apps", systemImage: "phone") }
            SoundSettings(model: model)
                .tabItem { Label("Sound", systemImage: "mic") }
            BrowserSettings(model: model)
                .tabItem { Label("Browser", systemImage: "globe") }
            ServerSettings(model: model)
                .tabItem { Label("Server", systemImage: "arrow.up.circle") }
        }
        .frame(width: 520, height: 560)
        .tint(Brand.accent)
        .onAppear { model.refreshPermissions() }
    }
}

/// A section footer, set flush left like the rows above it.
private struct Footnote: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .multilineTextAlignment(.leading)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct ModePicker: View {
    let title: String
    @Binding var mode: RecordingMode

    var body: some View {
        LabeledContent(title) {
            ModeSwitch(mode: mode) { mode = $0 }
        }
    }
}

struct GeneralSettings: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Form {
            Section {
                ModePicker(title: "A recording with a call app starts as", mode: $model.settings.callMode)
                ModePicker(title: "A room recording starts as", mode: $model.settings.roomMode)
            } footer: {
                Footnote("You can switch the mode before, during or after any recording.")
            }

            Section {
                Toggle("Keep Private recordings on this Mac", isOn: $model.settings.privateStaysHere)
                Picker("Don't keep recordings shorter than", selection: $model.settings.minimumSeconds) {
                    Text("Keep all").tag(0)
                    ForEach([5, 10, 15, 30, 60], id: \.self) { Text("\($0) seconds").tag($0) }
                }
            } footer: {
                Footnote("A Private recording is not sent, so nothing transcribes it. You can still send one from the Recordings window. A recording under the shortest length is removed when it ends, and the app says so.")
            }

            Section {
                LabeledContent("Start and stop") {
                    HStack {
                        ShortcutField(shortcut: $model.settings.shortcut) { model.pauseShortcut($0) }
                            .frame(width: 150)
                        Button("Clear") { model.settings.shortcut = nil }
                            .disabled(model.settings.shortcut == nil)
                    }
                }
                if let problem = model.shortcutProblem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.secondary)
                }
            } header: {
                Text("Shortcut")
            } footer: {
                Footnote("Works from any app. Recording still starts only when you press it.")
            }

            Section {
                Toggle("Show the floating pill", isOn: $model.settings.showPill)
                Toggle("Open at login", isOn: $model.settings.launchAtLogin)
                if let problem = model.loginProblem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.secondary)
                }
            } footer: {
                Footnote("Opening at login only puts the button in the menu bar. It does not start a recording.")
            }

            Section("Permissions") {
                PermissionRow(title: "Microphone", state: model.microphonePermission, ask: model.askForMicrophone)
                PermissionRow(title: "Sound from call apps", state: model.appAudioPermission, ask: model.askForAppAudio)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .background(Brand.ground)
    }
}

struct PermissionRow: View {
    let title: String
    let state: PermissionState
    let ask: () -> Void

    private var text: String {
        switch state {
        case .granted: return "Allowed"
        case .denied: return "Not allowed"
        case .notDetermined: return "Not asked yet"
        case .unknown: return "Unknown"
        }
    }

    var body: some View {
        LabeledContent(title) {
            HStack {
                switch state {
                case .granted: Tag(text: text, ink: Brand.work, ground: Brand.workGround)
                case .denied: Tag(text: text, ink: Brand.red, ground: Brand.redGround)
                default: Tag(text: text, ink: Brand.amber, ground: Brand.amberGround)
                }
                if state != .granted {
                    Button(state == .denied ? "Open System Settings" : "Allow…", action: ask)
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title): \(text)")
    }
}

struct CallAppSettings: View {
    @ObservedObject var model: AppModel
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Only these apps are recorded on the app track, and only while a recording is on. Everything else on this Mac is left out.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            List {
                ForEach(model.settings.callApps, id: \.bundleID) { app in
                    HStack {
                        Image(nsImage: icon(for: app))
                            .resizable()
                            .frame(width: 22, height: 22)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(app.name)
                            Text(app.bundleID).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            model.removeCallApp(app)
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .help("Remove \(app.name)")
                        .accessibilityLabel("Remove \(app.name)")
                    }
                }
            }
            .listStyle(.bordered(alternatesRowBackgrounds: true))

            HStack {
                Button("Add App…", action: add)
                Button("Restore Defaults") {
                    model.restoreDefaultCallApps()
                    message = nil
                }
                Spacer()
            }
            if let message {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("Music and video apps can't be added. Browsers are off: while recording, the menu can turn one on for that recording only. Changes here apply from the next recording.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
    }

    private func icon(for app: AppRef) -> NSImage {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.bundleID) {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        return NSImage(systemSymbolName: "app.dashed", accessibilityDescription: nil) ?? NSImage()
    }

    private func add() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = "Choose a call app to record."
        panel.prompt = "Add"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        message = model.addCallApp(at: url)
    }
}

struct SoundSettings: View {
    @ObservedObject var model: AppModel
    @State private var devices: [InputDevice] = []

    var body: some View {
        Form {
            Section {
                Picker("Microphone", selection: $model.settings.microphoneUID) {
                    Text("System default" + (InputDevice.defaultName().map { " (\($0))" } ?? "")).tag(String?.none)
                    ForEach(devices) { device in
                        Text(device.name).tag(String?.some(device.uid))
                    }
                    if let uid = model.settings.microphoneUID, !devices.contains(where: { $0.uid == uid }) {
                        Text("Not connected").tag(String?.some(uid))
                    }
                }
            } footer: {
                Footnote("If the chosen microphone is unplugged, the system default is used and the recording carries on.")
            }

            Section {
                Toggle("Take the call's sound out of the microphone track", isOn: $model.settings.cancelEcho)
            } footer: {
                Footnote("For calls played through speakers. It works on the recording only, so it never changes how loud the call or your music is. It removes sound from the call apps, not music from other apps. Room recordings are never touched.")
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .background(Brand.ground)
        .onAppear { devices = InputDevice.all() }
    }
}

struct BrowserSettings: View {
    @ObservedObject var model: AppModel
    @State private var copied = false

    var body: some View {
        Form {
            Section {
                Toggle("Record a meeting tab from the browser extension",
                       isOn: Binding(get: { model.browserLinkShown }, set: { model.settings.browserLink = $0 }))
            } footer: {
                Footnote("For Google Meet and Microsoft Teams in Chrome or Edge. The extension sends the sound of the one tab you press Record on, so music or video in other tabs is not heard. Nothing starts by itself.")
            }

            if model.browserLinkShown {
                Section {
                    HStack {
                        Text("Extension")
                        Spacer()
                        switch model.browserLink {
                        case .off, .starting: Tag(text: "Starting", ink: Brand.amber, ground: Brand.amberGround)
                        case .waiting: Tag(text: "Not connected")
                        case .connected: Tag(text: "Connected", ink: Brand.work, ground: Brand.workGround)
                        case .failed: Tag(text: "Can't listen", ink: Brand.red, ground: Brand.redGround)
                        }
                    }
                    HStack {
                        Text("Pairing code")
                        Spacer()
                        Text(model.browserCode)
                            .font(.system(size: 12, design: .monospaced))
                            .textSelection(.enabled)
                        Button(copied ? "Copied" : "Copy") { copy() }
                            .frame(minWidth: 62)
                    }
                    if case .failed(let why) = model.browserLink {
                        Text(why).font(.caption).foregroundStyle(Brand.red)
                    }
                    Button("Make a New Code") { model.newBrowserCode() }
                } footer: {
                    Footnote("Paste the code into the extension once. The link works on this Mac only: it is not reachable from the network, web pages can't use it, and it carries nothing until the code matches. A new code cuts off an extension that has the old one.")
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .background(Brand.ground)
        .animation(.easeOut(duration: 0.18), value: model.settings.browserLink)
    }

    private func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(model.browserCode, forType: .string)
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { copied = false }
    }
}

struct ServerSettings: View {
    @ObservedObject var model: AppModel
    @State private var address = ""
    @State private var token = ""
    @State private var result: String?
    @State private var testing = false

    private var changed: Bool {
        address != model.settings.serverURL || token != model.serverToken()
    }

    var body: some View {
        Form {
            Section {
                TextField("Address", text: $address, prompt: Text("https://akroa.example.com"))
                    .textContentType(.URL)
                    .autocorrectionDisabled()
                SecureField("Token", text: $token)
                HStack {
                    Button("Save") { save() }
                        .disabled(!changed)
                        .keyboardShortcut(.defaultAction)
                    Button(testing ? "Testing…" : "Test Connection") { test() }
                        .disabled(testing || address.isEmpty || token.isEmpty)
                    Spacer()
                    Button("Remove Server", role: .destructive) {
                        address = ""
                        token = ""
                        save()
                    }
                    .disabled(model.settings.serverURL.isEmpty && model.serverToken().isEmpty)
                }
                if let result {
                    Text(result).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            } header: {
                HStack {
                    Text("Server")
                    Spacer()
                    switch model.connection {
                    case .none: Tag(text: "Not set")
                    case .unknown: Tag(text: "Checking", ink: Brand.amber, ground: Brand.amberGround)
                    case .connected: Tag(text: "Connected", ink: Brand.work, ground: Brand.workGround)
                    case .failed: Tag(text: "Not reachable", ink: Brand.red, ground: Brand.redGround)
                    }
                }
            } footer: {
                Footnote("The token is kept in your Keychain. A recording is deleted from this Mac only after the server confirms it has it. Recordings made while no server was set stay here until you send them from the Recordings window.")
            }

            Section {
                if let line = model.uploadLine {
                    Text(line)
                }
                HStack {
                    Button("Open Recordings Folder") { model.openRecordingsFolder() }
                    if model.uploads.serverSet {
                        Button("Try Uploading Now") { model.retryUploads() }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .background(Brand.ground)
        .onAppear {
            address = model.settings.serverURL
            token = model.serverToken()
            model.checkConnection()
        }
    }

    private func save() {
        let clean = address.trimmingCharacters(in: .whitespacesAndNewlines)
        address = clean
        if !clean.isEmpty, ServerConfig(address: clean, token: token.isEmpty ? "x" : token) == nil {
            result = "The address has to start with https:// or http://."
            return
        }
        model.setServer(address: clean, token: token)
        result = clean.isEmpty ? "No server set. Recordings stay on this Mac." : "Saved."
    }

    private func test() {
        testing = true
        result = nil
        let (a, t) = (address.trimmingCharacters(in: .whitespacesAndNewlines), token)
        Task {
            let answer = await model.testServer(address: a, token: t)
            testing = false
            result = answer
        }
    }
}
