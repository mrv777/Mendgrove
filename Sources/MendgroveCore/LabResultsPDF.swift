import Foundation
import CoreGraphics

/// Immutable snapshot of individually selected result IDs. Unselected cells
/// contribute no text, method, source information or comparison warnings.
public struct LabResultsPDF: Sendable {
    public static let resultLimit = 5_000
    public let title: String
    public let count: Int
    fileprivate let columns: [Column]
    fileprivate let rows: [Row]
    fileprivate let name: String?
    fileprivate let sample: Bool
    fileprivate let prepared: Date

    fileprivate struct Column: Sendable {
        let date: Date
        let source: String?
    }

    fileprivate struct Cell: Sendable {
        let title: String
        let printed: String?
        let panel: String
        let value: String
        let limits: String?
        let note: String?
        let method: String?
        let source: String?
        let origin: String?
        let status: RangeStatus?

        init(_ entry: LabResultsTable.Entry, original: Int?, includeSource: Bool) throws {
            let record = entry.row
            let file = entry.document?.document?.filename
            let stem = file.map { ($0 as NSString).deletingPathExtension }
            func label(_ raw: String?) -> String? {
                guard let text = raw?.trim, !text.isEmpty, !text.hasPrefix("/"),
                      !text.localizedCaseInsensitiveContains("file://"),
                      !text.localizedCaseInsensitiveContains("/Users/") else { return nil }
                if let file, !file.isEmpty, text.localizedCaseInsensitiveContains(file) { return nil }
                if let stem, text.keyForm == stem.keyForm { return nil }
                if ["pdf","png","jpg","jpeg","heic","tiff","dcm","json","zip","csv","xml"]
                    .contains((text as NSString).pathExtension.lowercased()) { return nil }
                return text
            }
            // Never replace a value or a reference with an invented substitute.
            // Stop if a linked filename appears inside a selected clinical field.
            func clinical(_ raw: String?) throws -> String? {
                guard let text = raw?.trim, !text.isEmpty else { return nil }
                if let file, !file.isEmpty, text.localizedCaseInsensitiveContains(file) { throw Issue.privateText }
                if text.localizedCaseInsensitiveContains("file://") || text.localizedCaseInsensitiveContains("/Users/") {
                    throw Issue.privateText
                }
                return text
            }
            title = try clinical(record.title) ?? "Lab result"
            printed = label(entry.printedName)
            // A default document title may be its filename. An explicit lab
            // panel is the only heading exported from the record.
            panel = label(record.lab?.panel) ?? "Lab results"
            if let reading = record.reading, record.kind == .measurement {
                let unit = try clinical(reading.unit) ?? ""
                _ = try clinical(reading.qualifier)
                value = (reading.qualifier + Brief.number(reading.value) + " " + unit).trim
                limits = Self.reference(reading)
                status = reading.status
            } else {
                value = try clinical(record.detail) ?? "No value recorded"
                limits = nil
                status = nil
            }
            note = try clinical(record.lab?.referenceText)
            let details = [entry.calculated ? "Calculated" : nil, label(entry.method)].compactMap { $0 }
            method = details.isEmpty ? nil : details.joined(separator: " · ")
            let reported = record.source?.trim ?? ""
            source = includeSource ? label(reported.isEmpty ? entry.document?.source : reported) : nil
            if let original {
                let page = record.sourcePage.map { ", p. \($0)" } ?? ""
                origin = "Original \(original)\(page)"
            } else { origin = nil }
        }

        /// Use the same signs as Reading.rangeText and round-trip precision.
        private static func reference(_ reading: Reading) -> String? {
            let low = reading.lowerExclusive == true ? ">" : "≥"
            let high = reading.upperExclusive == true ? "<" : "≤"
            switch (reading.low, reading.high) {
            case let (a?, b?):
                if reading.lowerExclusive == true || reading.upperExclusive == true {
                    return "\(low) \(Brief.number(a)) to \(high) \(Brief.number(b))"
                }
                return "\(Brief.number(a))–\(Brief.number(b))"
            case let (a?, nil): return "\(low) \(Brief.number(a))"
            case let (nil, b?): return "\(high) \(Brief.number(b))"
            default: return nil
            }
        }
    }

    fileprivate struct Row: Sendable {
        let left: Cell?
        let right: Cell?
        let heading: String
        let panel: String
        let checks: String
    }

    enum Issue: LocalizedError {
        case selection, privateText, heading
        var errorDescription: String? {
            switch self {
            case .selection: "Choose results from the current profile and reports."
            case .privateText: "A result contains a file name or local path. Review it before exporting."
            case .heading: "A report heading is too long to repeat on each page. Shorten it or omit the name."
            }
        }
    }

