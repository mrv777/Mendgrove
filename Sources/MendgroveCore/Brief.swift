import Foundation

/// A snapshot of one person's explicit selection. Every output uses the same allowlisted fields.
/// This API never fetches related records, reads originals, or uses Record.summary's notes fallback.
public struct Brief: Sendable {
    public var includeNotes = false
    public var includeContact = true
    public var includeBirth = true
    public var sample = false

    private let profile: BriefProfile
    private let selected: [BriefEntry]
    private let questions: String?
    private let emergency: Bool
    private let date: Date

    public init(person: Person, records: [Record], questions: String = "", emergency: Bool = false,
                date: Date = .now) {
        self.emergency = emergency
        self.date = date
        self.questions = emergency ? nil : questions.nonemptyBriefField
        self.profile = BriefProfile(name: person.name.trim, birth: person.birth?.nonemptyBriefField,
                                    bloodType: person.bloodType.nonemptyBriefField,
                                    emergencyName: person.emergencyName.nonemptyBriefField,
                                    emergencyPhone: person.emergencyPhone.nonemptyBriefField,
                                    doctor: person.doctor.nonemptyBriefField,
                                    doctorPhone: person.doctorPhone.nonemptyBriefField)
        var seen = Set<UUID>()
        let scoped = records.filter { item in
            guard item.personID == person.id, item.deleted == nil else { return false }
            if emergency && (!item.isOpen || ![Kind.allergy, .medication, .condition, .device].contains(item.kind)) {
                return false
            }
            return seen.insert(item.id).inserted
        }
        let documents = Dictionary(uniqueKeysWithValues: scoped.compactMap { item -> (UUID, String)? in
            guard item.kind == .document, let name = item.document?.filename else { return nil }
            return (item.id, name)
        })
        self.selected = scoped.map { item in
            let linkedFilename = item.sourceID.flatMap { documents[$0] }
            return BriefEntry(item, emergency: emergency, linkedFilename: linkedFilename)
        }
    }

    public func pdf() throws -> Data {
        try BriefPDF(payload()).render()
    }

    /// UTF-8 with CRLF records. Only user-controlled text is escaped for spreadsheet consumers.
    /// True numeric cells remain numbers, including negative readings and negative reference limits.
    public func csv() -> Data {
        let panels = selected.contains { $0.kind == .measurement && $0.lab != nil }
        let columns = "date,title,value,unit,low,high,qualifier,source,notes,patient"
        let extra = panels ? ",labPanel,printedName,referenceText,calculated,labMethod" : ""
        var bytes = Data((columns + extra + "\r\n").utf8)
        let patient = Self.textCell(profile.name)
        for item in selected where item.kind == .measurement {
            guard let measurement = item.reading, measurement.value.isFinite else { continue }
            var fields = [
                Self.iso(item.date),
                Self.textCell(item.title),
                Self.number(measurement.value),
                Self.textCell(measurement.unit),
                measurement.low.map { (measurement.lowerExclusive == true ? ">" : "") + Self.number($0) } ?? "",
                measurement.high.map { (measurement.upperExclusive == true ? "<" : "") + Self.number($0) } ?? "",
                Self.textCell(measurement.qualifier == "=" ? "" : measurement.qualifier),
                Self.textCell(item.source ?? ""),
                Self.textCell(includeNotes ? item.notes ?? "" : ""),
                patient
            ]
            if panels {
                fields += [item.lab?.panel, item.lab?.printedName, item.lab?.referenceText,
                           item.lab.map { $0.calculated ? "true" : "false" }, item.lab?.method].map { Self.textCell($0 ?? "") }
            }
            bytes.append(contentsOf: fields.joined(separator: ",").utf8)
            bytes.append(contentsOf: [13, 10])
        }
        return bytes
    }

