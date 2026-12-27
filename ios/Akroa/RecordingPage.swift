// SPDX-License-Identifier: LicenseRef-Akroa
import AppCore
import SwiftUI

/// The colours the web page gives the voices of a recording, in the same order.
enum Tone {
    static let all: [Color] = [
        Color(light: 0x0B7566, dark: 0x3DDBB4), Color(light: 0xB4531A, dark: 0xFF9A5C), Color(light: 0x6650C4, dark: 0xA78BFA),
        Color(light: 0x1F6FB5, dark: 0x62B5FF), Color(light: 0xA2336F, dark: 0xF783BD), Color(light: 0x5C7A14, dark: 0xB4D455),
    ]
    static func of(_ index: Int) -> Color { all[index % all.count] }
}

/// One recording: what it is, where it is, what the server made of it, and what can be done with it.
struct RecordingDetail: View {
    @EnvironmentObject private var model: Model
    @Environment(\.dismiss) private var dismiss
    let id: UUID
    /// A line to go to, when the page was opened from a search.
    var line: Int?
    @State private var askDelete = false
    @State private var withTranscript = false
    @State private var copied = false
    /// The line a cut starts at, while its end is still to be chosen.
    @State private var cutFrom: Int?
    @State private var hearAgain: ServerAPI.Again?
    @State private var naming: ServerAPI.Speaker?
    @State private var typedName = ""
    @State private var remembering: ServerAPI.Speaker?

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                if let meta = model.recordings.first(where: { $0.clientID == id }) {
                    content(meta)
                }
            }
            .onChange(of: model.results[id]?.lines.count ?? 0) { _, count in
                // Opened from a search: the page goes to the line once the lines are there.
                guard let line, count > 0 else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { withAnimation { proxy.scrollTo("L\(line)", anchor: .center) } }
            }
            .onAppear {
                guard let line, model.results[id]?.lines.isEmpty == false else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { proxy.scrollTo("L\(line)", anchor: .center) }
            }
        }
        .background(Ink.paper)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Ink.paper, for: .navigationBar)
        .safeAreaInset(edge: .bottom) { cutBar }
        .onAppear { model.opening(id); model.loadLists() }
        .onChange(of: model.recordings.contains { $0.clientID == id }) { _, there in if !there { dismiss() } }
    }

    @ViewBuilder
    private func content(_ meta: RecordingMeta) -> some View {
        let result = model.current(meta)
        let standing = Standing.of(meta, model)
        let title = model.title(meta)
        let busy = model.editing.contains(id)
        VStack(alignment: .leading, spacing: 16) {
            NoticeBar().padding(.horizontal, -16)
            VStack(alignment: .leading, spacing: 6) {
                Said(text: title.isEmpty ? L("untitled") : title).font(.system(size: 26, weight: .semibold))
                Text("\(Clock.day(meta.startedAt)) · \(Clock.time(meta.startedAt)) · \(Clock.length(meta.seconds))")
                    .font(.system(size: 14)).foregroundStyle(Ink.soft)
                Tag(text: standing.text, tint: standing.tint, back: standing.back)
            }
            ModeSwitch(mode: meta.mode, compact: true) { new in
                model.setRecordingMode(id, new)
                model.notice = L(new == .work ? "mode_now_work" : "mode_now_private")
            }
            question(meta, result)
            if let result {
                points(result, busy: busy)
                voices(result, busy: busy)
                transcript(result, busy: busy)
            }
            actions(meta, result)
        }
        .padding(16)
        .confirmationDialog(L("rec_delete_title"), isPresented: $askDelete, titleVisibility: .visible) {
            Button(L("rec_delete"), role: .destructive) {
                model.delete(id)
                model.notice = L("rec_deleted")
            }
            Button(L("cancel"), role: .cancel) {}
        } message: {
            Text(L(meta.upload.phase == .pending ? "rec_delete_body_local" : "rec_delete_body_server"))
        }
        .confirmationDialog(L("again_ask_title"), isPresented: Binding(get: { hearAgain != nil }, set: { if !$0 { hearAgain = nil } }),
                            titleVisibility: .visible) {
            Button(L("again_transcript")) {
                if let what = hearAgain { model.runAgain(id, what) }
                hearAgain = nil
            }
            Button(L("cancel"), role: .cancel) { hearAgain = nil }
        } message: {
            Text(L("again_ask_body"))
        }
        .confirmationDialog(L("voice_remember"), isPresented: Binding(get: { remembering != nil }, set: { if !$0 { remembering = nil } }),
                            titleVisibility: .visible) {
            Button(L("voice_remember")) {
                if let voice = remembering {
                    if voice.me == true {
                        model.setSpeaker(id, label: voice.label, .me(remember: true))
                    } else if let person = voice.personID {
                        model.setSpeaker(id, label: voice.label, .person(person, remember: true))
                    }
                }
                remembering = nil
            }
            Button(L("cancel"), role: .cancel) { remembering = nil }
        } message: {
            Text(L("voice_remember_body"))
        }
        .alert(L("voice_rename"), isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
            TextField(L("voice_rename"), text: $typedName)
            Button(L("save")) {
                let name = typedName.trimmingCharacters(in: .whitespacesAndNewlines)
                if let voice = naming { model.setSpeaker(id, label: voice.label, .name(name.isEmpty ? nil : name)) }
                naming = nil
            }
            Button(L("cancel"), role: .cancel) { naming = nil }
        }
    }

    // MARK: points

    @ViewBuilder
    private func points(_ result: ServerAPI.RecordingResult, busy: Bool) -> some View {
        if !result.points.isEmpty {
            HStack {
                Text(L("points_title")).groupTitle()
                if result.companies != nil, !model.companies.isEmpty {
                    // One company for the whole recording, or each point with its own.
                    Menu {
                        Button(L("company_each")) { model.setCompany(id, company: nil) }
                        ForEach(model.companies) { company in
                            Button(company.name) { model.setCompany(id, company: company.id) }
                        }
                    } label: {
                        Chip(text: L("company_whole"))
                    }
                    .disabled(busy)
                }
            }
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(result.points.enumerated()), id: \.offset) { index, point in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text("\(index + 1)").font(.system(size: 13, weight: .semibold, design: .monospaced)).foregroundStyle(Ink.accent)
                        VStack(alignment: .leading, spacing: 6) {
                            Said(text: point.text).font(.system(size: 16))
                            if result.companies != nil, !model.companies.isEmpty, let pointID = point.id {
                                Menu {
                                    Button(L("company_none")) { model.setCompany(id, point: pointID, company: nil) }
                                    ForEach(model.companies) { company in
                                        Button(company.name) { model.setCompany(id, point: pointID, company: company.id) }
                                    }
                                } label: {
                                    Chip(text: point.company ?? L("company_none"), quiet: point.company == nil)
                                }
                                .disabled(busy)
                            } else if let company = point.company, !company.isEmpty {
                                Tag(text: company)
                            }
                        }
                    }
                    // An Arabic point is mirrored whole, number and all, like on the web page.
                    .environment(\.layoutDirection, point.text.readsFromRight ? .rightToLeft : .leftToRight)
                }
            }
            .card()
        }
        if result.pointsStale == true {
            VStack(alignment: .leading, spacing: 12) {
                Text(L("stale_note")).foregroundStyle(Ink.soft)
                Button(L("again_points")) { model.runAgain(id, .points) }.buttonStyle(Outline()).disabled(busy)
            }
            .card()
        }
    }

    // MARK: voices

    @ViewBuilder
    private func voices(_ result: ServerAPI.RecordingResult, busy: Bool) -> some View {
        if let voices = result.speakers, !voices.isEmpty {
            Text(L("voices_title")).groupTitle()
            Flow(spacing: 8) {
                ForEach(Array(voices.enumerated()), id: \.element.label) { index, voice in
                    Menu {
                        Button(L("voice_rename")) {
                            typedName = voice.personID == nil && voice.me != true && !voice.name.hasPrefix("Speaker") ? voice.name : ""
                            naming = voice
                        }
                        if voice.me != true { Button(L("voice_me")) { model.setSpeaker(id, label: voice.label, .me(remember: false)) } }
                        if !model.people.isEmpty {
                            Menu(L("voice_person")) {
                                ForEach(model.people.filter { $0.me != true }) { person in
                                    Button(person.name) { model.setSpeaker(id, label: voice.label, .person(person.id, remember: false)) }
                                }
                            }
                        }
                        if (voice.personID != nil || voice.me == true), voice.remembered != true, result.mode == "work" {
                            Button(L("voice_remember")) { remembering = voice }
                        }
                        if voice.personID != nil || voice.me == true || !voice.name.hasPrefix("Speaker") {
                            Button(L("voice_clear"), role: .destructive) { model.setSpeaker(id, label: voice.label, .name(nil)) }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Circle().fill(Tone.of(index)).frame(width: 8, height: 8)
                            Text(voice.name).font(.system(size: 15, weight: .semibold)).foregroundStyle(Ink.ink)
                            if voice.remembered == true { Image(systemName: "waveform").font(.system(size: 11)).foregroundStyle(Ink.soft) }
                            if voice.guess != nil { Text("?").font(.system(size: 13, weight: .bold)).foregroundStyle(Ink.accent) }
                            Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(Ink.soft)
                        }
                        .padding(.horizontal, 12).frame(minHeight: 36)
                        .background(Ink.card, in: Capsule())
                        .overlay(Capsule().stroke(Ink.line))
                    }
                    .disabled(busy)
                }
            }
            ForEach(voices.filter { $0.guess != nil }) { voice in
                if let guess = voice.guess {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(L("voice_guess", voice.name, guess.name))
                        HStack(spacing: 10) {
                            Button(L("voice_yes", guess.name)) { model.setSpeaker(id, label: voice.label, .confirm(true)) }.buttonStyle(Solid())
                            Button(L("no")) { model.setSpeaker(id, label: voice.label, .confirm(false)) }.buttonStyle(Outline())
                        }
                    }
                    .card()
                    .disabled(busy)
                }
            }
        }
    }

    // MARK: transcript

    @ViewBuilder
    private func transcript(_ result: ServerAPI.RecordingResult, busy: Bool) -> some View {
        if !result.lines.isEmpty || !(result.cuts ?? []).isEmpty {
            let tones = Dictionary(uniqueKeysWithValues: (result.speakers ?? []).enumerated().map { ($1.name, $0) })
            let placed = Turns.place(result.cuts ?? [], among: result.lines)
            HStack {
                Text(L("transcript_title")).groupTitle()
                if busy { ProgressView().controlSize(.small) }
                if result.canCut, result.isSettled { againMenu(result).disabled(busy) }
            }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Turns.rows(result.lines)) { row in
                    ForEach(placed.before[row.line.n] ?? [], id: \.id) { cutRow($0, busy: busy) }
                    if let pause = row.pause {
                        Text(LN("min_silence", pause)).font(.system(size: 12, design: .monospaced)).foregroundStyle(Ink.soft)
                            .frame(maxWidth: .infinity).padding(.vertical, 10)
                    }
                    lineRow(row, tone: tones[row.line.speaker].map(Tone.of) ?? Ink.ink, result: result, busy: busy)
                }
                ForEach(placed.after, id: \.id) { cutRow($0, busy: busy) }
            }
        }
    }

    private func lineRow(_ row: Turns.Row, tone: Color, result: ServerAPI.RecordingResult, busy: Bool) -> some View {
        let line = row.line
        let at = Clock.length(Double(line.startMs) / 1000)
        return Group {
            if row.brief {
                // A short answer between two turns: one small row.
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(line.speaker).font(.system(size: 13, weight: .semibold)).foregroundStyle(tone)
                    Text(line.text).font(.system(size: 15)).foregroundStyle(Ink.soft)
                    Spacer(minLength: 0)
                    Text(at).font(.system(size: 12, design: .monospaced)).foregroundStyle(Ink.soft)
                }
                .environment(\.layoutDirection, line.text.readsFromRight ? .rightToLeft : .leftToRight)
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    if !row.continues {
                        HStack(spacing: 8) {
                            Text(line.speaker).font(.system(size: 13, weight: .semibold)).foregroundStyle(tone)
                            Text(at).font(.system(size: 12, design: .monospaced)).foregroundStyle(Ink.soft)
                        }
                    }
                    Said(text: line.failed ? L("line_failed") : line.text).font(.system(size: 16)).foregroundStyle(line.failed ? Ink.soft : Ink.ink)
                }
            }
        }
        .padding(.top, row.continues ? 4 : 12).padding(.bottom, 2).padding(.horizontal, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cutFrom == line.n || line.n == self.line ? Ink.amberBack : Color.clear, in: RoundedRectangle(cornerRadius: 10))
        .padding(.horizontal, -8)
        .contentShape(Rectangle())
        .id("L\(line.n)")
        .contextMenu {
            if result.canCut, result.isSettled, !busy {
                if let from = cutFrom, from != line.n {
                    Button { model.cut(id, from: from, to: line.n); cutFrom = nil } label: { Label(L("cut_end"), systemImage: "scissors") }
                }
                Button { cutFrom = line.n } label: { Label(L("cut_start"), systemImage: "arrow.down.to.line") }
                Button { model.cut(id, from: line.n, to: line.n); cutFrom = nil } label: { Label(L("cut_one"), systemImage: "scissors") }
            }
            Button { UIPasteboard.general.string = line.text } label: { Label(L("export_copy"), systemImage: "doc.on.doc") }
        }
    }

    /// One row stands for a part that was cut out.
    private func cutRow(_ cut: ServerAPI.RecordingResult.Cut, busy: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "scissors").font(.system(size: 13)).foregroundStyle(Ink.soft)
            Text(L("cut_row", Clock.length(Double(cut.endMs - cut.startMs) / 1000))).font(.system(size: 14)).foregroundStyle(Ink.soft)
            Spacer(minLength: 0)
            Button(L("cut_back")) { model.restoreCut(id, cut: cut.id) }
                .font(.system(size: 14, weight: .semibold)).foregroundStyle(Ink.ink).disabled(busy)
        }
        .padding(.horizontal, 12).frame(minHeight: 40)
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Ink.line, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
        .padding(.vertical, 8)
    }

    private func againMenu(_ result: ServerAPI.RecordingResult) -> some View {
        Menu {
            Button(L("again_points")) { model.runAgain(id, .points) }
            if result.speakers != nil { Button(L("again_speakers")) { model.runAgain(id, .speakers) } }
            Menu(L("again_transcript")) {
                Button(L("again_any")) { hearAgain = .transcript(language: nil) }
                ForEach(["ar", "en", "fr", "de", "es", "tr"], id: \.self) { code in
                    Button(L("again_only", Locale.current.localizedString(forLanguageCode: code) ?? code)) {
                        hearAgain = .transcript(language: code)
                    }
                }
            }
        } label: {
            Chip(text: L("again"))
        }
    }

    /// Shows while a cut has a start and no end yet.
    @ViewBuilder
    private var cutBar: some View {
        if let from = cutFrom, let line = model.results[id]?.lines.first(where: { $0.n == from }) {
            HStack(spacing: 10) {
                Image(systemName: "scissors").foregroundStyle(Ink.soft)
                Text(L("cut_hint", Clock.length(Double(line.startMs) / 1000))).font(.system(size: 14)).frame(maxWidth: .infinity, alignment: .leading)
                Button(L("cancel")) { cutFrom = nil }.font(.system(size: 14, weight: .semibold)).foregroundStyle(Ink.ink)
            }
            .padding(.horizontal, 16).frame(minHeight: 52)
            .background(Ink.card)
            .overlay(alignment: .top) { Rectangle().fill(Ink.line).frame(height: 1) }
        }
    }

    // MARK: the server's question

    /// The card that says why a recording was not processed, and takes the answer.
    @ViewBuilder
    private func question(_ meta: RecordingMeta, _ result: ServerAPI.RecordingResult?) -> some View {
        let busy = model.isDeciding(id)
        if meta.upload.isHeld {
            VStack(alignment: .leading, spacing: 12) {
                Text(L(meta.upload.heldWhy == .privateMode ? "held_private" : "held_other")).foregroundStyle(Ink.soft)
                Button(L("held_send")) { model.sendHeld(id) }.buttonStyle(Solid())
            }
            .card()
        } else if meta.upload.phase == .failed {
            VStack(alignment: .leading, spacing: 12) {
                Text(L("st_failed", meta.upload.lastError ?? "")).foregroundStyle(Ink.soft)
                Button(L("rec_retry")) { model.retryUploads(); model.notice = L("rec_retrying") }.buttonStyle(Solid())
            }
            .card()
        } else if let result, result.needsAnswer {
            VStack(alignment: .leading, spacing: 12) {
                Text(L(result.reason == "personal" ? "ask_personal" : "ask_unsure")).font(.system(size: 17, weight: .semibold))
                Text(L("ask_body")).foregroundStyle(Ink.soft)
                Button(L("ask_work")) { model.decide(id, .work) }.buttonStyle(Solid())
                Button(L("ask_private")) { model.decide(id, .private) }.buttonStyle(Outline())
            }
            .card()
            .disabled(busy)
        } else if let result, result.isUnprocessed {
            VStack(alignment: .leading, spacing: 12) {
                Text(L("unprocessed_note")).foregroundStyle(Ink.soft)
                Button(L("ask_transcribe")) { model.decide(id, .transcribe) }.buttonStyle(Outline())
            }
            .card()
            .disabled(busy)
        } else if meta.upload.phase == .confirmed, result?.isSettled != true {
            Text(L("result_wait")).foregroundStyle(Ink.soft).card()
        }
    }

    /// Export, the server's page, delete. One button for each.
    @ViewBuilder
    private func actions(_ meta: RecordingMeta, _ result: ServerAPI.RecordingResult?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let result, !result.points.isEmpty || !result.lines.isEmpty {
                let notes = Notes(meta: meta, result: result, transcript: withTranscript || result.points.isEmpty)
                Text(L("export")).groupTitle().padding(.top, 8)
                VStack(alignment: .leading, spacing: 10) {
                    if !result.points.isEmpty && !result.lines.isEmpty {
                        Toggle(L("export_transcript"), isOn: $withTranscript).tint(Ink.work)
                    }
                    HStack(spacing: 10) {
                        ShareLink(item: notes.text, subject: Text(notes.title)) { Label(L("export_share"), systemImage: "square.and.arrow.up") }
                            .buttonStyle(Outline())
                        Button {
                            UIPasteboard.general.string = notes.text
                            // The answer shows on the button itself: the notice line is far up the page by now.
                            copied = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = false }
                        } label: { Label(L(copied ? "copied" : "export_copy"), systemImage: copied ? "checkmark" : "doc.on.doc") }
                            .buttonStyle(Outline())
                    }
                    ShareLink(item: PDFNotes(notes: notes), preview: SharePreview(notes.title)) { Label(L("export_pdf"), systemImage: "doc.richtext") }
                        .buttonStyle(Outline())
                }
                .card()
            }
            HStack(spacing: 10) {
                if meta.upload.phase == .confirmed, let page = model.webPage(for: id) {
                    Link(destination: page) { Label(L("rec_open"), systemImage: "safari") }.buttonStyle(Outline())
                }
                Spacer()
                Button(L("rec_delete")) { askDelete = true }.buttonStyle(Outline(tint: Ink.red))
            }
            .padding(.top, 8)
        }
    }
}

