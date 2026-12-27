import Foundation
import CryptoKit

public extension String {
    var trim: String {
        if first?.isWhitespace != true && last?.isWhitespace != true { return self }
        return trimmingCharacters(in: .whitespacesAndNewlines)
    }
    var keyForm: String {
        let value = trim
        if value.utf8.allSatisfy({ $0 < 128 }) { return value.lowercased() }
        return value.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }
    func or(_ fallback: String) -> String { trim.isEmpty ? fallback : self }
}

public enum Day {
    public static func key(_ date: Date) -> String {
        let components = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", components.year ?? 0, components.month ?? 0, components.day ?? 0)
    }
    public static func date(_ key: String) -> Date? {
        guard key.utf8.count == 10, key.utf8.allSatisfy({ $0 == 45 || (48...57).contains($0) }) else { return nil }
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, (1...9999).contains(parts[0]), (1...12).contains(parts[1]), (1...31).contains(parts[2]) else { return nil }
        let calendar = Calendar(identifier: .gregorian)
        guard let value = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12)),
              self.key(value) == key else { return nil }
        return value
    }
    public static func time(_ minutes: Int, on day: Date) -> Date {
        Calendar.current.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: day) ?? day
    }
}

public struct Person: Codable, Identifiable, Hashable, Sendable {
    public var id = UUID()
    public var name: String
    public var relationship: String
    public var birth: String?
    public var bloodType = ""
    public var emergencyName = ""
    public var emergencyPhone = ""
    public var doctor = ""
    public var doctorPhone = ""
    public var notes = ""
    public var color: Int
    public var photo: Data?
    public var pins: [MetricKey] = []
    public var archived = false
    public init(_ name: String = "", relationship: String = "Me", color: Int = 0) {
        self.name = name
        self.relationship = relationship
        self.color = color
    }
    public var firstName: String { name.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? name }
    public var initials: String {
        let parts = name.split(whereSeparator: \.isWhitespace)
        return [parts.first, parts.count > 1 ? parts.last : nil].compactMap { $0?.first }.map(String.init).joined().uppercased()
    }
    public var birthDate: Date? { birth.flatMap(Day.date) }
    public var age: String? {
        guard let birthDate else { return nil }
        let age = Calendar.current.dateComponents([.year, .month], from: Calendar.current.startOfDay(for: birthDate), to: .now)
        guard let years = age.year, years >= 0 else { return nil }
        return years == 0 ? "\(age.month ?? 0) mo" : "\(years) yr"
    }
}

public enum Kind: String, CaseIterable, Codable, Sendable, Identifiable {
    case measurement, labText, document, visit, appointment, reminder, medication, allergy, condition
    case immunization, procedure, symptom, note, insurance, provider, familyHistory, dental, vision, expense, device
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .measurement: "Measurement"
        case .labText: "Text lab result"
        case .document: "Document"
        case .visit: "Visit"
        case .appointment: "Appointment"
        case .reminder: "Task"
        case .medication: "Medication"
        case .allergy: "Allergy"
        case .condition: "Condition"
        case .immunization: "Immunization"
        case .procedure: "Procedure"
        case .symptom: "Symptom"
        case .note: "Note"
        case .insurance: "Insurance"
        case .provider: "Care provider"
        case .familyHistory: "Family history"
        case .dental: "Dental"
        case .vision: "Vision"
        case .expense: "Expense"
        case .device: "Medical device"
        }
    }
    public var plural: String {
        switch self {
        case .allergy: "Allergies"
        case .familyHistory, .dental, .insurance, .vision: label
        default: label + "s"
        }
    }
    public var symbol: String {
        switch self {
        case .measurement: "waveform.path.ecg"
        case .labText: "testtube.2"
        case .document: "doc.text.fill"
        case .visit: "stethoscope"
        case .appointment: "calendar"
        case .reminder: "checklist"
        case .medication: "pills.fill"
        case .allergy: "exclamationmark.triangle.fill"
        case .condition: "cross.case.fill"
        case .immunization: "syringe.fill"
        case .procedure: "bandage.fill"
        case .symptom: "thermometer.medium"
        case .note: "note.text"
        case .insurance: "creditcard.fill"
        case .provider: "person.crop.rectangle.fill"
        case .familyHistory: "person.2.fill"
        case .dental: "mouth.fill"
        case .vision: "eye.fill"
        case .expense: "dollarsign.circle.fill"
        case .device: "applewatch"
        }
    }
    public var isPlanned: Bool { self == .appointment || self == .reminder }
    public var isOngoing: Bool { [.condition, .allergy, .medication, .insurance, .device, .provider].contains(self) }
    public var timeOptional: Bool { self == .symptom || self == .visit || self == .note }
    public var hasTime: Bool { isPlanned || self == .symptom || self == .measurement || self == .labText || self == .visit || self == .note }
    public static let health: [Kind] = [.allergy, .condition, .immunization, .procedure, .visit, .provider, .insurance, .familyHistory, .device, .dental, .vision, .expense, .symptom, .note]
}

