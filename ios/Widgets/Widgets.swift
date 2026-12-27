// SPDX-License-Identifier: LicenseRef-Akroa
import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

@main
struct AkroaWidgets: WidgetBundle {
    var body: some Widget {
        RecordWidget()
        RecordingLive()
    }
}

// MARK: the lock screen and the Dynamic Island, while recording

struct RecordingLive: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RecordingActivity.self) { context in
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    StateLine(state: context.state)
                    Text(context.attributes.startedAt, style: .timer)
                        .font(.system(size: 34, weight: .semibold, design: .rounded)).monospacedDigit()
                        .foregroundStyle(Plate.ink)
                }
                Spacer(minLength: 0)
                StopButton()
            }
            .padding(.horizontal, 18).padding(.vertical, 14)
            .activityBackgroundTint(Plate.ground)
            .activitySystemActionForegroundColor(Plate.ink)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    StateLine(state: context.state).padding(.leading, 6)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(context.attributes.startedAt, style: .timer)
                        .font(.system(size: 17, weight: .semibold)).monospacedDigit()
                        .multilineTextAlignment(.trailing).frame(maxWidth: 90, alignment: .trailing).padding(.trailing, 6)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    StopButton(wide: true)
                }
            } compactLeading: {
                Circle().fill(Plate.accent).frame(width: 10, height: 10)
            } compactTrailing: {
                Text(context.attributes.startedAt, style: .timer)
                    .monospacedDigit().frame(maxWidth: 52).foregroundStyle(Plate.ink)
            } minimal: {
                Circle().fill(Plate.accent).frame(width: 10, height: 10)
            }
        }
    }
}

/// "Recording · Work", or what it waits for.
struct StateLine: View {
    let state: RecordingActivity.ContentState

    var body: some View {
        HStack(spacing: 7) {
            Circle().fill(state.hearing ? Plate.accent : Plate.soft).frame(width: 8, height: 8)
            Text(L(state.hearing ? "state_recording" : "state_waiting"))
                .font(.system(size: 14, weight: .semibold)).foregroundStyle(Plate.ink)
            Text(L(state.work ? "mode_work" : "mode_private"))
                .font(.system(size: 13, weight: .semibold)).foregroundStyle(Plate.mode(state.work))
        }
        .lineLimit(1)
    }
}

struct StopButton: View {
    var wide = false

    var body: some View {
        Button(intent: StopRecording()) {
            HStack(spacing: 7) {
                RoundedRectangle(cornerRadius: 2).fill(Plate.ground).frame(width: 11, height: 11)
                Text(L("stop")).font(.system(size: 15, weight: .semibold)).foregroundStyle(Plate.ground)
            }
            .frame(maxWidth: wide ? .infinity : nil)
            .padding(.horizontal, 16).frame(minHeight: 40)
            .background(Plate.ink, in: RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
    }
}

// MARK: the home screen and lock screen widget

struct RecordEntry: TimelineEntry {
    let date: Date
    let startedAt: Date?
    let work: Bool
}

struct RecordProvider: TimelineProvider {
    func placeholder(in context: Context) -> RecordEntry { RecordEntry(date: Date(), startedAt: nil, work: false) }

    func getSnapshot(in context: Context, completion: @escaping (RecordEntry) -> Void) {
        completion(now())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<RecordEntry>) -> Void) {
        // The app says when something changed. Nothing here changes by the clock.
        completion(Timeline(entries: [now()], policy: .never))
    }

    private func now() -> RecordEntry {
        RecordEntry(date: Date(), startedAt: SharedState.startedAt, work: SharedState.work)
    }
}

struct RecordWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "dev.akroa.ios.record", provider: RecordProvider()) { entry in
            RecordWidgetView(entry: entry)
                .containerBackground(for: .widget) { Plate.ground }
        }
        .configurationDisplayName(L("app_name"))
        .description(L("widget_description"))
        .supportedFamilies([.systemSmall, .accessoryCircular, .accessoryRectangular])
    }
}

struct RecordWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: RecordEntry

    var body: some View {
        switch family {
        case .accessoryCircular: circle
        case .accessoryRectangular: strip
        default: square
        }
    }

    /// The home screen: what is going on, and the one button that fits it.
    private var square: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Circle().fill(entry.startedAt == nil ? Plate.soft : Plate.accent).frame(width: 8, height: 8)
                Text(L(entry.startedAt == nil ? "state_ready" : "state_recording"))
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(Plate.ink)
            }
            if let startedAt = entry.startedAt {
                Text(startedAt, style: .timer)
                    .font(.system(size: 28, weight: .semibold, design: .rounded)).monospacedDigit()
                    .foregroundStyle(Plate.ink).padding(.top, 6)
                Text(L(entry.work ? "mode_work" : "mode_private"))
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(Plate.mode(entry.work))
            } else {
                Text(L("app_name")).font(.system(size: 20, weight: .semibold)).foregroundStyle(Plate.ink).padding(.top, 6)
            }
            Spacer(minLength: 8)
            if entry.startedAt == nil {
                Button(intent: StartRecording()) { face(L("widget_record"), dot: true) }.buttonStyle(.plain)
            } else {
                Button(intent: StopRecording()) { face(L("stop"), dot: false) }.buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func face(_ text: String, dot: Bool) -> some View {
        HStack(spacing: 7) {
            if dot {
                Circle().fill(Plate.accent).frame(width: 11, height: 11)
            } else {
                RoundedRectangle(cornerRadius: 2).fill(Plate.ground).frame(width: 11, height: 11)
            }
            Text(text).font(.system(size: 15, weight: .semibold)).foregroundStyle(Plate.ground)
        }
        .frame(maxWidth: .infinity).frame(minHeight: 38)
        .background(Plate.ink, in: RoundedRectangle(cornerRadius: 10))
    }

    /// The lock screen, round: one press records or stops.
    private var circle: some View {
        Group {
            if let startedAt = entry.startedAt {
                Button(intent: StopRecording()) {
                    ZStack {
                        AccessoryWidgetBackground()
                        VStack(spacing: 1) {
                            Image(systemName: "stop.fill").font(.system(size: 13))
                            Text(startedAt, style: .timer).font(.system(size: 11, weight: .semibold)).monospacedDigit()
                                .multilineTextAlignment(.center)
                        }
                        .padding(.horizontal, 4)
                    }
                }
            } else {
                Button(intent: StartRecording()) {
                    ZStack {
                        AccessoryWidgetBackground()
                        Image(systemName: "mic.fill").font(.system(size: 20))
                    }
                }
            }
        }
        .buttonStyle(.plain)
    }

    /// The lock screen, wide.
    private var strip: some View {
        Group {
            if let startedAt = entry.startedAt {
                Button(intent: StopRecording()) {
                    HStack(spacing: 8) {
                        Image(systemName: "stop.fill")
                        VStack(alignment: .leading, spacing: 0) {
                            Text(L("state_recording")).font(.system(size: 13, weight: .semibold))
                            Text(startedAt, style: .timer).font(.system(size: 17, weight: .semibold)).monospacedDigit()
                        }
                        Spacer(minLength: 0)
                    }
                }
            } else {
                Button(intent: StartRecording()) {
                    HStack(spacing: 8) {
                        Image(systemName: "mic.fill")
                        VStack(alignment: .leading, spacing: 0) {
                            Text(L("app_name")).font(.system(size: 13, weight: .semibold))
                            Text(L("widget_record")).font(.system(size: 17, weight: .semibold))
                        }
                        Spacer(minLength: 0)
                    }
                }
            }
        }
        .buttonStyle(.plain)
    }
}
