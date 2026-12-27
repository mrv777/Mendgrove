import Foundation
import XCTest
@testable import MendgroveCore

final class ScanDateTests: XCTestCase {
    func testClinicalEventsRankAheadOfReportAndKeepSourceLines() {
        let collection = "  Specimen Collection Date/Time:\t2024-02-29 09:15 AM  "
        let pages = [
            "Report date: 2024-03-10\nAppointment: April 4, 2024\nExam date: Mar. 2, 2024",
            "Date of service | March 1 2024\nSAMPLED ON: 2/28/2024 at 11:59 pm",
            "",
            collection
        ]
        let items = ScanDate.suggestions(in: pages)
        XCTAssertEqual(items.map(\.label), [
            "Collection date", "Sample date · US MM/DD/YYYY", "Service date",
            "Exam date", "Appointment date", "Report date"
        ])
        XCTAssertEqual(items.map(\.page), [4, 2, 2, 1, 1, 1])
        XCTAssertEqual(items.map { Day.key($0.date) }, [
            "2024-02-29", "2024-02-28", "2024-03-01", "2024-03-02", "2024-04-04", "2024-03-10"
        ])
        XCTAssertEqual(items.first?.line, collection)
        XCTAssertTrue(items.allSatisfy { Calendar(identifier: .gregorian).component(.hour, from: $0.date) == 12 })
        XCTAssertEqual(items.map(\.id), ScanDate.suggestions(in: pages).map(\.id))
    }

    func testExactDeduplicationKeepsMostRelevantLabelPerPage() {
        let rows = ScanDate.suggestions(in: [
            """
            Report date: 2025-12-08
            Exam date: 2025-12-08
            Collected: 12/08/2025
            Sample collected on December 8, 2025
            Collected 2025-12-07
            Date collected: 2025-12-08
            """,
            "Report: 2025-12-08\nReported on: 2025-12-08"
        ])
        XCTAssertEqual(rows.map(\.id), ["1|2025-12-08", "1|2025-12-07", "2|2025-12-08"])
        XCTAssertEqual(rows.map(\.label), ["Collection date", "Collection date", "Report date"])
        XCTAssertEqual(rows.first?.line, "Sample collected on December 8, 2025")
    }

    func testExplicitLabelsAndNotation() throws {
        let inputs = [
            "Date of specimen collection: 2026-09-08", "SPECIMEN COLLECTED\tSep 8 2026",
            "• Exam date – September 08, 2026", "| Date of visit | Sept. 8, 2026 |",
            "Appointment scheduled for 2026-09-08 13:00:05", "Reported on 2026-09-08",
            "Collected date: 2026-09-08", "Sampled date: Sep 8, 2026", "Sample collection: 2026-09-08",
            "Collection date / time: 2026-09-08 13:50",
            "DOS: 09/08/2026", "Date & time of service = 9/8/2026 8:05AM",
            "Sample date 09/08/2026", "Blood drawn on 09/08/2026 at 12:00 PM"
        ]
        for input in inputs {
            let rows = ScanDate.suggestions(in: [input])
            let entry = try XCTUnwrap(rows.first, input)
            XCTAssertEqual(entry.line, input)
            XCTAssertEqual(Day.key(entry.date), "2026-09-08", input)
            XCTAssertEqual(entry.label.contains("US MM/DD/YYYY"), input.contains("/8/") || input.contains("/08/"), input)
        }
    }

    func testRejectUnrelatedDatesAndAmbiguousRows() {
        let unrelated = [
            "DOB: 1987-03-01", "Birth date: 03/01/1987", "Date of birth: March 1, 1987",
            "D.O.B. 1987-03-01", "Report printed on: 2025-06-01", "Printed: 2025-06-01",
            "Report generated: 2025-06-01", "Timestamp 2025-06-01T00:00:00Z",
            "2025-06-01 13:45:07", "Expiration date: 2025-06-01", "Expires on 2025-06-01",
            "Date: 2025-06-01", "2025-06-01", "Receipt Date: 2025-06-01",
            "Previous report date 2024-01-02", "Next appointment 2025-06-01",
            "DOB: 1987-03-01 | Exam date: 2025-06-01", "Collection date: DOB 1987-03-01",
            "Exam date: 2025-06-01 to 2025-06-08", "Collected: 2025-06-01, prior 2025-05-20",
            "Exam: 2025-06-01T14:05:08Z", "Data collection date: 2025-06-01",
            "Collection date", "2025-06-01", "Account: 2025-06-01", "Specimen: 2025-06-01"
        ]
        XCTAssertTrue(ScanDate.suggestions(in: [unrelated.joined(separator: "\n")]).isEmpty)
        XCTAssertTrue(ScanDate.suggestions(in: ["Date of service:", "2026-12-24"]).isEmpty)
    }

    func testInvalidValuesAreNeverRepairedOrRolledForward() {
        let dates = [
            "2025-02-29", "1900-02-29", "2024-02-30", "2026-13-01", "2026-00-01",
            "2026-01-00", "2026-01-32", "2026-1-3", "2026/01/10", "12/30/26",
            "24/12/2026", "00/01/2026", "02/29/2025", "April 31, 2026", "Dec 0 2026",
            "1 March 2026", "Fog 9, 2026", "2025-01-01 25:00", "2025-01-01 13:30 PM",
            "2025-01-01 07:90", "2025-01-01 8:30:61", "2O26-01-01", "2025-12-31123"
        ]
        let result = ScanDate.suggestions(in: [dates.map { "Collected: " + $0 }.joined(separator: "\n")])
        XCTAssertTrue(result.isEmpty, "\(result.map(\.line))")
    }

    func testBudgetsAndPriorityOnLongInputs() {
        let reports = (1...28).map { String(format: "Report date: 2025-01-%02d", $0) }.joined(separator: "\n")
        let result = ScanDate.suggestions(in: [reports, "Collection date: 2025-01-04"])
        XCTAssertEqual(result.count, 16)
        XCTAssertEqual(result.first?.id, "2|2025-01-04")
        let valid = "Exam date: 2024-01-01"
        XCTAssertTrue(ScanDate.suggestions(in: Array(repeating: "", count: 200) + [valid]).isEmpty)
        XCTAssertTrue(ScanDate.suggestions(in: [String(repeating: " ", count: 400) + valid]).isEmpty)
        XCTAssertTrue(ScanDate.suggestions(in: [String(repeating: "x\n", count: 20_000) + valid]).isEmpty)
        let prefix = String(repeating: "x", count: 2_000_000 - valid.utf8.count - 1) + "\n"
        XCTAssertTrue(ScanDate.suggestions(in: [prefix + valid + " comparison"]).isEmpty)
    }

    func testCancellationDoesNotLeaveReviewChoices() async {
        let interrupted = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return ScanDate.suggestions(in: ["Collection date: 2024-01-01"])
        }
        let choices = await interrupted.value
        XCTAssertTrue(choices.isEmpty)
    }
}
