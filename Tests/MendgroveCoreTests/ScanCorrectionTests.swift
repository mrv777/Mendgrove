import Foundation
import XCTest
@testable import MendgroveCore

final class ScanCorrectionTests: XCTestCase {
    private let original = Data("Synthetic original attachment".utf8)

    func testCorrectionSurvivesReloadAndDoesNotModifyOriginalOrLinkedRecord() async throws {
        let doc = Document(filename: "fixture.txt", data: original, pageCount: 3,
                           pages: ["First page", "misspe11ing", "Last page"], usedOCR: true)
        let person = Person("Sample")
        var row = Record(.document, "Report", person: person.id)
        row.document = doc
        var reading = Record(.measurement, "Marker", person: person.id, reading: Reading(7, "mg/L"))
        reading.sourceID = row.id
        reading.sourcePage = 2
        let library = Library(people: [person], records: [row, reading])
        let owner = LoadedLibrary(library: library, demoData: [doc.id: original])
        // Warm the search cache before correcting a page in the next revision.
        XCTAssertEqual(owner.index.search("misspe11ing").first?.page, 2)
        let text = "Specimen corrected\nMarker 7 mg/L"
        let updated = try ScanCorrection.replacing(text, on: 2, in: doc, original: original)
        var next = library
        row.document = updated
        next.upsert(row)
        let saved = try await owner.replacing(next)
        XCTAssertEqual(saved.index.search("corrected").first?.page, 2)
        XCTAssertTrue(saved.index.search("misspe11ing").isEmpty)
        XCTAssertEqual(saved.index.byID[reading.id], reading)
        let encoded = try JSONEncoder().encode(saved.library)
        let decoded = try JSONDecoder().decode(Library.self, from: encoded)
        try decoded.validate()
        let loaded = LoadedLibrary(library: decoded, demoData: saved.demoData)
        let stored = try XCTUnwrap(loaded.index.documents.first?.document)
        XCTAssertEqual(stored.pages, ["First page", text, "Last page"])
        XCTAssertEqual(stored.correctedPages, [2])
        XCTAssertEqual(stored.digest, doc.digest)
        XCTAssertEqual(stored.usedOCR, doc.usedOCR)
        XCTAssertEqual(loaded.index.search("corrected").first?.page, 2)
        XCTAssertEqual(ScanReader.candidates(in: stored.pages).first?.page, 2)
        let exported = try await loaded.original(stored)
        XCTAssertEqual(exported, original)
    }

    func testSparsePagesAndRepeatedCorrectionsRespectPageLimit() throws {
        let doc = Document(filename: "fixture.tiff", data: original, pageCount: 230, pages: ["one"])
        let last = try ScanCorrection.replacing("late", on: 200, in: doc, original: original)
        XCTAssertEqual(last.pages.count, 200)
        XCTAssertEqual(last.pages[198], "")
        XCTAssertEqual(last.pages[199], "late")
        let early = try ScanCorrection.replacing("two", on: 2, in: last, original: original)
        let again = try ScanCorrection.replacing("second", on: 2, in: early, original: original)
        XCTAssertEqual(again.correctedPages, [2, 200])
        XCTAssertEqual(again.pages[0], "one")
        XCTAssertEqual(again.pages[1], "second")
        for page in [Int.min, 0, 201, Int.max] {
            XCTAssertThrowsError(try ScanCorrection.replacing("out", on: page, in: doc, original: original))
        }
    }

    func testByteBudgetIsForAllPagesAndDoesNotTruncateUnicode() throws {
        let full = String(repeating: "Ω", count: 999_998)
        let doc = Document(filename: "fixture.txt", data: original, pageCount: 2, pages: [full, "four"])
        XCTAssertEqual(ScanCorrection.availableBytes(in: doc, page: 2), 4)
        let fitting = try ScanCorrection.replacing("😀", on: 2, in: doc, original: original)
        XCTAssertEqual(fitting.pages[1], "😀")
        XCTAssertThrowsError(try ScanCorrection.replacing("😀x", on: 2, in: doc, original: original))
        XCTAssertThrowsError(try ScanCorrection.replacing("a\0b", on: 2, in: doc, original: original))
        let tooLarge = Document(filename: "fixture.txt", data: original, pageCount: 2, pages: [full + "12345"])
        XCTAssertThrowsError(try ScanCorrection.replacing("", on: 2, in: tooLarge, original: original))
    }

    func testOriginalIntegrityAndDICOMExclusion() {
        let doc = Document(filename: "text.txt", data: original)
        var altered = original
        altered[0] ^= 0x01
        XCTAssertThrowsError(try ScanCorrection.replacing("x", on: 1, in: doc, original: altered))
        XCTAssertThrowsError(try ScanCorrection.replacing("x", on: 2, in: doc, original: original))
        let dicom = Data(repeating: 0, count: 128) + Data("DICM".utf8)
        for (name, bytes) in [("frame.dcm", original), ("frame.bin", dicom), ("missing.pdf", original)] {
            let restricted = Document(filename: name, data: bytes)
            XCTAssertThrowsError(try ScanCorrection.replacing("no", on: 1, in: restricted, original: bytes))
        }
    }
}
