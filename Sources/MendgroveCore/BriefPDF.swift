import CoreGraphics
import Foundation

/// Letter-size vector output. Measure before drawing to print complete page
/// numbers without retaining an entire document's worth of glyph runs.
final class BriefPDF {
    private static let margin: CGFloat = 42
    private static let width: CGFloat = 528
    private static let bottom: CGFloat = 729
    private static let bodyTop: CGFloat = 72
    private static let continuationTop: CGFloat = 95
    private static let ink = CGColor(srgbRed: 23/255, green: 34/255, blue: 49/255, alpha: 1)
    private static let graphite = CGColor(srgbRed: 76/255, green: 90/255, blue: 103/255, alpha: 1)
    private static let teal = CGColor(srgbRed: 0, green: 133/255, blue: 119/255, alpha: 1)
    private static let darkTeal = CGColor(srgbRed: 0, green: 102/255, blue: 94/255, alpha: 1)
    private static let mist = CGColor(srgbRed: 235/255, green: 247/255, blue: 244/255, alpha: 1)
    private static let rule = CGColor(srgbRed: 214/255, green: 223/255, blue: 226/255, alpha: 1)
    private let brand = BriefFont(16, ink, "HelveticaNeue-Bold", tracking: -0.45)
    private let title = BriefFont(13, ink, "HelveticaNeue-Medium")
    private let identity = BriefFont(26, ink, "HelveticaNeue-Bold", tracking: -0.55)
    private let section = BriefFont(13.4, darkTeal, "HelveticaNeue-Bold", tracking: -0.09)
    private let label = BriefFont(8.6, darkTeal, "HelveticaNeue-Bold", tracking: 0.55)
    private let labelInk = BriefFont(8.6, graphite, "HelveticaNeue-Bold", tracking: 0.3)
    private let body = BriefFont(11, ink)
    private let question = BriefFont(11.5, ink)
    private let contact = BriefFont(11.2, ink, "HelveticaNeue-Medium")
    private let small = BriefFont(9.8, graphite)
    private let secondary = BriefFont(10.1, graphite)
    private let footer = BriefFont(9.2, graphite)
    private let tableTitle = BriefFont(10.4, ink, "HelveticaNeue-Medium")
    private let tableValue = BriefFont(10.5, ink, "HelveticaNeue-Bold")
    private let tableText = BriefFont(10.3, ink)
    private let recordTitle: BriefFont
    private let recordDetail: BriefFont
    private let payload: BriefPayload
    private let sections: [(heading: Heading, rows: [BriefEntry])]
    private let dateFormatter: DateFormatter
    private let calendar: Calendar
    private var compact = false
    private var headingReduction: CGFloat { compact ? 4 : 0 }
    private var context: CGContext?
    private var number = 0
    private var total = 0
    private var y: CGFloat = 0

    private struct Heading {
        let text: String
        var table = false
        var height: CGFloat { table ? 53 : 30 }
    }

    private enum RowStyle {
        case identity, contacts, questions, record, measurement
        func padding(compact: Bool) -> CGFloat {
            switch self {
            case .identity: 0
            case .contacts: compact ? 8 : 10
            case .questions: compact ? 4 : 5
            case .record: compact ? 4 : 7
            case .measurement: compact ? 4 : 6
            }
        }
    }

    init(_ payload: BriefPayload) {
        self.payload = payload
        self.recordTitle = BriefFont(payload.emergency ? 12.8 : 11.2, Self.ink, "HelveticaNeue-Bold")
        self.recordDetail = BriefFont(payload.emergency ? 12 : 10.9, Self.ink)
        self.sections = Self.group(payload)
        self.calendar = Calendar(identifier: .gregorian)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "MMM d, yyyy"
        self.dateFormatter = formatter
    }