public struct Document: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var filename: String
    public var digest: String
    public var size: Int
    public var pageCount: Int
    public var pages: [String]
    public var usedOCR: Bool
    /// One-based pages whose searchable transcript was reviewed and saved by a person.
    public var correctedPages: [Int]?
    public var study: StudyInfo?
    public var thumbnail: Data?
    public var warnings: [String]
    public init(id: UUID = UUID(), filename: String, data: Data, pageCount: Int = 1, pages: [String] = [], usedOCR: Bool = false, thumbnail: Data? = nil, warnings: [String] = []) {
        self.init(id:id,filename:filename,digest:Self.hash(data),size:data.count,pageCount:pageCount,pages:pages,usedOCR:usedOCR,thumbnail:thumbnail,warnings:warnings)
    }
    init(id: UUID = UUID(), filename:String,digest:String,size:Int,pageCount:Int,pages:[String],usedOCR:Bool,thumbnail:Data?,warnings:[String]) {
        self.id = id
        self.filename = filename
        self.digest = digest
        self.size = size
        self.pageCount = pageCount
        self.pages = pages
        self.usedOCR = usedOCR
        self.thumbnail = thumbnail
        self.warnings = warnings
    }
    public static func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    public var isMarkdown: Bool { ["md","markdown","mdown","mdx"].contains(fileExtension) }
    public var fileExtension: String { (filename as NSString).pathExtension.lowercased() }
    public var sizeLabel: String { ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file) }
    public var summary: String {
        if let study { return "DICOM  ·  \(study.count) slices  ·  \(sizeLabel)" }
        return [fileExtension.uppercased(), sizeLabel, pageCount > 1 ? "\(pageCount) pages" : "", usedOCR ? "OCR" : ""].filter { !$0.isEmpty }.joined(separator: "  ·  ")
    }
}

/// A lab result also needs a matching panel, calculation and method. The
/// optional fields keep previously saved measurement pins readable.
public struct MetricKey: Codable, Hashable, Sendable {
    public var title: String
    public var unit: String
    public var source: String
    public struct LabContext: Codable, Hashable, Sendable {
        public let panel:String
        public let method:String
        public let calculated:Bool
    }
    public var lab:LabContext?
    /// Without a recorded source, only readings linked to the same original
    /// can be treated as one series. This identifier is never a display name.
    public private(set) var documentID:UUID?
    public init(_ title: String, _ unit: String, _ source: String, panel:String? = nil, method:String? = nil,
                calculated:Bool = false, documentID:UUID? = nil) {
        self.title = title.keyForm
        self.unit = unit.trim
        self.source = source.keyForm
        self.documentID = self.source.isEmpty ? documentID : nil
        if let panel {
            lab = LabContext(panel:panel.keyForm,method:method?.keyForm ?? "",calculated:calculated)
        }
    }
    var beforeDocumentScope:Self {
        var key = self
        key.documentID = nil
        return key
    }
    var legacy:Self {
        var key = beforeDocumentScope
        key.lab = nil
        return key
    }
}

