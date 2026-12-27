import Foundation

/// A draft. Identity, dates, units and reported limits need review before committing it.
public struct StructuredItem: Identifiable, Sendable {
    public let id: UUID
    public var kind: String
    public var title: String
    public var date: Date?
    public var value: Double?
    public var unit: String
    public var low: Double?
    public var high: Double?
    public var lab: LabInfo?
    public var lowerExclusive = false
    public var upperExclusive = false
    public var qualifier: String
    public var source: String
    public var notes: String
    /// The identity the file supplies, never an inferred household member.
    public var patient: String
    /// Never infer identity from the rendered name alone when the source also
    /// carries an identifier. Used only for grouping within this import.
    var patientKey: String?
    var anonymousGroup: Int?

    public init(id: UUID = UUID(), kind: String = "measurement", title: String, date: Date? = nil,
                value: Double? = nil, unit: String = "", low: Double? = nil, high: Double? = nil,
                qualifier: String = "", source: String = "", notes: String = "", patient: String = "") {
        self.id = id
        self.kind = kind
        self.title = title
        self.date = date
        self.value = value
        self.unit = unit
        self.low = low
        self.high = high
        self.qualifier = qualifier
        self.source = source
        self.notes = notes
        self.patient = patient
    }
}

public struct StructuredResult: Sendable {
    public var items: [StructuredItem]
    public var warnings: [String]
    /// Includes identities found on skipped resources and conflicting references.
    var patientConflict = false
    var excludeOriginal = false
    /// Identifies a recognized format inside a container. Never a filename.
    var sourceFormat: String?

    public init(items: [StructuredItem], warnings: [String] = []) {
        self.items = items
        self.warnings = warnings
    }
}

public enum StructuredImport {
    /// This is a blocking, local-file-only operation. Invoke on a worker task.
    /// No draft is saved, no archive is extracted to disk and no link in the file is fetched.
    public static func parse(url: URL) throws -> StructuredResult {
        try Task.checkCancellation()
        guard url.isFileURL, (url.host ?? "").isEmpty || url.host == "localhost" else {
            throw ImportIssue("Choose a local file.")
        }
        let ext = url.pathExtension.lowercased()
        let xml = ["xml", "ccda", "cda"].contains(ext)
        let wearable = StructuredWearableSource(fileExtension: ext)
        guard xml || wearable != nil || ["json", "csv", "tsv", "zip"].contains(ext) else {
            throw ImportIssue("Choose an Apple Health or smartwatch export, FIT, TCX, C-CDA, JSON, CSV or TSV file.")
        }
        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard info.isRegularFile == true, let size = info.fileSize, size > 0 else {
            throw ImportIssue("Choose a nonempty file.")
        }
        if xml {
            guard size <= 4 * 1024 * 1024 * 1024 else { throw ImportIssue("XML files must be at most 4 GiB.") }
            return try StructuredXML.read(url)
        }
        if ext == "zip" { return try StructuredHealthZIP.read(url, size: size) }
        let limit = wearable == nil ? textLimit : StructuredWearableSource.memberLimit
        let tooLarge = wearable == nil ? ImportIssue.textSize : StructuredWearableSource.tooLarge
        guard size <= limit else { throw tooLarge }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var data = Data()
        while let chunk = try handle.read(upToCount: 256 * 1024), !chunk.isEmpty {
            try Task.checkCancellation()
            guard data.count + chunk.count <= limit else { throw tooLarge }
            data.append(chunk)
        }
        if let wearable {
            let drafts = ImportDrafts(), reader = WearableImport(drafts)
            try wearable.read(data, into: reader)
            try reader.finish()
            var result = try drafts.result()
            result.sourceFormat = wearable.label
            return result
        }
        if ext == "json" {
            if let fitbit = try FitbitImport.readIfRecognized(data,filename:url.lastPathComponent) { return fitbit }
            if var result = try WearableImport.readJSONIfRecognized(data) {
                result.sourceFormat = result.sourceFormat ?? "Garmin Connect"
                return result
            }
            return try StructuredFHIR.read(data)
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw ImportIssue("Save the spreadsheet as a UTF-8 CSV and try again.")
        }
        if ext == "csv", let fitbit = try FitbitImport.readCSVIfRecognized(text, filename: url.lastPathComponent) {
            return fitbit
        }
        return try parseCSV(text)
    }