    public init(table: LabResultsTable, selected: Set<UUID>, person: Person, includeName: Bool = false,
                includeSources: Bool = true, sample: Bool = false, prepared: Date = .now) throws {
        try Task.checkCancellation()
        guard !selected.isEmpty, table.primary.records.first?.personID == person.id else { throw Issue.selection }
        guard selected.count <= Self.resultLimit else { throw BriefFailure.tooLarge }
        let left = table.primary.records.contains { selected.contains($0.id) }
        let right = table.comparison?.records.contains { selected.contains($0.id) } == true
        let comparing = left && right
        self.title = comparing ? "Lab comparison" : "Lab results"
        self.count = selected.count
        self.name = includeName ? person.name.trim : nil
        self.prepared = prepared
        self.sample = sample
        var files = [UUID:Int](), seen = Set<UUID>(), bytes = 0
        // Number included originals left to right even when the first
        // alphabetical result appears only in the second column.
        for report in [table.primary, table.comparison].compactMap({ $0 }) {
            for row in report.records where selected.contains(row.id) {
                try Task.checkCancellation()
                guard let source = report.document(for: row)?.id, files[source] == nil else { continue }
                files[source] = files.count + 1
            }
        }
        var firstSource: String?, secondSource: String?
        var grouped = [String:[Row]](), order = [String]()
        func cell(_ entry: LabResultsTable.Entry?) throws -> Cell? {
            guard let entry, selected.contains(entry.id) else { return nil }
            guard entry.row.personID == person.id, entry.row.deleted == nil,
                  seen.insert(entry.id).inserted else { throw Issue.selection }
            let output = try Cell(entry, original: entry.document.flatMap { files[$0.id] }, includeSource: includeSources)
            let values = [output.title, output.printed, output.panel, output.value, output.limits,
                          output.note, output.method, output.source, output.origin]
            for field in values {
                guard let field else { continue }
                bytes += field.utf8.count
                guard field.utf8.count <= 131_072, bytes <= 4 << 20 else { throw BriefFailure.tooLarge }
            }
            return output
        }
        for section in table.sections() {
            for line in section.lines {
                try Task.checkCancellation()
                let a = try cell(line.first), b = try cell(line.second)
                guard let chosen = a ?? b else { continue }
                if firstSource == nil { firstSource = a?.source }
                if secondSource == nil { secondSource = b?.source }
                var checks = [String]()
                if a != nil && b != nil {
                    if line.unitMismatch { checks.append("Different units") }
                    if line.typeMismatch { checks.append("Different formats") }
                    if line.methodMismatch { checks.append("Check method") }
                }
                let item = Row(left: left ? a : b, right: comparing ? b : nil, heading: chosen.title,
                               panel: chosen.panel, checks: checks.joined(separator: " · "))
                let key = chosen.panel.keyForm
                if grouped[key] == nil { order.append(key) }
                grouped[key, default: []].append(item)
            }
        }
        guard seen == selected else { throw Issue.selection }
        rows = order.flatMap { grouped[$0] ?? [] }
        var columns = [Column]()
        if left { columns.append(Column(date: table.primary.date, source: firstSource)) }
        if right, let other = table.comparison { columns.append(Column(date: other.date, source: secondSource)) }
        guard !columns.isEmpty else { throw Issue.selection }
        self.columns = columns
    }

    public func render() throws -> Data { try LabPDFRenderer(self).render() }
}

/// The same measured Core Text lines used by visit briefs are drawn as
/// selectable text. Letter paper leaves a half-inch margin on every side.
private final class LabPDFRenderer {
    private static let ink = CGColor(srgbRed: 0.09, green: 0.13, blue: 0.19, alpha: 1)
    private static let gray = CGColor(srgbRed: 0.29, green: 0.35, blue: 0.42, alpha: 1)
    private static let teal = CGColor(srgbRed: 0.0, green: 0.39, blue: 0.35, alpha: 1)
    private static let indigo = CGColor(srgbRed: 0.27, green: 0.30, blue: 0.72, alpha: 1)
    private static let orange = CGColor(srgbRed: 0.65, green: 0.28, blue: 0.05, alpha: 1)
    private static let wash = CGColor(srgbRed: 0.92, green: 0.96, blue: 0.95, alpha: 1)
    private static let rule = CGColor(srgbRed: 0.83, green: 0.87, blue: 0.89, alpha: 1)

