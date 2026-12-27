import Foundation

public enum ReadingSetPreset:String, CaseIterable, Identifiable, Sendable {
    case pressure = "Blood pressure"
    case vitals = "Home readings"
    case lipid = "Lipid panel"
    case custom = "Custom"
    public var id:Self { self }
    public func lines() -> [ReadingLine] {
        switch self {
        case .pressure: [ReadingLine("Systolic blood pressure","mmHg"),ReadingLine("Diastolic blood pressure","mmHg"),ReadingLine("Heart rate","bpm")]
        case .vitals: [ReadingLine("Weight","lb"),ReadingLine("Height","in"),ReadingLine("Heart rate","bpm"),ReadingLine("Temperature","°F"),ReadingLine("Oxygen saturation","%")]
        case .lipid: [ReadingLine("Total cholesterol","mg/dL"),ReadingLine("LDL cholesterol","mg/dL"),ReadingLine("HDL cholesterol","mg/dL"),ReadingLine("Triglycerides","mg/dL")]
        case .custom: [ReadingLine(),ReadingLine(),ReadingLine()]
        }
    }
}

/// A group shares a collection time and source. Empty values are never interpreted as zero.
public struct ReadingLine:Identifiable, Sendable, Hashable {
    public let id = UUID()
    public var title:String
    public var form:ReadingDraft
    public init(_ title:String = "",_ unit:String = "") {
        self.title = title
        var draft = ReadingDraft()
        draft.unit = unit
        form = draft
    }
    public var entered:Bool { !form.value.trim.isEmpty }
    public var hasInput:Bool { entered || !form.low.trim.isEmpty || !form.high.trim.isEmpty || !form.qualifier.isEmpty }
}

public struct ReadingSet: Sendable, Equatable {
    public var preset:ReadingSetPreset
    public var lines:[ReadingLine]
    public var date:Date
    public var source:String
    public var notes = ""
    public var linked:UUID?
    public var page = 1

    public init(_ preset:ReadingSetPreset, date:Date = .now, source:String = "", linked:UUID? = nil) {
        self.preset = preset
        self.lines = preset.lines()
        self.date = date; self.source = source; self.linked = linked
    }
    public mutating func use(_ preset:ReadingSetPreset) {
        self.preset = preset
        lines = preset.lines()
    }

    public func records(for person:UUID,index:RecordsIndex,locale:Locale = .current) throws -> [Record] {
        if let linked {
            guard let document = index.byID[linked],document.personID == person,let info = document.document,
                  (1...max(1,info.pageCount)).contains(page) else { throw LibraryError.link }
        }
        if preset == .pressure {
            guard lines.count >= 2,lines[0].entered,lines[1].entered else {
                throw LibraryError.invalid("Enter both blood pressure numbers. Use a single measurement if you only have one.")
            }
        }
        var seen = Set<MetricKey>()
        var output = [Record]()
        for (position,entry) in lines.enumerated() where entry.hasInput {
            let name = entry.title.trim
            guard !name.isEmpty else { throw LibraryError.invalid("Give row \(position+1) a measurement name.") }
            let result:Reading
            do { result = try entry.form.result(locale:locale) }
            catch { throw LibraryError.invalid("\(name) · \(error.localizedDescription)") }
            let key = MetricKey(name,result.unit,source)
            guard seen.insert(key).inserted else { throw LibraryError.invalid("“\(name)” is entered twice. Use one value per measurement at this time.") }
            var row = Record(.measurement,name,person:person,date:date,source:source.trim.isEmpty ? nil : source.trim,
                             notes:notes.trim.isEmpty ? nil : notes.trim,reading:result)
            row.sourceID = linked
            row.sourcePage = linked == nil ? nil : page
            output.append(row)
        }
        guard !output.isEmpty else { throw LibraryError.invalid("Enter at least one result.") }
        return output
    }
}

public extension MetricKey {
    /// Same source and case-sensitive unit. Never infer a pressure pair from unrelated metrics.
    var pressureCompanion:MetricKey? {
        var other = self
        switch title {
        case "systolic blood pressure": other.title = "diastolic blood pressure"
        case "diastolic blood pressure": other.title = "systolic blood pressure"
        default: return nil
        }
        return other
    }
}
