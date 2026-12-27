// SPDX-License-Identifier: LicenseRef-Akroa
import AppKit
import SwiftUI

/// The mark and the app's one accent colour, drawn here once. The mark is an A
/// whose crossbar is the record dot. The same shape is in the server's
/// bits.html and in Resources/AppIcon.svg.
enum Brand {
    /// The accent as drawn in the menu bar, which is never themed.
    static let accentNS = NSColor(srgbRed: 1, green: 0x5A / 255.0, blue: 0x3C / 255.0, alpha: 1)

    // The same colours as the server's app.css, dark then light.
    static let accent = pair(0xFF5A3C, 0xD2381C)
    static let onAccent = pair(0x000000, 0xFFFFFF)
    /// Behind the app's own windows: true black in dark mode.
    static let groundNS = pairNS(0x000000, 0xFAFAFA)
    static let ground = Color(nsColor: groundNS)
    static let card = pair(0x0A0A0B, 0xFFFFFF)
    static let line = pair(0x1E1E21, 0xE4E4E8)
    static let hover = pair(0x151517, 0xF0F0F2)
    static let selected = pair(0x1A1A1D, 0xE9E9EC)
    static let ink = pair(0xF5F5F6, 0x0A0A0A)
    static let soft = pair(0x8D8D95, 0x63636B)
    static let work = pair(0x3DDBB4, 0x0B7566)
    static let workGround = pair(0x0A2A23, 0xDCF1EC)
    static let `private` = pair(0xA78BFA, 0x6650C4)
    static let privateGround = pair(0x1D1638, 0xE9E4FB)
    static let onMode = pair(0x050505, 0xFFFFFF)
    static let red = pair(0xFF6B5E, 0xC8412B)
    static let redGround = pair(0x2E1210, 0xFBE5E0)
    static let amber = pair(0xF0B44C, 0x9A6410)
    static let amberGround = pair(0x2B200A, 0xF8EBCF)
    /// One colour per speaker, in order of first speaking.
    static let tones = [pair(0x3DDBB4, 0x0B7566), pair(0xFF9A5C, 0xB4531A), pair(0xA78BFA, 0x6650C4),
                        pair(0x62B5FF, 0x1F6FB5), pair(0xF783BD, 0xA2336F), pair(0xB4D455, 0x5C7A14)]

    static let cardRadius: CGFloat = 12
    static let radius: CGFloat = 8
    /// The one curve every move uses, as on the web pages.
    static let ease = Animation.timingCurve(0.2, 0.8, 0.2, 1, duration: 0.22)

    static func tone(_ index: Int) -> Color { tones[((index % tones.count) + tones.count) % tones.count] }

    private static func pairNS(_ dark: UInt32, _ light: UInt32) -> NSColor {
        NSColor(name: nil) { look in
            let hex = look.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        }
    }

    private static func pair(_ dark: UInt32, _ light: UInt32) -> Color { Color(nsColor: pairNS(dark, light)) }

    /// The two legs, on a 24 unit grid with y pointing down, scaled to `rect`.
    static func legs(in rect: CGRect) -> Path {
        let unit = min(rect.width, rect.height) / 24
        var line = Path()
        line.move(to: CGPoint(x: 3.6, y: 19))
        line.addLine(to: CGPoint(x: 12, y: 4.6))
        line.addLine(to: CGPoint(x: 20.4, y: 19))
        return line
            .strokedPath(StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
            .applying(placement(unit, rect))
    }

    static func dot(in rect: CGRect) -> Path {
        let unit = min(rect.width, rect.height) / 24
        return Path(ellipseIn: CGRect(x: 9.6, y: 14.4, width: 4.8, height: 4.8)).applying(placement(unit, rect))
    }

    private static func placement(_ unit: CGFloat, _ rect: CGRect) -> CGAffineTransform {
        CGAffineTransform(translationX: rect.midX - 12 * unit, y: rect.midY - 12 * unit).scaledBy(x: unit, y: unit)
    }

    /// The menu bar button. Idle, it is a template image, so macOS colours it
    /// like every other item. While recording only the dot turns, and the legs
    /// take the menu bar's own text colour.
    static func menuBarImage(recording: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { rect in
            (recording ? NSColor.labelColor : NSColor.black).setFill()
            NSBezierPath(cgPath: legs(in: rect).cgPath).fill()
            if recording { accentNS.setFill() }
            NSBezierPath(cgPath: dot(in: rect).cgPath).fill()
            return true
        }
        image.isTemplate = !recording
        return image
    }
}

private struct MarkLegs: Shape {
    func path(in rect: CGRect) -> Path { Brand.legs(in: rect) }
}

private struct MarkDot: Shape {
    func path(in rect: CGRect) -> Path { Brand.dot(in: rect) }
}

/// The mark as a view, in the colour around it. Pass `dot` to colour the dot alone.
struct Mark: View {
    var dot: Color?

    var body: some View {
        ZStack {
            MarkLegs()
            if let dot { MarkDot().fill(dot) } else { MarkDot() }
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }
}
