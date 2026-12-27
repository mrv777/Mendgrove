import Foundation
import XCTest
@testable import MendgroveCore

final class FamilySummaryTests: XCTestCase {
    private let a = Person("Synthetic A")
    private let b = Person("Synthetic B")
    private let c = Person("Synthetic C")
    private let base = Date(timeIntervalSinceReferenceDate: 810_000_000)

    private func document(_ person: Person, size: Int) -> Record {
        let data = Data(repeating: UInt8(size % 251), count: size)
        var row = Record(.document, "Example \(size)", person: person.id, date: base)
        row.document = Document(filename: "example.pdf", data: data, pages: ["Synthetic page"])
        return row
    }

    func testLiveCountsCalendarsAndPhysicalTotalsHaveSeparateScopes() throws {
        var archived = c
        archived.archived = true
        let first = Record(.appointment, "First", person: b.id, date: base)
        let second = Record(.reminder, "Second", person: a.id, date: base.addingTimeInterval(60))
        let third = Record(.appointment, "Third", person: a.id, date: base.addingTimeInterval(100))
        var older = Record(.reminder, "Done first", person: a.id, date: base.addingTimeInterval(600))
        older.completed = base
        var latest = Record(.appointment, "Done second", person: b.id, date: base)
        latest.completed = base.addingTimeInterval(10)
        var trashed = document(a, size: 11)
        trashed.deleted = base
        var hidden = Record(.reminder, "Deleted", person: b.id, date: base)
        hidden.deleted = base
        var hiddenDone = hidden
        hiddenDone.id = UUID()
        hiddenDone.completed = base
        let records = [
            third, first, older, latest, hidden, second, hiddenDone,
            document(a, size: 5), trashed, document(archived, size: 7),
            Record(.appointment, "Archived", person: c.id, date: base),
            Record(.measurement, "Test", person: b.id, date: base, reading: Reading(1, "unit"))
        ]
        let library = Library(people: [a, b, archived], records: records)
        try library.validate()
        let loaded = LoadedLibrary(library: library)
        let summary = loaded.family
        XCTAssertNil(loaded.metadataUsage)
        XCTAssertEqual(summary.upcoming, library.agenda())
        XCTAssertEqual(summary.upcoming, [first, second, third])
        XCTAssertEqual(summary.completed, [latest, older])
        XCTAssertEqual(summary[a.id].upcoming, [second, third])
        XCTAssertEqual(summary[b.id].upcoming, [first])
        XCTAssertEqual(summary[a.id].completed, [older])
        XCTAssertEqual(summary[b.id].completed, [latest])
        XCTAssertEqual(summary[a.id].recordCount, 4)
        XCTAssertEqual(summary[a.id].fileCount, 1)
        XCTAssertEqual(summary[b.id].recordCount, 3)
        XCTAssertEqual(summary[b.id].fileCount, 0)
        XCTAssertEqual(summary[c.id].recordCount, 0)
        XCTAssertEqual(summary[UUID()].fileCount, 0)
        XCTAssertEqual(summary.originalCount, 3)
        XCTAssertEqual(summary.originalBytes, 23)
    }

    // Compare the storage of two nonempty value arrays while both buffers are alive.
    private func sharesRows(_ first: LoadedLibrary, _ second: LoadedLibrary) -> Bool {
        first.index.records.withUnsafeBufferPointer { old in
            second.index.records.withUnsafeBufferPointer { new in
                !old.isEmpty && old.baseAddress == new.baseAddress
            }
        }
    }