/// A small pill that opens a menu.
struct Chip: View {
    let text: String
    var quiet = false

    var body: some View {
        HStack(spacing: 5) {
            Text(text).font(.system(size: 13, weight: .semibold)).lineLimit(1)
            Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
        }
        .foregroundStyle(quiet ? Ink.soft : Ink.ink)
        .padding(.horizontal, 10).frame(minHeight: 30)
        .background(Ink.hover, in: Capsule())
    }
}

/// How a transcript reads: a voice is named once for what it says in a row, a short answer between
/// two turns takes one small row, and a long silence is said. The web page reads the same way.
enum Turns {
    struct Row: Identifiable {
        let line: ServerAPI.RecordingResult.Line
        /// The same voice as the line before, so its name is not said again.
        let continues: Bool
        let brief: Bool
        /// Minutes of silence before this line, when it is two or more.
        let pause: Int?
        var id: Int { line.n }
    }

    static let longPauseMs: Int64 = 120_000

    static func rows(_ lines: [ServerAPI.RecordingResult.Line]) -> [Row] {
        var out: [Row] = []
        for (index, line) in lines.enumerated() {
            let before = index > 0 ? lines[index - 1] : nil
            let after = index + 1 < lines.count ? lines[index + 1] : nil
            // Lines next to each other in number: a cut part between two lines names the voice again.
            let gap = before.map { line.startMs - ($0.endMs ?? $0.startMs) } ?? 0
            let joined = before.map { $0.n + 1 == line.n } ?? false
            let pause = joined && gap >= longPauseMs ? Int(gap / 60_000) : nil
            let continues = joined && pause == nil && before?.speaker == line.speaker && !line.failed && before?.failed == false
            let followed = after.map { $0.n == line.n + 1 && $0.speaker == line.speaker
                && $0.startMs - (line.endMs ?? line.startMs) < longPauseMs } ?? false
            let brief = !continues && !followed && !line.failed && line.text.count <= 24
                && line.text.split(separator: " ").count <= 3
            out.append(Row(line: line, continues: continues, brief: brief, pause: pause))
        }
        return out
    }

