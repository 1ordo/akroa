// SPDX-License-Identifier: LicenseRef-Akroa
import AppCore
import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The app's one window with content: every recording this Mac knows, and for
/// the one picked, what the server made of it.
struct RecordingsView: View {
    @ObservedObject var model: AppModel
    @State var selection: UUID?
    @State private var importing = false
    /// Show only recordings with a point about this company. Nil shows all.
    @State var company: Int?
    @Environment(\.accessibilityReduceMotion) private var still

    private let tick = Timer.publish(every: 4, on: .main, in: .common).autoconnect()

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 310)
            Rectangle().fill(Brand.line).frame(width: 1)
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 860, minHeight: 560)
        .background(Brand.ground)
        .foregroundStyle(Brand.ink)
        .tint(Brand.accent)
        .onAppear {
            if selection == nil { selection = model.recordings.first?.clientID }
            model.refreshRecordings()
            model.checkConnection()
            model.loadServerList()
            model.opening(selection)
            model.loadResults()
            model.loadCompanies()
            model.loadPeople()
        }
        .onReceive(tick) { _ in model.loadResults() }
        .onChange(of: selection) { _, new in model.opening(new) }
        .onChange(of: model.recordings.map(\.clientID)) { _, ids in
            if let selection, ids.contains(selection) { return }
            selection = ids.first
        }
    }

    // MARK: the list

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                Mark(dot: Brand.accent).frame(width: 20, height: 20)
                Text(AppInfo.current.name).font(.system(size: 15, weight: .semibold))
                Spacer()
                Button(importing ? "Importing…" : "Import…", action: pickFile)
                    .buttonStyle(QuietButton())
                    .disabled(importing)
                    .help("Bring a sound file in as a recording. It starts as Private, and the server keeps it unread until you say what it is.")
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 12)

            if !model.companies.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        Chip(text: "All", on: company == nil) { company = nil }
                        ForEach(model.companies) { item in
                            Chip(text: item.name, on: company == item.id) { company = company == item.id ? nil : item.id }
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .padding(.bottom, 8)
                .accessibilityLabel("Show one company")
            }

            if model.recordings.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Nothing recorded yet").font(.system(size: 13, weight: .semibold))
                    Text("Click the button in the menu bar to record, or import a sound file.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Brand.soft)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(16)
                Spacer(minLength: 0)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(days, id: \.label) { day in
                            SectionLabel(day.label)
                                .padding(.horizontal, 8)
                                .padding(.top, 12)
                                .padding(.bottom, 4)
                            ForEach(day.items, id: \.clientID) { meta in
                                row(meta)
                            }
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 10)
                    if model.moreOnServer {
                        Button(model.loadingServerList ? "Loading…" : "Show older recordings") { model.loadServerList(more: true) }
                            .buttonStyle(QuietButton())
                            .disabled(model.loadingServerList)
                            .frame(maxWidth: .infinity)
                            .padding(.bottom, 12)
                    }
                }
            }

            Rectangle().fill(Brand.line).frame(height: 1)
            connectionLine
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
        }
    }

    private struct Day {
        let label: String
        var items: [RecordingMeta]
    }

    private var days: [Day] {
        var out: [Day] = []
        for meta in model.recordings {
            if let company, about(meta).contains(where: { $0.id == company }) != true { continue }
            let label = RecordingsView.dayLabel(meta.startedAt)
            if out.last?.label == label { out[out.count - 1].items.append(meta) } else { out.append(Day(label: label, items: [meta])) }
        }
        return out
    }

    static func dayLabel(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "Today" }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: Date())
        return date.formatted(sameYear ? .dateTime.day().month(.abbreviated) : .dateTime.day().month(.abbreviated).year())
    }

    private func row(_ meta: RecordingMeta) -> some View {
        let picked = selection == meta.clientID
        let state = RowState(meta, result: model.current(meta), uploads: model.uploads, listed: model.summaries[meta.clientID]?.status)
        return Button {
            selection = meta.clientID
        } label: {
            Hovering { over in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(meta.startedAt.formatted(date: .omitted, time: .shortened))
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(Brand.soft)
                        .lineLimit(1)
                        .fixedSize()
                        .frame(width: 62, alignment: .leading)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title(meta))
                            .font(.system(size: 13, weight: .medium))
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        HStack(spacing: 5) {
                            ModeTag(mode: meta.mode)
                            if let tag = state.tag { tag }
                            Text(RecordingsView.length(meta)).font(.system(size: 11.5)).foregroundStyle(Brand.soft)
                        }
                        if case let about = about(meta), !about.isEmpty {
                            Text(about.map(\.name).joined(separator: ", "))
                                .font(.system(size: 11.5))
                                .foregroundStyle(Brand.soft)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 8)
                .background(picked ? Brand.selected : (over ? Brand.hover : .clear), in: RoundedRectangle(cornerRadius: Brand.radius))
                .contentShape(RoundedRectangle(cornerRadius: Brand.radius))
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(picked ? .isSelected : [])
    }

    /// The companies a recording is about: from its result when that was read, from the server's list otherwise.
    private func about(_ meta: RecordingMeta) -> [ServerAPI.Company] {
        model.results[meta.clientID]?.companies ?? model.summaries[meta.clientID]?.companies ?? []
    }

    private func title(_ meta: RecordingMeta) -> String {
        if let title = model.results[meta.clientID]?.title, !title.isEmpty { return title }
        if let title = model.summaries[meta.clientID]?.title, !title.isEmpty { return title }
        return meta.source == .call && !meta.apps.isEmpty ? "Call in \(meta.apps.map(\.name).joined(separator: ", "))" : "Recording"
    }

    static func length(_ meta: RecordingMeta) -> String {
        StatusItemController.clock((meta.endedAt ?? meta.startedAt).timeIntervalSince(meta.startedAt))
    }

    private var connectionLine: some View {
        let (dot, text): (Color, String) = {
            switch model.connection {
            case .none: return (Brand.soft, "No server set. Recordings stay on this Mac.")
            case .unknown: return (Brand.amber, "Checking the server…")
            case .connected: return (Brand.work, "Connected to \(model.serverHost ?? "the server")")
            case .failed(let why): return (Brand.red, why)
            }
        }()
        return HStack(spacing: 7) {
            Circle().fill(dot).frame(width: 7, height: 7)
            Text(text).font(.system(size: 11.5)).foregroundStyle(Brand.soft).lineLimit(2)
        }
        .accessibilityElement(children: .combine)
    }

    private func pickFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        panel.allowsMultipleSelection = false
        panel.message = "Choose a sound file to bring in. It starts as Private: the server keeps it unread until you switch it to Work."
        panel.prompt = "Import"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        importing = true
        Task {
            if let id = await model.importSound(url) { selection = id }
            importing = false
        }
    }

    // MARK: one recording

    @ViewBuilder private var detail: some View {
        if let id = selection, let meta = model.recordings.first(where: { $0.clientID == id }) {
            RecordingDetail(model: model, meta: meta, title: title(meta))
                .id(id)
                .transition(.opacity)
                .animation(still ? nil : .easeOut(duration: 0.14), value: id)
        } else {
            VStack(spacing: 12) {
                MarkTile(size: 44)
                Text("Pick a recording").font(.system(size: 15, weight: .semibold))
                Text("Its points and its transcript show here once the server has worked on it.")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Brand.soft)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 280)
            }
        }
    }
}