    func testProfileCacheReusesOnePreviousIndexAndRenewsUIIdentity() async throws {
        let people = [a, b, c]
        let rows = people.flatMap { person in
            (0..<8).map { Record(.note, "Test \($0)", person: person.id, date: base) }
        }
        let start = LoadedLibrary(library: Library(people: people, records: rows))
        let same = await start.selecting(a.id)
        XCTAssertTrue(sharesRows(start, same))
        XCTAssertEqual(start.index.id, same.index.id)
        let second = await same.selecting(b.id)
        let back = await second.selecting(a.id)
        XCTAssertTrue(sharesRows(start, back))
        XCTAssertNotEqual(back.index.id, start.index.id)
        XCTAssertEqual(back.selected.id, a.id)
        XCTAssertEqual(back.family[a.id].recordCount, 8)
        XCTAssertTrue(back.index.records.allSatisfy { $0.personID == a.id })
        let third = await second.selecting(c.id)
        let evicted = await third.selecting(a.id)
        XCTAssertFalse(sharesRows(start, evicted))
        XCTAssertEqual(evicted.index.records, start.index.records)
        let previous = await third.selecting(b.id)
        XCTAssertTrue(sharesRows(second, previous))
        XCTAssertNotEqual(previous.index.id, second.index.id)
        let fallback = await third.selecting(UUID())
        XCTAssertEqual(fallback.selected.id, a.id)
    }

    func testChangingSampleInvalidatesCacheAndKeepsPreviousSnapshotIntact() async throws {
        let plan = Record(.reminder, "Old title", person: a.id, date: base)
        let initial = LoadedLibrary(library: Library(people: [a, b], records: [plan]))
        let other = await initial.selecting(b.id)
        var next = other.library
        next.records[0].title = "New title"
        next.records[0].completed = base
        let changed = try await other.replacing(next)
        let back = await changed.selecting(a.id)
        XCTAssertEqual(back.index.records.first?.title, "New title")
        XCTAssertFalse(sharesRows(initial, back))
        XCTAssertTrue(back.family.upcoming.isEmpty)
        XCTAssertEqual(back.family[a.id].completed.first?.title, "New title")
        XCTAssertEqual(initial.family[a.id].upcoming, [plan])
        XCTAssertEqual(initial.index.records.first?.title, "Old title")
        XCTAssertNil(back.metadataUsage)
    }

    func testMetadataUsesTheMoreConstrainedLimit() {
        XCTAssertEqual(MetadataUsage.plainLimit, 384 << 20)
        XCTAssertEqual(MetadataUsage.packedLimit, 128 << 20)
        XCTAssertEqual(MetadataUsage(plainBytes: 288 << 20, packedBytes: 1).fraction, 0.75)
        XCTAssertEqual(MetadataUsage(plainBytes: 1, packedBytes: 96 << 20).fraction, 0.75)
    }

    private func assertMeasuredUsage(_ state: LoadedLibrary) async throws {
        let store = try XCTUnwrap(state.store)
        let data = try await store.read()
        let directory = try JSONDecoder().decode(SegmentDirectory.self, from: data.dropFirst(4))
        var plain = data.count
        var packed = data.count
        for block in directory.blocks {
            let bytes = try await store.attachment(block.id)
            packed += bytes.count
            plain += try (bytes as NSData).decompressed(using: .lzfse).length
        }
        let usage = try XCTUnwrap(state.metadataUsage)
        XCTAssertEqual(usage.plainBytes, plain)
        XCTAssertEqual(usage.packedBytes, packed)
    }

    func testUsageAndRestoreOverviewCountRealBytesAndExcludeOriginalsFromCapacity() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Mendgrove-family-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = Repository(directory: root.appendingPathComponent("local"))
        let initial = try await repo.create(a)
        try await assertMeasuredUsage(initial)
        var rows = (0..<600).map { Record(.note, "Example \($0)", person: a.id, date: base) }
        let size = 1 << 20
        var file = document(b, size: size)
        file.deleted = base
        let id = try XCTUnwrap(file.document?.id)
        rows.append(file)
        let data = Data(repeating: UInt8(size % 251), count: size)
        let saved = try await initial.replacing(Library(people: [a, b], records: rows), adding: [id: data])
        try await assertMeasuredUsage(saved)
        XCTAssertEqual(saved.family[b.id].fileCount, 0)
        XCTAssertEqual(saved.family.originalBytes, size)
        XCTAssertLessThan(try XCTUnwrap(saved.metadataUsage).packedBytes, size)
        let other = await saved.selecting(b.id)
        XCTAssertEqual(other.metadataUsage, saved.metadataUsage)
        var edit = other.library
        edit.records[400].notes = "More data • 1234"
        let updated = try await other.replacing(edit)
        try await assertMeasuredUsage(updated)
        XCTAssertNotEqual(updated.metadataUsage, other.metadataUsage)
        let back = await updated.selecting(a.id)
        XCTAssertEqual(back.index.search("1234").first?.id, edit.records[400].id)
        let source = try XCTUnwrap(back.url)
        let store = try XCTUnwrap(back.store)
        let checked = try await Repository.check(store)
        XCTAssertEqual(checked.recordCount, 601)
        XCTAssertEqual(checked.originalCount, 1)
        let backup = root.appendingPathComponent("copy.mendgrove")
        try await store.backup(to: backup)
        await store.close()

