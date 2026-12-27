// SPDX-License-Identifier: LicenseRef-Akroa
import AppCore
import SwiftUI

/// What a recording's card says about where it is. The words are the Android app's.
struct Standing {
    let text: String
    var tint = Ink.soft
    var back = Ink.hover

    @MainActor
    static func of(_ meta: RecordingMeta, _ model: Model) -> Standing {
        let upload = meta.upload
        if upload.isHeld { return Standing(text: L("st_held")) }
        switch upload.phase {
        case .failed:
            return Standing(text: L("st_failed", upload.lastError ?? ""), tint: Ink.red, back: Ink.hover)
        case .pending:
            return Standing(text: L(model.serverSet ? "st_waiting" : "st_on_phone"), tint: Ink.amber, back: Ink.amberBack)
        case .registered:
            return Standing(text: L("st_sending"), tint: Ink.amber, back: Ink.amberBack)
        case .confirmed:
            // The result when this phone has read it, the server's list otherwise.
            guard let status = model.serverStatus(meta) else { return Standing(text: L("st_sent")) }
            switch status {
            case "done": return Standing(text: L("st_done"), tint: Ink.work, back: Ink.workBack)
            case "failed": return Standing(text: L("st_server_failed"), tint: Ink.red)
            case "waiting": return Standing(text: L("st_needs_you"), tint: Ink.onAccent, back: Ink.accent)
            case "unprocessed": return Standing(text: L("st_unprocessed"))
            default: return Standing(text: L("st_processing"), tint: Ink.amber, back: Ink.amberBack)
            }
        }
    }
}

extension RecordingMeta {
    var seconds: TimeInterval { (endedAt ?? startedAt).timeIntervalSince(startedAt) }
}

/// Every recording: the ones this phone made, and the ones the server holds from any other device.
struct RecordingsView: View {
    @EnvironmentObject private var model: Model
    @State private var words = ""

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 10) {
                NoticeBar()
                if words.trimmingCharacters(in: .whitespaces).isEmpty {
                    list
                } else {
                    SearchResults()
                }
            }
            .padding(16)
        }
        .background(Ink.paper)
        .navigationTitle(L("recordings"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Ink.paper, for: .navigationBar)
        .searchable(text: $words, placement: .navigationBarDrawer(displayMode: .always), prompt: Text(L("search_prompt")))
        .autocorrectionDisabled()
        .onChange(of: words) { _, new in model.search(new) }
        .onAppear { model.refreshRecordings(); model.loadServerList(); model.loadResults() }
        .refreshable { model.refreshRecordings(); model.loadServerList(); model.loadResults(); model.kickQueue(now: true) }
    }

    @ViewBuilder
    private var list: some View {
        let days = Dictionary(grouping: model.recordings) { Calendar.current.startOfDay(for: $0.startedAt) }
        if model.recordings.isEmpty {
            VStack(spacing: 6) {
                Text(L("rec_empty_title")).font(.system(size: 18, weight: .semibold))
                Text(L("rec_empty_body")).foregroundStyle(Ink.soft).multilineTextAlignment(.center)
            }
            .padding(.top, 80).padding(.horizontal, 32)
        }
        ForEach(days.keys.sorted(by: >), id: \.self) { day in
            Text(Clock.day(day)).groupTitle().padding(.top, 10).padding(.horizontal, 4)
            ForEach(days[day] ?? [], id: \.clientID) { meta in
                NavigationLink(value: Route.recording(meta.clientID)) { RecordingRow(meta: meta) }.buttonStyle(.plain)
            }
        }
        if model.moreOnServer {
            Button {
                model.loadServerList(more: true)
            } label: {
                HStack(spacing: 8) {
                    if model.loadingServerList { ProgressView().controlSize(.small) }
                    Text(L("list_more"))
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(Outline())
            .disabled(model.loadingServerList)
            .padding(.top, 8)
        }
        if let total = model.serverTotal, total > 0 {
            Text(L("list_count", total)).font(.system(size: 12, design: .monospaced)).foregroundStyle(Ink.soft)
                .frame(maxWidth: .infinity).padding(.top, 6)
        }
    }
}

/// What a search found: recordings by their title, then the lines that hold the words.
struct SearchResults: View {
    @EnvironmentObject private var model: Model

    var body: some View {
        if let found = model.found {
            let titled = found.recordings.compactMap { row in model.recordings.first { $0.clientID == row.uuid } }
            if titled.isEmpty && found.lines.isEmpty {
                Text(L("search_none")).foregroundStyle(Ink.soft).padding(.top, 60)
            }
            if !titled.isEmpty {
                Text(L("recordings")).groupTitle().padding(.top, 10).padding(.horizontal, 4)
                ForEach(titled, id: \.clientID) { meta in
                    NavigationLink(value: Route.recording(meta.clientID)) { RecordingRow(meta: meta) }.buttonStyle(.plain)
                }
            }
            if !found.lines.isEmpty {
                Text(L("search_said")).groupTitle().padding(.top, 10).padding(.horizontal, 4)
                ForEach(found.lines) { line in
                    if let id = line.uuid {
                        NavigationLink(value: Route.line(id, line.n)) { FoundLine(line: line) }.buttonStyle(.plain)
                    }
                }
            }
        } else if model.searching {
            ProgressView().padding(.top, 60)
        }
    }
}

struct FoundLine: View {
    let line: ServerAPI.Found.Line

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(line.speaker).font(.system(size: 13, weight: .semibold))
                Text(Clock.length(Double(line.startMs) / 1000)).font(.system(size: 12, design: .monospaced)).foregroundStyle(Ink.soft)
                Spacer(minLength: 0)
                if let date = RFC3339.date(line.startedAt) {
                    Text(Clock.day(date)).font(.system(size: 12)).foregroundStyle(Ink.soft).lineLimit(1)
                }
            }
            Said(text: line.text).font(.system(size: 16)).lineLimit(4)
            if let title = line.title, !title.isEmpty {
                Text(title).font(.system(size: 13)).foregroundStyle(Ink.soft).lineLimit(1)
            }
        }
        .card(padding: 14)
        .contentShape(Rectangle())
    }
}