    /// Where each cut part sits among the lines that are left: before the first line that starts after it.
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
}

/// Lays its children out in rows, starting a new row when one is full.
struct Flow: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(subviews, width: proposal.width ?? .infinity)
        return CGSize(width: proposal.width ?? rows.map(\.width).max() ?? 0, height: rows.last.map { $0.y + $0.height } ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for row in arrange(subviews, width: bounds.width) {
            for item in row.items {
                subviews[item.index].place(at: CGPoint(x: bounds.minX + item.x, y: bounds.minY + row.y), proposal: .unspecified)
            }
        }
    }

    private struct RowOf {
        var items: [(index: Int, x: CGFloat)] = []
        var y: CGFloat = 0
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> [RowOf] {
        var rows = [RowOf()]
        for (index, view) in subviews.enumerated() {
            let size = view.sizeThatFits(.unspecified)
            if !rows[rows.count - 1].items.isEmpty, rows[rows.count - 1].width + spacing + size.width > width {
                let last = rows[rows.count - 1]
                rows.append(RowOf(y: last.y + last.height + spacing))
            }
            let x = rows[rows.count - 1].items.isEmpty ? 0 : rows[rows.count - 1].width + spacing
            rows[rows.count - 1].items.append((index, x))
            rows[rows.count - 1].width = x + size.width
            rows[rows.count - 1].height = max(rows[rows.count - 1].height, size.height)
        }
        return rows
    }
}
