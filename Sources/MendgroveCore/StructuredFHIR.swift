import Foundation

private typealias Resource = [String: Any]

private extension Dictionary where Key == String, Value == Any {
    func text(_ key: String) -> String { ImportField.trimmed(self[key] as? String) }
    func object(_ key: String) -> Resource { self[key] as? Resource ?? [:] }
    func many(_ key: String) -> [Resource] { self[key] as? [Resource] ?? [] }
    func numeric(_ key: String) -> Double? {
        guard let n = self[key] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
              Reading.isSupportedNumber(n.doubleValue) else { return nil }
        return n.doubleValue
    }
    var display: String {
        let coded = many("coding")
        return [text("text"), text("display"), coded.lazy.map { $0.text("display") }.first { !$0.isEmpty } ?? "",
                text("code"), coded.first?.text("code") ?? ""].first { !$0.isEmpty } ?? ""
    }
    var unitName: String { text("unit").isEmpty ? text("code") : text("unit") }
    var quantityDescription: String {
        guard let number = numeric("value") else { return "" }
        return ImportField.joined([text("comparator") + String(number), unitName], with: " ")
    }
    var hasModifiers: Bool { self["modifierExtension"] != nil || self["implicitRules"] != nil }
}

/// A deliberately narrow reader for R4 resources. References are looked up only in this file.
final class StructuredFHIR {
    private let drafts = ImportDrafts()
    private var labels: [String: String] = [:]
    private var patientNames: [String: String] = [:]
    private var targetTypes: [String: String] = [:]
    private var patientKeys: [String: String] = [:]
    private var firstPatientKey: String?
    private var patientCount = 0

    static func read(_ data: Data) throws -> StructuredResult {
        let reader = StructuredFHIR()
        let checked = try reader.checkStructure(data)
        guard let root = try JSONSerialization.jsonObject(with: checked) as? Resource,
              !root.text("resourceType").isEmpty else {
            throw ImportIssue("Choose an R4 Bundle or a single FHIR JSON resource.")
        }
        guard !root.hasModifiers else { throw ImportIssue("This file uses unsupported FHIR modifier rules.") }
        if root.text("resourceType") == "Bundle" {
            let entries = root.many("entry")
            guard entries.count <= 250_000 else { throw ImportIssue.limit }
            for (index, entry) in entries.enumerated() {
                if index & 127 == 0 { try Task.checkCancellation() }
                guard !entry.hasModifiers else { throw ImportIssue("A bundle entry has unsupported modifier rules.") }
                try reader.index(entry.object("resource"), url: entry.text("fullUrl"))
            }
            if reader.patientCount > 1 {
                reader.drafts.flagPatientConflict()
                reader.drafts.warn("This bundle contains more than one patient. Check each reference.")
            }
            if root.many("link").contains(where: { $0.text("relation") == "next" }) {
                reader.drafts.warn("This bundle is one page of a larger set. Only this file was read.")
            }
            for (index, entry) in entries.enumerated() {
                if index & 127 == 0 { try Task.checkCancellation() }
                try reader.extract(entry.object("resource"), index: index)
            }
        } else {
            try reader.extract(root, index: 0)
        }
        return try reader.drafts.result()
    }

    // Limit container overhead and depth before Foundation builds a JSON graph.
    private func checkStructure(_ data: Data) throws -> Data {
        var depth = 0, tokens = 0, quoted = false, escaped = false
        var number: Int?
        var checked = data
        // Foundation rejects overflowing decimals and can silently read a nonzero
        // underflow as zero. Mark only well-formed, unsupported numeric tokens as
        // absent. Invalid JSON syntax must still fail the entire read.
        func finishNumber(_ start: Int, _ end: Int) throws {
            guard end - start <= 4096 else { throw ImportIssue.limit }
            let token = String(decoding: data[start..<end], as: UTF8.self)
            guard ImportField.number(token) == nil, end - start >= 4 else { return }
            guard token.range(of: #"^-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?$"#,
                              options: .regularExpression) != nil else {
                throw ImportIssue("Malformed number in FHIR JSON.")
            }
            checked.replaceSubrange(start..<end, with: ("null" + String(repeating: " ", count: end - start - 4)).utf8)
            drafts.count("Ignored FHIR numbers outside the supported range")
        }
        for (i, byte) in data.enumerated() {
            if i & 16383 == 0 { try Task.checkCancellation() }
            guard byte != 0 else { throw ImportIssue("Choose UTF-8 FHIR JSON.") }
            if escaped { escaped = false; continue }
            if quoted && byte == 92 { escaped = true; continue }
            if !quoted {
                if (48...57).contains(byte) || byte == 45 || (number != nil && [43, 46, 69, 101].contains(byte)) {
                    if number == nil { number = i }
                    continue
                }
                if let start = number { try finishNumber(start, i); number = nil }
            }
            if byte == 34 { quoted.toggle(); continue }
            if quoted { continue }
            if byte == 123 || byte == 91 { depth += 1; tokens += 1 }
            if byte == 125 || byte == 93 { depth -= 1 }
            if byte == 44 { tokens += 1 }
            guard (0...64).contains(depth), tokens <= 2_000_000 else { throw ImportIssue.limit }
        }
        return checked
    }

