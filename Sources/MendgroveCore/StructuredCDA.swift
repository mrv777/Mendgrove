import Foundation

/// Only structured measurements are extracted. Narrative tables, historical
/// assertions and other peoples' observations are not treated as test results.
final class StructuredCDA {
    private final class Observation {
        let depth: Int
        var eligible = false
        var skip = false
        var name = "", code = "", when = "", unit = "", qualifier = ""
        var low = "", high = "", interpretation = "", rangeText = "", lab = ""
        var value: Double?
        var rangeCount = 0
        var invalidRange = false
        var limitUnits: [String] = []
        init(depth: Int) { self.depth = depth }
    }

    private let drafts: ImportDrafts
    private var path: [String] = []
    private var sectionCodes: [String] = []
    private var recordTarget = false
    private var roleSeen = false, patientSeen = false
    private var startingCounts: [Int] = []
    private var person = ""
    private var organization = ""
    private var text = ""
    private var blockDepth: Int?
    private var current: Observation?

    init(drafts: ImportDrafts) { self.drafts = drafts }

    func start(_ name: String, attributes a: [String: String]) throws {
        text = ""
        let parent = path.last
        path.append(name)
        startingCounts.append(drafts.items.count)
        if name == "recordTarget" {
            guard !recordTarget, path.count == 1, drafts.items.isEmpty else {
                throw ImportIssue("This C-CDA has ambiguous patient records. Choose a single-patient file.")
            }
            recordTarget = true
        }
        if path == ["recordTarget", "patientRole"] {
            guard !roleSeen else { throw ImportIssue("Multiple patient roles in this C-CDA. Export one person at a time.") }
            roleSeen = true
        }
        if path == ["recordTarget", "patientRole", "patient"] {
            guard !patientSeen else { throw ImportIssue("Multiple patients in this C-CDA. Export one person at a time.") }
            patientSeen = true
        }
        if name == "section" { sectionCodes.append("") }
        if name == "code", parent == "section", !sectionCodes.isEmpty {
            sectionCodes[sectionCodes.count - 1] = a["code"] ?? ""
        }
        if name == "subject" {
            drafts.disallowOriginal()
            if startingCounts.count > 1, startingCounts[startingCounts.count - 2] < drafts.items.count {
                throw ImportIssue("A C-CDA subject changes after the observations. Check the original document.")
            }
        }
        let invalidOrganizer = name == "organizer" && ((a["moodCode"] ?? "EVN") != "EVN" || a["nullFlavor"] != nil)
        if name == "subject" || invalidOrganizer || a["negationInd"] == "true" || a["negationInd"] == "1" {
            if blockDepth == nil { blockDepth = max(1, path.count - (name == "subject" ? 1 : 0)) }
            current?.skip = true
        }
        if name == "observation", current == nil, path.contains("entry") {
            let obs = Observation(depth: path.count)
            obs.eligible = ["30954-2", "8716-3"].contains(sectionCodes.last ?? "")
            obs.skip = blockDepth != nil || (a["moodCode"] ?? "EVN") != "EVN" || a["nullFlavor"] != nil
            current = obs
            return
        }
        guard let o = current, !o.skip else { return }
        let relative = path.count - o.depth
        let value = ImportField.trimmed(a["value"])
        switch (relative, name) {
        case (1, "templateId"):
            if ["2.16.840.1.113883.10.20.22.4.2", "2.16.840.1.113883.10.20.22.4.27"].contains(a["root"] ?? "") {
                o.eligible = true
            }
        case (1, "code"):
            o.name = ImportField.trimmed(a["displayName"])
            o.code = ImportField.trimmed(a["code"])
        case (1, "statusCode"): o.skip = ["nullified", "aborted", "cancelled", "obsolete"].contains(a["code"] ?? "")
        case (1, "effectiveTime"): o.when = value
        case (2, "low") where parent == "effectiveTime": o.when = value
        case (1, "value"):
            let type = (a["xsi:type"] ?? a["type"] ?? "PQ").split(separator: ":").last
            guard let type, ["PQ", "REAL", "INT"].contains(String(type)),
                  a["nullFlavor"] == nil, let numeric = ImportField.number(value), o.value == nil,
                  let comparator = ImportField.qualifier(a["comparator"] ?? "") else { o.skip = true; return }
            o.value = numeric
            o.qualifier = comparator
            o.unit = ImportField.trimmed(a["unit"])
        case (1, "interpretationCode"): o.interpretation = a["displayName"] ?? a["code"] ?? ""
        case (1, "referenceRange"):
            o.rangeCount += 1
            if o.rangeCount > 1 { o.invalidRange = true }
        case (4, "low"), (4, "high"):
            guard path[o.depth] == "referenceRange", parent == "value" else { return }
            if a["inclusive"] == "false" || a["inclusive"] == "0" || a["nullFlavor"] != nil ||
                a["comparator"] != nil || value.isEmpty || (name == "low" ? !o.low.isEmpty : !o.high.isEmpty) {
                o.invalidRange = true
            }
            if let unit = a["unit"], !unit.isEmpty { o.limitUnits.append(unit) }
            if name == "low" { o.low = value } else { o.high = value }
        default: break
        }
    }

