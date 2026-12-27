import Foundation

/// Decimal parsing shared by manual entry and review. Empty bounds stay absent.
public struct ReadingDraft: Hashable, Sendable {
    public var value: String
    public var low: String
    public var high: String
    public var unit: String
    public var qualifier: String
    public init(_ reading: Reading? = nil) {
        func stringify(_ value: Double?) -> String {
            guard let value, value.isFinite else { return "" }
            var exact = String(value)
            if exact.hasSuffix(".0") { exact = String(exact.dropLast(2)) }
            return exact
        }
        value = stringify(reading?.value)
        low = (reading?.lowerExclusive == true ? ">":"") + stringify(reading?.low)
        high = (reading?.upperExclusive == true ? "<":"") + stringify(reading?.high)
        unit = reading?.unit ?? ""
        qualifier = reading?.qualifier ?? ""
    }
    public func result(locale: Locale = .current) throws -> Reading {
        func number(_ text: String, _ name: String) throws -> Double {
            var s = text.trim.replacingOccurrences(of: "−", with: "-")
            if locale.decimalSeparator == "," && !s.contains(".") { s = s.replacingOccurrences(of: ",", with: ".") }
            guard let v = ImportField.number(s), Reading.isSupportedNumber(v) else {
                throw LibraryError.invalid("Enter a valid \(name) without thousands separators.")
            }
            return v
        }
        let result = try number(value, "result")
        func limit(_ part:String,lower:Bool) throws -> (Double?,Bool) {
            let text = part.trim
            guard !text.isEmpty else { return (nil,false) }
            let signs = lower ? [">=","≥",">"] : ["<=","≤","<"]
            let sign = signs.first { text.hasPrefix($0) } ?? ""
            return (try number(String(text.dropFirst(sign.count)),lower ? "lower limit":"upper limit"),sign == ">" || sign == "<")
        }
        let (lower,strictLow) = try limit(low,lower:true)
        let (upper,strictHigh) = try limit(high,lower:false)
        if let lower, let upper, lower > upper || (lower == upper && (strictLow || strictHigh)) {
            throw LibraryError.invalid("The reference limits must leave room for a result.")
        }
        return Reading(result, unit.trim,low:lower,high:upper,qualifier:qualifier,lowerExclusive:strictLow,upperExclusive:strictHigh)
    }
}

public struct SuggestedReading: Identifiable, Sendable {
    public let id: UUID
    public var title: String
    public var form: ReadingDraft
    public let page: Int
    public let line: String
    public var selected: Bool
    public var existing: Bool
    public init(candidate: ScanCandidate, linked: [Record] = []) {
        self.init(candidate:candidate,index:LinkedReadings(rows:linked))
    }
    public init(candidate:ScanCandidate, index:LinkedReadings) {
        id = candidate.id
        title = candidate.title
        let value = Reading(candidate.value, candidate.unit, low: candidate.low, high: candidate.high, qualifier: candidate.qualifier,
                            lowerExclusive:candidate.lowerExclusive, upperExclusive:candidate.upperExclusive)
        form = ReadingDraft(value)
        page = candidate.page
        line = candidate.line
        selected = false
        existing = index.contains(candidate)
    }
    public func record(for source: Record) throws -> Record {
        guard source.document != nil, !title.trim.isEmpty else { throw LibraryError.invalid("Check the source and give each result a name.") }
        var row = try Record(.measurement, title.trim, person:source.personID, date:source.date, source:source.source, reading:form.result())
        if source.detail == "Lab report" { row.lab = LabInfo(source.title) }
        row.sourceID = source.id; row.sourcePage = page
        return row
    }
}

public struct FileBatch: Sendable {
    public var records: [Record]
    public var contents: [UUID:Data]
    public init() { records = []; contents = [:] }
    mutating func add(_ file: Record, bytes: Data, readings: [SuggestedReading]) throws {
        guard let doc = file.document, file.kind == .document, !file.title.trim.isEmpty, !bytes.isEmpty else {
            throw LibraryError.invalid("Give each document a title and choose a nonempty file.")
        }
        guard contents[doc.id] == nil else { throw LibraryError.duplicate }
        let linked = try readings.filter(\.selected).map { try $0.record(for:file) }
        contents[doc.id] = bytes
        records.append(file)
        records.append(contentsOf: linked)
    }
}

public enum Measurements {
    public static let templates: [(name: String, unit: String)] = [
        ("Weight", "lb"), ("Height", "in"), ("Resting heart rate", "bpm"), ("Heart rate", "bpm"),
        ("Systolic blood pressure", "mmHg"), ("Diastolic blood pressure", "mmHg"), ("Blood glucose", "mg/dL"),
        ("Temperature", "°F"), ("Oxygen saturation", "%"), ("Sleep", "hr"), ("Steps", "steps"),
        ("LDL cholesterol", "mg/dL"), ("HDL cholesterol", "mg/dL"), ("Triglycerides", "mg/dL"), ("Hemoglobin A1c", "%")
    ]
}