    /// Versioned, readable single-person export. A complete library backup uses VaultStore instead.
    public func json() throws -> Data {
        try Task.checkCancellation()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var value = encoder.singleValueContainer()
            try value.encode(Self.iso(date))
        }
        return try encoder.encode(payload())
    }

    private func payload() -> BriefPayload {
        var person = profile
        if !includeBirth { person.birth = nil }
        if !includeContact {
            person.emergencyName = nil
            person.emergencyPhone = nil
            person.doctor = nil
            person.doctorPhone = nil
        }
        let records = selected.map { item in
            var copy = item
            if !includeNotes || emergency {
                copy.notes = nil
                copy.tags = nil
            }
            return copy
        }
        return BriefPayload(generatedAt: date, sample: sample, emergency: emergency,
                            person: person, questions: questions, records: records)
    }

    static func number(_ value: Double) -> String {
        let raw = String(value)
        return raw.hasSuffix(".0") ? String(raw.dropLast(2)) : raw
    }

    private static func textCell(_ value: String) -> String {
        let clean = value.replacingOccurrences(of: "\u{0}", with: "�")
        let first = clean.unicodeScalars.first { scalar in
            !scalar.properties.isWhitespace && scalar.properties.generalCategory != .format
        }
        // Use a leading tab *inside* the quoted cell for formula-shaped text. Mendgrove's CSV
        // reader trims it when round-tripping. Guard full-width forms and hidden prefixes too.
        let risk = first.map { "=+-@＝＋－＠".unicodeScalars.contains($0) } ?? false
        let escaped = clean.replacingOccurrences(of: "\"", with: "\"\"")
        return "\"" + (risk ? "\t" : "") + escaped + "\""
    }

    /// Preserve the original instant, even when it has sub-millisecond precision.
    private static func iso(_ date: Date) -> String {
        let value = date.timeIntervalSinceReferenceDate
        guard value.isFinite else { return "" }
        let floorValue = floor(value)
        let nanos = Int(((value - floorValue) * 1_000_000_000).rounded())
        let second = Date(timeIntervalSinceReferenceDate: floorValue + (nanos == 1_000_000_000 ? 1 : 0))
        let iso = second.formatted(.iso8601)
        if nanos == 0 || nanos == 1_000_000_000 { return iso }
        return String(iso.dropLast()) + String(format: ".%09dZ", nanos)
    }
}

struct BriefPayload: Encodable, Sendable {
    let format = "Mendgrove personal records"
    let version = 1
    let generatedAt: Date
    let sample: Bool
    let emergency: Bool
    let person: BriefProfile
    let questions: String?
    let records: [BriefEntry]
}

struct BriefProfile: Encodable, Sendable {
    let name: String
    var birth: String?
    let bloodType: String?
    var emergencyName: String?
    var emergencyPhone: String?
    var doctor: String?
    var doctorPhone: String?
}

struct BriefEntry: Encodable, Sendable {
    let kind: Kind
    let title: String
    let date: Date
    let dateOnly: Bool?
    let detail: String?
    let source: String?
    let sourcePage: Int?
    let reading: Reading?
    let lab: LabInfo?
    let recurrence: Recurrence?
    let doseTimes: [Int]?
    let doseLog: [DoseLog]?
    let completed: Date?
    let updated: Date
    var notes: String?
    var tags: [String]?

