// SPDX-License-Identifier: LicenseRef-Akroa
import AppCore
import CoreTransferable
import UIKit
import UniformTypeIdentifiers

/// A recording's notes as something to take elsewhere: the title, when it was, the points, and the
/// transcript when asked for. The same words and order as the web page's Export.
struct Notes {
    let title: String
    let when: String
    /// The same, with the length in words, for paper: "31:00" beside "10:00" reads as a second time.
    let whenOnPaper: String
    let points: [(text: String, company: String?)]
    let lines: [(at: String, speaker: String, text: String, opens: Bool)]
    /// Who spoke, in the order they first did. Voices nobody named are only counted.
    let heard: String

    /// On paper a name is printed where a turn opens: somebody else spoke before, or the same voice comes back after this long.
    static let turnPause: Int64 = 60_000

    init(meta: RecordingMeta, result: ServerAPI.RecordingResult, transcript: Bool) {
        let name = result.title ?? ""
        title = name.isEmpty ? L("untitled") : name
        let day = "\(meta.startedAt.formatted(.dateTime.weekday(.wide).day().month(.wide).year())) · \(Clock.time(meta.startedAt))"
        when = "\(day) · \(Clock.length(meta.seconds))"
        whenOnPaper = "\(day) · \(Notes.span(meta.seconds))"
        points = result.points.map { (Notes.oneLine($0.text), $0.company) }
        var before: ServerAPI.RecordingResult.Line?
        lines = !transcript ? [] : result.lines.map { line in
            let opens = before.map { $0.speaker != line.speaker || line.startMs - $0.startMs > Notes.turnPause } ?? true
            before = line
            return (Clock.length(Double(line.startMs) / 1000), line.speaker, line.failed ? L("line_failed") : Notes.oneLine(line.text), opens)
        }
        var names: [String] = []
        for line in result.lines where !names.contains(line.speaker) { names.append(line.speaker) }
        let unnamed = names.allSatisfy { $0.range(of: #"^Speaker( \d+)?$"#, options: .regularExpression) != nil }
        heard = names.isEmpty ? "" : unnamed ? LN("n_voices", names.count) : names.joined(separator: ", ")
    }

    private static func oneLine(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// How long it was, in words.
    static func span(_ seconds: TimeInterval) -> String {
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .short
        formatter.allowedUnits = seconds < 60 ? [.second] : [.hour, .minute]
        formatter.calendar = Calendar.current
        return formatter.string(from: seconds < 60 ? seconds.rounded(.down) : (seconds / 60).rounded() * 60) ?? Clock.length(seconds)
    }

    /// Plain text that reads well pasted into a chat or a mail.
    var text: String {
        var out = [title, when]
        if !points.isEmpty {
            out += ["", L("points_title")]
            out += points.enumerated().map { "\($0.offset + 1). \($0.element.text)" + ($0.element.company.map { " (\($0))" } ?? "") }
        }
        if !lines.isEmpty {
            out += ["", L("transcript_title")]
            out += lines.map { "[\($0.at)] \($0.speaker): \($0.text)" }
        }
        return out.joined(separator: "\n") + "\n"
    }

    /// A4 pages laid out like the server's page to print: a header, the points, and the transcript in three columns,
    /// when, who and what, with a name only where a turn opens. The pages are drawn here, row by row. The system's
    /// print engine cuts a row in two wherever a page ends, and this way a row is always whole. The letters are still
    /// the system's, so Arabic is shaped as it should be, starts from the right of its column, and is drawn a little
    /// larger, since its letters are smaller at the same size.
    @MainActor
    func pdf() -> Data {
        var paper = Paper(mirrored: L("recordings").readsFromRight)
        paper.add(Paper.text(title, size: 20, weight: .bold, leading: 1.15), below: 0)
        paper.add(Paper.text(whenOnPaper, size: 9.5, color: Paper.soft), below: 3)
        if !heard.isEmpty {
            paper.row([(Paper.text(L("notes_heard"), size: 9, color: Paper.quiet), 58), (Paper.text(heard, size: 9), nil)], below: 7)
        }
        paper.rule(below: 10)
        if !points.isEmpty {
            paper.heading(L("points_title"))
            for (index, point) in points.enumerated() {
                let said = NSMutableAttributedString(attributedString: Paper.text(point.text, size: Paper.body(point.text)))
                if let company = point.company {
                    said.append(NSAttributedString(string: "  ·\u{00A0}" + company.replacingOccurrences(of: " ", with: "\u{00A0}"),
                                                   attributes: [.font: UIFont.systemFont(ofSize: 8.5), .foregroundColor: Paper.quiet]))
                }
                paper.row([(Paper.text("\(index + 1).", size: 10.5, color: Paper.quiet), 20), (said, nil)], below: 4, mirrored: point.text.readsFromRight)
            }
        }
        if !lines.isEmpty {
            paper.heading(L("transcript_title"))
            for line in lines {
                paper.row([(Paper.text(line.at, size: 8.5, color: Paper.faint, rise: 2.2), 36),
                           (Paper.text(line.opens ? line.speaker : "", size: 9.5, weight: .semibold, rise: 0.8), 92),
                           (Paper.text(line.text, size: Paper.body(line.text)), nil)], below: line.opens ? 7 : 2)
            }
        }
        return paper.data(title: title)
    }

    var fileName: String {
        let unsafe = CharacterSet(charactersIn: "/\\:?%*|\"<>\n")
        let clean = title.components(separatedBy: unsafe).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return String(clean.prefix(80)) + ".pdf"
    }
}

/// The PDF is made only when the share sheet asks for it.
struct PDFNotes: Transferable {
    let notes: Notes

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .pdf) { item in
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(item.notes.fileName)
            try await MainActor.run { try item.notes.pdf().write(to: url, options: .atomic) }
            return SentTransferredFile(url)
        }
    }
}

/// Rows of text placed on A4 pages. Everything is measured first, so a row is never cut by the end of a page, and the
/// number of pages is known before the first one is drawn.
@MainActor
private struct Paper {
    static let page = CGRect(x: 0, y: 0, width: 595.2, height: 841.8)
    static let inside = page.insetBy(dx: 46, dy: 52)
    static let ink = UIColor(white: 0.07, alpha: 1), soft = UIColor(white: 0.27, alpha: 1)
    static let quiet = UIColor(white: 0.4, alpha: 1), faint = UIColor(white: 0.47, alpha: 1)
    /// The space between two columns, kept free at the far end of each cell.
    static let gap: CGFloat = 6

