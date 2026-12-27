import Foundation
import XCTest
import PDFKit
import MendgroveCore

/// Artificial reports. The values and limits exercise display and matching.
final class LabReportTests: XCTestCase {
    private let person = Person("Synthetic person")
    private let newer = Day.date("2026-06-23")!
    private let older = Day.date("2026-06-04")!

    private func result(_ name: String, _ value: Double = 6, _ unit: String = "mg/dL",
                        panel: String = "Chemistry", previous: Bool = false) -> Record {
        var row = Record(.measurement, name, person: person.id, date: previous ? older : newer,
                         source: previous ? "Report B" : "Report A", reading: Reading(value, unit, low: 4, high: 9))
        row.lab = LabInfo(panel)
        return row
    }

    private func document(_ title: String = "Report") -> Record {
        var row = Record(.document, title, person: person.id, date: newer, detail: "Lab report", source: "Report A")
        row.document = Document(filename: "example.pdf", data: Data(title.utf8), pageCount: 7)
        return row
    }

    private func index(_ records: [Record]) -> RecordsIndex {
        RecordsIndex(Library(people: [person], records: records), person: person)
    }

    private func comparison(_ records: [Record]) throws -> LabResultsTable {
        let history = LabReportIndex(index: index(records))
        XCTAssertEqual(history.reports.count, 2)
        return LabResultsTable(primary: try XCTUnwrap(history.reports.first), comparison: history.reports.last)
    }

    func testScopeIncludesTaggedObservationsAndLinkedLabsOnly() throws {
        let doc = document(), pending = document("Unlinked")
        var linked = result("Example A")
        linked.lab = nil
        linked.sourceID = doc.id
        linked.sourcePage = 4
        linked.source = nil
        var fhir = result("Example B")
        fhir.lab = nil
        fhir.tags = ["Imported", "FHIR"]
        var cda = result("Example C")
        cda.lab = nil
        cda.tags = ["C-CDA"]
        let text = Record(.labText, "Example D", person: person.id, date: newer, detail: "Reported", source: "Report A")
        var home = result("No lab metadata")
        home.lab = nil
        var wearable = result("Wearable")
        wearable.tags = ["Imported", "Fitbit"]
        wearable.sourceID = doc.id
        var watch = result("Watch")
        watch.notes = "Watch summary · Steps"
        var removed = result("Removed")
        removed.deleted = .now
        var other = result("Other person")
        other.personID = UUID()
        let rows = [linked, fhir, cda, text, home, wearable, watch, removed, other, doc, pending]
        let snapshot = index(rows)
        let history = LabReportIndex(index: snapshot)
        XCTAssertEqual(history.reports.count, 1)
        let group = try XCTUnwrap(history.reports.first)
        XCTAssertEqual(group.source, "Report A")
        XCTAssertEqual(Set(group.records.map(\.id)), [linked.id, fhir.id, cda.id, text.id])
        XCTAssertEqual(group.textCount, 1)
        XCTAssertEqual(group.document(for: linked), doc)
        XCTAssertEqual(group.panel(for: linked), doc.title)
        XCTAssertEqual(history.unlinkedDocuments, [pending])
        XCTAssertTrue(LabReportIndex.includes(linked, in: snapshot))
        XCTAssertFalse(LabReportIndex.includes(other, in: snapshot))
        XCTAssertFalse(LabReportIndex.includes(wearable, in: snapshot))
        XCTAssertNil(history.report(containing: removed.id))
    }

    func testObservationDatesAndDocumentFocusAreDistinct() throws {
        let doc = document("Combined collection dates")
        let other = document("Supplement")
        var a = result("One")
        a.sourceID = doc.id
        a.sourcePage = 6
        var b = result("One", previous: true)
        b.source = "report a"
        b.sourceID = doc.id
        b.sourcePage = 1
        var c = result("Second")
        c.source = " REPORT  A "
        c.date = newer.addingTimeInterval(-1_800)
        c.sourceID = other.id
        var d = result("Separate laboratory")
        d.source = "Lab C"
        d.date = newer.addingTimeInterval(-900)
        let history = LabReportIndex(index: index([b, doc, d, c, a, other]))
        XCTAssertEqual(history.reports.map { Day.key($0.date) }, ["2026-06-23", "2026-06-23", "2026-06-04"])
        let group = try XCTUnwrap(history.report(containing: a.id))
        XCTAssertEqual(group.records.map(\.id), [a.id, c.id])
        XCTAssertEqual(group.documents.count, 2)
        XCTAssertEqual(history.report(containing: doc.id)?.id, group.id)
        XCTAssertEqual(history.report(containing: try XCTUnwrap(doc.document?.id))?.id, group.id)
        XCTAssertEqual(history.report(containing: b.id)?.date, older)
        XCTAssertEqual(history.report(containing: other.id)?.id, group.id)
        XCTAssertNotEqual(history.report(containing: d.id)?.id, group.id)
    }

