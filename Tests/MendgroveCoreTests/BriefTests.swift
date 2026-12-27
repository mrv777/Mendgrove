import Foundation
import PDFKit
import XCTest
@testable import MendgroveCore

final class BriefTests: XCTestCase {
    private let when = Date(timeIntervalSinceReferenceDate: 780_123_456.123456)

    private func profile() -> Person {
        var person = Person("Robin Rivera")
        person.birth = "1987-03-19"
        person.bloodType = "O+"
        person.emergencyName = "ContactNameOnly"
        person.emergencyPhone = "555-0107"
        person.doctor = "DoctorNameOnly"
        person.doctorPhone = "555-0121"
        person.notes = "HiddenProfileNotes"
        person.photo = Data("PhotoBytesOnly".utf8)
        return person
    }

    private func pdf(_ brief: Brief) throws -> PDFDocument {
        try XCTUnwrap(PDFDocument(data: brief.pdf()))
    }

    private func strings(_ brief: Brief) throws -> [String] {
        let document = try pdf(brief)
        return [try XCTUnwrap(document.string), String(decoding: try brief.json(), as: UTF8.self),
                String(decoding: brief.csv(), as: UTF8.self)]
    }

    private func object(_ brief: Brief) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: brief.json()) as? [String: Any])
    }

    func testSelectionExcludesTrashRelativesAndDocumentInternals() throws {
        let person = profile()
        let another = Person("OtherPersonSecret")
        let other = Record(.measurement, "OtherPersonValue", person: another.id, reading: Reading(123, "mg"))
        var trashed = Record(.measurement, "TrashSecret", person: person.id, reading: Reading(91, "mg"))
        trashed.deleted = when
        var report = Record(.document, "HiddenFilename", person: person.id, detail: "Lab report",
                            source: "Dr Test", notes: "PrivateDocumentNotes")
        let doc = Document(filename: "HiddenFilename.pdf", data: Data("PrivateOriginal".utf8),
                           pages: ["PrivateRawText"], usedOCR: true, thumbnail: Data("PrivateThumbnail".utf8),
                           warnings: ["PrivateParserWarning"])
        report.document = doc
        var row = Record(.measurement, "PublicMeasurement", person: person.id, date: when,
                         source: "HiddenFilename.pdf", notes: "PrivateUserNote", reading: Reading(-1.3, "mg/dL"))
        row.tags = ["PrivateTag"]
        row.sourceID = report.id
        row.sourcePage = 1
        row.nextID = UUID()
        let policy = Record(.insurance, "Coverage plan", person: person.id, detail: "HiddenMemberNumber")
        var brief = Brief(person: person, records: [other, trashed, row, row, report, policy])
        brief.includeBirth = false
        brief.includeContact = false
        for text in try strings(brief) {
            XCTAssertTrue(text.contains("PublicMeasurement"))
            XCTAssertTrue(text.contains(person.name))
            let secrets = [
                "OtherPersonSecret", "OtherPersonValue", "TrashSecret", "HiddenFilename", "PrivateRawText",
                "PrivateOriginal", "PrivateThumbnail", "PrivateParserWarning", "PrivateUserNote", "PrivateTag",
                "PrivateDocumentNotes", "HiddenMemberNumber", "1987-03-19", "Mar 19, 1987",
                "ContactNameOnly", "DoctorNameOnly", "555-0107", "555-0121", "HiddenProfileNotes",
                person.photo!.base64EncodedString(), doc.thumbnail!.base64EncodedString(), doc.digest,
                row.id.uuidString, row.nextID!.uuidString, person.id.uuidString, report.id.uuidString,
                doc.id.uuidString, another.id.uuidString
            ]
            for secret in secrets { XCTAssertFalse(text.contains(secret), secret) }
        }
        let rows = try XCTUnwrap(try object(brief)["records"] as? [[String: Any]])
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(rows.first?["sourcePage"] as? Int, 1)
        XCTAssertEqual(rows[1]["title"] as? String, "Lab report")
        let standalone = Brief(person: person, records: [row])
        let single = try XCTUnwrap(try object(standalone)["records"] as? [[String: Any]])
        XCTAssertNil(single[0]["sourcePage"])
        XCTAssertNil(single[0]["source"])
    }

    func testImportedProvenanceIsPrivateEvenWithoutTheOriginal() throws {
        let person = profile()
        let start = Library(people: [person])
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("PrivateSourceName.CSV")
        try "date,title,value,unit,notes\n2023-01-15,Test reading,4.5,mg,RetainedClinicalNote\n"
            .write(to: file, atomically: true, encoding: .utf8)
        let plan = try StructuredReviewPlan(.file(file), destination: person, library: start)
        let batch = try plan.batch(for: 0)
        for linked in [false, true] {
            let prepared = try plan.prepare(batch, selected: batch.eligible, identityConfirmed: true,
                                            markActive: false, linkOriginal: linked, in: start)
            let row = try XCTUnwrap(prepared.library.records.first { $0.kind == .measurement })
            XCTAssertEqual(row.sourceID != nil, linked)
            XCTAssertFalse(row.notes?.contains("PrivateSourceName") == true)
            XCTAssertTrue(row.notes?.contains("Imported from CSV") == true)
            var edited = row
            edited.notes = (row.notes ?? "") + "\nAsk about results in portal.csv"
            var share = Brief(person: person, records: [edited])
            share.includeNotes = true
            for text in try strings(share) { XCTAssertTrue(text.contains("Ask about results in portal.csv")) }
            var legacy = row
            legacy.notes = "RetainedClinicalNote\nPrivateSourceName.CSV"
            for selection in [[row], prepared.library.records, [legacy]] {
                var brief = Brief(person: person, records: selection)
                brief.includeNotes = true
                for text in try strings(brief) {
                    XCTAssertTrue(text.contains("RetainedClinicalNote"))
                    XCTAssertFalse(text.contains("PrivateSourceName"))
                }
            }
        }
    }

    func testNotesMentioningFormatsAndURLsRemainIntact() throws {
        let person = profile()
        let note = "Dizziness resolved. Request a .csv export.\r\n" +
            "Keep portal.json with other files.\r\nhttps://example.test/visit.json\r\n" +
            "Ask for a copy as .csv"
        let detail = "Mild. Ask if a .json copy is available."
        var row = Record(.measurement, "Example", person: person.id, date: when, notes: note,
                         reading: Reading(5, "mg"))
        let visit = Record(.visit, "Review", person: person.id, date: when, detail: detail, notes: note)
        for imported in [false, true] {
            row.tags = imported ? ["Imported", "CSV"] : nil
            var brief = Brief(person: person, records: [row, visit])
            brief.includeNotes = true
            let items = try XCTUnwrap(try object(brief)["records"] as? [[String: Any]])
            XCTAssertEqual(items[0]["notes"] as? String, note)
            XCTAssertEqual(items[1]["notes"] as? String, note)
            XCTAssertEqual(items[1]["detail"] as? String, detail)
            let restored = try StructuredImport.parseCSV(String(decoding: brief.csv(), as: UTF8.self))
            XCTAssertEqual(restored.items.first?.notes, note)
            let printed = try XCTUnwrap(try pdf(brief).string)
            XCTAssertTrue(printed.contains("Dizziness resolved"))
            XCTAssertTrue(printed.contains("Ask for a copy as .csv"))
            XCTAssertTrue(printed.contains(detail))
        }
    }

    func testLinkedFilenameIsRedactedWithoutLosingProseOrExposingTheOriginal() throws {
        let person = profile()
        let filename = "Confidential patient report.pdf"
        var doc = Record(.document, "Confidential patient report", person: person.id, detail: "Selected results")
        doc.document = Document(filename: filename, data: Data("PrivateBinary".utf8), pages: ["HiddenOCROnly"])
        var row = Record(.measurement, "Example", person: person.id, date: when,
                         detail: "Reviewed \(filename) with clinician.",
                         notes: "Before \(filename) after.\nFollow-up question.", reading: Reading(1, "mg"))
        row.sourceID = doc.id
        var brief = Brief(person: person, records: [row, doc])
        brief.includeNotes = true
        for text in try strings(brief) {
            XCTAssertTrue(text.contains("Before [file omitted] after."))
            XCTAssertTrue(text.contains("Follow-up question."))
            XCTAssertFalse(text.contains("Confidential patient report"))
            XCTAssertFalse(text.contains("HiddenOCROnly"))
            XCTAssertFalse(text.contains("PrivateBinary"))
        }
        let entries = try XCTUnwrap(try object(brief)["records"] as? [[String: Any]])
        XCTAssertEqual(entries[0]["detail"] as? String, "Reviewed [file omitted] with clinician.")
        XCTAssertEqual(entries[1]["title"] as? String, "Selected results")
    }

    func testLegacyHealthZIPLeavesOnlyTheClinicalNoteAndReviewDateCaveat() throws {
        let person = profile()
        var row = Record(.measurement, "Sleep", person: person.id, date: when, reading: Reading(7.2, "h"))
        row.tags = ["Imported", "Apple Health"]
        for suffix in ["", " · Date added during review"] {
            row.notes = "ClinicalNoteFirst\nImported from another practice\nClinicalNoteSecond\nPrivate Name 2025.ZIP" + suffix
            var brief = Brief(person: person, records: [row])
            brief.includeNotes = true
            for text in try strings(brief) {
                XCTAssertTrue(text.contains("ClinicalNoteFirst"))
                XCTAssertTrue(text.contains("Imported from another practice"))
                XCTAssertTrue(text.contains("ClinicalNoteSecond"))
                XCTAssertEqual(text.contains("Date added during review"), !suffix.isEmpty)
                XCTAssertFalse(text.contains("Private Name"))
            }
        }
    }

    func testImportedHistoryAndEmergencyOmitOriginalFilenameAndKeepDateCaveat() throws {
        let person = profile()
        let history = Record(.note, "Example", person: person.id,
                             detail: "Medication history · PrivateHistory.CCDA · Date added during review")
        let allergy = Record(.allergy, "Selected allergen", person: person.id, detail: "PrivateAllergy.CDA",
                             source: "PrivateSource.ccda")
        let visit = Record(.visit, "Selected visit", person: person.id, detail: "PrivateVisit.json")
        let measurement = Record(.measurement, "Selected measurement", person: person.id,
                                 notes: "Retain this\nPrivateHealth.xml\nPrivateSheet.tsv · Date added during review",
                                 reading: Reading(4.5, "mg"))
        for emergency in [false, true] {
            var brief = Brief(person: person, records: [history, allergy, visit, measurement], emergency: emergency)
            brief.includeNotes = true
            let exported = try strings(brief)
            for text in exported {
                for secret in ["PrivateHistory", "PrivateAllergy", "PrivateSource", "PrivateVisit", "PrivateHealth", "PrivateSheet"] {
                    XCTAssertFalse(text.contains(secret), secret)
                }
                if !emergency {
                    XCTAssertTrue(text.contains("Retain this"))
                    XCTAssertTrue(text.contains("Date added during review"))
                }
            }
            for text in exported.prefix(2) {
                XCTAssertTrue(text.contains("Selected allergen"))
                if !emergency { XCTAssertTrue(text.contains("Medication history")) }
            }
        }
    }

    func testEmergencyAllowlistAlwaysOmitsNotesQuestionsAndInactiveRows() throws {
        let person = profile()
        var medication = Record(.medication, "Active example", person: person.id, detail: "Detail only",
                                notes: "PrivateRecordNotes")
        medication.tags = ["PrivateRecordTag"]
        medication.doseTimes = [0, 720, 1380]
        medication.setDose(on: when, minute: 720, state: .taken)
        var inactive = medication
        inactive.id = UUID()
        inactive.title = "PastOnlyMedication"
        inactive.completed = when
        let allergy = Record(.allergy, "Contact allergen", person: person.id, detail: "Recorded reaction")
        let device = Record(.device, "Selected device", person: person.id)
        let condition = Record(.condition, "Selected condition", person: person.id)
        let unrelated = Kind.allCases.filter { ![Kind.medication, .allergy, .device, .condition].contains($0) }
            .map { Record($0, "PrivateOtherKind", person: person.id) }
        var brief = Brief(person: person, records: [medication, inactive, allergy, device, condition] + unrelated,
                          questions: "PrivateQuestions", emergency: true)
        brief.includeNotes = true
        let values = try strings(brief)
        for text in values {
            for secret in ["PrivateOtherKind", "PrivateRecordNotes", "PrivateRecordTag", "PastOnlyMedication",
                           "PrivateQuestions", "HiddenProfileNotes", "doseLog", "Taken"] {
                XCTAssertFalse(text.contains(secret), secret)
            }
        }
        for text in values.prefix(2) {
            for shown in ["Active example", "Contact allergen", "Recorded reaction", "Selected condition",
                          "Selected device", "ContactNameOnly", "DoctorNameOnly", "O+"] {
                XCTAssertTrue(text.contains(shown), shown)
            }
        }
        XCTAssertTrue(values[0].contains("12:00 AM"))
        XCTAssertTrue(values[0].contains("12:00 PM"))
        XCTAssertTrue(values[0].contains("11:00 PM"))
        XCTAssertEqual(try pdf(brief).pageCount, 1)
        XCTAssertEqual(values[2], "date,title,value,unit,low,high,qualifier,source,notes,patient\r\n")
        let empty = try pdf(Brief(person: person, records: [], emergency: true))
        XCTAssertTrue(try XCTUnwrap(empty.string).contains("No entries selected"))
    }

    func testJSONPreservesSelectedStructureAndOptInFields() throws {
        let person = profile()
        var medication = Record(.medication, "Tablet", person: person.id, date: when, detail: "Selected dose",
                                source: "Example clinic", notes: "Opted in notes")
        medication.doseTimes = [450, 800]
        medication.tags = ["Example tag"]
        medication.setDose(on: when, minute: 450, state: .skipped)
        var task = Record(.reminder, "Follow-up", person: person.id, date: when)
        task.recurrence = .quarterly
        task.completed = when
        var brief = Brief(person: person, records: [medication, task], questions: "Visit question", date: when)
        brief.includeNotes = true
        brief.sample = true
        let json = try object(brief)
        XCTAssertEqual(json["format"] as? String, "Mendgrove personal records")
        XCTAssertEqual(json["version"] as? Int, 1)
        XCTAssertEqual(json["sample"] as? Bool, true)
        XCTAssertEqual(json["questions"] as? String, "Visit question")
        let exported = try XCTUnwrap(json["person"] as? [String: Any])
        XCTAssertEqual(exported["name"] as? String, person.name)
        XCTAssertEqual(exported["birth"] as? String, person.birth)
        XCTAssertEqual(exported["emergencyPhone"] as? String, person.emergencyPhone)
        XCTAssertNil(exported["id"])
        XCTAssertNil(exported["notes"])
        XCTAssertNil(exported["photo"])
        let entries = try XCTUnwrap(json["records"] as? [[String: Any]])
        XCTAssertEqual(entries[0]["notes"] as? String, medication.notes)
        XCTAssertEqual(entries[0]["tags"] as? [String], medication.tags)
        XCTAssertEqual(entries[0]["doseTimes"] as? [Int], medication.doseTimes)
        let logs = try XCTUnwrap(entries[0]["doseLog"] as? [[String: Any]])
        XCTAssertEqual(logs[0]["status"] as? String, "Skipped")
        XCTAssertEqual(entries[1]["recurrence"] as? String, Recurrence.quarterly.rawValue)
        XCTAssertEqual(entries[1]["completed"] as? String, json["generatedAt"] as? String)
        let document = try XCTUnwrap(try pdf(brief).string)
        XCTAssertTrue(document.contains("Visit question"))
        XCTAssertTrue(document.contains("Opted in notes"))
        XCTAssertTrue(document.contains("FICTIONAL SAMPLE"))
    }

    func testSpreadsheetEscapingAndStructuredRoundTrip() throws {
        let person = Person("Rivera, \"Pat\"")
        let fields = ["=2+2", "+3", "-leading", "@label", "＝2", "＋text", "－text", "＠text", "O₂ saturation"]
        let rows = fields.enumerated().map { i, title -> Record in
            let reading = Reading(-1.2345678901234567, "µg/mL", low: -2.75, high: 1.25e-10, qualifier: "<=")
            return Record(.measurement, title, person: person.id, date: when.addingTimeInterval(Double(i)),
                          source: "Clinic \"A\", North", notes: "=literal\r\nsecond line, \"quoted\"", reading: reading)
        }
        var brief = Brief(person: person, records: rows)
        let noNotes = try StructuredImport.parseCSV(String(decoding: brief.csv(), as: UTF8.self))
        XCTAssertTrue(noNotes.items.allSatisfy { $0.notes.isEmpty })
        brief.includeNotes = true
        let csv = String(decoding: brief.csv(), as: UTF8.self)
        XCTAssertTrue(csv.hasPrefix("date,title,value,unit,low,high,qualifier,source,notes,patient\r\n"))
        XCTAssertTrue(csv.contains(",-1.2345678901234567,"))
        XCTAssertTrue(csv.contains(",-2.75,1.25e-10,"))
        for dangerous in fields.dropLast() { XCTAssertTrue(csv.contains("\"\t" + dangerous + "\"")) }
        XCTAssertTrue(csv.contains("\"\t=literal"))
        let result = try StructuredImport.parseCSV(csv)
        XCTAssertEqual(result.warnings, [])
        XCTAssertEqual(result.items.count, rows.count)
        for (item, original) in zip(result.items, rows) {
            XCTAssertEqual(item.title, original.title)
            XCTAssertEqual(item.value, original.reading?.value)
            XCTAssertEqual(item.unit, original.reading?.unit)
            XCTAssertEqual(item.low, original.reading?.low)
            XCTAssertEqual(item.high, original.reading?.high)
            XCTAssertEqual(item.qualifier, original.reading?.qualifier)
            XCTAssertEqual(item.patient, person.name)
            XCTAssertEqual(item.notes, original.notes)
            XCTAssertEqual(item.source, original.source)
            XCTAssertEqual(try XCTUnwrap(item.date).timeIntervalSince(original.date), 0, accuracy: 0.000001)
        }
    }

    func testSelectedKindsAppearAndInactiveMedicinesAreSeparate() throws {
        let person = profile()
        var rows: [Record] = []
        for (index, kind) in Kind.allCases.enumerated() {
            var row = Record(kind, "ChosenKind\(100 + index)", person: person.id, date: when)
            if kind == .measurement { row.reading = Reading(14, "units") }
            if kind == .document {
                row.document = Document(filename: "OriginalNameOnly.pdf", data: Data([1, 2]))
            }
            rows.append(row)
        }
        var ended = Record(.medication, "HistoricalTablet", person: person.id, date: when,
                           source: "FileNameOnly.PDF page 8")
        ended.completed = when.addingTimeInterval(7 * 86_400)
        rows.append(ended)
        let brief = Brief(person: person, records: rows, date: when)
        let rendered = try XCTUnwrap(try pdf(brief).string)
        let portable = String(decoding: try brief.json(), as: UTF8.self)
        for row in rows {
            XCTAssertTrue(rendered.contains(row.title), row.kind.rawValue)
            XCTAssertTrue(portable.contains(row.title), row.kind.rawValue)
        }
        for value in [rendered, portable] {
            XCTAssertFalse(value.contains("OriginalNameOnly"))
            XCTAssertFalse(value.contains("FileNameOnly"))
        }
        XCTAssertTrue(rendered.contains("Active medications"))
        XCTAssertTrue(rendered.contains("Inactive medications"))
        let history = try XCTUnwrap(rendered.components(separatedBy: "Inactive medications").last)
        XCTAssertTrue(history.contains("HistoricalTablet"))
        XCTAssertTrue(history.contains("Ended"))
    }

    func testLongQuestionsKeepAllLinesAndRepeatTheHeading() throws {
        let person = profile()
        let questions = (0..<176).map { String(format: "Line%03d", $0) }.joined(separator: "\r\n")
        var brief = Brief(person: person, records: [], questions: questions)
        brief.includeContact = false
        brief.includeBirth = false
        let document = try pdf(brief)
        XCTAssertGreaterThan(document.pageCount, 3)
        for index in 0..<document.pageCount {
            let page = try XCTUnwrap(document.page(at: index))
            let text = try XCTUnwrap(page.string)
            XCTAssertTrue(text.contains("Questions for this visit"))
            XCTAssertTrue(text.contains("Line"))
            XCTAssertFalse(text.contains("1987"))
            XCTAssertFalse(text.contains("ContactNameOnly"))
            assertMargins(page)
        }
        let text = try XCTUnwrap(document.string)
        for n in 0..<176 { XCTAssertEqual(text.components(separatedBy: String(format: "Line%03d", n)).count, 2) }
    }

    func testOversizedSingleFieldFailsWithoutSilentTruncation() throws {
        let selection = Brief(person: profile(), records: [], questions: String(repeating: "X", count: 1_048_577))
        XCTAssertThrowsError(try selection.pdf()) { error in
            guard case BriefFailure.tooLarge = error else { return XCTFail("Unexpected PDF error") }
        }
    }

    func testEveryMeasurementPageRepeatsColumnsIdentityAndPageCount() throws {
        let person = profile()
        var rows: [Record] = []
        for n in 0..<82 {
            let value = Reading(Double(n), "mg/dL", low: 0, high: 156, qualifier: n == 0 ? "<" : "")
            let date = when.addingTimeInterval(-Double(n) * 60)
            rows.append(Record(.measurement, String(format: "Result%03d", n), person: person.id,
                               date: date, source: "Sample clinic", reading: value))
        }
        var brief = Brief(person: person, records: rows, date: when)
        brief.sample = true
        let document = try pdf(brief)
        XCTAssertGreaterThanOrEqual(document.pageCount, 4)
        for index in 0..<document.pageCount {
            let page = try XCTUnwrap(document.page(at: index))
            XCTAssertEqual(page.bounds(for: .mediaBox), CGRect(x: 0, y: 0, width: 612, height: 792))
            let text = try XCTUnwrap(page.string)
            for value in ["Mendgrove", "FICTIONAL SAMPLE", person.name, "Mar 19, 1987", "Measurements",
                          "REFERENCE", "SOURCE", "RECORDED", "Page \(index + 1) of \(document.pageCount)"] {
                XCTAssertTrue(text.contains(value), "Missing \(value) on page \(index + 1)")
            }
            if index > 0 { XCTAssertTrue(text.contains("CONTINUED")) }
            assertMargins(page)
        }
        let text = try XCTUnwrap(document.string)
        for row in rows { XCTAssertEqual(text.components(separatedBy: row.title).count, 2, row.title) }
        XCTAssertTrue(text.contains("<0 mg/dL"))
    }

    func testSmallSpillFitsOnOneSheetWithoutDroppingRows() throws {
        let person = profile()
        let rows = (0..<13).map { index in
            Record(.measurement, String(format: "Test%03d", index), person: person.id,
                   date: when.addingTimeInterval(Double(index)), reading: Reading(Double(index), "mg"))
        }
        let document = try pdf(Brief(person: person, records: rows, date: when))
        XCTAssertEqual(document.pageCount, 1)
        let text = try XCTUnwrap(document.string)
        for row in rows { XCTAssertEqual(text.components(separatedBy: row.title).count, 2) }
        XCTAssertTrue(text.contains("Page 1 of 1"))
        assertMargins(try XCTUnwrap(document.page(at: 0)))
    }

    func testLongUnicodeAndUnbrokenTokensFlowAcrossPages() throws {
        var person = profile()
        person.name = "Zoë 美玲 Peña • जय"
        person.emergencyName = String(repeating: "Clínica del Río ", count: 12)
        let noteText = (0..<125).map { index in
            String(format: "Paragraph%03d", index) + "    Español, 中文, 日本語, العربية, 한국어  🩹"
        }.joined(separator: "\n") + "\nFinalMarker"
        let note = Record(.symptom, "Headache", person: person.id, date: when,
                          detail: String(repeating: "X", count: 430) + " ENDDETAIL", notes: noteText)
        let measurement = Record(.measurement, "Precise test", person: person.id, date: when,
                                 source: "Clínica", reading: Reading(1.234567891234567, "mg/dL",
                                                                     low: 1e-100, high: 4.765432123456789))
        var brief = Brief(person: person, records: [note, measurement], questions: String(repeating: "Question ", count: 90))
        brief.includeNotes = true
        let document = try pdf(brief)
        XCTAssertGreaterThan(document.pageCount, 3)
        let text = try XCTUnwrap(document.string)
        for marker in ["Zoë", "ENDDETAIL", "FinalMarker", "1.234567891234567", "4.765432123456789"] {
            XCTAssertTrue(text.contains(marker), "Missing \(marker)")
        }
        for n in 0..<125 { XCTAssertTrue(text.contains(String(format: "Paragraph%03d", n))) }
        for n in 0..<document.pageCount { assertMargins(try XCTUnwrap(document.page(at: n))) }
    }

    private func assertMargins(_ page: PDFPage, file: StaticString = #filePath, line: UInt = #line) {
        let printable = CGRect(x: 33, y: 18, width: 546, height: 750)
        for index in 0..<page.numberOfCharacters {
            let glyph = page.characterBounds(at: index)
            if !glyph.isEmpty && !printable.contains(glyph) {
                XCTFail("Out-of-bounds text at \(glyph)", file: file, line: line)
                return
            }
        }
    }
}
