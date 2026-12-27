// SPDX-License-Identifier: LicenseRef-Akroa
import AppCore
import AppKit
import SwiftUI

/// Renders the app's windows to PNG files, in light and dark, without showing
/// anything on screen:
///
///     Akroa --snapshots <folder>
///
/// A way to review the interface after a change.
@MainActor
enum Snapshots {
    static var requested: Bool { CommandLine.arguments.contains("--snapshots") }

    static func run() -> Never {
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(of: "--snapshots"), index + 1 < arguments.count else { exit(2) }
        let folder = URL(fileURLWithPath: arguments[index + 1], isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let model = AppModel()

        let samples = Samples.make()
        model.showSamples(samples.list, results: samples.results, host: true,
                          people: [.init(id: 1, name: "Me", me: true, voiceSamples: 2), .init(id: 2, name: "Dana", voiceSamples: 1),
                                   .init(id: 3, name: "Sam", voiceSamples: 1)])
        let empty = AppModel()
        empty.showSamples([], results: [:], host: false)

        let browser = AppModel()
        browser.showBrowserSample()

        let views: [(String, AnyView)] = [
            ("settings-browser", AnyView(BrowserSettings(model: browser).frame(width: 520, height: 560))),
            ("settings-browser-off", AnyView(BrowserSettings(model: model).frame(width: 520, height: 560))),
            ("recordings", AnyView(RecordingsView(model: model, selection: samples.done).frame(width: 940, height: 620))),
            // Tall enough to show the transcript under the points, with a part that was cut out.
            ("recordings-transcript", AnyView(RecordingsView(model: model, selection: samples.done).frame(width: 940, height: 1180))),
            ("recordings-processing", AnyView(RecordingsView(model: model, selection: samples.working).frame(width: 940, height: 620))),
            ("recordings-asking", AnyView(RecordingsView(model: model, selection: samples.asking).frame(width: 940, height: 620))),
            ("recordings-unprocessed", AnyView(RecordingsView(model: model, selection: samples.unprocessed).frame(width: 940, height: 620))),
            ("recordings-held", AnyView(RecordingsView(model: model, selection: samples.held).frame(width: 940, height: 620))),
            ("recordings-empty", AnyView(RecordingsView(model: empty, selection: nil).frame(width: 940, height: 620))),
            ("settings-general", AnyView(GeneralSettings(model: model).frame(width: 520, height: 560))),
            ("settings-call-apps", AnyView(CallAppSettings(model: model).frame(width: 520, height: 560))),
            ("settings-sound", AnyView(SoundSettings(model: model).frame(width: 520, height: 560))),
            ("settings-server", AnyView(ServerSettings(model: model).frame(width: 520, height: 560))),
            ("welcome-1", AnyView(OnboardingView(model: model, finish: {}, step: 0))),
            ("welcome-2", AnyView(OnboardingView(model: model, finish: {}, step: 1))),
            ("welcome-3", AnyView(OnboardingView(model: model, finish: {}, step: 2))),
            ("welcome-4", AnyView(OnboardingView(model: model, finish: {}, step: 3))),
            ("pill", AnyView(PillView(model: model).padding(10))),
            ("menu-bar", AnyView(MenuBarSample())),
        ]
        for (name, view) in views {
            for (suffix, look) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                render(view, appearance: look, to: folder.appendingPathComponent("\(name)-\(suffix).png"))
            }
        }
        exit(0)
    }

    /// The menu bar button, idle and recording, as it is drawn in the bar.
    private struct MenuBarSample: View {
        var body: some View {
            HStack(spacing: 14) {
                Image(nsImage: Brand.menuBarImage(recording: false)).renderingMode(.template)
                Text("idle").foregroundStyle(.secondary)
                Image(nsImage: Brand.menuBarImage(recording: true))
                Text("0:42").font(.system(size: 13, weight: .medium).monospacedDigit())
                Text("recording").foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .frame(height: 24)
        }
    }

    private static func render(_ view: AnyView, appearance: NSAppearance.Name, to url: URL) {
        // An off-screen window draws no backdrop of its own, so give it one.
        let host = NSHostingController(rootView: view.background(Brand.ground))
        let window = NSWindow(contentViewController: host)
        window.styleMask = [.titled]
        window.appearance = NSAppearance(named: appearance)
        window.setContentSize(host.view.fittingSize)
        window.layoutIfNeeded()
        // A turn of the run loop lets SwiftUI finish its first layout.
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        guard let content = window.contentView,
              let bitmap = content.bitmapImageRepForCachingDisplay(in: content.bounds) else { return }
        content.cacheDisplay(in: content.bounds, to: bitmap)
        try? bitmap.representation(using: .png, properties: [:])?.write(to: url)
    }
}

/// Made-up recordings for the pictures. No real person said any of this.
@MainActor
struct Samples {
    let list: [RecordingMeta]
    let results: [UUID: ServerAPI.RecordingResult]
    let done, working, held, asking, unprocessed: UUID

