import Foundation
import PDFKit
import XCTest
@testable import Mendgrove
import MendgroveCore

final class LabExportDraftTests: XCTestCase {
    func testOnlyExpandedFilteredPanelsAreOfferedAndPairCanBeReduced() throws {
        let person = Person("Example profile")
        let firstDate = try XCTUnwrap(Day.date("2026-07-21"))
        let secondDate = try XCTUnwrap(Day.date("2026-07-08"))
        func number(_ title: String, _ value: Double, _ panel: String, before: Bool = false) -> Record {
            var row = Record(.measurement, title, person: person.id, date: before ? secondDate : firstDate,
                             source: before ? "Earlier lab" : "Current lab", reading: Reading(value, "mg/L", high: 6))
            row.lab = LabInfo(panel)
            return row
        }
        let high = number("Shown pair", 7, "Expanded")
        let normal = number("Shown pair", 5, "Expanded", before: true)
        let hidden = number("Hidden by filter", 4, "Expanded")
        let collapsed = number("Collapsed result", 9, "Collapsed")
        let index = RecordsIndex(Library(people: [person], records: [high, normal, hidden, collapsed]), person: person)
        let reports = LabReportIndex(index: index).reports
        let table = LabResultsTable(primary: try XCTUnwrap(reports.first), comparison: reports.last)
        let shown = table.sections(filter: .outside).filter { $0.title != "Collapsed" }
        let draft = LabExportDraft(table: table, sections: shown, person: person, indexID: index.id, sample: false)
        XCTAssertEqual(draft.offered, [high.id, normal.id])
        let chosen = try LabResultsPDF(table: draft.table, selected: draft.offered.subtracting([high.id]), person: person)
        let text = try XCTUnwrap(PDFDocument(data: try chosen.render())?.string)
        XCTAssertTrue(text.contains("Earlier lab"))
        XCTAssertTrue(text.contains("5 mg/L"))
        for omitted in ["7 mg/L", "Hidden by filter", "Collapsed result", "Current lab", "Jul 21, 2026", person.name] {
            XCTAssertFalse(text.contains(omitted))
        }
        let empty = LabExportDraft(table: table, sections: [], person: person, indexID: index.id, sample: false)
        XCTAssertTrue(empty.offered.isEmpty)
    }
}