    func testNoImplicitJoinOfUnknownSourcesOrPeople() throws {
        var one = document("First"), two = document("Second")
        one.source = nil
        two.source = nil
        var a = result("A"), b = result("B")
        a.source = nil; a.sourceID = one.id
        b.source = ""; b.sourceID = two.id
        let groups = LabReportIndex(index: index([one, two, a, b])).reports
        XCTAssertEqual(groups.count, 2)
        let group = try XCTUnwrap(groups.first)
        XCTAssertNil(LabResultsTable(primary: group, comparison: group).comparison)
        let person2 = Person("Synthetic second person")
        var foreign = result("A")
        foreign.personID = person2.id
        let another = RecordsIndex(Library(people: [person2], records: [foreign]), person: person2)
        let table = LabResultsTable(primary: group, comparison: LabReportIndex(index: another).reports.first)
        XCTAssertNil(table.comparison)
        XCTAssertTrue(table.lines.allSatisfy { $0.second == nil })
    }

    func testRepeatedNamesMatchByPanelAndUnitWithoutLosingRows() throws {
        let rows = [
            result("Example", 23, "%", panel: "Panel one"),
            result("Example", 12, "K/mcL", panel: "Panel one"),
            result("EXAMPLE", 5, "K/mcL", panel: "Panel two"),
            result("Example", 7, "mg/L", panel: "Panel two"),
            result("example ", 10, "x10E3/uL", panel: "Panel two", previous: true),
            result("Example", 13, "K/µL", panel: "Panel one", previous: true),
            result("Example", 24, "%", panel: "Panel one", previous: true)
        ]
        for batch in [rows, Array(rows.reversed())] {
            let table = try comparison(batch)
            XCTAssertEqual(table.lines.count, 4)
            XCTAssertEqual(table.count(.matched), 3)
            XCTAssertEqual(table.count(.single), 1)
            XCTAssertTrue(table.lines.allSatisfy(\.repeated))
            XCTAssertEqual(Set(table.lines.compactMap { $0.first?.id }), Set(rows.prefix(4).map(\.id)))
            XCTAssertEqual(Set(table.lines.compactMap { $0.second?.id }), Set(rows.suffix(3).map(\.id)))
            XCTAssertEqual(table.lines.first { $0.first?.id == rows[1].id }?.second?.id, rows[5].id)
            XCTAssertEqual(table.lines.first { $0.first?.id == rows[2].id }?.second?.id, rows[4].id)
            XCTAssertEqual(table.lines.first { !$0.paired }?.first?.id, rows[3].id)
            XCTAssertEqual(table.count(.differences), 0)
        }
        for unit in ["%", "％", "PERCENT", "pct", "% of total", "Percent of cells"] {
            let percent = try comparison([result("Example", 80, unit), result("Example", 7, "10*3/uL", previous: true)])
            XCTAssertEqual(percent.count(.matched), 0, unit)
            XCTAssertEqual(percent.count(.single), 2, unit)
        }
    }

    func testAliasMatchingNeverMutatesUnitsOrSharesLimits() throws {
        for (left, right, equivalent) in [
            ("K/mcL","x10E3/uL",true), ("mil/mcL","x10E6/uL",true), ("fl","fL",true),
            ("μIU/mL","µIU/mL",true), ("mL/min/1.73m²","mL/min/1.73m^2",true),
            ("mcUnits/mL","uIU/mL",false), ("IU/L","Units/L",false), ("mL/min/1.73","mL/min/1.73m²",false),
            ("nmol/L","mmol/L",false), ("mL","ML",false), ("K/mcL","x10E6/uL",false)
        ] {
            let a = result("Test A", 8, left)
            var b = result("Test   A", 8, right, previous: true)
            b.reading = Reading(8, right, high: 8, upperExclusive: true)
            let table = try comparison([a,b])
            let line = try XCTUnwrap(table.lines.first)
            XCTAssertEqual(table.lines.count, 1)
            XCTAssertEqual(line.unitMismatch, !equivalent, "\(left), \(right)")
            XCTAssertEqual(line.unitAlias, equivalent)
            XCTAssertEqual(line.first?.row.reading?.unit, left)
            XCTAssertEqual(line.second?.row.reading?.unit, right)
            XCTAssertEqual(line.first?.reference, "4–9")
            XCTAssertEqual(line.second?.reference, "< 8")
            XCTAssertFalse(try XCTUnwrap(line.first).outside)
            XCTAssertTrue(try XCTUnwrap(line.second).outside)
            XCTAssertEqual(table.count(.outside), 1)
        }
    }