    private let title = BriefFont(21, ink, "HelveticaNeue-Bold")
    private let label = BriefFont(9, gray, "HelveticaNeue-Bold", tracking: 0.3)
    private let heading = BriefFont(11, teal, "HelveticaNeue-Bold")
    private let alternate = BriefFont(11, indigo, "HelveticaNeue-Bold")
    private let result = BriefFont(11, ink, "HelveticaNeue-Bold")
    private let test = BriefFont(10.5, ink, "HelveticaNeue-Medium")
    private let body = BriefFont(10, ink)
    private let detail = BriefFont(9, gray)
    private let caution = BriefFont(9, indigo, "HelveticaNeue-Medium")
    private let flag = BriefFont(10, orange, "HelveticaNeue-Bold")
    private let data: LabResultsPDF
    private let formatter = DateFormatter()
    private var context: CGContext?
    private var number = 0, total = 0
    private var y: CGFloat = 0
    private let bottom: CGFloat = 730
    private var header = [BriefBand]()
    private var start: CGFloat = 0
    private var comparing: Bool { data.columns.count == 2 }

    init(_ data: LabResultsPDF) {
        self.data = data
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "MMM d, yyyy"
    }

    func render() throws -> Data {
        try Task.checkCancellation()
        header = try pageHeader()
        start = 65 + header.reduce(0) { $0 + $1.height } + 8
        guard start < 230 else { throw LabResultsPDF.Issue.heading }
        try layout()
        total = number
        number = 0
        let bytes = NSMutableData()
        var paper = CGRect(x: 0, y: 0, width: 612, height: 792)
        let metadata: [CFString:Any] = [kCGPDFContextCreator: "Mendgrove", kCGPDFContextTitle: data.title]
        guard let consumer = CGDataConsumer(data: bytes),
              let pdf = CGContext(consumer: consumer, mediaBox: &paper, metadata as CFDictionary) else {
            throw BriefFailure.unavailable
        }
        context = pdf
        do {
            try layout()
            pdf.endPDFPage()
            pdf.closePDF()
            context = nil
        } catch {
            if number > 0 { pdf.endPDFPage() }
            pdf.closePDF()
            context = nil
            throw error
        }
        guard number == total, bytes.length > 0 else { throw BriefFailure.unavailable }
        return bytes as Data
    }

    private func pageHeader() throws -> [BriefBand] {
        var lines = [BriefBand]()
        if let name = data.name, !name.isEmpty {
            lines += BriefBand.rows([try BriefCell(0, 540, [(name, result)])])
        }
        let summary = "\(data.count) selected result\(data.count == 1 ? "" : "s")"
        let explanation = comparing ? "Matched by test name. Check each report’s units, method and reference limits." :
            "Results and reference limits as recorded. A flag uses only the supplied numeric limits."
        lines += BriefBand.rows([try BriefCell(0, 540, [(summary + "   ·   " + explanation, detail)])])
        lines.append(.space(10))
        let first = data.columns[0]
        if comparing {
            let second = data.columns[1]
            let sameDate = formatter.calendar.isDate(first.date, inSameDayAs: second.date)
            let ambiguous = sameDate && (first.source == nil || second.source == nil || first.source == second.source)
            let left = (ambiguous ? "A  ·  " : "") + formatter.string(from: first.date)
            let right = (ambiguous ? "B  ·  " : "") + formatter.string(from: second.date)
            lines += BriefBand.rows([
                try BriefCell(6, 152, [("TEST", label)]),
                try BriefCell(166, 177, [(left, heading), (first.source, test)]),
                try BriefCell(354, 180, [(right, alternate), (second.source, test)])
            ])
        } else {
            let source = [formatter.string(from: first.date), first.source].compactMap { $0 }.joined(separator: "   ·   ")
            lines += BriefBand.rows([try BriefCell(0, 540, [(source, heading)])])
            lines.append(.space(8))
            lines += BriefBand.rows([
                try BriefCell(6, 162, [("TEST", label)]), try BriefCell(178, 164, [("RESULT", label)]),
                try BriefCell(351, 183, [("REFERENCE & SOURCE", label)])
            ])
        }
        return lines
    }