/// Reconcile only against the rows that remain in a person's copy. Older
/// pins can lack a panel or document, but scoped pins never fall back to a
/// different document. Only a surviving, explicitly detached row can move one.
struct RetainedMeasurementPins {
    private var missing = [UUID:Set<MetricKey>]()
    private var replacements = [UUID:[MetricKey:MetricKey]]()

    init(_ people:[Person]) {
        for person in people where !person.pins.isEmpty { missing[person.id] = Set(person.pins) }
    }

    mutating func keep(_ row:Record, detachedFrom prior:MetricKey?) {
        let owner = row.personID
        guard missing[owner]?.isEmpty == false, let key = row.metric else { return }
        missing[owner]?.remove(key)
        if key.documentID != nil { missing[owner]?.remove(key.beforeDocumentScope) }
        if key.lab != nil { missing[owner]?.remove(key.legacy) }
        if let prior, prior.documentID != nil, missing[owner]?.remove(prior) != nil {
            replacements[owner,default:[:]][prior] = key
        }
    }

    func apply(to people:inout [Person]) {
        for i in people.indices {
            let owner = people[i].id
            guard let absent = missing[owner] else { continue }
            var seen = Set<MetricKey>()
            let retained = people[i].pins.compactMap { key -> MetricKey? in
                guard !absent.contains(key) else { return nil }
                let resolved = replacements[owner]?[key] ?? key
                return seen.insert(resolved).inserted ? resolved : nil
            }
            people[i].pins = retained
        }
    }
}

public enum RangeStatus: String, Codable, Sendable {
    case below = "Below range", above = "Above range", inside = "In range", unknown = "No range", qualified = "Qualified value"
    public var flagged: Bool { self == .above || self == .below }
}

public struct Reading: Codable, Hashable, Sendable {
    public var value: Double
    public var unit: String
    public var low: Double?
    public var high: Double?
    public var qualifier: String
    // Omitted in earlier libraries and for inclusive limits.
    public var lowerExclusive:Bool?
    public var upperExclusive:Bool?
    public init(_ value: Double, _ unit: String, low: Double? = nil, high: Double? = nil, qualifier: String = "",
                lowerExclusive:Bool = false,upperExclusive:Bool = false) {
        self.lowerExclusive = lowerExclusive && low != nil ? true : nil
        self.upperExclusive = upperExclusive && high != nil ? true : nil
        self.value = value
        self.unit = unit
        self.low = low
        self.high = high
        self.qualifier = qualifier
    }
    /// Leave ample headroom for differences, means, chart scales and axis tick calculations.
    public static func isSupportedNumber(_ value: Double) -> Bool {
        value == 0 || (value.isFinite && (1e-100...1e100).contains(abs(value)))
    }
    public var number: String { qualifier + value.display }
    public var formatted: String { (number + " " + unit).trim }
    public var rangeText: String? {
        switch (low, high) {
        case let (.some(a),.some(b)):
            if lowerExclusive == true || upperExclusive == true {
                return (lowerExclusive == true ? ">" : "≥") + a.display + " to " + (upperExclusive == true ? "<" : "≤") + b.display
            }
            return "\(a.display)–\(b.display)"
        case let (.some(a),nil): return (lowerExclusive == true ? "> ":"≥ ") + a.display
        case let (nil,.some(b)): return (upperExclusive == true ? "< ":"≤ ") + b.display
        default: return nil
        }
    }
    public var status: RangeStatus {
        if !qualifier.isEmpty { return .qualified }
        if let low,value < low || (lowerExclusive == true && value == low) { return .below }
        if let high,value > high || (upperExclusive == true && value == high) { return .above }
        return (low == nil && high == nil) ? .unknown : .inside
    }
}

