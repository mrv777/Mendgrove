import Foundation
import XCTest
@testable import MendgroveCore

final class LinkedReadingsTests: XCTestCase {
    private func record(page: Int? = 4, qualifier: String = "") -> Record {
        var saved = Record(.measurement, "  TéST marker ", person: UUID(),
                           reading: Reading(4.75, " mg/L ", qualifier: qualifier))
        saved.sourceID = UUID()
        saved.sourcePage = page
        return saved
    }

    private func candidate(page: Int = 4, qualifier: String = "") -> ScanCandidate {
        ScanCandidate(title: "test marker", value: 4.75, qualifier: qualifier, unit: "mg/L",
                      low: 1, high: 5, page: page, line: "Test marker 4.75 mg/L")
    }

    func testComparisonFormsPreserveStrictnessAndDirection() {
        let groups = [["", "="], ["<=", "≤"], ["≥", ">="], ["<"], [">"]]
        for group in groups {
            for saved in group {
                let index = LinkedReadings(rows: [record(qualifier: " \(saved) ")])
                for form in groups.joined() {
                    XCTAssertEqual(index.contains(candidate(qualifier: form)), group.contains(form),
                                   "Saved \(saved), proposed \(form)")
                }
            }
        }
    }

    func testPageSensitiveUnlessLinkIsForWholeDocument() {
        let index = LinkedReadings(rows: [record()])
        XCTAssertTrue(index.contains(candidate()))
        XCTAssertFalse(index.contains(candidate(page: 2)))
        XCTAssertTrue(LinkedReadings(rows: [record(page: nil)]).contains(candidate(page: 2)))
    }

    func testDistinctValuesUnitsAndTitlesStayInOriginalOrder() {
        let index = LinkedReadings(rows: [record()])
        var unit = candidate()
        unit.unit = "Mg/L"
        var value = candidate()
        value.value = value.value.nextUp
        var name = candidate()
        name.title = "Another marker"
        let all = [unit, candidate(), name, value, candidate()]
        XCTAssertEqual(index.unlinked(all).map(\.id), [unit.id, name.id, value.id])
        XCTAssertEqual(LinkedReadings(rows: []).unlinked(all).map(\.id), all.map(\.id))
    }

    func testExcludedRowsCannotSuppressASuggestion() {
        var deleted = record()
        deleted.deleted = Date()
        var note = record()
        note.kind = .note
        var incomplete = record()
        incomplete.reading = nil
        let index = LinkedReadings(rows: [deleted, note, incomplete])
        XCTAssertFalse(index.contains(candidate()))
    }
}
