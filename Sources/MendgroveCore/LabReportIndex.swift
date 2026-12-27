import Foundation

private extension String {
    /// Preserve punctuation and symbols. For example, a test with a plus
    /// sign must not match a test whose name has a minus sign.
    var labKey: String {
        let key = keyForm
        if key.contains("  ") || key.contains(where: { $0.isWhitespace && $0 != " " }) {
            return key.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        return key
    }

    /// Match a short whitelist of printed spellings at the same scale.
    /// In particular a generic unit and an international unit stay distinct.
    var labUnitKey: String {
        var value = trim
        if value.contains("μ") || value.contains("µ") {
            value = value.replacingOccurrences(of: "µ", with: "u").replacingOccurrences(of: "μ", with: "u")
        }
        if value.hasSuffix("/mcL") { value = String(value.dropLast(4)) + "/uL" }
        switch value {
        case "K/uL", "x10E3/uL", "10^3/uL", "x10^3/uL", "×10³/uL", "10³/uL": return "10*3/uL"
        case "mil/uL", "Mil/uL", "x10E6/uL", "10^6/uL", "x10^6/uL", "×10⁶/uL", "10⁶/uL": return "10*6/uL"
        case "fl": return "fL"
        case "mL/min/1.73m²", "mL/min/1.73 m²", "mL/min/1.73m^2", "mL/min/1.73 m^2",
             "mL/min/{1.73_m2}", "mL/min/1.73m2": return "mL/min/1.73m²"
        case "percent", "Percent", "PERCENT", "%", "％": return "%"
        default: return value
        }
    }

    /// Composite percentage units keep their own spellings for mismatch
    /// warnings, but must never be paired with an absolute count.
    var labPercentage: Bool {
        if contains("%") || contains("％") || contains("٪") { return true }
        let first = split(whereSeparator: \.isWhitespace).first?.lowercased()
        return first == "percent" || first == "pct" || first == "pct."
    }
}

/// One person's results from the same collection day and source. Multiple
/// pages, documents and observations can all contribute to a report.
public struct LabReport: Identifiable, Sendable {
    public let id: UUID
    public let date: Date
    public let source: String
    public let records: [Record]
    public let documents: [Record]
    public let panelCount: Int
    public let outsideCount: Int
    public let calculatedCount: Int
    public let inRangeCount: Int
    public let textCount: Int
    fileprivate let personID: UUID
    private let byID: [UUID:Record]

    fileprivate init(_ rows: [Record], source: String, index: RecordsIndex) {
        let first = rows[0]
        id = first.id
        date = first.date
        personID = first.personID
        self.source = source
        self.records = rows
        var documents = [Record](), ids = [UUID:Record]()
        var outside = 0, calculated = 0, inside = 0, text = 0
        var names = Set<String>()
        for row in rows {
            if let id = row.sourceID, ids[id] == nil, let doc = index.byID[id],
               doc.personID == first.personID, doc.kind == .document, doc.document != nil {
                ids[id] = doc
                documents.append(doc)
            }
            if row.reading?.status.flagged == true { outside += 1 }
            if row.reading?.status == .inside { inside += 1 }
            if row.kind == .labText { text += 1 }
            if row.lab?.calculated == true { calculated += 1 }
            names.insert(Self.panel(row, document: row.sourceID.flatMap { ids[$0] }).labKey)
        }
        self.documents = documents
        byID = ids
        outsideCount = outside
        calculatedCount = calculated
        panelCount = names.count
        inRangeCount = inside
        textCount = text
    }

    public func document(for row: Record) -> Record? {
        guard row.personID == personID, let id = row.sourceID else { return nil }
        return byID[id]
    }

    public func panel(for row: Record) -> String {
        Self.panel(row, document: document(for: row))
    }