/// What a row says about where its recording is.
struct RowState {
    var tag: Tag?
    var note: String?

    /// `listed` is where the server's list says the recording stands, for one whose result was not read.
    init(_ meta: RecordingMeta, result: ServerAPI.RecordingResult?, uploads: UploadQueue.Summary, listed: String? = nil) {
        if meta.upload.isHeld || (!uploads.serverSet && meta.upload.phase != .confirmed) {
            tag = Tag(text: "On this Mac")
            return
        }
        switch meta.upload.phase {
        case .pending, .registered:
            let now = uploads.uploading == meta.stem
            tag = Tag(text: now ? "Uploading" : "Waiting", ink: Brand.amber, ground: Brand.amberGround, busy: now)
        case .failed:
            tag = Tag(text: "Refused", ink: Brand.red, ground: Brand.redGround)
            note = meta.upload.lastError
        case .confirmed:
            switch result?.status ?? listed {
            case "done": tag = nil
            case "waiting":
                tag = Tag(text: "Needs you", ink: Brand.amber, ground: Brand.amberGround)
            case "unprocessed":
                tag = Tag(text: "Not processed")
            case "failed":
                tag = Tag(text: "Failed", ink: Brand.red, ground: Brand.redGround)
            default:
                tag = Tag(text: "Processing", ink: Brand.amber, ground: Brand.amberGround, busy: true)
            }
            note = result?.error
        }
    }
}