    private static func group(_ payload: BriefPayload) -> [(Heading, [BriefEntry])] {
        let order: [Kind] = [.allergy, .medication, .condition, .device, .symptom, .visit, .procedure,
                             .immunization, .familyHistory, .measurement, .labText, .dental, .vision, .appointment,
                             .reminder, .provider, .document, .note, .insurance, .expense]
        let byKind = Dictionary(grouping: payload.records, by: \.kind)
        var result: [(Heading, [BriefEntry])] = []
        var history: [(Heading, [BriefEntry])] = []
        for kind in order {
            let entries = (byKind[kind] ?? []).sorted { lhs, rhs in
                if lhs.date != rhs.date { return kind.isPlanned ? lhs.date < rhs.date : lhs.date > rhs.date }
                return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            }
            let current = kind.isOngoing ? entries.filter { $0.completed == nil } : entries
            if !current.isEmpty || (payload.emergency && (kind == .allergy || kind == .medication)) {
                let heading = kind == .medication ? "Active medications" : kind.plural
                result.append((Heading(text: heading, table: kind == .measurement), current))
            }
            if kind.isOngoing {
                let ended = entries.filter { $0.completed != nil }
                if !ended.isEmpty {
                    history.append((Heading(text: "Inactive " + kind.plural.lowercased()), ended))
                }
            }
        }
        return result + history
    }

    func render() throws -> Data {
        try Task.checkCancellation()
        try layout()
        total = number
        // Try tighter gaps for a short spill onto a second sheet. Keep the
        // regular spacing unless this saves a whole page. Type sizes, line
        // heights and the printable margins are identical in both layouts.
        if number == 2 && y < Self.continuationTop + 120 {
            number = 0
            compact = true
            try layout()
            compact = number == 1
            if compact { total = 1 }
        }
        number = 0
        let data = NSMutableData()
        var paper = CGRect(x: 0, y: 0, width: 612, height: 792)
        let metadata: [CFString: Any] = [
            kCGPDFContextCreator: "Mendgrove",
            kCGPDFContextTitle: payload.emergency ? "Emergency summary" : "Visit brief"
        ]
        guard let consumer = CGDataConsumer(data: data),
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
        guard number == total, data.length > 0 else { throw BriefFailure.unavailable }
        return data as Data
    }

    private func layout() throws {
        try nextPage()
        let person = payload.person
        var fields: [String] = []
        if let birth = person.birth {
            fields.append("Date of birth   " + (Day.date(birth).map(dateFormatter.string(from:)) ?? birth))
        }
        if let bloodType = person.bloodType { fields.append("Blood type   " + bloodType) }
        var patient = try BriefBand.rows([BriefCell(0, Self.width, [(person.name.or("Name not supplied"), identity)])])
        if !fields.isEmpty {
            patient.append(.space(3))
            patient += try BriefBand.rows([BriefCell(0, Self.width, [(fields.joined(separator: "      ·      "), body)])])
        }
        try flow(patient, style: .identity)
        let contacts = [
            ("EMERGENCY CONTACT", person.emergencyName, person.emergencyPhone),
            ("PRIMARY CLINICIAN", person.doctor, person.doctorPhone)
        ].filter { $0.1 != nil || $0.2 != nil }
        if !contacts.isEmpty {
            y += 14
            let width = Self.width / CGFloat(contacts.count)
            let cells = try contacts.enumerated().map { index, info -> BriefCell in
                let value = [info.1, info.2].compactMap { $0 }.joined(separator: "   ·   ")
                var parts = [(String?(info.0), label)]
                if value.utf8.count < 256 && contact.single(value).width <= width - 25 {
                    parts.append((value, contact))
                } else {
                    parts += [(info.1, contact), (info.2, contact)]
                }
                return try BriefCell(width * CGFloat(index) + 12, width - 24, parts)
            }
            try flow(BriefBand.rows(cells), style: .contacts)
        }
        y += 5
        if let questions = payload.questions {
            let bands = try BriefBand.rows([BriefCell(10, Self.width - 10, [(questions, question)])])
            try flow(bands, style: .questions, heading: Heading(text: "Questions for this visit"), first: true)
        }
        for (heading, rows) in sections {
            try Task.checkCancellation()
            if rows.isEmpty {
                let bands = try BriefBand.rows([BriefCell(0, Self.width, [("No entries selected for this summary.", secondary)])])
                try flow(bands, style: .record, heading: heading, first: true)
            }
            for (index, item) in rows.enumerated() {
                try autoreleasepool {
                    let bands = try record(item)
                    try flow(bands, style: heading.table ? .measurement : .record,
                             heading: heading, first: index == 0, subject: item.title)
                }
            }
        }
    }