    static func make() -> Samples {
        let now = Date()
        func recording(_ minutesAgo: Double, _ minutes: Double, _ mode: RecordingMode, call: Bool,
                       _ change: (inout RecordingMeta) -> Void) -> RecordingMeta {
            var meta = RecordingMeta(startedAt: now.addingTimeInterval(-minutesAgo * 60), mode: mode, source: call ? .call : .room)
            meta.endedAt = meta.startedAt.addingTimeInterval(minutes * 60)
            meta.state = .finished
            if call { meta.apps = [AppRef(bundleID: "us.zoom.xos", name: "Zoom")] }
            change(&meta)
            return meta
        }
        let done = recording(42, 18.4, .work, call: true) { $0.upload.phase = .confirmed }
        let working = recording(9, 6.1, .work, call: true) { $0.upload.phase = .confirmed }
        let personal = recording(60 * 26, 3.2, .private, call: false) { $0.upload.phase = .confirmed }
        let held = recording(60 * 27, 0.5, .private, call: false) { $0.upload.held = true; $0.upload.heldWhy = .privateMode }
        let asking = recording(95, 11.3, .work, call: true) { $0.upload.phase = .confirmed }
        let unprocessed = recording(60 * 28, 7.4, .private, call: true) { $0.upload.phase = .confirmed }

        typealias Line = ServerAPI.RecordingResult.Line
        let lines = [
            Line(n: 1, startMs: 4_000, speaker: "Me", text: "Thanks for joining. I want to settle the pallet labels today, because the scanners at dock two keep rejecting the new ones.", failed: false),
            Line(n: 2, startMs: 19_000, speaker: "Dana", text: "The printer is fine. The labels are a millimetre too narrow for the reader, so the last digit falls off the edge.", failed: false),
            Line(n: 3, startMs: 41_000, speaker: "Me", text: "Then we go back to the wide roll until the new batch comes. Can you order it this week?", failed: false),
            Line(n: 4, startMs: 58_000, speaker: "Dana", text: "Yes. I will order forty rolls on Thursday and send you the delivery date.", failed: false),
            Line(n: 5, startMs: 73_000, speaker: "Speaker 3", text: "I will update the scanner settings on Friday so both widths read until the old stock is gone.", failed: false),
        ]
        let results: [UUID: ServerAPI.RecordingResult] = [
            done.clientID: .init(clientID: done.clientID.uuidString.lowercased(), status: "done", mode: "work",
                                 title: "Pallet labels at dock two", error: nil, lines: lines, points: [
                                    .init(id: 1, text: "The new labels are a millimetre too narrow for the dock two scanners.", lines: [1, 2],
                                          companyID: 1, company: "Lantern Freight", companyManual: false),
                                    .init(id: 2, text: "The warehouse goes back to the wide roll until the new batch comes.", lines: [3],
                                          companyID: 1, company: "Lantern Freight", companyManual: false),
                                    .init(id: 3, text: "Dana orders forty wide rolls on Thursday and sends the delivery date.", lines: [4],
                                          companyID: 2, company: "Brindle Print", companyManual: true),
                                    .init(id: 4, text: "Sam changes the scanner settings on Friday so both widths read.", lines: [5]),
                                 ], companies: [.init(id: 1, name: "Lantern Freight"), .init(id: 2, name: "Brindle Print")],
                                 speakers: [
                                    .init(label: "mic:SPEAKER_00", name: "Me", personID: 1, me: true, match: "voice", remembered: false),
                                    .init(label: "app:SPEAKER_00", name: "Dana", personID: 2, me: false, match: "voice", remembered: false),
                                    .init(label: "app:SPEAKER_01", name: "Speaker 3", guess: .init(personID: 3, name: "Sam")),
                                 ], cuts: [.init(id: 1, startMs: 47_000, endMs: 57_000, lines: 2)], pointsStale: true),
            working.clientID: .init(clientID: working.clientID.uuidString.lowercased(), status: "processing", mode: "work",
                                    title: nil, error: nil, lines: [], points: []),
            asking.clientID: .init(clientID: asking.clientID.uuidString.lowercased(), status: "waiting", mode: "work",
                                   title: nil, error: nil, reason: "personal", lines: [], points: []),
            unprocessed.clientID: .init(clientID: unprocessed.clientID.uuidString.lowercased(), status: "unprocessed", mode: "private",
                                        title: nil, error: nil, lines: [], points: []),
            personal.clientID: .init(clientID: personal.clientID.uuidString.lowercased(), status: "done", mode: "private",
                                     title: "Notes for the move", error: nil, lines: [
                                        Line(n: 1, startMs: 2_000, speaker: "Me", text: "Boxes for the books first, then the kitchen. The van is booked for Saturday at nine.", failed: false),
                                     ], points: [.init(text: "The van is booked for Saturday at nine.", lines: [1])]),
        ]
        return Samples(list: [working, done, asking, personal, held, unprocessed].sorted { $0.startedAt > $1.startedAt },
                       results: results, done: done.clientID, working: working.clientID, held: held.clientID,
                       asking: asking.clientID, unprocessed: unprocessed.clientID)
    }
}