    private func index(_ r: Resource, url: String) throws {
        let type = r.text("resourceType"), id = r.text("id")
        let relative = id.isEmpty ? "" : type + "/" + id
        guard relative.utf8.count <= 2048, url.utf8.count <= 2048 else { throw ImportIssue.limit }
        let keys = Set([relative, url]).filter { !$0.isEmpty }
        for key in keys {
            guard targetTypes.updateValue(type, forKey: key) == nil else {
                throw ImportIssue("Duplicate FHIR references. Export one patient and source at a time.")
            }
        }
        if type == "Patient" {
            patientCount += 1
            let canonical = relative.isEmpty ? url : relative
            for key in keys { patientKeys[key] = canonical }
            register(canonical)
        }
        guard !r.hasModifiers else { drafts.disallowOriginal(); return }
        var label: String, person: String?
        switch type {
        case "Patient":
            let name = r.many("name").first ?? [:]
            let given = (name["given"] as? [String] ?? []).joined(separator: " ")
            let rendered = name.text("text").isEmpty ?
                ImportField.joined([given, name.text("family")], with: " ") : name.text("text")
            person = rendered
            let ref = relative.isEmpty ? url : relative
            label = ImportField.joined([rendered, ref.isEmpty ? "" : "[\(ref)]"], with: " ")
        case "Organization": label = r.text("name")
        case "Medication": label = r.object("code").display
        default: return
        }
        guard label.utf8.count <= 2048 else { throw ImportIssue.limit }
        for key in keys {
            labels[key] = label
            patientNames[key] = person
        }
    }

    private func register(_ key: String) {
        guard !key.isEmpty else { return }
        if let firstPatientKey, firstPatientKey != key {
            drafts.flagPatientConflict()
            drafts.warn("Different patient references were found. The original file cannot be attached to one person.")
        } else { firstPatientKey = key }
    }

    /// Inspect even skipped resources. An unsupported or cancelled result may
    /// still refer to another person in the original attachment.
    private func patientIdentity(_ subject: Resource, parent: Resource, index: Int) throws -> String? {
        if subject.hasModifiers || (subject["reference"] != nil && subject["reference"] as? String == nil) ||
            (subject["identifier"] != nil && subject["identifier"] as? Resource == nil) { return nil }
        let ref = subject.text("reference")
        let declared = subject.text("type").split(separator: "/").last
        let id = subject.object("identifier")
        guard ref.utf8.count <= 2048, subject.text("display").utf8.count <= 2048,
              id.text("system").utf8.count + id.text("value").utf8.count <= 2048 else { throw ImportIssue.limit }
        if let declared, declared != "Patient" { return nil }
        if let type = targetTypes[ref], type != "Patient" { return nil }
        if ref.hasPrefix("#") {
            let matches = parent.many("contained").filter { "#" + $0.text("id") == ref }
            guard matches.count == 1, matches[0].text("resourceType") == "Patient" else { return nil }
            return "entry \(index + 1) " + ref
        }
        if !ref.isEmpty {
            if let key = patientKeys[ref] { return key }
            var path = ref.split(separator: "/")
            if path.count >= 4 && path[path.count - 2] == "_history" { path.removeLast(2) }
            guard ref.hasPrefix("urn:") || (path.count >= 2 && path[path.count - 2] == "Patient") else { return nil }
            return ref
        }
        guard !id.text("value").isEmpty else { return "" }
        return "identifier " + id.text("system") + "|" + id.text("value")
    }