struct RecordingDetail: View {
    @State private var confirmDelete = false
    @State private var confirmServerDelete = false
    /// The line a cut was started from, while its end is still to be picked.
    @State private var cutFrom: Int?
    /// A new transcript that waits for a yes, because it replaces the lines.
    @State private var hearAgain: ServerAPI.Again?
    @ObservedObject var model: AppModel
    let meta: RecordingMeta
    let title: String
    @Environment(\.accessibilityReduceMotion) private var still

    private var result: ServerAPI.RecordingResult? { model.current(meta) }

    var body: some View {
        let state = RowState(meta, result: result, uploads: model.uploads)
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text(title)
                    .font(.system(size: 24, weight: .semibold))
                    .kerning(-0.5)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)

                HStack(spacing: 10) {
                    Text("\(meta.startedAt.formatted(date: .abbreviated, time: .shortened)), \(RecordingsView.length(meta))")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Brand.soft)
                    if let tag = state.tag { tag }
                    Spacer(minLength: 8)
                    ModeSwitch(mode: meta.mode) { model.setRecordingMode(meta.clientID, $0) }
                }
                .padding(.top, 8)

                Text(meta.mode == .work ? "Work: its points can go to memory and to Claude." : "Private: kept for you. Nothing goes to memory or to Claude.")
                    .font(.system(size: 12))
                    .foregroundStyle(Brand.soft)
                    .padding(.top, 8)

                if meta.upload.isHeld { held.padding(.top, 18) }
                if let note = state.note, !note.isEmpty {
                    Text(note)
                        .font(.system(size: 12.5))
                        .foregroundStyle(Brand.red)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 14)
                }

                if let result, result.isSettled {
                    settled(result)
                        .transition(.opacity)
                } else if let result, result.needsAnswer || result.isUnprocessed {
                    answer(result).padding(.top, 18)
                        .transition(.opacity)
                } else if meta.upload.phase == .confirmed, model.results[meta.clientID] != nil {
                    // The answer in hand is for the other mode.
                    waiting("The server is being told this is now \(meta.mode.title). What it makes of it shows here.")
                } else if meta.upload.phase == .confirmed {
                    waiting("The server is working on it. The points and the transcript appear here when it is done.")
                } else if !meta.upload.isHeld {
                    waiting(model.uploads.serverSet ? "It goes to the server as soon as it can."
                                                    : "No server is set, so this recording stays on this Mac.")
                }
            }
            .padding(.horizontal, 26)
            .padding(.vertical, 22)
            .frame(maxWidth: 640, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .animation(still ? nil : .easeOut(duration: 0.18), value: result?.status)
        }
    }

    private var held: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Kept on this Mac").font(.system(size: 13, weight: .semibold))
            Text(meta.upload.heldWhy == .privateMode
                 ? "It is Private, so it has not been sent and nothing has read it. It stays here until you send it or delete it."
                 : "It was recorded while no server was set, so it has not been sent. It stays here until you send it.")
                .font(.system(size: 12.5))
                .foregroundStyle(Brand.soft)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button("Send to the server") { model.sendHeld(meta.clientID) }
                    .buttonStyle(FilledButton())
                    .disabled(!model.uploads.serverSet)
                Button("Show in Finder") { model.openRecordingsFolder() }
                    .buttonStyle(QuietButton())
                Spacer()
                Button("Delete") { confirmDelete = true }
                    .buttonStyle(QuietButton())
            }
            .confirmationDialog("Delete this recording from this Mac?", isPresented: $confirmDelete) {
                Button("Delete", role: .destructive) { model.deleteHeld(meta.clientID) }
            } message: {
                Text("Its sound and its record are removed. It was never sent, so no copy is left.")
            }
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    /// The server did not process this one. The owner says what it is.
    private func answer(_ result: ServerAPI.RecordingResult) -> some View {
        let busy = model.deciding.contains(meta.clientID)
        return VStack(alignment: .leading, spacing: 10) {
            Text(result.isUnprocessed ? "This is Private, so it was not processed."
                 : result.reason == "personal" ? "This sounds personal, so it was not processed."
                 : "Couldn't tell if this is work.")
                .font(.system(size: 13, weight: .semibold))
            Text(result.isUnprocessed
                 ? "The server holds the sound and nothing has read it. Switch it to Work above to get its points and let memory and Claude use them, or get a transcript only you can see."
                 : "The server heard only the opening and kept nothing from it. Say what this recording is.")
                .font(.system(size: 12.5))
                .foregroundStyle(Brand.soft)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                if result.isUnprocessed {
                    Button("Transcribe for my eyes only") { model.decide(meta.clientID, .transcribe) }
                        .buttonStyle(FilledButton())
                } else {
                    Button("Process as Work") { model.decide(meta.clientID, .work) }
                        .buttonStyle(FilledButton())
                    Button("Keep as Private") { model.decide(meta.clientID, .private) }
                        .buttonStyle(QuietButton())
                }
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                Button("Delete") { confirmServerDelete = true }
                    .buttonStyle(QuietButton())
            }
            .disabled(busy)
            .padding(.top, 2)
            .confirmationDialog("Delete this recording?", isPresented: $confirmServerDelete) {
                Button("Delete", role: .destructive) { model.decide(meta.clientID, .delete) }
            } message: {
                Text("Its sound is removed from the server and its record from this Mac. This can't be undone.")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    private func waiting(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12.5))
            .foregroundStyle(Brand.soft)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .card()
            .padding(.top, 18)
    }

    /// Who is talking: one chip per voice, with a menu to say whose it is,
    /// and a question for each voice the server is not sure about.
    @ViewBuilder private func voices(_ voices: [ServerAPI.Speaker], order: [String]) -> some View {
        SectionLabel("Voices").padding(.top, 24).padding(.bottom, 10)
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(voices) { voice in
                    SpeakerMenu(voice: voice, tone: Brand.tone(order.firstIndex(of: voice.name) ?? 0), people: model.people,
                                busy: model.naming.contains("\(meta.clientID.uuidString)/\(voice.label)")) {
                        model.setSpeaker(meta.clientID, label: voice.label, $0)
                    }
                }
            }
        }
        ForEach(voices.filter { $0.guess != nil }) { voice in
            if let guess = voice.guess {
                HStack(spacing: 10) {
                    Text("\(voice.name) sounds like \(guess.name).")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Brand.ink)
                    Spacer(minLength: 8)
                    Button("Yes, it is \(guess.name)") { model.setSpeaker(meta.clientID, label: voice.label, .confirm(true)) }
                        .buttonStyle(FilledButton())
                    Button("No") { model.setSpeaker(meta.clientID, label: voice.label, .confirm(false)) }
                        .buttonStyle(QuietButton())
                }
                .disabled(model.naming.contains("\(meta.clientID.uuidString)/\(voice.label)"))
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Brand.hover, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .padding(.top, 8)
                .accessibilityElement(children: .contain)
            }
        }
    }

    @ViewBuilder private func settled(_ result: ServerAPI.RecordingResult) -> some View {
        if !result.points.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                SectionLabel("Points")
                Spacer(minLength: 8)
                if meta.mode == .work, !model.companies.isEmpty {
                    let about = result.companies ?? []
                    Text("Whole recording").font(.system(size: 11.5)).foregroundStyle(Brand.soft)
                    CompanyMenu(companies: model.companies, picked: about.count == 1 ? about[0].id : nil,
                                label: about.count > 1 ? "Each point has its own" : about.first?.name ?? "No company") {
                        model.setCompany(meta.clientID, company: $0)
                    }
                }
            }
            .padding(.top, 24).padding(.bottom, 8)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(result.points.enumerated()), id: \.offset) { index, point in
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text("\(index + 1)")
                            .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Brand.accent)
                            .frame(width: 16, alignment: .trailing)
                        Text(point.text)
                            .font(.system(size: 13.5))
                            .lineSpacing(2)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                        Spacer(minLength: 8)
                        if meta.mode == .work, !model.companies.isEmpty, let pointID = point.id {
                            CompanyMenu(companies: model.companies, picked: point.companyID, label: point.company ?? "No company") {
                                model.setCompany(meta.clientID, point: pointID, company: $0)
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .card(padding: 5)
        }

        let busy = model.editing.contains(meta.clientID)
        if result.pointsStale == true, !result.lines.isEmpty {
            // A cut runs no model, so the title and the points are older than the cuts until this is pressed.
            HStack(spacing: 10) {
                Text("You cut or put back a part after the points and the title were written.")
                    .font(.system(size: 12))
                    .foregroundStyle(Brand.soft)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button("Make points again") { model.runAgain(meta.clientID, .points) }
                    .buttonStyle(QuietButton())
                    .disabled(busy)
            }
            .padding(.top, 10)
        }

        if !result.lines.isEmpty {
            let speakers = result.lines.reduce(into: [String]()) { if !$0.contains($1.speaker) { $0.append($1.speaker) } }
            if meta.mode == .work, let voices = result.speakers, !voices.isEmpty {
                self.voices(voices, order: speakers)
            }
            let placed = Self.place(result.cuts ?? [], among: result.lines)
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                SectionLabel("Transcript")
                if let from = cutFrom, let line = result.lines.first(where: { $0.n == from }) {
                    Text("Cut from \(StatusItemController.clock(Double(line.startMs) / 1000)). Pick the line where it ends.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Brand.soft)
                    Button("Cancel") { cutFrom = nil }
                        .buttonStyle(.plain)
                        .font(.system(size: 11.5, weight: .semibold))
                }
                Spacer(minLength: 8)
                if busy { ProgressView().controlSize(.small) }
                if result.canCut {
                    AgainMenu(language: result.language) { what in
                        if case .transcript = what { hearAgain = what } else { model.runAgain(meta.clientID, what) }
                    }
                    .disabled(busy)
                }
            }
            .padding(.top, 24).padding(.bottom, 10)
            .confirmationDialog("Hear it again?", isPresented: Binding(get: { hearAgain != nil }, set: { if !$0 { hearAgain = nil } })) {
                Button("Hear it again") {
                    if let what = hearAgain { model.runAgain(meta.clientID, what) }
                    hearAgain = nil
                }
            } message: {
                Text("The sound is transcribed again and the lines are replaced. Fixes made to lines on the web page are lost. Names of voices and your cuts stay.")
            }
            VStack(alignment: .leading, spacing: 14) {
                ForEach(result.lines) { line in
                    ForEach(placed.before[line.n] ?? []) { cutRow($0, busy: busy) }
                    TranscriptLine(line: line, tone: Brand.tone(speakers.firstIndex(of: line.speaker) ?? 0),
                                   canCut: result.canCut && !busy, cutFrom: cutFrom,
                                   from: cutFrom.flatMap { n in result.lines.first { $0.n == n } }) { act in
                        switch act {
                        case .start: cutFrom = line.n
                        case .cancel: cutFrom = nil
                        case .cut(let from):
                            model.cut(meta.clientID, from: from, to: line.n)
                            cutFrom = nil
                        }
                    }
                }
                ForEach(placed.after) { cutRow($0, busy: busy) }
            }
            .onChange(of: meta.clientID) { _ in cutFrom = nil }
        } else if let cuts = result.cuts, !cuts.isEmpty {
            // Every line was cut. The parts can still be put back.
            SectionLabel("Transcript").padding(.top, 24).padding(.bottom, 10)
            VStack(alignment: .leading, spacing: 14) { ForEach(cuts) { cutRow($0, busy: busy) } }
        }

        if result.points.isEmpty, result.lines.isEmpty, (result.cuts ?? []).isEmpty {
            waiting(result.status == "failed" ? "The server could not work on this recording." : "The server found no speech in this recording.")
        }

        if let page = model.webPage(for: meta.clientID) {
            Button("Open on the web") { NSWorkspace.shared.open(page) }
                .buttonStyle(QuietButton())
                .padding(.top, 22)
        }
    }

    /// Where each cut shows among the lines that are left: before the first
    /// line that starts after it, or after the last line.
    static func place(_ cuts: [ServerAPI.RecordingResult.Cut], among lines: [ServerAPI.RecordingResult.Line])
        -> (before: [Int: [ServerAPI.RecordingResult.Cut]], after: [ServerAPI.RecordingResult.Cut]) {
        var before: [Int: [ServerAPI.RecordingResult.Cut]] = [:]
        var after: [ServerAPI.RecordingResult.Cut] = []
        for cut in cuts.sorted(by: { $0.startMs < $1.startMs }) {
            if let next = lines.first(where: { $0.startMs >= cut.startMs }) {
                before[next.n, default: []].append(cut)
            } else {
                after.append(cut)
            }
        }
        return (before, after)
    }

    /// One row stands for a part that was cut out.
    private func cutRow(_ cut: ServerAPI.RecordingResult.Cut, busy: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "scissors").font(.system(size: 11))
            Text("Cut out · \(StatusItemController.clock(Double(cut.endMs - cut.startMs) / 1000)) · \(cut.lines) \(cut.lines == 1 ? "line" : "lines")")
                .font(.system(size: 12))
            Spacer(minLength: 8)
            Button("Put back") { model.restoreCut(meta.clientID, cut: cut.id) }
                .buttonStyle(.plain)
                .font(.system(size: 11.5, weight: .semibold))
                .disabled(busy)
        }
        .foregroundStyle(Brand.soft)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Brand.line, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
        .accessibilityElement(children: .combine)
    }
}

