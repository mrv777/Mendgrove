import Foundation
import XCTest
import MendgroveCore

// All test inputs are generated here. Nothing is read from a real health export.
func parseSynthetic(_ text: String, as ext: String) throws -> StructuredResult {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
    try Data(text.utf8).write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    return try StructuredImport.parse(url: url)
}

final class StructuredImportTests: XCTestCase {
    func testHeaderOrderUnicodeEmbeddedQuotesNewlinesAndScientificNotation() throws {
        let data = "\u{feff}Patient Name,Test Name,Date,Result,Units,Ref Low,Ref High,Lab Name,Comment\r\n"
            + "\"Tran, Néa\",\"Marker \"\"A\"\"\",2024-02-29,≤1.25e-2,µg/L,-.1,.5,\"One, Clinic\",\"Check again\r\nnext week.\"\r\n"
        let r = try parseSynthetic(data, as: "CSV")
        XCTAssertTrue(r.warnings.isEmpty)
        XCTAssertEqual(r.items.count, 1)
        let i = try XCTUnwrap(r.items.first)
        XCTAssertEqual(i.kind, "measurement")
        XCTAssertEqual(i.patient, "Tran, Néa")
        XCTAssertEqual(i.title, "Marker \"A\"")
        XCTAssertEqual(i.value, 0.0125)
        XCTAssertEqual(i.qualifier, "<=")
        XCTAssertEqual(i.unit, "µg/L")
        XCTAssertEqual(i.low, -0.1)
        XCTAssertEqual(i.high, 0.5)
        XCTAssertEqual(i.source, "One, Clinic")
        XCTAssertEqual(i.notes, "Check again\r\nnext week.")
        XCTAssertEqual(Calendar(identifier: .gregorian).component(.day, from: try XCTUnwrap(i.date)), 29)
    }

    func testSemicolonTabAndSignedRanges() throws {
        for sep in [";", "\t"] {
            let csv = ["metric|reading|reference range|qualifier|patient|patient id",
                       "Temperature|-1.2|-4.5 – -0.5|>|Alex|abc",
                       "Weight|100|2-10||Alex|xyz"].joined(separator: "\n").replacingOccurrences(of: "|", with: sep)
            let r = try StructuredImport.parseCSV(csv)
            XCTAssertEqual(r.items.count, 2)
            guard r.items.count == 2 else { return }
            XCTAssertEqual(r.items[0].low, -4.5)
            XCTAssertEqual(r.items[0].high, -0.5)
            XCTAssertEqual(r.items[0].qualifier, ">")
            XCTAssertEqual(r.items[1].low, 2)
            XCTAssertEqual(r.items[1].high, 10)
            XCTAssertNotEqual(r.items[0].patient, r.items[1].patient)
            XCTAssertTrue(r.warnings.contains { $0.contains("Multiple patient") })
            XCTAssertNil(r.items[0].date)
        }
    }

    func testBadRowsNeverBecomeZeroOrClipBounds() throws {
        let r = try StructuredImport.parseCSV("""
        name,value,low,high,qualifier,date
        Good,0,8,6,,2024-02-30
        Over,1e999,,10,,
        Under,1e-999,,10,,
        NaN,NaN,,,,
        NegativeInfinity,-inf,,3,,
        Hex,0xabc,,,,
        Empty,,,,,
        ,5,,,,
        Both,<=5,,,>,
        Ambiguous,"1,234",,,,
        Extra,5,,,,,extra
        Last,>.5,,<7,,2023
        """)
        XCTAssertEqual(r.items.map(\.title), ["Good", "Last"])
        XCTAssertTrue(r.items.allSatisfy { $0.low == nil && $0.date == nil })
        XCTAssertNil(r.items.first?.high)
        XCTAssertEqual(r.items.last?.high,7)
        XCTAssertTrue(r.items.last?.upperExclusive == true)
        XCTAssertEqual(r.items.first?.value, 0)
        XCTAssertEqual(r.items.last?.value, 0.5)
        XCTAssertTrue(r.items.first?.notes.contains("2024-02-30") == true)
        XCTAssertFalse(r.items.last?.notes.contains("<7") == true)
        XCTAssertTrue(r.items.last?.notes.contains("2023") == true)
        XCTAssertFalse(r.warnings.isEmpty)
    }

    func testDatesDoNotSilentlyChangeTimeZoneOrGuessMissingValues() throws {
        let r = try StructuredImport.parseCSV("""
        title,date,value
        Alpha,2024-09-08T12:30:00.500+02:30,5
        Beta,2024-09-08 10:00:00.500 +0000,5
        Gamma,2/3/2020,4
        Delta,2025-02-29,1
        Epsilon,,1
        """)
        XCTAssertEqual(r.items.count, 5)
        guard r.items.count == 5 else { return }
        XCTAssertNotNil(r.items[0].date)
        XCTAssertEqual(r.items[0].date, r.items[1].date)
        let cal = Calendar(identifier: .gregorian)
        XCTAssertEqual(cal.component(.month, from: try XCTUnwrap(r.items[2].date)), 2)
        XCTAssertEqual(cal.component(.day, from: try XCTUnwrap(r.items[2].date)), 3)
        XCTAssertNil(r.items[3].date)
        XCTAssertNil(r.items[4].date)
        XCTAssertTrue(r.warnings.contains { $0.contains("month/day/year") })
    }

    func testRepeatedObservationsRetainDistinctDrafts() throws {
        let r = try StructuredImport.parseCSV("name,result\nA,5\nA,5")
        XCTAssertEqual(r.items.count, 2)
        XCTAssertNotEqual(r.items.first?.id, r.items.last?.id)
    }

    func testRejectsAmbiguousHeadersMalformedQuotesAndOversizedFields() {
        for value in ["", "noHeader,5", "title,value,result\nA,2,3", "name,reading\n\"A\"x,3",
                      "title,value\n\"open,2", "name,result\nA\"B,5", "name,value\nA\u{0},5",
                      "name,value\n" + String(repeating: "a", count: 131_074) + ",12"] {
            XCTAssertThrowsError(try StructuredImport.parseCSV(value))
        }
    }

    func testRejectsNonlocalUnknownAndEmptyFiles() {
        XCTAssertThrowsError(try StructuredImport.parse(url: URL(string: "https://invalid.example/records.csv")!))
        XCTAssertThrowsError(try parseSynthetic("ZIP", as: "zip"))
        XCTAssertThrowsError(try parseSynthetic("", as: "json"))
    }

    func testCancellationIsDistinctFromInvalidData() async throws {
        let task = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return try StructuredImport.parseCSV("title,value\nX,2")
        }
        do { _ = try await task.value; XCTFail("Cancellation was ignored") }
        catch { XCTAssertTrue(error is CancellationError) }
    }
}