struct RecordingRow: View {
    @EnvironmentObject private var model: Model
    let meta: RecordingMeta

    var body: some View {
        let standing = Standing.of(meta, model)
        let title = model.title(meta)
        let row = model.summaries[meta.clientID]
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(Clock.time(meta.startedAt)).font(.system(size: 13, design: .monospaced)).foregroundStyle(Ink.soft)
                Text(title.isEmpty ? Clock.length(meta.seconds) : title)
                    .font(.system(size: 16, weight: .semibold)).lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Tag(text: meta.mode.word, tint: Ink.tint(meta.mode), back: Ink.back(meta.mode))
            }
            HStack(spacing: 8) {
                // A recording that is ready says what is in it. Anything else says where it stands.
                if let row, row.status == "done", meta.upload.phase == .confirmed {
                    Text(facts(row, titled: !title.isEmpty)).font(.system(size: 13)).foregroundStyle(Ink.soft).lineLimit(1)
                } else {
                    Tag(text: standing.text, tint: standing.tint, back: standing.back)
                    if !title.isEmpty { Text(Clock.length(meta.seconds)).font(.system(size: 13)).foregroundStyle(Ink.soft) }
                }
                if meta.previousClientID != nil { Text(L("rec_continues")).font(.system(size: 13)).foregroundStyle(Ink.soft).lineLimit(1) }
                if meta.recovered { Text(L("rec_recovered")).font(.system(size: 13)).foregroundStyle(Ink.soft).lineLimit(1) }
            }
            if let names = row?.companies?.map(\.name), !names.isEmpty {
                HStack(spacing: 6) { ForEach(names.prefix(3), id: \.self) { Tag(text: $0) } }
            }
        }
        .card(padding: 14)
        .contentShape(Rectangle())
    }

    /// "31:00 · 4 voices · 9 points · Zoom", as the web page's list says it.
    private func facts(_ row: ServerAPI.RecordingSummary, titled: Bool) -> String {
        var parts: [String] = titled ? [Clock.length(meta.seconds)] : []
        if row.speakers > 0 { parts.append(LN("n_voices", row.speakers)) }
        if row.points > 0 { parts.append(LN("n_points", row.points)) }
        if let app = row.apps.first { parts.append(app) }
        return parts.isEmpty ? L("st_done") : parts.joined(separator: " · ")
    }
}