public extension Double {
    var display: String {
        if self == 0 { return "0" }
        if abs(self) < 0.000001 || abs(self) > 1e12 { return String(self) }
        return formatted(.number.grouping(.never).precision(.significantDigits(1...12)))
    }
}

public enum Recurrence: String, CaseIterable, Codable, Sendable {
    case never = "Never", daily = "Daily", weekly = "Weekly", monthly = "Monthly", quarterly = "Every 3 months", yearly = "Yearly"
    public func next(after date: Date) -> Date? {
        let cal = Calendar.current
        switch self {
        case .never: return nil
        case .daily: return cal.date(byAdding: .day, value: 1, to: date)
        case .weekly: return cal.date(byAdding: .day, value: 7, to: date)
        case .monthly, .quarterly: return cal.date(byAdding: .month, value: self == .monthly ? 1 : 3, to: date)
        case .yearly: return cal.date(byAdding: .year, value: 1, to: date)
        }
    }
}

public enum DoseState: String, Codable, Sendable { case taken = "Taken", skipped = "Skipped" }
public struct DoseLog: Codable, Hashable, Sendable, Identifiable {
    public var day: String
    public var minute: Int
    public var status: DoseState
    public var timestamp: Date
    public var id: String { "\(day)@\(minute)" }
    public init(day: String, minute: Int, status: DoseState, timestamp: Date = .now) {
        self.day = day; self.minute = minute; self.status = status; self.timestamp = timestamp
    }
}

public struct Record: Codable, Identifiable, Hashable, Sendable {
    // An entry is shared by the timeline, search, chart series and per-kind index.
    // Copy-on-write keeps those references small without leaking draft mutations.
    private final class Storage: Codable, @unchecked Sendable {
        var id: UUID
        var personID: UUID
        var kind: Kind
        var title: String
        var date: Date
        var detail: String?
        var notes: String?
        var source: String?
        var tags: [String]?
        var reading: Reading?
        var lab: LabInfo?
        var dateOnly: Bool?
        var document: Document?
        var sourceID: UUID?
        var sourcePage: Int?
        var recurrence: Recurrence?
        var nextID: UUID?
        var doseTimes: [Int]?
        var doseLog: [DoseLog]?
        var completed: Date?
        var deleted: Date?
        var updated: Date

        init(kind: Kind, title: String, person: UUID, date: Date) {
            id = UUID(); personID = person; self.kind = kind; self.date = date
            self.title = title; updated = .now
        }
        init(copy other: Storage) {
            id = other.id
            personID = other.personID
            kind = other.kind
            title = other.title
            date = other.date
            detail = other.detail
            notes = other.notes
            source = other.source
            tags = other.tags
            reading = other.reading
            lab = other.lab
            dateOnly = other.dateOnly
            document = other.document
            sourceID = other.sourceID
            sourcePage = other.sourcePage
            recurrence = other.recurrence
            nextID = other.nextID
            doseTimes = other.doseTimes
            doseLog = other.doseLog
            completed = other.completed
            deleted = other.deleted
            updated = other.updated
        }
    }
    private var storage: Storage
    private mutating func ensureWritable() {
        if !isKnownUniquelyReferenced(&storage) { storage = Storage(copy: storage) }
    }
    public init(from decoder: Decoder) throws { storage = try Storage(from: decoder) }
    public func encode(to encoder: Encoder) throws { try storage.encode(to: encoder) }
    public static func == (a: Record, b: Record) -> Bool {
        if a.storage === b.storage { return true }
        if a.id != b.id { return false }
        if a.personID != b.personID { return false }
        if a.kind != b.kind { return false }
        if a.title != b.title { return false }
        if a.date != b.date { return false }
        if a.detail != b.detail { return false }
        if a.notes != b.notes { return false }
        if a.source != b.source { return false }
        if a.tags != b.tags { return false }
        if a.reading != b.reading || a.lab != b.lab || a.dateOnly != b.dateOnly { return false }
        if a.document != b.document { return false }
        if a.sourceID != b.sourceID { return false }
        if a.sourcePage != b.sourcePage { return false }
        if a.recurrence != b.recurrence { return false }
        if a.nextID != b.nextID { return false }
        if a.doseTimes != b.doseTimes { return false }
        if a.doseLog != b.doseLog { return false }
        if a.completed != b.completed { return false }
        if a.deleted != b.deleted { return false }
        if a.updated != b.updated { return false }
        return true
    }
    public func hash(into hasher: inout Hasher) { hasher.combine(id) }