    func characters(_ string: String) throws {
        if path.last == "name" || path.last == "given" || path.last == "family" ||
            (path.last == "text" && current != nil && path.contains("referenceRange")) {
            guard text.utf8.count + string.utf8.count <= 8192 else { throw ImportIssue.limit }
            text += string
        }
    }

    func end(_ name: String) throws {
        defer {
            if path.count == blockDepth { blockDepth = nil }
            path.removeLast()
            startingCounts.removeLast()
            text = ""
        }
        if name == "section" { sectionCodes.removeLast() }
        let content = ImportField.trimmed(text)
        if !content.isEmpty {
            if path.starts(with: ["recordTarget", "patientRole", "patient", "name"]) &&
                ["given", "family", "name"].contains(name) {
                person = ImportField.joined([person, content], with: " ")
                guard person.utf8.count <= 2048 else { throw ImportIssue.limit }
            }
            if path == ["recordTarget", "patientRole", "providerOrganization", "name"] {
                organization = content
            }
            if name == "name", path.contains("representedOrganization"), path.contains("performer") {
                current?.lab = content
            }
            if name == "text", path.contains("referenceRange") { current?.rangeText = content }
        }
        guard let o = current, path.count == o.depth, name == "observation" else { return }
        current = nil
        guard o.eligible, !o.skip, let number = o.value else {
            drafts.count("Skipped unsupported, negated or nonnumeric C-CDA observations")
            return
        }
        let date = ImportField.date(o.when, cda: true)
        var low = ImportField.number(o.low), high = ImportField.number(o.high)
        var notes = [ImportField.labeled("C-CDA code", o.code), ImportField.labeled("Reported interpretation", o.interpretation),
                     ImportField.labeled("Reported range", o.rangeText), ImportField.dateNote(o.when, parsed: date)]
        if o.invalidRange || o.limitUnits.contains(where: { $0 != o.unit }) ||
            (!o.low.isEmpty && low == nil) || (!o.high.isEmpty && high == nil) ||
            (low ?? -.infinity) > (high ?? .infinity) {
            drafts.count("Omitted complex or mismatched C-CDA limits")
            notes.append("Check reference limits in the original document.")
            low = nil
            high = nil
        }
        let source = !o.lab.isEmpty ? o.lab : (!organization.isEmpty ? organization : "C-CDA")
        try drafts.add(StructuredItem(title: o.name.isEmpty ? o.code : o.name, date: date,
                                      value: number, unit: o.unit, low: low, high: high, qualifier: o.qualifier,
                                      source: source, notes: ImportField.joined(notes), patient: person))
    }
}