    private static func panel(_ row: Record, document: Record?) -> String {
        if let name = row.lab?.panel.trim, !name.isEmpty { return name }
        if let document, document.detail?.keyForm == "lab report" { return document.title.trim.or("Lab results") }
        return "Lab results"
    }
}

public struct LabReportIndex: Sendable {
    public let reports: [LabReport]
    /// Lab documents without a linked result can be opened for transcription.
    public let unlinkedDocuments: [Record]
    private let reportOffsets: [UUID:Int]
    private struct Key: Hashable {
        let day: Date
        let source: String
        let missingSourceDocument: UUID?
    }

    public static func includes(_ record: Record, in index: RecordsIndex) -> Bool {
        guard record.deleted == nil, index.byID[record.id]?.personID == record.personID else { return false }
        return belongs(record, index)
    }

    private static func belongs(_ row: Record, _ index: RecordsIndex) -> Bool {
        guard row.kind == .labText || (row.kind == .measurement && row.reading != nil) else { return false }
        if let tags = row.tags, tags.contains(where: StructuredReviewPlan.watchFormats.contains) { return false }
        if row.notes?.hasPrefix("Watch summary · ") == true { return false }
        if row.kind == .labText || row.lab != nil { return true }
        if row.tags?.contains(where: { $0 == "FHIR" || $0 == "C-CDA" || $0 == "Lab report" }) == true { return true }
        guard let id = row.sourceID, let doc = index.byID[id], doc.kind == .document,
              doc.personID == row.personID else { return false }
        return doc.detail?.keyForm == "lab report"
    }

    public init(index: RecordsIndex) {
        let calendar = Calendar(identifier: .gregorian)
        var buckets = [Key:Int](), groups = [[Record]](), names = [String]()
        // RecordsIndex is already newest first. Grouping on the observation
        // date, not the document date, keeps a multi-date PDF separable.
        for row in index.records where Self.belongs(row, index) {
            let doc = row.sourceID.flatMap { index.byID[$0] }
            let lab = (row.source?.trim ?? "").or(doc?.source?.trim ?? "")
            let key = Key(day: calendar.startOfDay(for: row.date), source: lab.labKey,
                          missingSourceDocument: lab.isEmpty ? row.sourceID : nil)
            if let offset = buckets[key] {
                groups[offset].append(row)
            } else {
                buckets[key] = groups.count
                groups.append([row])
                names.append(lab.or(doc?.title.trim.or("Source not recorded") ?? "Source not recorded"))
            }
        }
        var reports = [LabReport](), offsets = [UUID:Int]()
        reports.reserveCapacity(groups.count)
        for (offset, group) in groups.enumerated() {
            let report = LabReport(group, source: names[offset], index: index)
            reports.append(report)
            for row in group { offsets[row.id] = offset }
            for doc in report.documents {
                if offsets[doc.id] == nil { offsets[doc.id] = offset }
                if let id = doc.document?.id, offsets[id] == nil { offsets[id] = offset }
            }
        }
        self.reports = reports
        reportOffsets = offsets
        unlinkedDocuments = index.documents.filter { offsets[$0.id] == nil && $0.detail?.keyForm == "lab report" }
    }

    public func report(containing id: UUID) -> LabReport? {
        guard let i = reportOffsets[id] else { return nil }
        return reports[i]
    }
}

/// Matching is for side-by-side display only. The source values, limits and
/// units are never converted, merged or subtracted.
public struct LabResultsTable: Sendable {
    public enum Filter: String, CaseIterable, Identifiable, Sendable {
        case all = "All results", outside = "Outside range", matched = "Both reports"
        case single = "One report", differences = "Check format"
        case calculated = "Calculated", text = "Text results"
        public var id: Self { self }
        public var comparisonOnly: Bool { self == .matched || self == .single || self == .differences }
    }

