import Foundation

enum StructuredCSV {
    private enum Column: String {
        case title, value, date, unit, low, high, range, qualifier, source, notes, patient, patientID, kind
        case panel, printedName, referenceText, calculated, method

        init?(_ raw: String) {
            let name = raw.lowercased().filter { $0.isLetter || $0.isNumber }
            switch name {
            case "title", "name", "measurement", "measurementname", "test", "testname", "analyte",
                "biomarker", "metric", "parameter", "observation", "labtest", "component": self = .title
            case "value", "result", "resultvalue", "numericvalue", "reading", "quantity", "measurementvalue":
                self = .value
            case "date", "collectiondate", "collected", "collectedat", "startdate", "timestamp",
                "measuredat", "datetime", "effectivedatetime", "testdate", "observationdate", "resultdate":
                self = .date
            case "unit", "units", "uom", "unitofmeasure", "resultunit", "resultunits": self = .unit
            case "low", "lower", "min", "lowerlimit", "referencelow", "reflow", "referencerangelow",
                "rangelow", "lowerbound", "normallow": self = .low
            case "high", "upper", "max", "upperlimit", "referencehigh", "refhigh", "referencerangehigh",
                "rangehigh", "upperbound", "normalhigh": self = .high
            case "range", "reference", "referencerange", "refrange", "normalrange": self = .range
            case "qualifier", "operator", "comparator", "comparison": self = .qualifier
            case "source", "provider", "lab", "laboratory", "labname", "organization", "facility", "sourcename":
                self = .source
            case "note", "notes", "comments", "comment", "details": self = .notes
            case "patient", "patientname", "person", "personname", "profile", "profilename",
                "member", "familymember", "subject": self = .patient
            case "patientid", "memberid", "personid", "subjectid", "profileid", "mrn": self = .patientID
            case "panel", "labpanel", "panelname": self = .panel
            case "printedname": self = .printedName
            case "referencetext": self = .referenceText
            case "calculated": self = .calculated
            case "labmethod": self = .method
            case "kind", "recordkind": self = .kind
            default: return nil
            }
        }
    }

    static func read(_ text: String) throws -> StructuredResult {
        let drafts = ImportDrafts()
        var columns: [Column: Int] = [:]
        var width = 0
        var wearable: WearableCSV?
        var preamble: String?
        try rows(text) { row in
            guard row.contains(where: { !$0.isEmpty }) else { return }
            if width == 0 {
                // The legacy Fitbit export adds a single section name above the header.
                if preamble == nil, row.count == 1, ["activities", "body"].contains(row[0].keyForm) {
                    preamble = row[0].keyForm
                    return
                }
                width = row.count
                let common = row.compactMap { Column($0) }
                if !common.contains(.title) || !common.contains(.value),
                   let device = try WearableCSV(header: row, drafts: drafts, preamble: preamble) {
                    wearable = device
                    return
                }
                guard preamble == nil else { throw ImportIssue("Choose one Fitbit activity or body report with its column headers.") }
                for (index, header) in row.enumerated() {
                    guard let column = Column(header) else {
                        drafts.count("Ignored unrecognized columns")
                        continue
                    }
                    guard columns.updateValue(index, forKey: column) == nil else {
                        throw ImportIssue("More than one column matches \(column.rawValue). Rename or remove the duplicate.")
                    }
                }
                guard columns[.title] != nil, columns[.value] != nil else {
                    throw ImportIssue("Add a header row with title and value columns. Date, unit, low, high, source and patient are optional.")
                }
                return
            }
            // Garmin reports can contain a short date heading before a group
            // of full-width readings. The device reader validates both shapes.
            if let wearable { try wearable.add(row); return }
            guard row.count == width else {
                drafts.count("Skipped rows with the wrong number of columns")
                return
            }
            func field(_ column: Column) -> String { columns[column].map { row[$0] } ?? "" }
            switch field(.kind).lowercased() {
            case "", "measurement", "lab", "vital", "vitals": break
            default:
                drafts.count("Skipped rows outside the measurement category")
                return
            }
            let patient = ImportField.joined([field(.patient), field(.patientID).isEmpty ? "" : "[\(field(.patientID))]"], with: " ")
            var raw = field(.value)
            let prefix = ["<=", ">=", "<", ">", "≤", "≥", "="].first(where: { raw.hasPrefix($0) }) ?? ""
            raw = ImportField.trimmed(String(raw.dropFirst(prefix.count)))
            guard let value = ImportField.number(raw), let inline = ImportField.qualifier(prefix),
                  let separate = ImportField.qualifier(field(.qualifier)),
                  prefix.isEmpty || field(.qualifier).isEmpty || inline == separate else {
                drafts.count("Skipped rows with invalid numbers or conflicting qualifiers")
                return
            }
            let when = field(.date)
            let date = csvDate(when, drafts: drafts)
            var notes = [field(.notes), ImportField.dateNote(when, parsed: date)]
            let range = field(.range), lo = field(.low), hi = field(.high)
            let prefixLow = [">=","≥",">"].first(where:{ lo.hasPrefix($0) }) ?? ""
            let prefixHigh = ["<=","≤","<"].first(where:{ hi.hasPrefix($0) }) ?? ""
            var low = ImportField.number(String(lo.dropFirst(prefixLow.count)).trim)
            var high = ImportField.number(String(hi.dropFirst(prefixHigh.count)).trim)
            if !range.isEmpty && lo.isEmpty && hi.isEmpty, let pair = parseRange(range) {
                (low, high) = pair
            } else if !range.isEmpty {
                notes.append("Reference in file \(range)")
                drafts.count("Extra or nonnumeric ranges kept in notes")
            }
            if (!lo.isEmpty && low == nil) || (!hi.isEmpty && high == nil) ||
                (low ?? -.infinity) > (high ?? .infinity) ||
                (low == high && (prefixLow == ">" || prefixHigh == "<")) {
                notes += [ImportField.labeled("Reported low", lo), ImportField.labeled("Reported high", hi)]
                low = nil
                high = nil
                drafts.count("Invalid ranges kept in notes")
            }
            var item = StructuredItem(
                title: field(.title), date: date, value: value, unit: field(.unit), low: low, high: high,
                qualifier: prefix.isEmpty ? separate : inline, source: field(.source),
                notes: ImportField.joined(notes), patient: patient
            )
            item.lowerExclusive = low != nil && prefixLow == ">"
            item.upperExclusive = high != nil && prefixHigh == "<"
            if !field(.panel).trim.isEmpty || field(.kind).keyForm == "lab" {
                func text(_ fieldName:Column) -> String? {
                    let value = field(fieldName).trim
                    return value.isEmpty ? nil : value
                }
                item.lab = LabInfo(field(.panel),printedName:text(.printedName),referenceText:text(.referenceText),
                                   calculated:["true","yes","1"].contains(field(.calculated).keyForm),method:text(.method))
            }
            item.patientKey = field(.patientID)
            try drafts.add(item)
        }
        guard width > 0 else { throw ImportIssue("The CSV contains no header.") }
        try wearable?.finish()
        var result = try drafts.result()
        result.sourceFormat = wearable?.format
        return result
    }