    private func record(_ item: BriefEntry) throws -> [BriefBand] {
        let date = dateFormatter.string(from: item.date)
        let source = [item.source, item.sourcePage.map { "p. " + String($0) }].compactMap { $0 }.joined(separator: " · ")
        var output: [BriefBand] = []
        if let value = item.reading {
            let number = value.qualifier + Brief.number(value.value)
            let result = (number + " " + value.unit).trim
            let reference: String
            switch (value.low, value.high) {
            case let (.some(low), .some(high)):
                reference = (value.lowerExclusive == true ? ">" : "") + Brief.number(low) + " to " +
                    (value.upperExclusive == true ? "<" : "") + Brief.number(high)
            case let (.some(low), nil): reference = (value.lowerExclusive == true ? "> " : "≥ ") + Brief.number(low)
            case let (nil, .some(high)): reference = (value.upperExclusive == true ? "< " : "≤ ") + Brief.number(high)
            case (nil, nil): reference = item.lab?.referenceText ?? "No range"
            }
            // A full-width detail line is preferable to splitting a precise number across lines.
            let wideValue = tableValue.single(number).width > 84
            let wideRange = [value.low, value.high].compactMap { $0 }
                .contains { tableText.single(Brief.number($0)).width > 72 }
            output = try BriefBand.rows([
                BriefCell(0, 141, [(item.title, tableTitle)] + (item.lab.map { info in
                    [([info.panel, info.calculated ? "Calculated" : nil, info.method].compactMap { $0 }.joined(separator:" · "), small)]
                } ?? [])),
                BriefCell(151, 86, [(wideValue ? "See below" : result, wideValue ? small : tableValue)]),
                BriefCell(247, 80, [(wideRange ? "See below" : reference, wideRange ? small : tableText)]),
                BriefCell(337, 91, [(source.isEmpty ? "-" : source, small)]),
                BriefCell(438, 90, [(date, small), (clock(item.date), small)], alignRight: true)
            ])
            if wideValue || wideRange {
                let text = [wideValue ? "Result   " + result : nil, wideRange ? "Reference   " + reference : nil]
                    .compactMap { $0 }.joined(separator: "      ")
                output += try BriefBand.rows([BriefCell(0, Self.width, [(text, tableText)])])
            }
            if let detail = item.detail {
                output += try BriefBand.rows([BriefCell(0, Self.width, [(detail, secondary)])])
            }
        } else {
            let when = item.kind.hasTime && item.dateOnly != true ? date + "  ·  " + clock(item.date) : date
            var details: [(String?, BriefFont)] = [(item.detail, recordDetail)]
            if let doseTimes = item.doseTimes, !doseTimes.isEmpty {
                let times = doseTimes.sorted().filter { (0..<1440).contains($0) }
                if !times.isEmpty {
                    // Keep each AM/PM suffix on the same line as its time.
                    var line = times.count == 1 ? "Time   " : "Times   "
                    for (index, minute) in times.enumerated() {
                        let time = hour(minute / 60, minute % 60)
                        let proposed = line + (index == 0 ? "" : ", ") + time
                        if body.single(proposed).width <= 189 {
                            line = proposed
                        } else {
                            details.append((line, body))
                            line = time
                        }
                    }
                    details.append((line, body))
                }
            }
            if let recurrence = item.recurrence, recurrence != .never { details.append((recurrence.rawValue, secondary)) }
            if let completed = item.completed {
                let term = item.kind.isOngoing ? "Ended " : "Completed "
                details.append((term + dateFormatter.string(from: completed), secondary))
            }
            let hasDetails = details.contains { $0.0 != nil }
            output = try BriefBand.rows([
                BriefCell(0, hasDetails ? 155 : 358, [(item.title, recordTitle)]),
                BriefCell(167, 191, details),
                BriefCell(370, 158, [(when, small), (source, small)], alignRight: true)
            ])
        }
        if let notes = item.notes {
            output.append(.space(3))
            output += try BriefBand.rows([BriefCell(0, Self.width, [(notes, secondary)])])
        }
        return output
    }