    public struct Entry: Identifiable, Sendable {
        public var id: UUID { row.id }
        public let row: Record
        public let document: Record?
        public let panel: String
        public let source: String
        public var value: String { row.reading?.formatted ?? row.detail?.trim.or("No value recorded") ?? "No value recorded" }
        public var reference: String? {
            if let limits = row.reading?.rangeText { return limits }
            guard let text = row.lab?.referenceText?.trim, !text.isEmpty else { return nil }
            return text
        }
        public var printedName: String? {
            guard let printed = row.lab?.printedName?.trim, !printed.isEmpty, printed != row.title.trim else { return nil }
            return printed
        }
        public var calculated: Bool { row.lab?.calculated == true }
        public var method: String? {
            guard let name = row.lab?.method?.trim, !name.isEmpty else { return nil }
            return name
        }
        public var outside: Bool { row.reading?.status.flagged == true }
        fileprivate let titleKey: String
        fileprivate let panelKey: String
        fileprivate let unitKey: String?
        fileprivate let percentage: Bool
        fileprivate init(_ row: Record, report: LabReport) {
            self.row = row
            source = report.source
            document = report.document(for: row)
            panel = report.panel(for: row)
            panelKey = panel.labKey
            titleKey = row.title.labKey
            unitKey = row.reading?.unit.labUnitKey
            percentage = unitKey?.labPercentage == true
        }
        fileprivate func matches(_ term: String) -> Bool {
            if titleKey.contains(term) || panelKey.contains(term) { return true }
            let fields = [source, value, row.detail, row.notes, row.lab?.printedName, row.lab?.referenceText, method,
                          reference, document?.title, document?.document?.filename, row.reading?.status.rawValue,
                          calculated ? "Calculated" : nil]
            return fields.contains { $0?.keyForm.contains(term) == true }
        }
    }

    public struct Line: Identifiable, Sendable {
        public let first: Entry?
        public let second: Entry?
        public let repeated: Bool
        public var id: UUID { leading.id }
        public var leading: Entry { first ?? second! }
        public var paired: Bool { first != nil && second != nil }
        public var outside: Bool { first?.outside == true || second?.outside == true }
        public var calculated: Bool { first?.calculated == true || second?.calculated == true }
        public var text: Bool { first?.row.kind == .labText || second?.row.kind == .labText }
        public var unitMismatch: Bool {
            guard let a = first?.unitKey, let b = second?.unitKey else { return false }
            return a != b
        }
        public var unitAlias: Bool {
            guard let a = first?.row.reading, let b = second?.row.reading else { return false }
            return !unitMismatch && a.unit.trim != b.unit.trim
        }
        public var typeMismatch: Bool { paired && first?.row.kind != second?.row.kind }
        public var methodMismatch: Bool {
            guard let first, let second else { return false }
            return first.calculated != second.calculated || first.method?.labKey != second.method?.labKey
        }
        public var panelMismatch: Bool { paired && first?.panelKey != second?.panelKey }
        public var differences: Bool { unitMismatch || typeMismatch || methodMismatch }
        public func qualifies(_ filter: Filter) -> Bool {
            switch filter {
            case .all: true
            case .outside: outside
            case .matched: paired
            case .single: !paired
            case .calculated: calculated
            case .text: text
            case .differences: differences
            }
        }
    }

    public struct Panel: Identifiable, Sendable {
        public let id: String
        public let title: String
        public let lines: [Line]
        public let outsideCount: Int
    }

    public let primary: LabReport
    public let comparison: LabReport?
    public let lines: [Line]
    public let panels: [String]
    private let counts: [Filter:Int]
    public func count(_ filter: Filter) -> Int { counts[filter, default: 0] }

    private struct PairKey: Hashable {
        let title: String
        let panel: String?
        let kind: Kind?
        let unit: String?
        let calculated: Bool?
        let method: String?
        let percentage: Bool
        init(_ entry: Entry, pass: Int) {
            title = entry.titleKey
            panel = pass == 0 || pass == 2 || pass == 4 ? entry.panelKey : nil
            kind = pass < 6 ? entry.row.kind : nil
            unit = pass < 4 ? entry.unitKey : nil
            calculated = pass < 2 ? entry.calculated : nil
            method = pass < 2 ? entry.method?.labKey : nil
            percentage = entry.percentage
        }
    }

