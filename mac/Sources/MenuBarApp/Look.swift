// SPDX-License-Identifier: LicenseRef-Akroa
import AppCore
import SwiftUI

// The pieces every window is built from. They follow the server's web pages:
// black ground, cards with a hairline, one accent, and a colour each for Work
// and Private. Everything that moves does so because something changed, and
// stands still under Reduce Motion.

extension RecordingMode {
    var tint: Color { self == .work ? Brand.work : Brand.private }
    var tintGround: Color { self == .work ? Brand.workGround : Brand.privateGround }
}

/// A small pill: a mode, a status, a name.
struct Tag: View {
    let text: String
    var ink = Brand.soft
    var ground = Brand.hover
    var busy = false

    var body: some View {
        HStack(spacing: 5) {
            if busy {
                ProgressView().controlSize(.mini).scaleEffect(0.75).frame(width: 9, height: 9).tint(ink)
            }
            Text(text).font(.system(size: 10.5, weight: .semibold))
        }
        .foregroundStyle(ink)
        .padding(.horizontal, 8)
        .padding(.vertical, 2)
        .background(ground, in: Capsule())
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}

struct ModeTag: View {
    let mode: RecordingMode
    var body: some View { Tag(text: mode.title, ink: mode.tint, ground: mode.tintGround) }
}

/// The uppercase label over a section.
struct SectionLabel: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 10.5, weight: .semibold))
            .kerning(0.7)
            .foregroundStyle(Brand.soft)
            .accessibilityAddTraits(.isHeader)
    }
}

extension View {
    /// A card: its own ground, a hairline, rounded corners.
    func card(padding: CGFloat = 14) -> some View {
        self.padding(padding)
            .background(Brand.card, in: RoundedRectangle(cornerRadius: Brand.cardRadius))
            .overlay(RoundedRectangle(cornerRadius: Brand.cardRadius).strokeBorder(Brand.line))
    }
}

/// The main action of a screen: filled with the accent.
struct FilledButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Brand.onAccent)
            .padding(.horizontal, 14)
            .frame(minHeight: 30)
            .background(Brand.accent.opacity(configuration.isPressed ? 0.82 : 1), in: RoundedRectangle(cornerRadius: Brand.radius))
            .opacity(enabled ? 1 : 0.45)
            .contentShape(RoundedRectangle(cornerRadius: Brand.radius))
    }
}

/// Every other button: a hairline box that fills in under the pointer.
struct QuietButton: ButtonStyle {
    var ink = Brand.ink
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        Hovering { over in
            configuration.label
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(ink)
                .padding(.horizontal, 11)
                .frame(minHeight: 28)
                .background(configuration.isPressed ? Brand.selected : (over ? Brand.hover : Brand.card),
                            in: RoundedRectangle(cornerRadius: Brand.radius))
                .overlay(RoundedRectangle(cornerRadius: Brand.radius).strokeBorder(Brand.line))
                .opacity(enabled ? 1 : 0.45)
                .contentShape(RoundedRectangle(cornerRadius: Brand.radius))
        }
    }
}

/// Tells its content whether the pointer is over it.
struct Hovering<Content: View>: View {
    @ViewBuilder var content: (Bool) -> Content
    @State private var over = false

    var body: some View {
        content(over).onHover { over = $0 }
    }
}

/// Work or Private, with a thumb that slides to the chosen side and takes its
/// colour. The same control as on the web page of a recording.
struct ModeSwitch: View {
    let mode: RecordingMode
    let pick: (RecordingMode) -> Void
    @Environment(\.accessibilityReduceMotion) private var still
    @Namespace private var space