    func testRepeatedTestsPreferSameUnitsAcrossDifferentPanelsAndMethods() throws {
        var a = result("Repeated", 1, "g/L", panel: "New A")
        let b = result("Repeated", 2, "mg/dL", panel: "New B")
        var c = result("Repeated", 3, "mg/dL", panel: "Old C", previous: true)
        var d = result("Repeated", 4, "g/L", panel: "Old D", previous: true)
        a.lab?.method = "New method"
        c.lab?.method = "Old method"
        d.lab?.method = "Old method"
        for entry in [[a,b,c,d],[a,b,d,c],[b,a,d,c]] {
            let table = try comparison(entry)
            XCTAssertEqual(table.count(.matched), 2)
            XCTAssertTrue(table.lines.allSatisfy { !$0.unitMismatch && $0.methodMismatch && $0.panelMismatch })
            XCTAssertEqual(table.lines.first { $0.first?.id == a.id }?.second?.id, d.id)
        }
    }

    func testTextResultsQualifiedValuesMethodsPanelChangesAndSearch() throws {
        var a = result("Example method")
        a.lab = LabInfo("Panel A", printedName: "Reported alias", calculated: true, method: "Formula A")
        var b = result("Example method", panel: "Panel B", previous: true)
        b.lab?.method = "Direct"
        var text = Record(.labText, "Color", person: person.id, date: newer, detail: "Pale yellow", source: "Report A")
        text.lab = LabInfo("Other panel", referenceText: "Variable")
        var qualified = result("Color", previous: true)
        qualified.reading = Reading(2, "units", low: 4, qualifier: "<")
        let table = try comparison([a,b,text,qualified])
        XCTAssertEqual(table.count(.text), 1)
        XCTAssertEqual(table.count(.calculated), 1)
        XCTAssertEqual(table.count(.outside), 0)
        XCTAssertEqual(table.count(.differences), 2)
        let method = try XCTUnwrap(table.sections(query: "alias direct", panel: "Panel B").first?.lines.first)
        XCTAssertTrue(method.methodMismatch)
        XCTAssertTrue(method.panelMismatch)
        XCTAssertEqual(method.first?.printedName, "Reported alias")
        let color = try XCTUnwrap(table.sections(query: "YELLOW variable", filter: .text).first?.lines.first)
        XCTAssertTrue(color.typeMismatch)
        XCTAssertEqual(color.first?.value, "Pale yellow")
        XCTAssertEqual(color.first?.reference, "Variable")
        XCTAssertEqual(color.second?.value, "<2 units")
        XCTAssertTrue(table.sections(query: "unrelated").isEmpty)
    }

    func testDenseReportsKeepAllResultsAndQualitativeRows() throws {
        var rows = [Record]()
        for previous in [false, true] {
            for i in 0..<(previous ? 39 : 88) {
                var sample = result("Synthetic \(i)", Double(i), panel: "Panel \(i % (previous ? 5 : 15))", previous: previous)
                if i.isMultiple(of: 8) {
                    sample.kind = .labText
                    sample.reading = nil
                    sample.detail = "Qualitative"
                }
                rows.append(sample)
            }
        }
        let table = try comparison(rows)
        XCTAssertEqual(table.primary.panelCount, 15)
        XCTAssertEqual(table.comparison?.panelCount, 5)
        XCTAssertEqual(table.count(.all), 88)
        XCTAssertEqual(table.count(.matched), 39)
        XCTAssertEqual(table.count(.single), 49)
        XCTAssertEqual(table.count(.text), 11)
        XCTAssertEqual(table.sections().flatMap(\.lines).count, 88)
        XCTAssertEqual(table.sections(filter: .matched).flatMap(\.lines).count, 39)
        XCTAssertEqual(table.sections(filter: .single).flatMap(\.lines).count, 49)
        let swapped = LabResultsTable(primary: try XCTUnwrap(table.comparison), comparison: table.primary)
        XCTAssertEqual(swapped.count(.matched), 39)
        XCTAssertEqual(swapped.lines.filter { $0.first == nil }.count, 49)
    }