    private func label(_ ref: Resource, identity: Bool = false) -> String {
        var reference = ref.text("reference")
        if !reference.isEmpty, let indexed = labels[reference], !indexed.isEmpty { return indexed }
        if reference.isEmpty {
            let ident = ref.object("identifier")
            if !ident.text("value").isEmpty {
                reference = ImportField.joined([ident.text("system"), ident.text("value")], with: "|")
            }
        }
        let display = ref.text("display")
        if identity, !display.isEmpty, !reference.isEmpty { return "\(display) [\(reference)]" }
        return display.isEmpty ? reference : display
    }

    private func extract(_ r: Resource, index: Int) throws {
        let type = r.text("resourceType"), status = r.text("status")
        guard r["patient"] == nil || r["subject"] == nil else {
            drafts.flagPatientConflict()
            drafts.count("Skipped entries with conflicting patient references")
            return
        }
        let subjectField = r["patient"] != nil ? "patient" : "subject"
        let subject = r.object(subjectField)
        guard r[subjectField] == nil || !subject.isEmpty,
              let key = try patientIdentity(subject, parent: r, index: index) else {
            drafts.disallowOriginal()
            drafts.count("Skipped entries with non-patient or unresolved subjects")
            return
        }
        let ref = subject.text("reference")
        let display = subject.text("display")
        register(key.isEmpty && !display.isEmpty ? "name " + display : key)
        let differentName = !display.isEmpty && patientNames[ref].map { $0.caseInsensitiveCompare(display) != .orderedSame } == true
        if differentName {
            drafts.flagPatientConflict()
            drafts.warn("A patient display name differs from the linked record. Verify both names.")
        }
        if r.many("contained").contains(where: { $0.text("resourceType") == "Patient" }) {
            drafts.disallowOriginal()
        }
        guard !r.hasModifiers else { drafts.count("Skipped entries with unsupported modifier rules"); return }
        guard !["Patient", "Organization", "Medication"].contains(type) else { return }
        let verification = (r.object("verificationStatus").many("coding").map { $0.text("code") } +
                            [r.object("verificationStatus").display]).map { $0.lowercased() }
        guard !["entered-in-error", "cancelled", "not-done", "not-taken"].contains(status),
              !verification.contains(where: { ["refuted", "entered-in-error"].contains($0) }),
              r["doNotPerform"] as? Bool != true else {
            drafts.count("Skipped cancelled, negated, refuted or erroneous entries")
            return
        }
        var patient = label(subject, identity: true)
        if differentName { patient += " · " + display }
        if ref.hasPrefix("#") {
            // Contained identifiers have meaning only within their parent resource.
            patient = ImportField.joined([subject.text("display"), "[entry \(index + 1) \(ref)]"], with: " ")
        }
        let performer = r.many("performer").first ?? r.object("performer")
        let source = [label(performer), label(performer.object("actor")), label(r.object("serviceProvider")),
                      label(r.object("requester")), label(r.object("recorder"))].first { !$0.isEmpty } ?? "FHIR"
        let dateFields: [(String, String)] = [
            ("effective", r.text("effectiveDateTime")), ("effective", r.text("effectiveInstant")),
            ("effective start", r.object("effectivePeriod").text("start")), ("occurrence", r.text("occurrenceDateTime")),
            ("occurrence", r.text("occurrenceString")), ("performed", r.text("performedDateTime")),
            ("performed start", r.object("performedPeriod").text("start")), ("start", r.object("period").text("start")),
            ("onset", r.text("onsetDateTime")), ("onset", r.object("onsetPeriod").text("start")),
            ("authored", r.text("authoredOn")), ("recorded", r.text("recordedDate")),
            ("recorded", r.text("recorded")), ("asserted", r.text("dateAsserted")), ("issued", r.text("issued"))
        ]
        let (dateKind, rawDate) = dateFields.first { !$0.1.isEmpty } ?? ("", "")
        let date = ImportField.date(rawDate)
        let clinical = (r.object("clinicalStatus").many("coding").map { $0.text("code") } +
                        [r.object("clinicalStatus").display]).map { $0.lowercased() }
        var notes = [ImportField.joined(["FHIR", type, r.text("id")], with: " "),
                     ImportField.labeled("Status", status), ImportField.labeled("Clinical status", r.object("clinicalStatus").display),
                     ImportField.labeled("Verification", r.object("verificationStatus").display),
                     ImportField.labeled("Date field", dateKind), ImportField.dateNote(rawDate, parsed: date)]
        notes += r.many("note").map { $0.text("text") }
        var item = StructuredItem(title: r.object("code").display, date: date, source: source, patient: patient)
        item.patientKey = key
        item.anonymousGroup = index
        switch type {
        case "Observation":
            item.notes = ImportField.joined(notes)
            let components = r.many("component")
            if components.isEmpty || r.keys.contains(where: { $0.hasPrefix("value") }) {
                try observation(r, base: item)
            }
            for (idx, c) in components.enumerated() {
                if idx & 127 == 0 { try Task.checkCancellation() }
                var child = item
                child.title = c.object("code").display
                child.notes = ImportField.joined([item.notes, ImportField.labeled("Panel", item.title)])
                try observation(c, base: child)
            }
            return
        case "MedicationRequest", "MedicationStatement":
            let med = r.object("medicationReference")
            let contained = r.many("contained").first {
                $0.text("resourceType") == "Medication" && "#" + $0.text("id") == med.text("reference")
            }
            item.title = [r.object("medicationCodeableConcept").display, contained?.object("code").display ?? "",
                          label(med)].first { !$0.isEmpty } ?? ""
            item.kind = "medication"
            let doses = r.many(type == "MedicationRequest" ? "dosageInstruction" : "dosage")
            for dose in doses {
                if dose.hasModifiers { drafts.count("Skipped medication with modified instructions"); return }
                notes.append(dose.text("text"))
                notes.append(ImportField.labeled("Route", dose.object("route").display))
                for detail in dose.many("doseAndRate") {
                    notes.append(ImportField.labeled("Dose", detail.object("doseQuantity").quantityDescription))
                }
            }
            if type == "MedicationRequest" {
                notes.append("Medication order. Confirm current use.")
                drafts.warn("Medication orders may differ from medicines currently taken. Confirm each one.")
            }
            if status != "active" || r.object("effectivePeriod")["end"] != nil { item.kind = "note" }
        case "AllergyIntolerance":
            item.kind = "allergy"
            notes.append(ImportField.labeled("Criticality", r.text("criticality")))
            for reaction in r.many("reaction") {
                notes.append(ImportField.joined(reaction.many("manifestation").map(\.display) +
                                                [reaction.text("severity"), reaction.text("description")], with: " · "))
            }
        case "Condition":
            item.kind = "condition"
            notes.append(ImportField.labeled("Severity", r.object("severity").display))
        case "Immunization":
            item.title = r.object("vaccineCode").display
            item.kind = status == "completed" ? "immunization" : "note"
            notes += [ImportField.labeled("Lot", r.text("lotNumber")), ImportField.labeled("Dose", r.object("doseQuantity").quantityDescription)]
        case "Encounter":
            item.title = [r.many("type").first?.display ?? "", r.many("reasonCode").first?.display ?? "",
                          r.object("class").display].first { !$0.isEmpty } ?? "Encounter"
            item.kind = "visit"
            notes += r.many("reasonCode").map(\.display)
        case "Procedure":
            item.kind = status == "completed" ? "procedure" : "note"
            notes.append(ImportField.labeled("Outcome", r.object("outcome").display))
        case "DiagnosticReport":
            guard !r.text("conclusion").isEmpty else {
                drafts.count("Skipped reports without conclusion text")
                return
            }
            item.kind = "note"
            notes.append(r.text("conclusion"))
        default:
            drafts.count("Skipped unsupported FHIR resources")
            return
        }
        if clinical.contains(where: { ["inactive", "resolved", "remission"].contains($0) }) ||
            verification.contains(where: { ["unconfirmed", "differential", "provisional"].contains($0) }) ||
            r.keys.contains(where: { $0.hasPrefix("abatement") }) {
            item.kind = "note"
        }
        if item.kind == "note", type != "DiagnosticReport" {
            drafts.count("Historical, uncertain or incomplete clinical entries kept as notes")
        }
        notes += [r.object("effectivePeriod").text("end"), r.object("period").text("end"),
                  r.object("performedPeriod").text("end"), r.text("abatementDateTime")].map { ImportField.labeled("End", $0) }
        item.notes = ImportField.joined(notes)
        try drafts.add(item)
    }