    public static func parseCSV(_ text: String) throws -> StructuredResult {
        try Task.checkCancellation()
        guard text.utf8.count <= textLimit else { throw ImportIssue.textSize }
        return try StructuredCSV.read(text)
    }

    private static let textLimit = 32 * 1024 * 1024
}

enum StructuredWearableSource: Hashable {
    case fit, tcx, daily, sleep

    init?(fileExtension: String) {
        switch fileExtension {
        case "fit": self = .fit
        case "tcx": self = .tcx
        default: return nil
        }
    }

    static let memberLimit = 64 * 1024 * 1024
    static let tooLarge = ImportIssue("Choose a FIT or TCX file no larger than 64 MiB.")
    var summary: Bool { self == .daily || self == .sleep }
    var label: String { summary ? "Garmin Connect" : self == .fit ? "FIT" : "TCX" }

    func read(_ data: Data, into reader: WearableImport) throws {
        try Task.checkCancellation()
        switch self {
        case .fit: try reader.readFIT(data)
        case .tcx: try reader.readTCX(data)
        case .daily, .sleep: try reader.readGarminSummary(data, sleep: self == .sleep)
        }
    }
}

struct ImportIssue: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
    static let textSize = Self("CSV and JSON files must be at most 32 MiB.")
    static let limit = Self("This file exceeds the review limit. Split it into smaller exports.")
    static let xml = Self("Unsupported or malformed XML. Choose an unzipped Apple Health or C-CDA file.")
}

/// Bounds data returned to the review UI, including repeated fields originating in a single reference.
final class ImportDrafts {
    static let maxItems = 150_000
    private(set) var items: [StructuredItem] = []
    private var warnings: [String] = []
    private var counts: [String: Int] = [:]
    private var bytes = 0
    private var firstPatient: String?
    private var mixed = false
    private var unnamed = false
    private var patientConflict = false
    private var excludeOriginal = false

    func warn(_ message: String) {
        if !warnings.contains(message) { warnings.append(message) }
    }

    func count(_ reason: String) { counts[reason, default: 0] += 1 }

    func flagPatientConflict() { patientConflict = true }
    func disallowOriginal() { excludeOriginal = true }

    func annotate(_ index: Int, with line: String) throws {
        bytes += line.utf8.count + 1
        guard bytes <= 96 * 1024 * 1024, items.indices.contains(index),
              items[index].notes.utf8.count + line.utf8.count < 131_072 else { throw ImportIssue.limit }
        items[index].notes = ImportField.joined([items[index].notes, line])
    }

    func add(_ item: StructuredItem) throws {
        if items.count & 255 == 0 { try Task.checkCancellation() }
        guard items.count < Self.maxItems, item.title.utf8.count <= 4096,
              item.source.utf8.count <= 2048, item.patient.utf8.count <= 2048,
              item.unit.utf8.count <= 512, item.notes.utf8.count <= 131_072 else {
            throw ImportIssue.limit
        }
        bytes += item.title.utf8.count + item.source.utf8.count + item.patient.utf8.count
        bytes += item.unit.utf8.count + item.notes.utf8.count
        guard bytes <= 96 * 1024 * 1024 else { throw ImportIssue.limit }
        guard !item.title.isEmpty else { count("Skipped entries without a name"); return }
        if item.kind == "measurement" && item.value.map(Reading.isSupportedNumber) != true {
            count("Skipped measurements outside the supported numeric range")
            return
        }
        if item.kind == "measurement" && item.unit.isEmpty { count("Measurements without a unit") }
        if item.date == nil { count("Entries with a missing or unreadable date") }
        if item.patient.isEmpty { unnamed = true }
        if let firstPatient { mixed = mixed || firstPatient != item.patient }
        else { firstPatient = item.patient }
        items.append(item)
    }