    private static func csvDate(_ raw: String, drafts: ImportDrafts) -> Date? {
        let bits = raw.split(separator: "/", omittingEmptySubsequences: false)
        guard bits.count == 3, bits[2].count == 4, bits[0].count <= 2, bits[1].count <= 2,
              let m = Int(bits[0]), let d = Int(bits[1]), let y = Int(bits[2]) else {
            return ImportField.date(raw)
        }
        drafts.warn("Slash dates use month/day/year. Check the dates before saving.")
        return ImportField.date(String(format: "%04d-%02d-%02d", y, m, d))
    }

    private static let rangePattern = try! NSRegularExpression(
        pattern: #"^([+-]?(?:\d+\.?\d*|\.\d+)(?:[eE][+-]?\d+)?)\s*(?:-|–|—|to)\s*([+-]?(?:\d+\.?\d*|\.\d+)(?:[eE][+-]?\d+)?)$"#,
        options: .caseInsensitive
    )

    private static func parseRange(_ raw: String) -> (Double, Double)? {
        let text = raw as NSString
        guard text.length <= 200,
              let m = rangePattern.firstMatch(in: raw, range: NSRange(location: 0, length: text.length)),
              let low = ImportField.number(text.substring(with: m.range(at: 1))),
              let high = ImportField.number(text.substring(with: m.range(at: 2))), low <= high else { return nil }
        return (low, high)
    }

    /// Byte-oriented so CRLF, embedded newlines and escaped quotes work independently
    /// of Swift's grapheme clustering. Only one record is materialized at a time.
    static func rows(_ text: String, yield: ([String]) throws -> Void) throws {
        let bytes = Array(text.utf8)
        var offset = bytes.starts(with: [239, 187, 191]) ? 3 : 0
        var separator: UInt8?
        var quoted = false, closed = false
        var row: [String] = []
        var buffer: [UInt8] = []
        var record = 1, nextCancellationCheck = 4096
        func finishField() throws {
            guard row.count < 128 else { throw ImportIssue.limit }
            row.append(ImportField.trimmed(String(decoding: buffer, as: UTF8.self)))
            buffer.removeAll(keepingCapacity: true)
            closed = false
        }
        func finishRow() throws {
            try finishField()
            try yield(row)
            row.removeAll(keepingCapacity: true)
            record += 1
        }
        func quoteError() -> ImportIssue {
            ImportIssue("Invalid quotation marks in CSV record \(record). Use two quotes for a quote inside a field.")
        }
        while offset < bytes.count {
            if offset >= nextCancellationCheck {
                try Task.checkCancellation()
                nextCancellationCheck = offset + 4096
            }
            let byte = bytes[offset]
            offset += 1
            guard byte != 0, buffer.count <= 131_072 else { throw ImportIssue.limit }
            if quoted {
                if byte != 34 { buffer.append(byte) }
                else if offset < bytes.count && bytes[offset] == 34 { buffer.append(34); offset += 1 }
                else { quoted = false; closed = true }
                continue
            }
            if separator == nil, byte == 44 || byte == 9 || byte == 59 { separator = byte }
            if byte == separator {
                try finishField()
            } else if byte == 13 || byte == 10 {
                if byte == 13 && offset < bytes.count && bytes[offset] == 10 { offset += 1 }
                try finishRow()
            } else if closed {
                guard byte == 32 || byte == 9 else { throw quoteError() }
            } else if byte == 34 {
                guard buffer.allSatisfy({ $0 == 32 || $0 == 9 }) else { throw quoteError() }
                buffer.removeAll(keepingCapacity: true)
                quoted = true
            } else {
                buffer.append(byte)
            }
        }
        guard !quoted else { throw quoteError() }
        if !buffer.isEmpty || closed || !row.isEmpty { try finishRow() }
    }
}