/// One line of the transcript. A pair of scissors shows on it under the
/// pointer: the first press starts a cut, a press on another line ends it.
struct TranscriptLine: View {
    enum Act { case start, cancel, cut(from: Int) }

    let line: ServerAPI.RecordingResult.Line
    let tone: Color
    let canCut: Bool
    /// The number of the line a cut was started from, if one was.
    let cutFrom: Int?
    /// That line itself, for saying its time.
    let from: ServerAPI.RecordingResult.Line?
    let act: (Act) -> Void
    @State private var under = false

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 7) {
                Circle().fill(tone).frame(width: 7, height: 7)
                Text(line.speaker)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(tone)
                Text(StatusItemController.clock(Double(line.startMs) / 1000))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Brand.soft)
                Spacer(minLength: 8)
                if canCut, under || cutFrom != nil { scissors }
            }
            .frame(height: 16)
            Text(line.failed ? "This part could not be transcribed." : line.text)
                .font(.system(size: 13.5))
                .lineSpacing(3)
                .foregroundStyle(line.failed ? Brand.soft : Brand.ink)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(cutFrom == line.n ? Brand.accent.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 8))
        .padding(.horizontal, -8)
        .padding(.vertical, -5)
        .contentShape(Rectangle())
        .onHover { under = $0 }
    }

    @ViewBuilder private var scissors: some View {
        if let from, from.n != line.n {
            Button { act(.cut(from: from.n)) } label: {
                Text("Cut \(StatusItemController.clock(Double(min(from.startMs, line.startMs)) / 1000)) to here")
                    .font(.system(size: 11, weight: .semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(Brand.hover, in: Capsule())
            }
            .buttonStyle(.plain)
            .opacity(under ? 1 : 0)
        } else if cutFrom == line.n {
            Button("Cut only this line") { act(.cut(from: line.n)) }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .semibold))
        } else {
            Button { act(.start) } label: {
                Image(systemName: "scissors").font(.system(size: 11)).foregroundStyle(Brand.soft)
                    .frame(width: 20, height: 16).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Cut from this line")
            .accessibilityLabel("Cut from this line")
        }
    }
}
