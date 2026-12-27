// SPDX-License-Identifier: LicenseRef-Akroa
import Foundation

/// The app's words, by the names the Android app gave them. See scripts/strings.py.
func L(_ key: String, _ args: CVarArg...) -> String {
    let format = NSLocalizedString(key, bundle: Words.bundle, comment: "")
    return args.isEmpty ? format : String(format: format, locale: Locale.current, arguments: args)
}

/// A line that changes with a count. Arabic has six forms, English two.
func LN(_ key: String, _ count: Int, _ args: CVarArg...) -> String {
    let arabic = (Words.bundle.preferredLocalizations.first ?? "en").hasPrefix("ar")
    let form: String
    if arabic {
        switch (count, count % 100) {
        case (0, _): form = "zero"
        case (1, _): form = "one"
        case (2, _): form = "two"
        case (_, 3...10): form = "few"
        case (_, 11...99): form = "many"
        default: form = "other"
        }
    } else {
        form = count == 1 ? "one" : "other"
    }
    var format = NSLocalizedString("\(key).\(form)", bundle: Words.bundle, comment: "")
    if format == "\(key).\(form)" { format = NSLocalizedString("\(key).other", bundle: Words.bundle, comment: "") }
    return String(format: format, locale: Locale.current, arguments: args.isEmpty ? [count] : args)
}

/// Where the words are. The widget extension has none of its own: it reads the app's, so there
/// is one copy. An extension sits two folders inside the app.
enum Words {
    static let bundle: Bundle = {
        let main = Bundle.main
        guard main.bundleURL.pathExtension == "appex" else { return main }
        return Bundle(url: main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()) ?? main
    }()
}

enum Clock {
    /// 12:34 or 1:02:03.
    static func length(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds.rounded(.down)))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }

    static func time(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }

    static func day(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return L("today") }
        if calendar.isDateInYesterday(date) { return L("yesterday") }
        return date.formatted(.dateTime.weekday(.wide).day().month(.wide).year())
    }
}

extension String {
    /// True when a line reads from the right: it has more Arabic or Hebrew letters than Latin ones.
    /// The first word does not decide it, since Arabic speech often opens with an English name or word.
    var readsFromRight: Bool {
        var right = 0, left = 0
        for scalar in unicodeScalars {
            switch scalar.value {
            case 0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFF: right += 1
            case 0x41...0x5A, 0x61...0x7A, 0xC0...0x24F: left += 1
            default: continue
            }
        }
        return right > left
    }
}