    /// Arabic letters are drawn smaller than Latin ones at the same size.
    static func body(_ text: String) -> CGFloat { text.readsFromRight ? 11.5 : 10.5 }

    /// `rise` moves a small text down so that it sits on the line of the larger text beside it.
    static func text(_ text: String, size: CGFloat, weight: UIFont.Weight = .regular, color: UIColor = Paper.ink,
                     leading: CGFloat = 1.3, rise: CGFloat = 0, kern: CGFloat = 0) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.baseWritingDirection = text.readsFromRight ? .rightToLeft : .leftToRight
        // Natural alignment follows the language of the phone here, not the line, so the side is named.
        style.alignment = text.readsFromRight ? .right : .left
        style.lineHeightMultiple = leading
        style.paragraphSpacingBefore = rise
        return NSAttributedString(string: text, attributes: [.font: UIFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color,
                                                             .paragraphStyle: style, .kern: kern])
    }

    private struct Mark {
        var top: CGFloat
        let height: CGFloat
        let heading: Bool
        let draw: (CGFloat, CGContext) -> Void
    }

    private var pages: [[Mark]] = [[]]
    private var y = Paper.inside.minY
    private let mirrored: Bool

    init(mirrored: Bool) { self.mirrored = mirrored }

    private mutating func place(height: CGFloat, below: CGFloat, heading: Bool = false, _ draw: @escaping (CGFloat, CGContext) -> Void) {
        var top = y + (y == Paper.inside.minY ? 0 : below)
        if top + height > Paper.inside.maxY, y > Paper.inside.minY {
            // A heading goes to the next page together with the first row under it.
            var held = pages[pages.count - 1].last.flatMap { $0.heading ? $0 : nil }
            if held != nil { pages[pages.count - 1].removeLast() }
            pages.append([])
            top = Paper.inside.minY
            if held != nil {
                held!.top = top
                top += held!.height + below
                pages[pages.count - 1].append(held!)
            }
        }
        pages[pages.count - 1].append(Mark(top: top, height: height, heading: heading, draw: draw))
        y = top + height
    }

    mutating func add(_ text: NSAttributedString, below: CGFloat) {
        row([(text, nil)], below: below)
    }

    /// Cells side by side. A width of nil takes what is left. A mirrored row starts from the right.
    mutating func row(_ cells: [(NSAttributedString, CGFloat?)], below: CGFloat, mirrored flip: Bool? = nil, heading: Bool = false) {
        let fixed = cells.compactMap(\.1).reduce(0, +)
        let widths = cells.map { $0.1 ?? Paper.inside.width - fixed + Paper.gap }
        let options: NSStringDrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
        let heights = zip(cells, widths).map { cell, width in
            cell.0.length == 0 ? 0 : ceil(cell.0.boundingRect(with: CGSize(width: width - Paper.gap, height: .greatestFiniteMagnitude), options: options, context: nil).height)
        }
        let right = flip ?? mirrored
        place(height: heights.max() ?? 0, below: below, heading: heading) { top, _ in
            var x = right ? Paper.inside.maxX : Paper.inside.minX
            for (index, cell) in cells.enumerated() {
                let width = widths[index]
                let left = right ? x - width + Paper.gap : x
                cell.0.draw(with: CGRect(x: left, y: top, width: width - Paper.gap, height: heights[index] + 2), options: options, context: nil)
                x += right ? -width : width
            }
        }
    }

    mutating func rule(below: CGFloat) {
        place(height: 1.5, below: below) { top, context in
            context.setFillColor(Paper.ink.cgColor)
            context.fill(CGRect(x: Paper.inside.minX, y: top, width: Paper.inside.width, height: 1.5))
        }
    }

    mutating func heading(_ text: String) {
        row([(Paper.text(text.uppercased(), size: 8, weight: .semibold, color: Paper.quiet, leading: 1.9, kern: text.readsFromRight ? 0 : 1), nil)],
            below: 16, heading: true)
    }

    func data(title: String) -> Data {
        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [kCGPDFContextTitle as String: title, kCGPDFContextCreator as String: L("app_name")]
        let margin: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 8.5), .foregroundColor: UIColor(white: 0.55, alpha: 1)]
        return UIGraphicsPDFRenderer(bounds: Paper.page, format: format).pdfData { context in
            for (index, page) in pages.enumerated() {
                context.beginPage()
                page.forEach { $0.draw($0.top, context.cgContext) }
                let name = L("app_name") as NSString, number = "\(index + 1) / \(pages.count)" as NSString
                let nameAt = mirrored ? Paper.inside.maxX - name.size(withAttributes: margin).width : Paper.inside.minX
                let numberAt = mirrored ? Paper.inside.minX : Paper.inside.maxX - number.size(withAttributes: margin).width
                name.draw(at: CGPoint(x: nameAt, y: 26), withAttributes: margin)
                number.draw(at: CGPoint(x: numberAt, y: Paper.page.maxY - 36), withAttributes: margin)
            }
        }
    }
}