    func result() throws -> StructuredResult {
        try Task.checkCancellation()
        var notices: [String] = []
        if mixed { notices.append("Multiple patient labels found. Review one person at a time.") }
        if unnamed { notices.append("Some entries have no patient name. Confirm who they belong to.") }
        if items.isEmpty { notices.append("No supported entries were found.") }
        notices += warnings
        notices += counts.keys.sorted().map { "\($0) (\(counts[$0, default: 0]))." }
        var result = StructuredResult(items: items, warnings: notices)
        result.patientConflict = patientConflict || mixed
        result.excludeOriginal = excludeOriginal
        return result
    }
}

enum ImportField {
    static func trimmed(_ raw: String?) -> String {
        raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    static func joined(_ parts: [String], with separator: String = "\n") -> String {
        parts.filter { !$0.isEmpty }.joined(separator: separator)
    }

    static func labeled(_ label: String, _ value: String) -> String {
        value.isEmpty ? "" : label + " " + value
    }

    /// Reject NaN, infinity, hexadecimal, locale-dependent grouping and overflow.
    static func number(_ raw: String) -> Double? {
        guard !raw.isEmpty, raw.utf8.count <= 96,
              raw.utf8.allSatisfy({ (48...57).contains($0) || [43, 45, 46, 69, 101].contains($0) }),
              let value = Double(raw), Reading.isSupportedNumber(value) else { return nil }
        if value == 0 && raw.utf8.prefix(while: { $0 != 101 && $0 != 69 }).contains(where: { (49...57).contains($0) }) {
            return nil
        }
        return value
    }

    static func qualifier(_ raw: String) -> String? {
        switch raw {
        case "", "=": return ""
        case "≥", ">=": return ">="
        case "≤", "<=": return "<="
        case ">", "<": return raw
        default: return nil
        }
    }

    private static let datePattern = try! NSRegularExpression(
        pattern: #"^(\d{4})-(\d{2})-(\d{2})(?:[T ](\d{2}):(\d{2})(?::(\d{2})(?:\.(\d{1,9}))?)?(?: ?(Z|[+-]\d{2}:?\d{2}))?)?$"#
    )
    private static let cdaPattern = try! NSRegularExpression(
        pattern: #"^(\d{4})(\d{2})(\d{2})(?:(\d{2})(\d{2})(?:(\d{2})(?:\.(\d{1,9}))?)?([+-]\d{4})?)?$"#
    )

    /// Preserve actual instants. Date-only input uses noon in the current time zone.
    /// Incomplete or invalid dates stay unknown, including FHIR year-only values.
    static func date(_ raw: String, cda: Bool = false) -> Date? {
        guard !raw.isEmpty, raw.utf8.count <= 48 else { return nil }
        let pattern = cda ? cdaPattern : datePattern
        let text = raw as NSString
        guard let match = pattern.firstMatch(in: raw, range: NSRange(location: 0, length: text.length)) else {
            return nil
        }
        func field(_ i: Int) -> String {
            let r = match.range(at: i)
            return r.location == NSNotFound ? "" : text.substring(with: r)
        }
        guard let year = Int(field(1)), let month = Int(field(2)), let day = Int(field(3)), year > 0 else {
            return nil
        }
        let hour = Int(field(4)) ?? 12, minute = Int(field(5)) ?? 0, second = Int(field(6)) ?? 0
        var cal = Calendar(identifier: .gregorian)
        let zone = field(8).replacingOccurrences(of: ":", with: "")
        if !zone.isEmpty {
            var seconds = 0
            if zone != "Z" {
                guard let h = Int(zone.dropFirst().prefix(2)), let m = Int(zone.suffix(2)),
                      h <= 14, m < 60, h != 14 || m == 0 else { return nil }
                seconds = (h * 3600 + m * 60) * (zone.first == "-" ? -1 : 1)
            }
            guard let tz = TimeZone(secondsFromGMT: seconds) else { return nil }
            cal.timeZone = tz
        }
        let components = DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second)
        guard components.isValidDate(in: cal), let result = cal.date(from: components) else { return nil }
        return result.addingTimeInterval(Double("0." + field(7)) ?? 0)
    }

    static func dateNote(_ raw: String, parsed date: Date?) -> String {
        date == nil ? labeled("Date in file", raw) : ""
    }
}