    private func layout() throws {
        try nextPage()
        var last: String?
        for row in data.rows {
            try Task.checkCancellation()
            let bands = try rowBands(row)
            let panel = try heading.lines(row.panel, width: 524)
            let headingHeight = panel.reduce(CGFloat(12)) { $0 + $1.height }
            guard headingHeight < 120 else { throw LabResultsPDF.Issue.heading }
            let newGroup = last != row.panel
            let block = bands.reduce(CGFloat(12)) { $0 + $1.height }
            let minimum = bands.prefix(2).reduce(CGFloat(12)) { $0 + $1.height }
            let required = block + headingHeight <= bottom - start ? block : minimum
            let pageBreak = y + required + (newGroup ? headingHeight : 0) > bottom
            if pageBreak { try nextPage() }
            if pageBreak || newGroup { drawPanel(panel, height: headingHeight) }
            last = row.panel
            var i = 0
            while i < bands.count {
                let before = i
                y += 6
                while i < bands.count && y + bands[i].height + 6 <= bottom {
                    draw(bands[i])
                    i += 1
                }
                guard i > before else { throw BriefFailure.invalidText }
                y += 6
                fill(y, height: 0.55, color: Self.rule)
                if i < bands.count {
                    try nextPage()
                    drawPanel(panel, height: headingHeight)
                    put(caution.running("Continued · " + row.heading, width: 524), offset: 6, top: y + 5)
                    y += 18
                }
            }
        }
    }

    private func rowBands(_ row: LabResultsPDF.Row) throws -> [BriefBand] {
        let name = try BriefCell(6, comparing ? 150 : 160, [(row.heading, test),
            (comparing ? nil : row.left?.printed, detail), (row.checks, caution)])
        if comparing {
            let a = try pairedCell(row.left, at: 166, heading: row.heading, panel: row.panel)
            let b = try pairedCell(row.right, at: 354, heading: row.heading, panel: row.panel)
            return BriefBand.rows([name, a, b])
        }
        guard let item = row.left else { throw LabResultsPDF.Issue.selection }
        return try BriefBand.rows([name,
            BriefCell(178, 162, [(item.value, result), (status(item), flag), (item.method, caution)]),
            BriefCell(351, 183, [(item.limits ?? item.note ?? "No reference supplied", body),
                                 (item.limits == nil || item.note == item.limits ? nil : item.note, detail),
                                 (item.origin, detail)])
        ])
    }

    private func pairedCell(_ item: LabResultsPDF.Cell?, at x: CGFloat, heading: String, panel: String) throws -> BriefCell {
        guard let item else { return try BriefCell(x, 177, [("—", detail)]) }
        let reference = item.limits ?? item.note
        let printed = item.printed ?? (item.title == heading ? nil : item.title)
        return try BriefCell(x, 177, [(item.value, result), (status(item), flag),
            (reference.map { "Ref. " + $0 } ?? "No reference supplied", detail),
            (item.limits == nil || item.note == item.limits ? nil : item.note, detail),
            (item.method, caution), (printed, detail), (item.panel == panel ? nil : item.panel, detail),
            (item.origin, detail)])
    }

    private func status(_ item: LabResultsPDF.Cell) -> String? {
        switch item.status {
        case .above: "Above range"
        case .below: "Below range"
        default: nil
        }
    }

    private func nextPage() throws {
        try Task.checkCancellation()
        guard number < 500 else { throw BriefFailure.tooLarge }
        if number > 0 { context?.endPDFPage() }
        number += 1
        context?.beginPDFPage(nil)
        put(title.single(data.title), offset: 0, top: 33)
        let date = "Prepared " + formatter.string(from: data.prepared)
        let mark = data.sample ? "MENDGROVE  ·  FICTIONAL SAMPLE" : "MENDGROVE"
        right(label.single(mark), top: 32)
        right(detail.single(date), top: 46)
        y = 65
        for line in header { draw(line) }
        y = start
        fill(742, height: 0.65, color: Self.rule)
        let footer = comparing ? "Selected results only. A dash means no result is included in that column." :
            "Selected results only. Original page labels refer to the source report."
        put(detail.single(footer), offset: 0, top: 750)
        right(detail.single("Page \(number) of \(total)"), top: 750)
    }

    private func drawPanel(_ lines: [BriefLine], height: CGFloat) {
        fill(y, height: height, color: Self.wash)
        y += 6
        for line in lines {
            put(line, offset: 7, top: y)
            y += line.height
        }
        y += 6
    }

    private func draw(_ band: BriefBand) {
        if let context {
            for span in band.spans {
                span.line.draw(in: context, left: 36 + span.offset, baseline: y + band.baseline)
            }
        }
        y += band.height
    }

    private func right(_ line: BriefLine, top: CGFloat) { put(line, offset: 540 - line.width, top: top) }
    private func put(_ line: BriefLine, offset: CGFloat, top: CGFloat) {
        guard let context else { return }
        line.draw(in: context, left: 36 + offset, baseline: top + line.baseline)
    }
    private func fill(_ top: CGFloat, height: CGFloat, color: CGColor) {
        guard let context else { return }
        context.setFillColor(color)
        context.fill(CGRect(x: 36, y: 792 - top - height, width: 540, height: height))
    }
}
