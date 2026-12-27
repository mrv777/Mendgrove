import Foundation

/// An explicit date printed on a source line. A suggestion requires review and
/// never changes a document or a measurement by itself.
public struct ScanDateSuggestion: Sendable, Identifiable {
    public var id: String
    public var date: Date
    public var page: Int
    public var line: String
    public var label: String
}

public enum ScanDate {
    // Priority is clinical event before administrative report. Preserve source
    // order within each group, including when the same day occurs on two pages.
    private enum Kind: String, CaseIterable {
        case collection = "Collection date"
        case sampled = "Sample date"
        case service = "Service date"
        case exam = "Exam date"
        case appointment = "Appointment date"
        case report = "Report date"
    }

    private static let limit = 16

    public static func suggestions(in pages: [String]) -> [ScanDateSuggestion] {
        var remainingBytes = ScanReader.maxTextBytes
        var remainingLines = 20_000
        // A page of report dates must not crowd out a collection date found later.
        var groups = [Kind: [ScanDateSuggestion]]()
        for (index, source) in pages.prefix(ScanReader.maxPages).enumerated() {
            guard !Task.isCancelled, remainingBytes > 0, remainingLines > 0 else { break }
            let text: String
            if source.utf8.count > remainingBytes {
                // Don't accept a prefix of a line that continues beyond the budget.
                let bytes = source.utf8.prefix(remainingBytes)
                guard let end = bytes.lastIndex(where: { $0 == 10 || $0 == 13 }) else { break }
                text = String(decoding: bytes[..<end], as: UTF8.self)
                remainingBytes = 0
            } else {
                text = source
                remainingBytes -= source.utf8.count
            }
            let page = index + 1
            text.enumerateLines { raw, stop in
                guard !Task.isCancelled, remainingLines > 0 else { stop = true; return }
                remainingLines -= 1
                guard let match = parse(raw) else { return }
                let id = "\(page)|\(match.key)"
                let label = match.kind.rawValue + (match.us ? " · US MM/DD/YYYY" : "")
                if let i = groups[match.kind]?.firstIndex(where: { $0.id == id }) {
                    // For equivalent dates favor the unambiguous source notation.
                    if !match.us, groups[match.kind]?[i].label != label {
                        groups[match.kind]?[i].line = raw
                        groups[match.kind]?[i].label = label
                    }
                    return
                }
                guard (groups[match.kind]?.count ?? 0) < limit, let date = Day.date(match.key) else { return }
                let value = ScanDateSuggestion(id: id, date: date, page: page, line: raw, label: label)
                groups[match.kind, default: []].append(value)
            }
        }
        guard !Task.isCancelled else { return [] }
        var seen = Set<String>()
        let ordered = Kind.allCases.flatMap { groups[$0] ?? [] }
        return Array(ordered.filter { seen.insert($0.id).inserted }.prefix(limit))
    }

    // Match the entire row. A DOB, timestamp, print header, historical comparison
    // or multiple dates on a line cannot supply a date to a neighboring label.
    private static let pattern = try! NSRegularExpression(
        pattern: #"^([a-z][a-z./& ]{2,47}?)(?: *[:=|–—-] *| )"#
            + #"(?:((?:19|20)[0-9]{2})-([0-9]{2})-([0-9]{2})"#
            + #"|([a-z]{3,9})\.? ([0-9]{1,2}),? ((?:19|20)[0-9]{2})"#
            + #"|([0-9]{1,2})/([0-9]{1,2})/((?:19|20)[0-9]{2}))"#
            + #"(?: (?:at )?(?:(?:0?[1-9]|1[0-2]):[0-5][0-9](?::[0-5][0-9])? ?[ap]m"#
            + #"|(?:[01]?[0-9]|2[0-3]):[0-5][0-9](?::[0-5][0-9])?))?$"#,
        options: [.caseInsensitive]
    )

    private static let months: [String: Int] = [
        "jan": 1, "january": 1, "feb": 2, "february": 2, "mar": 3, "march": 3, "apr": 4, "april": 4,
        "may": 5, "jun": 6, "june": 6, "jul": 7, "july": 7, "aug": 8, "august": 8,
        "sep": 9, "sept": 9, "september": 9, "oct": 10, "october": 10,
        "nov": 11, "november": 11, "dec": 12, "december": 12
    ]

    private static func parse(_ raw: String) -> (kind: Kind, key: String, us: Bool)? {
        guard (12...384).contains(raw.utf8.count), raw.utf8.contains(where: { $0 == 49 || $0 == 50 }) else { return nil }
        var row = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if row.hasPrefix("• ") || row.hasPrefix("- ") { row.removeFirst(2) }
        if row.hasPrefix("|"), row.hasSuffix("|"), row.count > 2 {
            row = row.dropFirst().dropLast().trimmingCharacters(in: .whitespaces)
        }
        guard let result = pattern.firstMatch(in: row, range: NSRange(row.startIndex..., in: row)) else { return nil }
        func field(_ n: Int) -> String {
            guard let span = Range(result.range(at: n), in: row) else { return "" }
            return String(row[span])
        }
        guard let kind = kind(for: field(1)) else { return nil }
        let year: String
        let month: Int?
        let day: Int?
        let us = result.range(at: 8).location != NSNotFound
        if us {
            (month, day, year) = (Int(field(8)), Int(field(9)), field(10))
        } else if result.range(at: 5).location != NSNotFound {
            (month, day, year) = (months[field(5).lowercased()], Int(field(6)), field(7))
        } else {
            (year, month, day) = (field(2), Int(field(3)), Int(field(4)))
        }
        guard let month, let day, (1...12).contains(month), (1...31).contains(day) else { return nil }
        return (kind, year + String(format: "-%02d-%02d", month, day), us)
    }

    private static func kind(for label: String) -> Kind? {
        let key = label.lowercased().trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: "date/time", with: "date")
            .replacingOccurrences(of: "date / time", with: "date")
            .replacingOccurrences(of: "date & time", with: "date")
            .replacingOccurrences(of: "date and time", with: "date")
        switch key {
        case "collection", "collection date", "date of collection", "date collected", "collected date", "collected", "collected on",
             "specimen collected", "specimen collected on", "specimen collection", "specimen collection date",
             "date of specimen collection", "sample collected", "sample collected on", "sample collection", "sample collection date",
             "date of sample collection", "blood drawn", "blood drawn on":
            return .collection
        case "sampled", "sampled on", "sample date", "date sampled", "sampled date", "sampling date", "date of sampling":
            return .sampled
        case "date of service", "service date", "service", "dos", "d.o.s.", "visit date", "date of visit",
             "encounter date", "date of encounter":
            return .service
        case "exam", "exam date", "date of exam", "examination date", "date of examination",
             "exam performed on", "study date", "date of study":
            return .exam
        case "appointment", "appointment date", "appointment on", "date of appointment", "appointment scheduled for":
            return .appointment
        case "report", "reported", "reported on", "reported date", "date reported", "report date",
             "date of report", "final report date":
            return .report
        default:
            return nil
        }
    }
}