        let reopened = try await repo.open(source)
        XCTAssertEqual(reopened.metadataUsage, updated.metadataUsage)
        await reopened.store?.close()
        let (preview, verified) = try await Repository.overview(source: backup, password: "")
        XCTAssertEqual(preview.people.map(\.id), [a.id, b.id])
        XCTAssertEqual(preview.recordCount, 601)
        XCTAssertEqual(preview.originalCount, 1)
        let restored = try await repo.restore(verified: verified)
        await verified.close()
        XCTAssertEqual(restored.metadataUsage, updated.metadataUsage)
        XCTAssertEqual(restored.family.originalBytes, size)
        await restored.store?.close()
        let listing = try await repo.listing(includeCurrent: true)
        XCTAssertEqual(listing.files.count, 2)
        XCTAssertEqual(listing.current?.lastPathComponent, restored.url?.lastPathComponent)
        let otherListing = try await repo.listing(includeCurrent: false)
        XCTAssertNil(otherListing.current)
        XCTAssertEqual(otherListing.files.count, 2)
    }

    func testLegacyUsageAndFirstCommitMigration() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Mendgrove-legacy-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = Repository(directory: root)
        let source = root.appendingPathComponent("example.mendgrove")
        let library = Library(people: [a], records: [Record(.note, "Test", person: a.id, date: base)])
        let data = try LibraryCodec.encode(library)
        let store = try await VaultStore.create(at: source, data: data)
        await store.close()
        let loaded = try await repo.open(source)
        let raw = try JSONEncoder().encode(library)
        XCTAssertEqual(loaded.metadataUsage, MetadataUsage(plainBytes: raw.count, packedBytes: data.count))
        let upgraded = try await loaded.replacing(library)
        try await assertMeasuredUsage(upgraded)
        await upgraded.store?.close()
    }

    func testLargeReadingProfileHasConstantTimeSummaryAccessOnSwitch() async {
        let full = ProcessInfo.processInfo.environment["MENDGROVE_BENCHMARK_LIBRARY"] == "1"
        let count = full ? 100_000 : 1_000
        let records = (0..<count).map { i in
            Record(.measurement, "Steps · daily total", person: a.id, date: base.addingTimeInterval(Double(i)),
                   source: "Test Watch", reading: Reading(Double(i), "count"))
        }
        let library = Library(people: [a, b], records: records)
        let start = ContinuousClock.now
        let summary = FamilySummary(library)
        let summaryTime = start.duration(to: .now)
        XCTAssertEqual(summary[a.id].recordCount, count)
        let initial = LoadedLibrary(library: library)
        let sameStart = ContinuousClock.now
        let same = await initial.selecting(a.id)
        let sameTime = sameStart.duration(to: .now)
        let other = await same.selecting(b.id)
        let switchStart = ContinuousClock.now
        let back = await other.selecting(a.id)
        let cachedTime = switchStart.duration(to: .now)
        XCTAssertEqual(back.family[a.id].recordCount, count)
        XCTAssertTrue(back.index.upcoming.isEmpty)
        XCTAssertTrue(sharesRows(initial, back))
        if full {
            print("FAMILY records=\(count) summary=\(summaryTime) same=\(sameTime) cached=\(cachedTime)")
        }
    }
}
