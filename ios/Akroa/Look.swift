// SPDX-License-Identifier: LicenseRef-Akroa
import AppCore
import SwiftUI

/// The colours of the web page and the Android app: black, one orange accent, teal for Work, purple for Private.
enum Ink {
    static let paper = Color(light: 0xFAFAFA, dark: 0x000000)
    static let card = Color(light: 0xFFFFFF, dark: 0x0A0A0B)
    static let ink = Color(light: 0x0A0A0A, dark: 0xF5F5F6)
    static let soft = Color(light: 0x63636B, dark: 0x8D8D95)
    static let line = Color(light: 0xE4E4E8, dark: 0x1E1E21)
    static let hover = Color(light: 0xF0F0F2, dark: 0x151517)
    static let accent = Color(light: 0xD2381C, dark: 0xFF5A3C)
    static let onAccent = Color(light: 0xFFFFFF, dark: 0x000000)
    static let work = Color(light: 0x0B7566, dark: 0x3DDBB4)
    static let workBack = Color(light: 0xDCF1EC, dark: 0x0A2A23)
    static let `private` = Color(light: 0x6650C4, dark: 0xA78BFA)
    static let privateBack = Color(light: 0xE9E4FB, dark: 0x1D1638)
    static let onMode = Color(light: 0xFFFFFF, dark: 0x050505)
    static let red = Color(light: 0xC8412B, dark: 0xFF6B5E)
    static let amber = Color(light: 0x9A6410, dark: 0xF0B44C)
    static let amberBack = Color(light: 0xF8EBCF, dark: 0x2B200A)

    static func tint(_ mode: RecordingMode) -> Color { mode == .work ? work : `private` }
    static func back(_ mode: RecordingMode) -> Color { mode == .work ? workBack : privateBack }
}

extension Color {
    init(light: UInt32, dark: UInt32) {
        self.init(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light) })
    }
}

extension UIColor {
    convenience init(hex: UInt32) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

extension RecordingMode {
    var word: String { L(self == .work ? "mode_work" : "mode_private") }
}

/// The mark: an A without its bar, and a dot.
struct Mark: View {
    var body: some View {
        Canvas { context, size in
            let s = size.width / 24
            var path = Path()
            path.move(to: CGPoint(x: 3.6 * s, y: 19 * s))
            path.addLine(to: CGPoint(x: 12 * s, y: 4.6 * s))
            path.addLine(to: CGPoint(x: 20.4 * s, y: 19 * s))
            context.stroke(path, with: .color(Ink.accent), style: StrokeStyle(lineWidth: 3 * s, lineCap: .round, lineJoin: .round))
            context.fill(Path(ellipseIn: CGRect(x: 9.6 * s, y: 14.4 * s, width: 4.8 * s, height: 4.8 * s)), with: .color(Ink.accent))
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }
}

/// Work or Private. The thumb slides under the chosen word and takes that mode's colour.
struct ModeSwitch: View {
    let mode: RecordingMode
    var compact = false
    let change: (RecordingMode) -> Void

    var body: some View {
        HStack(spacing: 0) {
            ForEach([RecordingMode.work, .private], id: \.self) { each in
                Button { if each != mode { change(each) } } label: {
                    Text(each.word)
                        .font(.system(size: compact ? 14 : 16, weight: .semibold))
                        .foregroundStyle(each == mode ? Ink.onMode : Ink.soft)
                        .frame(maxWidth: .infinity, minHeight: compact ? 34 : 42)
                        .background(each == mode ? Ink.tint(each) : .clear, in: RoundedRectangle(cornerRadius: 8))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(each == mode ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Ink.hover, in: RoundedRectangle(cornerRadius: 11))
        .overlay(RoundedRectangle(cornerRadius: 11).stroke(Ink.line))
        .frame(maxWidth: compact ? 220 : 280)
        .animation(.easeOut(duration: 0.18), value: mode)
    }
}

struct Tag: View {
    let text: String
    var tint = Ink.soft
    var back = Ink.hover

    var body: some View {
        Text(text)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(back, in: Capsule())
    }
}

/// A filled button for the one thing a screen is for, and a bordered one for the rest.
struct Solid: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(Ink.paper)
            .frame(minHeight: 48).padding(.horizontal, 18)
            .background(Ink.ink.opacity(configuration.isPressed ? 0.8 : 1), in: RoundedRectangle(cornerRadius: 10))
    }
}

struct Outline: ButtonStyle {
    var tint = Ink.ink
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(tint)
            .frame(minHeight: 44).padding(.horizontal, 14)
            .background(configuration.isPressed ? Ink.hover : Ink.card, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Ink.line))
    }
}

extension View {
    /// A card: the web page's own, one line of border and no shadow.
    func card(padding: CGFloat = 16) -> some View {
        self.padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Ink.card, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Ink.line))
    }

    func groupTitle() -> some View {
        // Arabic letters join, so they get no extra space between them.
        self.font(.system(size: 12, weight: .semibold)).tracking(L("recordings").readsFromRight ? 0 : 1.1).textCase(.uppercase).foregroundStyle(Ink.soft)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Words that were said or written by people: Arabic reads from the right, English from the left,
/// whatever language the app itself is in.
struct Said: View {
    let text: String
    var body: some View {
        let right = text.readsFromRight
        // The words read from their own side, but the block stays at the start of whatever holds it,
        // so a short Arabic line sits under its speaker and not at the far edge.
        Text(text)
            .multilineTextAlignment(.leading)
            .environment(\.layoutDirection, right ? .rightToLeft : .leftToRight)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