    private func observation(_ r: Resource, base: StructuredItem) throws {
        guard !r.hasModifiers, !r.object("valueQuantity").hasModifiers else {
            drafts.count("Skipped observations with modifier rules")
            return
        }
        let valueKeys = r.keys.filter { $0.hasPrefix("value") }
        guard valueKeys.count == 1, r["dataAbsentReason"] == nil else {
            drafts.count("Skipped absent or conflicting observation values")
            return
        }
        var item = base
        var notes = [item.notes]
        let code = r.object("code").many("coding").first ?? [:]
        notes.append(ImportField.joined([code.text("system"), code.text("code")], with: " "))
        notes += r.many("interpretation").map { ImportField.labeled("Reported interpretation", $0.display) }
        let q = r.object("valueQuantity")
        if let value = q.numeric("value"), let comparator = ImportField.qualifier(q.text("comparator")) {
            item.value = value
            item.unit = q.unitName
            item.qualifier = comparator
            if !q.text("code").isEmpty && q.text("code") != item.unit {
                notes.append("Reported unit code " + q.text("code"))
            }
        } else if let value = r.numeric("valueInteger"), value.rounded() == value {
            item.value = value
        } else {
            var answer = r.text("valueString")
            if answer.isEmpty { answer = r.object("valueCodeableConcept").display }
            if let b = r["valueBoolean"] as? NSNumber, CFGetTypeID(b) == CFBooleanGetTypeID() {
                answer = String(b.boolValue)
            }
            guard !answer.isEmpty else {
                drafts.count("Skipped absent or unsupported observation values")
                return
            }
            item.kind = "note"
            notes.append(ImportField.labeled("Result", answer))
        }
        let ranges = r.many("referenceRange")
        if item.kind == "measurement", let bounds = ranges.first {
            let low = bounds.object("low"), high = bounds.object("high")
            let l = low.numeric("value"), h = high.numeric("value")
            let simple = ranges.count == 1 && bounds["appliesTo"] == nil && bounds["age"] == nil &&
                bounds["type"] == nil && !bounds.hasModifiers && (l != nil || h != nil) &&
                (l ?? -.infinity) <= (h ?? .infinity) && [low, high].allSatisfy { b in
                    b.isEmpty || (b.numeric("value") != nil && b.text("comparator").isEmpty &&
                                  !b.hasModifiers && Self.compatibleUnit(b, with: q))
                }
            if simple {
                item.low = l
                item.high = h
                notes.append(ImportField.labeled("Reported range", bounds.text("text")))
            } else {
                drafts.count("Complex or mismatched reference ranges kept in notes")
                notes.append("Check the original report for the applicable reference range.")
                for range in ranges {
                    let details = [range.text("text"), range.object("type").display,
                                   ImportField.labeled("Low", range.object("low").quantityDescription),
                                   ImportField.labeled("High", range.object("high").quantityDescription)] +
                        range.many("appliesTo").map(\.display)
                    notes.append(ImportField.labeled("Reported range", ImportField.joined(details, with: " · ")))
                }
            }
        }
        item.notes = ImportField.joined(notes)
        try drafts.add(item)
    }

    private static func compatibleUnit(_ bound: Resource, with value: Resource) -> Bool {
        let quantityCode = value.text("code"), limitCode = bound.text("code")
        if !quantityCode.isEmpty && !limitCode.isEmpty {
            guard quantityCode == limitCode else { return false }
            let system = value.text("system"), limitSystem = bound.text("system")
            guard system.isEmpty || limitSystem.isEmpty || system == limitSystem else { return false }
            if value.text("unit").isEmpty || bound.text("unit").isEmpty { return true }
        }
        return bound.unitName.isEmpty || bound.unitName == value.unitName
    }
}