    func testPanelOrderUsesFirstKnownSourcePage() throws {
        let doc = document()
        var first = result("First", panel: "Z panel"), last = result("Last", panel: "A panel")
        first.sourceID = doc.id; first.sourcePage = 1
        last.sourceID = doc.id; last.sourcePage = 5
        let report = try XCTUnwrap(LabReportIndex(index: index([first, doc, last])).reports.first)
        let table = LabResultsTable(primary: report)
        XCTAssertEqual(table.sections().map(\.title), ["Z panel", "A panel"])
    }

    private func pdf(_ report: LabResultsPDF) throws -> PDFDocument {
        let bytes = try report.render()
        XCTAssertTrue(bytes.starts(with: Data("%PDF".utf8)))
        return try XCTUnwrap(PDFDocument(data: bytes))
    }

    func testPDFSelectionAndOptionalNamesExcludeUnselectedCellsNotesAndPaths() throws {
        let doc = document("Private document title")
        var a = result("Marker", 6789, "mmol/L")
        a.lab = LabInfo("Do not include this panel", printedName: "First label", calculated: true)
        var b = result("Marker", 42, "units", panel: "Panel B", previous: true)
        b.lab = LabInfo("Panel B", printedName: "Special marker", method: "Assay B")
        b.sourceID = doc.id
        b.sourcePage = 4
        b.tags = ["Sensitive metadata"]
        b.notes = "Attachment example.pdf secret"
        let table = try comparison([a, doc, b])
        let report = try LabResultsPDF(table: table, selected: [b.id], person: person, sample: true)
        let document = try pdf(report)
        let text = try XCTUnwrap(document.string)
        XCTAssertEqual(document.pageCount, 1)
        XCTAssertEqual(report.title, "Lab results")
        for value in ["Lab results", "Jun 4, 2026", "Report B", "42 units", "Special marker", "Assay B",
                      "Original 1, p. 4", "FICTIONAL SAMPLE"] {
            XCTAssertTrue(text.contains(value), "Missing \(value): \(text)")
        }
        for forbidden in [person.name,"Report A","Jun 23, 2026","First label","Do not include","6789","mmol/L",
                          "secret","example.pdf","Private document title","Sensitive metadata","Different units","Calculated"] {
            XCTAssertFalse(text.contains(forbidden), forbidden)
        }
        XCTAssertTrue(try XCTUnwrap(document.page(at: 0)).annotations.isEmpty)
        let hidden = try pdf(LabResultsPDF(table: table, selected: [b.id], person: person, includeName: true, includeSources: false))
        XCTAssertTrue(hidden.string?.contains(person.name) == true)
        XCTAssertFalse(hidden.string?.contains("Report B") == true)
    }

    func testPDFReferenceSignsMethodsAndQualitativeResults() throws {
        var a = result("Example", 8, "mg/L")
        a.reading = Reading(8, "mg/L", high: 8, upperExclusive: true)
        a.lab = LabInfo("Panel A", calculated: true, method: "Formula A")
        var b = result("Example", 6, "g/L", panel: "Panel B", previous: true)
        b.reading = Reading(6, "g/L", low: 5, qualifier: "<", lowerExclusive: true)
        var c = Record(.labText, "Appearance", person: person.id, date: older, detail: "Clear", source: "Report B")
        c.lab = LabInfo("Panel B", referenceText: "As reported")
        let table = try comparison([a,b,c])
        let report = try LabResultsPDF(table: table, selected: [a.id, b.id, c.id], person: person)
        let text = try XCTUnwrap(try pdf(report).string)
        XCTAssertEqual(report.title, "Lab comparison")
        XCTAssertEqual(report.count, 3)
        for value in ["8 mg/L", "<6 g/L", "Ref. < 8", "Ref. > 5", "Above range", "Calculated", "Formula A",
                      "Check method", "Different units", "Clear", "Ref. As reported", "Jun 23, 2026", "Jun 4, 2026"] {
            XCTAssertTrue(text.contains(value), "Missing \(value): \(text)")
        }
        XCTAssertFalse(text.contains("Below range"))
    }

    func testPDFDistinguishesSameDayReportsWithHiddenLabNames() throws {
        var a = result("Example"), b = result("Example", previous: true)
        a.source = "Synthetic lab one"
        b.source = "Synthetic lab two"
        b.date = a.date.addingTimeInterval(-1800)
        let table = try comparison([a,b])
        let data = try LabResultsPDF(table: table, selected: [a.id,b.id], person: person, includeSources: false)
        let raw = try XCTUnwrap(try pdf(data).string)
        let text = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        XCTAssertTrue(text.contains("A · Jun 23, 2026"))
        XCTAssertTrue(text.contains("B · Jun 23, 2026"))
        XCTAssertFalse(text.contains("Synthetic lab"))
    }