    public init(primary: LabReport, comparison other: LabReport? = nil) {
        self.primary = primary
        let comparison = other.flatMap { $0.id != primary.id && $0.personID == primary.personID ? $0 : nil }
        self.comparison = comparison
        let a = primary.records.map { Entry($0, report: primary) }
        let b = comparison.map { report in report.records.map { Entry($0, report: report) } } ?? []
        var countsA = [String:Int](), countsB = [String:Int]()
        for item in a { countsA[item.titleKey, default: 0] += 1 }
        for item in b { countsB[item.titleKey, default: 0] += 1 }
        func repeated(_ entry: Entry) -> Bool {
            countsA[entry.titleKey, default: 0] > 1 || countsB[entry.titleKey, default: 0] > 1
        }
        // Match identical metadata first so a duplicate with a different
        // unit or panel cannot consume a more precise match. Each pass is linear.
        var matched = [Int:Int](), used = Set<Int>()
        if !b.isEmpty {
            // Match exact, then equivalent units across panels even when
            // methods differ, then same-type rows before trying text vs number.
            for pass in 0..<7 {
                var available = [PairKey:[Int]]()
                for i in b.indices.reversed() where !used.contains(i) {
                    available[PairKey(b[i], pass: pass), default: []].append(i)
                }
                for i in a.indices where matched[i] == nil {
                    if let j = available[PairKey(a[i], pass: pass)]?.popLast() {
                        matched[i] = j
                        used.insert(j)
                    }
                }
                if used.count == b.count || matched.count == a.count { break }
            }
        }
        var rows = a.indices.map { i in
            Line(first: a[i], second: matched[i].map { b[$0] }, repeated: repeated(a[i]))
        }
        for j in b.indices where !used.contains(j) {
            rows.append(Line(first: nil, second: b[j], repeated: repeated(b[j])))
        }
        var names = [String:String](), totals = [Filter:Int]()
        var primaryPages = [String:Int](), secondaryPages = [String:Int]()
        for line in rows {
            if let entry = line.first {
                names[entry.panelKey] = entry.panel
                primaryPages[entry.panelKey] = min(primaryPages[entry.panelKey] ?? .max, entry.row.sourcePage ?? .max)
            }
            if let entry = line.second {
                if names[entry.panelKey] == nil { names[entry.panelKey] = entry.panel }
                secondaryPages[entry.panelKey] = min(secondaryPages[entry.panelKey] ?? .max, entry.row.sourcePage ?? .max)
            }
            for filter in Filter.allCases where line.qualifies(filter) { totals[filter, default: 0] += 1 }
        }
        counts = totals
        panels = names.keys.sorted {
            if (primaryPages[$0] == nil) != (primaryPages[$1] == nil) { return primaryPages[$0] != nil }
            let a = primaryPages[$0] ?? secondaryPages[$0] ?? .max
            let b = primaryPages[$1] ?? secondaryPages[$1] ?? .max
            return a == b ? $0.localizedStandardCompare($1) == .orderedAscending : a < b
        }.compactMap { names[$0] }
        lines = rows.sorted {
            let a = $0.leading, b = $1.leading
            if a.panelKey != b.panelKey { return a.panelKey < b.panelKey }
            if a.titleKey != b.titleKey { return a.titleKey < b.titleKey }
            if a.row.date != b.row.date { return a.row.date > b.row.date }
            return (a.row.sourcePage ?? 0) < (b.row.sourcePage ?? 0)
        }
    }

    public func sections(query: String = "", filter: Filter = .all, panel: String? = nil) -> [Panel] {
        let terms = query.labKey.split(whereSeparator: \.isWhitespace).map(String.init)
        let key = panel?.labKey
        var groups = [String:[Line]]()
        for line in lines {
            if let key, line.first?.panelKey != key && line.second?.panelKey != key { continue }
            guard line.qualifies(filter) else { continue }
            guard terms.allSatisfy({ line.first?.matches($0) == true || line.second?.matches($0) == true }) else { continue }
            groups[key ?? line.leading.panelKey, default: []].append(line)
        }
        return panels.compactMap { title in
            let key = title.labKey
            guard let lines = groups[key] else { return nil }
            return Panel(id: key, title: title, lines: lines, outsideCount: lines.filter(\.outside).count)
        }
    }
}