    public var id: UUID {
        get { storage.id }
        set { ensureWritable(); storage.id = newValue }
    }
    public var personID: UUID {
        get { storage.personID }
        set { ensureWritable(); storage.personID = newValue }
    }
    public var kind: Kind {
        get { storage.kind }
        set { ensureWritable(); storage.kind = newValue }
    }
    public var title: String {
        get { storage.title }
        set { ensureWritable(); storage.title = newValue }
    }
    public var date: Date {
        get { storage.date }
        set { ensureWritable(); storage.date = newValue }
    }
    public var detail: String? {
        get { storage.detail }
        set { ensureWritable(); storage.detail = newValue }
    }
    public var notes: String? {
        get { storage.notes }
        set { ensureWritable(); storage.notes = newValue }
    }
    public var source: String? {
        get { storage.source }
        set { ensureWritable(); storage.source = newValue }
    }
    public var tags: [String]? {
        get { storage.tags }
        set { ensureWritable(); storage.tags = newValue }
    }
    public var reading: Reading? {
        get { storage.reading }
        set { ensureWritable(); storage.reading = newValue }
    }
    /// A historical note or encounter may have a calendar date with no clock time.
    /// Missing on older records leaves their existing timestamps visible.
    public var dateOnly: Bool {
        get { storage.dateOnly == true }
        set { ensureWritable(); storage.dateOnly = newValue ? true : nil }
    }
    public var displaysTime: Bool { kind.hasTime && (!kind.timeOptional || !dateOnly) }
    public var lab: LabInfo? {
        get { storage.lab }
        set { ensureWritable(); storage.lab = newValue }
    }
    public var document: Document? {
        get { storage.document }
        set { ensureWritable(); storage.document = newValue }
    }
    public var sourceID: UUID? {
        get { storage.sourceID }
        set { ensureWritable(); storage.sourceID = newValue }
    }
    public var sourcePage: Int? {
        get { storage.sourcePage }
        set { ensureWritable(); storage.sourcePage = newValue }
    }
    public var recurrence: Recurrence? {
        get { storage.recurrence }
        set { ensureWritable(); storage.recurrence = newValue }
    }
    public var nextID: UUID? {
        get { storage.nextID }
        set { ensureWritable(); storage.nextID = newValue }
    }
    public var doseTimes: [Int]? {
        get { storage.doseTimes }
        set { ensureWritable(); storage.doseTimes = newValue }
    }
    public var doseLog: [DoseLog]? {
        get { storage.doseLog }
        set { ensureWritable(); storage.doseLog = newValue }
    }
    public var completed: Date? {
        get { storage.completed }
        set { ensureWritable(); storage.completed = newValue }
    }
    public var deleted: Date? {
        get { storage.deleted }
        set { ensureWritable(); storage.deleted = newValue }
    }
    public var updated: Date {
        get { storage.updated }
        set { ensureWritable(); storage.updated = newValue }
    }
    public init(_ kind: Kind, _ title: String = "", person: UUID, date: Date = .now, detail: String? = nil, source: String? = nil, notes: String? = nil, reading: Reading? = nil) {
        storage = Storage(kind:kind,title:title,person:person,date:date)
        storage.detail = detail; storage.source = source; storage.notes = notes; storage.reading = reading
    }
    public var metric: MetricKey? {
        guard let reading, kind == .measurement else { return nil }
        return MetricKey(title,reading.unit,source ?? "",panel:lab?.panel,method:lab?.method,
                         calculated:lab?.calculated == true,documentID:sourceID)
    }
    public var isOpen: Bool { completed == nil && deleted == nil }
    public var summary: String {
        let parts: [String?] = [reading?.label(for:title), detail, source]
        let value = parts.compactMap { $0?.trim }.filter { !$0.isEmpty }.joined(separator: "  ·  ")
        return value.or(document?.summary ?? notes?.split(separator: "\n").first.map(String.init) ?? kind.label)
    }
    public var statusText: String? {
        if kind.isPlanned { return completed == nil ? nil : "Completed" }
        if kind.isOngoing { return completed == nil ? "Active" : "Inactive" }
        return nil
    }
    public func dose(on day: Date, minute: Int) -> DoseLog? {
        let key = Day.key(day)
        return doseLog?.first(where: { $0.day == key && $0.minute == minute })
    }
    public mutating func setDose(on day: Date, minute: Int, state: DoseState?) {
        let key = Day.key(day)
        var logs = doseLog ?? []
        logs.removeAll { $0.day == key && $0.minute == minute }
        if let state { logs.append(DoseLog(day: key, minute: minute, status: state)) }
        doseLog = logs
    }
}