    func testOriginalNumbersFollowSelectedColumnsEvenWhenFirstTestIsRightOnly() throws {
        let left = document("Left file"), right = document("Right file")
        var a = result("Later alphabetical title"), b = result("A first title", previous: true)
        a.sourceID = left.id
        a.sourcePage = 5
        b.sourceID = right.id
        b.sourcePage = 3
        let table = try comparison([left, right, a, b])
        let both = try LabResultsPDF(table: table, selected: [a.id, b.id], person: person)
        let text = try XCTUnwrap(try pdf(both).string)
        XCTAssertTrue(text.contains("Original 1, p. 5"))
        XCTAssertTrue(text.contains("Original 2, p. 3"))
        let single = try LabResultsPDF(table: table, selected: [b.id], person: person)
        let selection = try XCTUnwrap(try pdf(single).string)
        XCTAssertTrue(selection.contains("Original 1, p. 3"))
        XCTAssertFalse(selection.contains("Original 2"))
    }

    func testPDFPreservesLongTextAcrossPagesAndRepeatsBothColumns() throws {
        let body = String(repeating: "Synthetic multi-line result. ", count: 245) + "End of long finding"
        var long = Record(.labText, "Long report", person: person.id, date: newer, detail: body, source: "Report A")
        long.lab = LabInfo("Description")
        var short = Record(.labText, "Long report", person: person.id, date: older, detail: "Prior finding", source: "Report B")
        short.lab = LabInfo("Description")
        let table = try comparison([long,short])
        let output = try pdf(LabResultsPDF(table: table, selected: [long.id,short.id], person: person))
        XCTAssertGreaterThan(output.pageCount, 2)
        let content = try XCTUnwrap(output.string).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        XCTAssertTrue(content.contains("End of long finding"))
        XCTAssertEqual(content.components(separatedBy: "Synthetic multi-line result.").count - 1, 245)
        for i in 0..<output.pageCount {
            let page = try XCTUnwrap(output.page(at: i))
            let text = try XCTUnwrap(page.string)
            XCTAssertTrue(text.contains("Report A") && text.contains("Report B"))
            XCTAssertTrue(text.contains("Jun 23, 2026") && text.contains("Jun 4, 2026"))
            XCTAssertTrue(text.contains("Page \(i + 1) of \(output.pageCount)"))
            XCTAssertTrue(page.annotations.isEmpty)
            let pageBox = page.bounds(for: .mediaBox)
            XCTAssertEqual(pageBox.size, CGSize(width: 612, height: 792))
            for offset in stride(from: 0, to: page.numberOfCharacters, by: 19) {
                let bounds = page.characterBounds(at: offset)
                if bounds.width > 0 && bounds.height > 0 {
                    XCTAssertTrue(pageBox.insetBy(dx: 20, dy: 20).contains(bounds), "Page \(i), \(bounds)")
                }
            }
        }
    }

    func testPDFRejectsUnknownSelectionsMixedProfilesAndPrivateFields() throws {
        let doc = document()
        var a = result("Example")
        a.sourceID = doc.id
        a.lab = LabInfo("example.pdf", printedName: "example.pdf", method: "/Users/private/report.pdf")
        let b = result("Other", previous: true)
        let table = try comparison([doc,a,b])
        XCTAssertThrowsError(try LabResultsPDF(table: table, selected: [], person: person))
        XCTAssertThrowsError(try LabResultsPDF(table: table, selected: [UUID(),a.id], person: person))
        XCTAssertThrowsError(try LabResultsPDF(table: table, selected: [a.id], person: Person("Other")))
        let text = try XCTUnwrap(try pdf(LabResultsPDF(table: table, selected: [a.id], person: person)).string)
        XCTAssertFalse(text.contains("example.pdf"))
        XCTAssertFalse(text.contains("/Users/"))
        a.lab?.referenceText = "Look at example.pdf"
        let bad = try comparison([doc,a,b])
        XCTAssertThrowsError(try LabResultsPDF(table: bad, selected: [a.id], person: person))
    }

    func testPDFHonorsCancellation() async throws {
        let a = result("Example")
        let table = try comparison([a, result("Other", previous: true)])
        let report = try LabResultsPDF(table: table, selected: [a.id], person: person)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try report.render()
        }
        do { _ = try await task.value; XCTFail("Cancelled render returned a PDF") }
        catch is CancellationError {} catch { XCTFail("Unexpected error \(error)") }
    }
}