    private func hour(_ hour: Int, _ minutes: Int, seconds: Int = 0) -> String {
        let h = (hour + 11) % 12 + 1
        let tail = seconds == 0 ? "" : String(format: ":%02d", seconds)
        return String(format: "%d:%02d", h, minutes) + tail + (hour < 12 ? " AM" : " PM")
    }

    private func clock(_ date: Date) -> String {
        let parts = calendar.dateComponents([.hour, .minute, .second], from: date)
        return hour(parts.hour ?? 0, parts.minute ?? 0, seconds: parts.second ?? 0)
    }

    // MARK: Page flow

    private func flow(_ bands: [BriefBand], style: RowStyle, heading: Heading? = nil,
                      first: Bool = false, subject: String? = nil) throws {
        guard !bands.isEmpty else { return }
        let padding = style.padding(compact: compact)
        let full = bands.reduce(2 * padding) { $0 + $1.height }
        let minimum = bands.prefix(2).reduce(2 * padding) { $0 + $1.height }
        let height = heading.map { $0.height - headingReduction } ?? 0
        let fitsOnNextPage = full + height <= Self.bottom - Self.continuationTop
        let needed = (fitsOnNextPage ? full : minimum) + (first ? height : 0)
        let move = y + needed > Self.bottom
        if move { try nextPage() }
        if let heading, move || first { drawHeading(heading, continued: !first) }
        var start = 0
        while start < bands.count {
            var end = start
            var blockHeight = 2 * padding
            while end < bands.count && y + blockHeight + bands[end].height <= Self.bottom {
                blockHeight += bands[end].height
                end += 1
            }
            guard end > start else { throw BriefFailure.invalidText }
            if bands.count - end == 1, end - start >= 3 {
                end -= 1
                blockHeight -= bands[end].height
            }
            if style == .contacts {
                fill(x: 0, top: y, width: Self.width, height: blockHeight, radius: 8, color: Self.mist)
            } else if style == .questions {
                fill(x: 0, top: y + 3, width: 2, height: blockHeight - 6, radius: 1, color: Self.teal)
            }
            y += padding
            for band in bands[start..<end] {
                if let context {
                    for span in band.spans {
                        span.line.draw(in: context, left: Self.margin + span.offset, baseline: y + band.baseline)
                    }
                }
                y += band.height
            }
            y += padding
            if style == .record || style == .measurement { rule(at: y) }
            start = end
            if start < bands.count {
                try nextPage()
                if let heading { drawHeading(heading, continued: true) }
                if let subject {
                    put(tableTitle.running(subject, width: Self.width), at: 0, top: y + 1)
                    y += 18
                }
            }
        }
    }

    private func drawHeading(_ heading: Heading, continued: Bool) {
        y -= headingReduction
        let line = section.single(heading.text)
        put(line, at: 0, top: y + 9)
        let start = line.width + 10
        rule(at: y + 19, from: start, to: Self.width - (continued ? 73 : 0))
        if continued { right(label.single("CONTINUED"), top: y + 12) }
        if heading.table {
            fill(x: 0, top: y + 31, width: Self.width, height: 21, color: Self.mist)
            let columns: [(CGFloat, String)] = [(5, "MEASUREMENT"), (151, "RESULT"), (247, "REFERENCE"), (337, "SOURCE")]
            for (x, text) in columns { put(labelInk.single(text), at: x, top: y + 36) }
            right(labelInk.single("RECORDED"), top: y + 36, inset: 5)
        }
        y += heading.height
    }

