import CoreGraphics
import Foundation
import MendgroveCore
import XCTest
@testable import Mendgrove

final class DocumentViewerTests: XCTestCase {
    @MainActor func testCorrectionCommitAndReopenWithUntouchedOriginal() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Mendgrove-text-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let app = Session(repo: Repository(directory: root), preferences: nil)
        let person = Person("Synthetic")
        let created = try await app.repo.create(person)
        let original = Data("Uncorrected specimen".utf8)
        let doc = Document(filename: "fixture.txt", data: original, pages: ["Uncorrected specimen"])
        var record = Record(.document, "Test", person: person.id)
        record.document = doc
        var library = created.library
        library.upsert(record)
        await app.activate(try await created.replacing(library, adding:[doc.id:original]))

        let reader = DocumentReader()
        await reader.load(doc, library: app.state, initial: 1)
        XCTAssertTrue(reader.canUseText)
        let before = reader.textRevision
        let page = ViewerPage(number: 1)
        reader.editedText = (page, "temporary", [], [])
        let correction = ViewerCorrection(recordID: record.id, revision: app.index.id, page: page,
                                          bytes: original, saved: doc.pages[0], initial: "temporary",
                                          capacity: 2_000_000, temporary: true, compare: false)
        let text = "Reviewed specimen\nGlucose 89 mg/dL"
        let next = try await correction.prepare(text, in: app.state)
        let committed = await app.commit(next.library, expected: correction.revision)
        XCTAssertTrue(committed)
        reader.savedText(page: 1, readings: next.readings)
        XCTAssertNil(reader.editedText)
        XCTAssertNotEqual(reader.textRevision, before)
        XCTAssertEqual(reader.reviewItems.first?.value, 89)
        let url = try XCTUnwrap(app.state.url)
        let reopened = try await app.repo.open(url)
        let saved = try XCTUnwrap(reopened.index.documents.first?.document)
        XCTAssertEqual(saved.correctedPages, [1])
        XCTAssertEqual(reader.text(saved, on: 1), text)
        XCTAssertEqual(reopened.index.search("Reviewed").first?.page, 1)
        XCTAssertTrue(reopened.index.search("Uncorrected").isEmpty)
        let exported = try await reopened.original(saved)
        XCTAssertEqual(exported, original)
        do {
            _ = try await correction.prepare("stale", in: reopened)
            XCTFail("An outdated editor must not overwrite the current library.")
        } catch LibraryError.stale {}
    }

    @MainActor func testProtectedPDFRemainsReadOnlyAfterViewingUnlock() async throws {
        let output = try XCTUnwrap(CFDataCreateMutable(nil, 0))
        let consumer = try XCTUnwrap(CGDataConsumer(data: output))
        var rect = CGRect(x: 0, y: 0, width: 612, height: 792)
        let options = [kCGPDFContextUserPassword as String: "test",
                       kCGPDFContextOwnerPassword as String: "test-owner"]
        let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &rect, options as CFDictionary))
        context.beginPDFPage(nil)
        context.endPDFPage()
        context.closePDF()
        let bytes = output as Data
        let doc = Document(filename: "locked.pdf", data: bytes, pages: ["Glucose 89 mg/dL"])
        let snapshot = LoadedLibrary(library: Library(people: [Person("Sample")]), demoData: [doc.id: bytes])
        let reader = DocumentReader()
        await reader.load(doc, library: snapshot, initial: 1)
        XCTAssertEqual(reader.source, .locked)
        XCTAssertFalse(reader.canUseText)
        XCTAssertTrue(reader.reviewItems.isEmpty)
        reader.unlock("test", initial: 1)
        XCTAssertEqual(reader.source, .pdf)
        XCTAssertFalse(reader.canUseText)
        XCTAssertTrue(reader.reviewItems.isEmpty)
    }

    @MainActor func testLastTranscriptCanBeEditedAgainAfterClearing() async throws {
        let bytes = Data("Synthetic text".utf8)
        let doc = Document(filename: "fixture.txt", data: bytes, pages: ["Synthetic text"])
        let cleared = try ScanCorrection.replacing("", on: 1, in: doc, original: bytes)
        let snapshot = LoadedLibrary(library: Library(people: [Person("Sample")]), demoData: [doc.id: bytes])
        let reader = DocumentReader()
        await reader.load(cleared, library: snapshot, initial: 1)
        XCTAssertEqual(reader.tab, .text)
        XCTAssertTrue(reader.canUseText)
        XCTAssertEqual(reader.text(cleared, on: 1), "")
    }

    @MainActor func testPagingFilterAndMatchInvalidation() async throws {
        let owner = Person("Sample")
        let file = UUID()
        var rows = [Record]()
        for value in 0..<43 {
            var row = Record(.measurement, value == 0 ? "Pulse" : "Steps", person: owner.id,
                             date: Date(timeIntervalSince1970: Double(value)),
                             reading: Reading(Double(value), value == 0 ? "bpm" : "count"))
            row.sourceID = file
            rows.append(row)
        }
        let links = ViewerLinks()
        let all = RecordsIndex(Library(people: [owner], records: rows), person: owner)
        await links.load(all, source: file)
        XCTAssertEqual(links.visible.count, 20)
        XCTAssertEqual(links.pageCount, 3)
        links.move(to: Int.max)
        XCTAssertEqual(links.visible.count, 3)
        let candidate = ScanCandidate(title: "Pulse", value: 0, unit: "bpm", page: 1, line: "test")
        XCTAssertNil(links.pending(for: [candidate]))
        await links.check([candidate])
        XCTAssertEqual(links.pending(for: [candidate])?.count, 0)
        links.query = "BPM"
        await links.filter()
        XCTAssertEqual(links.page, 0)
        XCTAssertEqual(links.visible.first?.title, "Pulse")
        XCTAssertEqual(links.total, 1)
        await links.load(all, source: UUID())
        XCTAssertTrue(links.visible.isEmpty)
        XCTAssertEqual(links.pending(for: [candidate])?.count, 1)
    }
}