public enum LibraryError: LocalizedError {
    case unsupported, corrupt, missing, link, invalid(String), tooLarge, duplicate, stale
    public var errorDescription: String? {
        switch self {
        case .unsupported: "This library needs a different version of Mendgrove."
        case .corrupt: "The library could not be read. Try another backup."
        case .missing: "An original file is missing or doesn’t match the library."
        case .link: "The source must be a document for the same person."
        case .invalid(let reason): reason
        case .tooLarge: "This import is too large. Try a smaller batch."
        case .duplicate: "This file is already in this person’s documents."
        case .stale: "The library changed. Open the record again to continue."
        }
    }
}

public struct Library: Codable, Sendable {
    public var version = 1
    public var people: [Person]
    public var records: [Record]
    public init(people: [Person], records: [Record] = []) { self.people = people; self.records = records }
    public var attachmentIDs: Set<UUID> { Set(records.compactMap { $0.document?.id }) }
    public var active: [Person] { people.filter { !$0.archived } }
    public func person(_ id: UUID) -> Person? { people.first { $0.id == id } }
    public func record(_ id: UUID?) -> Record? { id.flatMap { key in records.first { $0.id == key } } }
    public func validate() throws {
        guard version == 1 else { throw LibraryError.unsupported }
        let ids = Set(people.map(\.id))
        guard !active.isEmpty, people.count == ids.count,
              people.allSatisfy({ !$0.name.trim.isEmpty && (0...100).contains($0.color) && ($0.birth == nil || $0.birthDate != nil) }) else { throw LibraryError.corrupt }
        var files = Set<UUID>()
        var documents = [UUID: (owner:UUID, pages:Int)]()
        var parents = [UUID:UUID]()
        var seen = Set<UUID>()
        for r in records {
            guard ids.contains(r.personID), seen.insert(r.id).inserted, !r.title.trim.isEmpty,
                  (r.kind == .measurement) == (r.reading != nil), (r.kind == .document) == (r.document != nil),
                  r.date.timeIntervalSinceReferenceDate.isFinite,
                  abs(r.date.timeIntervalSinceReferenceDate) < 253_000_000_000 else { throw LibraryError.corrupt }
            if let times = r.doseTimes {
                guard r.kind == .medication, times.allSatisfy({ (0..<1440).contains($0) }), Set(times).count == times.count else { throw LibraryError.corrupt }
            }
            if let doses = r.doseLog {
                guard r.kind == .medication, Set(doses.map(\.id)).count == doses.count,
                      doses.allSatisfy({ (0..<1440).contains($0.minute) && Day.date($0.day) != nil && $0.timestamp.timeIntervalSinceReferenceDate.isFinite }) else { throw LibraryError.corrupt }
            }
            if let lab = r.lab {
                guard r.kind == .measurement || r.kind == .labText, !lab.panel.trim.isEmpty else { throw LibraryError.corrupt }
            }
            if let value = r.reading {
                guard Reading.isSupportedNumber(value.value), value.low.map(Reading.isSupportedNumber) != false, value.high.map(Reading.isSupportedNumber) != false,
                      value.low ?? -.infinity <= value.high ?? .infinity,
                      (value.lowerExclusive != true || value.low != nil),
                      (value.upperExclusive != true || value.high != nil),
                      (value.low != value.high || (value.lowerExclusive != true && value.upperExclusive != true)) else { throw LibraryError.invalid("Check the measurement and its reference limits.") }
            }
            if let doc = r.document {
                guard files.insert(doc.id).inserted, doc.pageCount >= 0, doc.pageCount < 10_000_000, doc.size >= 0,
                      doc.filename == (doc.filename as NSString).lastPathComponent, !["", ".", ".."].contains(doc.filename) else { throw LibraryError.corrupt }
                if let study = doc.study {
                    try study.validate()
                    guard doc.pageCount == study.count,doc.fileExtension == "zip", doc.size <= StudyArchive.maximumBytes else { throw LibraryError.corrupt }
                }
                if let edits = doc.correctedPages {
                    guard edits.allSatisfy({ $0 > 0 && $0 <= doc.pages.count }), Set(edits).count == edits.count else { throw LibraryError.corrupt }
                }
                if let parent = r.sourceID { parents[r.id] = parent }
                documents[r.id] = (r.personID, max(1,doc.pageCount))
            }
        }
        var resolved = Set<UUID>()
        for root in parents.keys where !resolved.contains(root) {
            var pending = Set<UUID>()
            var current = root
            while let next = parents[current], !resolved.contains(current) {
                guard pending.insert(current).inserted else { throw LibraryError.link }
                current = next
            }
            resolved.formUnion(pending)
        }
        for r in records {
            if let id = r.sourceID {
                guard id != r.id, let source = documents[id], source.owner == r.personID,
                      r.sourcePage.map({ (1...source.pages).contains($0) }) != false else { throw LibraryError.link }
            } else if r.sourcePage != nil { throw LibraryError.link }
        }
    }
    public mutating func upsert(_ record: Record) {
        var record = record
        record.updated = .now
        if let index = records.firstIndex(where: { $0.id == record.id }) { records[index] = record }
        else { records.append(record) }
    }
    public mutating func setCompleted(_ id: UUID, done: Bool, at date: Date = .now) throws {
        guard var row = record(id), row.deleted == nil else { throw LibraryError.stale }
        guard (row.completed != nil) != done else { return }
        row.completed = done ? date : nil
        if done, row.kind.isPlanned, let nextDate = row.recurrence?.next(after: row.date),
           row.nextID.flatMap({ record($0) }) == nil {
            var next = row
            next.id = UUID(); next.date = nextDate; next.completed = nil; next.nextID = nil
            row.nextID = next.id
            upsert(next)
        }
        upsert(row)
    }
    /// Deleting source files never cascades to the measurements a user confirmed.
    public mutating func purge(_ ids: Set<UUID>) {
        let removed = records.filter { $0.deleted != nil && ids.contains($0.id) }
        guard !removed.isEmpty else { return }
        let trash = Set(removed.map(\.id))
        let affected = Set(removed.filter { $0.kind == .document || $0.kind == .measurement }.map(\.personID))
        var pins = RetainedMeasurementPins(people.filter { affected.contains($0.id) })
        records.removeAll { trash.contains($0.id) }
        for i in records.indices {
            var previous:MetricKey?
            if let file = records[i].sourceID, trash.contains(file) {
                previous = records[i].metric
                records[i].sourceID = nil
                records[i].sourcePage = nil
            }
            if let next = records[i].nextID, trash.contains(next) { records[i].nextID = nil }
            pins.keep(records[i],detachedFrom:previous)
        }
        pins.apply(to:&people)
    }
}