    private func nextPage() throws {
        try Task.checkCancellation()
        guard number < 2_000 else { throw BriefFailure.tooLarge }
        if number > 0 { context?.endPDFPage() }
        number += 1
        y = number == 1 ? Self.bodyTop : Self.continuationTop
        guard let context else { return }
        context.beginPDFPage(nil)
        let heading = payload.emergency ? "Emergency summary" : "Visit brief"
        drawLeaf(in: context)
        put(brand.single("Mendgrove"), at: 25, top: 31)
        fill(x: 87, top: 35, width: 0.75, height: 14, color: Self.rule)
        put(title.single(heading), at: 98, top: 33)
        if payload.sample {
            let sample = label.single("FICTIONAL SAMPLE")
            fill(x: 271, top: 31, width: sample.width + 14, height: 20, radius: 5, color: Self.mist)
            put(sample, at: 278, top: 35)
        }
        right(small.single("Prepared " + dateFormatter.string(from: payload.generatedAt)), top: 35)
        rule(at: 61)
        if number > 1 {
            let birth = payload.person.birth.map { "Born " + (Day.date($0).map(dateFormatter.string(from:)) ?? $0) }
            let patient = [payload.person.name, birth].compactMap { $0 }.joined(separator: "     ·     ")
            put(tableTitle.running(patient, width: Self.width), at: 0, top: 68)
        }
        rule(at: 744)
        let note = payload.sample ? "Fictional records for demonstration only" : "Patient-provided    ·    Selected records only"
        put(footer.single(note), at: 0, top: 752)
        right(small.single("Page \(number) of \(total)"), top: 751)
    }

    private func put(_ line: BriefLine, at x: CGFloat, top: CGFloat) {
        guard let context else { return }
        line.draw(in: context, left: Self.margin + x, baseline: top + line.baseline)
    }

    private func right(_ line: BriefLine, top: CGFloat, inset: CGFloat = 0) {
        put(line, at: Self.width - line.width - inset, top: top)
    }

    private func rule(at y: CGFloat, from: CGFloat = 0, to: CGFloat = BriefPDF.width) {
        fill(x: from, top: y, width: to - from, height: 0.58, color: Self.rule)
    }

    private func fill(x: CGFloat, top: CGFloat, width: CGFloat, height: CGFloat, radius: CGFloat = 0, color: CGColor) {
        guard let context else { return }
        let rect = CGRect(x: Self.margin + x, y: 792 - top - height, width: width, height: height)
        context.setFillColor(color)
        if radius == 0 { context.fill(rect) }
        else {
            context.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
            context.fillPath()
        }
    }

    // The vector silhouette matches Mendgrove's app mark and remains sharp on paper.
    private func drawLeaf(in context: CGContext) {
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: Self.margin + x * 21, y: 792 - 31 - y * 21)
        }
        context.beginPath()
        context.move(to: point(0.5, 0.94))
        context.addCurve(to: point(0.04, 0.39), control1: point(0.38, 0.79), control2: point(0.04, 0.74))
        context.addCurve(to: point(0.49, 0.17), control1: point(0.04, 0.13), control2: point(0.28, 0.06))
        context.addCurve(to: point(0.93, 0.03), control1: point(0.65, 0.06), control2: point(0.83, 0.08))
        context.addCurve(to: point(0.62, 0.81), control1: point(1.02, 0.52), control2: point(0.85, 0.67))
        context.addCurve(to: point(0.79, 0.24), control1: point(0.59, 0.59), control2: point(0.65, 0.4))
        context.addCurve(to: point(0.5, 0.58), control1: point(0.68, 0.31), control2: point(0.58, 0.43))
        context.addCurve(to: point(0.2, 0.34), control1: point(0.44, 0.46), control2: point(0.3, 0.36))
        context.addCurve(to: point(0.5, 0.94), control1: point(0.43, 0.53), control2: point(0.49, 0.67))
        context.closePath()
        context.setFillColor(Self.teal)
        context.fillPath()
    }
}