    init(_ item: Record, emergency: Bool, linkedFilename: String?) {
        kind = item.kind
        date = item.date
        dateOnly = item.kind.timeOptional && item.dateOnly ? true : nil
        completed = item.completed
        updated = item.updated
        // Imported document titles are often initialized from the filename. Keep their
        // human category/source, but strip the filename and its default title everywhere.
        let filename = (item.document?.filename ?? linkedFilename)?.trim
        let stem = filename.map { ($0 as NSString).deletingPathExtension }
        func field(_ text: String?, privateFile: Bool = false) -> String? {
            guard let value = text?.nonemptyBriefField else { return nil }
            if let filename, !filename.isEmpty, value.localizedCaseInsensitiveContains(filename) { return nil }
            if privateFile, let stem, value.keyForm == stem.keyForm { return nil }
            if privateFile && (value.hasPrefix("/") || value.localizedCaseInsensitiveContains("file://") ||
                (value.contains(".") && Self.filePattern.firstMatch(in: value,
                  range: NSRange(value.startIndex..., in: value)) != nil)) { return nil }
            return value
        }
        func clinicalText(_ text: String?, provenanceField: Bool) -> String? {
            guard var value = text?.nonemptyBriefField else { return nil }
            if provenanceField, value.contains(".") {
                value = Self.removingProvenance(value, tags: item.tags ?? [], filename: filename)
            }
            // When the user mentions an actual linked file in prose, hide only its
            // name. Keep the surrounding directions, findings and questions intact.
            if let filename, !filename.isEmpty, value.localizedCaseInsensitiveContains(filename) {
                if value.keyForm == filename.keyForm { return nil }
                if filename.contains(".") {
                    value = value.replacingOccurrences(of: filename, with: "[file omitted]", options: .caseInsensitive)
                }
            }
            return value.nonemptyBriefField
        }
        if let info = item.lab, item.kind == .measurement || item.kind == .labText {
            lab = LabInfo(field(info.panel,privateFile:true) ?? "Lab results",
                          printedName:field(info.printedName,privateFile:true),
                          referenceText:clinicalText(info.referenceText,provenanceField:false),
                          calculated:info.calculated,method:field(info.method,privateFile:true))
        } else { lab = nil }
        let label = field(item.title, privateFile: item.kind == .document)
        let description: String?
        switch item.kind {
        case .labText:
            description = [clinicalText(item.detail,provenanceField:false),lab?.referenceText?.nonemptyBriefField.map { "Reference " + $0 }]
                .compactMap { $0 }.joined(separator:" · ")
        case .insurance: description = nil
        case .document: description = field(item.detail, privateFile: true)
        default: description = clinicalText(item.detail, provenanceField: item.kind != .measurement)
        }
        if item.kind == .document && label == nil {
            title = description ?? item.kind.label
            detail = nil
        } else {
            title = label ?? item.kind.label
            detail = description
        }
        source = field(item.source, privateFile: true)
        sourcePage = linkedFilename != nil ? item.sourcePage.flatMap { $0 > 0 ? $0 : nil } : nil
        reading = item.kind == .measurement ? item.reading : nil
        recurrence = item.kind.isPlanned ? item.recurrence : nil
        doseTimes = item.kind == .medication ? item.doseTimes : nil
        doseLog = !emergency && item.kind == .medication ? item.doseLog : nil
        if !emergency && item.kind != .document {
            notes = clinicalText(item.notes, provenanceField: item.kind == .measurement)
            tags = item.tags?.compactMap { field($0) }
        }
    }

    // Older imports put a filename on its own line in measurement notes or in
    // a non-measurement detail. A reference to .csv or .json inside a sentence
    // is not a reason to discard that sentence. URLs and format names also stay.
    private static func removingProvenance(_ text: String, tags: [String], filename: String?) -> String {
        let dateNote = " · Date added during review"
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        // Only the exact label for this import format identifies a current
        // import. Similar wording in a patient's own note can predate it.
        let imported = tags.contains("Imported")
        if imported {
            for line in lines where line.hasPrefix("Imported from ") {
                let label = line.dropFirst("Imported from ".count)
                let format = label.hasSuffix(dateNote) ? label.dropLast(dateNote.count) : label
                if tags.contains(String(format)) { return text }
            }
        }
        var changed = false
        let cleaned = lines.enumerated().compactMap { index, part -> String? in
            let line = String(part)
            var name = line.trim
            let corrected = name.hasSuffix(dateNote)
            if corrected { name.removeLast(dateNote.count) }
            guard let dot = name.lastIndex(of: "."), dot != name.startIndex,
                  !name[name.index(before: dot)].isWhitespace,
                  importExtensions.contains(name[name.index(after: dot)...].lowercased()),
                  !name.contains("/") else { return line }
            let history = Kind.allCases.first { $0.isOngoing && name.hasPrefix($0.label + " history · ") }
            let standalone = !name.contains(where: \.isWhitespace)
            let known = filename.map { name.keyForm == $0.keyForm } == true
            let legacyTail = imported && filename == nil && index == lines.count - 1
            guard known || corrected || history != nil || standalone || legacyTail else {
                return line
            }
            changed = true
            var labels = [String]()
            if let history { labels.append(history.label + " history") }
            if corrected { labels.append("Date added during review") }
            return labels.isEmpty ? nil : labels.joined(separator: " · ")
        }
        guard changed else { return text }
        let separator = text.first(where: \.isNewline).map(String.init) ?? "\n"
        return cleaned.joined(separator: separator)
    }

    private static let importExtensions: Set<String> = ["csv", "tsv", "xml", "ccda", "cda", "json", "zip"]

    private static let filePattern = try! NSRegularExpression(
        pattern: #"\.(?:pdf|png|jpe?g|heif|heic|gif|webp|tiff?|bmp|dcm|dicom|docx?|rtf|txt|csv|tsv|xml|ccda|cda|json|html?|zip)\b"#,
        options: .caseInsensitive
    )
}

private extension String {
    var nonemptyBriefField: String? { trim.isEmpty ? nil : trim }
}