    var body: some View {
        HStack(spacing: 0) {
            ForEach(RecordingMode.allCases, id: \.self) { side in
                Button {
                    pick(side)
                } label: {
                    Text(side.title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(side == mode ? Brand.onMode : Brand.soft)
                        .frame(width: 64, height: 24)
                        .background {
                            if side == mode {
                                RoundedRectangle(cornerRadius: 6).fill(mode.tint)
                                    .matchedGeometryEffect(id: "thumb", in: space)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(side == mode ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Brand.card, in: RoundedRectangle(cornerRadius: Brand.radius))
        .overlay(RoundedRectangle(cornerRadius: Brand.radius).strokeBorder(Brand.line))
        .animation(still ? nil : Brand.ease, value: mode)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Mode")
    }
}

/// The mark on a small rounded tile, as on the sign-in page.
struct MarkTile: View {
    var size: CGFloat = 40

    var body: some View {
        Mark(dot: Brand.accent)
            .foregroundStyle(Brand.ink)
            .padding(size * 0.2)
            .frame(width: size, height: size)
            .background(Brand.card, in: RoundedRectangle(cornerRadius: size * 0.26))
            .overlay(RoundedRectangle(cornerRadius: size * 0.26).strokeBorder(Brand.line))
    }
}

/// A small pill that filters a list. Filled when it is the one picked.
struct Chip: View {
    let text: String
    let on: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(text)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(on ? Brand.ground : Brand.soft)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(on ? Brand.ink : Brand.hover, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// Picks one company from the owner's list, or none.
struct CompanyMenu: View {
    let companies: [ServerAPI.Company]
    let picked: Int?
    let label: String
    let pick: (Int?) -> Void

    var body: some View {
        Menu {
            ForEach(companies) { company in
                Button { pick(company.id) } label: {
                    if company.id == picked { Label(company.name, systemImage: "checkmark") } else { Text(company.name) }
                }
            }
            Divider()
            Button("No company") { pick(nil) }
        } label: {
            HStack(spacing: 4) {
                Text(label).font(.system(size: 11, weight: .semibold)).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 7.5, weight: .bold))
            }
            .foregroundStyle(picked == nil && label == "No company" ? Brand.soft : Brand.ink)
            .padding(.horizontal, 9)
            .padding(.vertical, 3)
            .background(Brand.hover, in: Capsule())
            .contentShape(Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Company: \(label)")
    }
}

/// Runs one part of the server's work on a recording again.
struct AgainMenu: View {
    /// The one language the recording is heard in now, or nil for whatever is spoken.
    let language: String?
    let run: (ServerAPI.Again) -> Void

    static let languages: [(code: String, name: String)] = [
        ("ar", "Arabic"), ("en", "English"), ("fr", "French"), ("de", "German"), ("es", "Spanish"), ("tr", "Turkish"),
    ]

    var body: some View {
        Menu {
            Button("Points") { run(.points) }
            Button("Speakers") { run(.speakers) }
            Menu("Transcript") {
                Button { run(.transcript(language: nil)) } label: {
                    if language == nil { Label("Whatever is spoken", systemImage: "checkmark") } else { Text("Whatever is spoken") }
                }
                Divider()
                ForEach(Self.languages, id: \.code) { item in
                    Button { run(.transcript(language: item.code)) } label: {
                        if language == item.code { Label("\(item.name) only", systemImage: "checkmark") } else { Text("\(item.name) only") }
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text("Run again").font(.system(size: 11, weight: .semibold)).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 7.5, weight: .bold))
            }
            .foregroundStyle(Brand.ink)
            .padding(.horizontal, 9)
            .padding(.vertical, 3)
            .background(Brand.hover, in: Capsule())
            .contentShape(Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Run again")
    }
}

/// One voice of a recording. Its menu says whose voice it is.
struct SpeakerMenu: View {
    let voice: ServerAPI.Speaker
    let tone: Color
    let people: [ServerAPI.Person]
    let busy: Bool
    let change: (ServerAPI.SpeakerChange) -> Void

    private var named: Bool { voice.personID != nil || voice.me == true }

    var body: some View {
        Menu {
            if let guess = voice.guess {
                Button("Yes, this is \(guess.name)") { change(.confirm(true)) }
                Button("No, not \(guess.name)") { change(.confirm(false)) }
                Divider()
            }
            Section("Whose voice is this?") {
                Button { change(.me(remember: false)) } label: {
                    if voice.me == true { Label("Me", systemImage: "checkmark") } else { Text("Me") }
                }
                ForEach(people.filter { $0.me != true }) { person in
                    Button { change(.person(person.id, remember: false)) } label: {
                        if person.id == voice.personID { Label(person.name, systemImage: "checkmark") } else { Text(person.name) }
                    }
                }
                if people.filter({ $0.me != true }).isEmpty {
                    Text("Add people on the server's web page")
                }
            }
            if named {
                Divider()
                if voice.remembered == true {
                    Text("This voice is remembered")
                } else {
                    Button("Remember this voice") {
                        if voice.me == true { change(.me(remember: true)) } else if let id = voice.personID { change(.person(id, remember: true)) }
                    }
                    Text("Only when that person agrees")
                }
            }
            if named || voice.match == "owner" {
                Divider()
                Button("Clear the name") { change(.name(nil)) }
            }
        } label: {
            HStack(spacing: 6) {
                Circle().fill(tone).frame(width: 7, height: 7)
                Text(voice.name).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                if voice.match == "voice" || voice.remembered == true {
                    Image(systemName: "waveform").font(.system(size: 9, weight: .semibold)).foregroundStyle(Brand.soft)
                }
                if voice.guess != nil {
                    Text("?").font(.system(size: 11, weight: .bold)).foregroundStyle(Brand.accent)
                }
                Image(systemName: "chevron.down").font(.system(size: 7.5, weight: .bold)).foregroundStyle(Brand.soft)
            }
            .foregroundStyle(Brand.ink)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Brand.hover, in: Capsule())
            .contentShape(Capsule())
            .opacity(busy ? 0.5 : 1)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(busy)
        .animation(.easeOut(duration: 0.15), value: busy)
        .accessibilityLabel(voice.guess.map { "\(voice.name), may be \($0.name)" } ?? (voice.match == "voice" ? "\(voice.name), known by voice" : voice.name))
    }
}
