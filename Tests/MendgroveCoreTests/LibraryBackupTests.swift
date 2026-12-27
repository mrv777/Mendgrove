import Foundation
import XCTest
@testable import MendgroveCore

final class LibraryBackupTests: XCTestCase {
    private var root: URL!
    private var repo: Repository { Repository(directory: root.appendingPathComponent("source")) }
    private var output: URL { root.appendingPathComponent("exports") }
    private var target: URL { output.appendingPathComponent("copy.mendgrove") }
    private let a = Person("Synthetic A")
    private let b = Person("Omitted_person_Q73")
    private let c = Person("Archived synthetic C")
    private let date = Date(timeIntervalSinceReferenceDate: 817_222_333)
    private let password = "Long synthetic password"

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("Mendgrove-handoff-\(UUID())")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let root { try FileManager.default.removeItem(at: root) }
    }

    private func contents() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: output.path).sorted()
    }

    private func fixture() async throws -> LoadedLibrary {
        let empty = try await repo.create(a)
        var first = a, omitted = b, archived = c
        archived.archived = true
        first.photo = Data("chosen photo".utf8)
        omitted.photo = Data("hidden photo".utf8)
        omitted.notes = "private_notes_D48"
        var originals = [UUID: Data]()
        func file(_ owner: Person, _ name: String, bytes: Data) -> Record {
            var row = Record(.document, name, person: owner.id, date: date)
            let document = Document(filename: "\(name).pdf", data: bytes, pageCount: 2,
                                    pages: ["\(name) page 1", "\(name) page 2"], thumbnail: Data(name.utf8))
            originals[document.id] = bytes
            row.document = document
            return row
        }
        let chosen = file(first, "Selected", bytes: Data(repeating: 0x33, count: VaultObject.chunkBytes * 2 + 17))
        let hidden = file(omitted, "private_scan_128", bytes: Data(repeating: 0x76, count: VaultObject.chunkBytes + 11))
        let retained = file(archived, "Archived", bytes: Data("Archived synthetic data".utf8))
        var trash = file(first, "deleted_scan_P58", bytes: Data("deleted contents".utf8))
        trash.deleted = date
        var linked = Record(.measurement, "Linked", person: a.id, date: date, reading: Reading(3, "unit"))
        linked.sourceID = chosen.id
        linked.sourcePage = 2
        var detached = Record(.measurement, "Detached", person: a.id, date: date, reading: Reading(4, "unit"))
        detached.sourceID = trash.id
        detached.sourcePage = 1
        var old = Record(.measurement, "deleted_metric_G68", person: a.id, date: date, reading: Reading(9, "unit"))
        old.deleted = date
        first.pins = [try XCTUnwrap(old.metric), try XCTUnwrap(linked.metric), try XCTUnwrap(detached.metric)]
        var next = Record(.reminder, "Deleted occurrence", person: a.id, date: date)
        next.deleted = date
        var plan = Record(.reminder, "Plan", person: a.id, date: date)
        plan.nextID = next.id
        var cross = Record(.appointment, "Outside pointer", person: a.id, date: date)
        let unrelated = Record(.appointment, "hidden_visit_M12", person: b.id, date: date)
        cross.nextID = unrelated.id
        let rows = [chosen, hidden, linked, retained, unrelated, trash, old, detached, next, plan, cross]
        return try await empty.replacing(Library(people: [first, omitted, archived], records: rows), adding: originals)
    }

    private func tokens(_ url: URL) throws -> Set<Data> {
        let db = try VaultDatabase(at: url, readOnly: true)
        defer { db.close() }
        let rows = try db.prepare("SELECT DISTINCT token FROM pieces")
        var tokens = Set<Data>()
        while try rows.next() { tokens.insert(try rows.data(0, maximum: 16)) }
        XCTAssertEqual(try db.integer("PRAGMA freelist_count"), 0)
        return tokens
    }

    func testSelectedCopyIncludesOnlyChosenRowsAndOriginalsEvenWithinMixedBlock() async throws {
        let source = try await fixture()
        let sourceURL = try XCTUnwrap(source.url)
        let before = try Data(contentsOf: sourceURL)
        let store = try XCTUnwrap(source.store)
        let sourceManifest = try await store.read()
        let mixed = try JSONDecoder().decode(SegmentDirectory.self, from: sourceManifest.dropFirst(4))
        XCTAssertEqual(mixed.blocks.count, 1)
        let plan = try await source.backupPlan(.selected([a.id], includeDeleted: false))
        XCTAssertEqual(plan.people.map(\.id), [a.id])
        XCTAssertEqual(plan.recordCount, 5)
        XCTAssertEqual(plan.originalCount, 1)
        XCTAssertEqual(plan.originalBytes, 2 * VaultObject.chunkBytes + 17)
        XCTAssertEqual(plan.detachedLinks, 3)
        try await plan.write(to: target, password: password)
        XCTAssertTrue(try VaultStore.needsPassword(at: target))
        XCTAssertEqual(try contents(), ["copy.mendgrove"])
        XCTAssertEqual(try VaultFiles.path(of: XCTUnwrap(repo.current())), try VaultFiles.path(of: sourceURL))
        XCTAssertEqual(before, try Data(contentsOf: sourceURL))
        XCTAssertTrue(try tokens(sourceURL).isDisjoint(with: tokens(target)))
        XCTAssertEqual(try tokens(target).count, 3)

        let (copy, verified) = try await Repository.preview(source: target, password: password)
        XCTAssertEqual(copy.people.map(\.id), [a.id])
        XCTAssertEqual(copy.people.first?.photo, source.library.people.first?.photo)
        XCTAssertEqual(copy.people.first?.pins, [MetricKey("Linked", "unit", "", documentID:copy.records[0].id),
                                                MetricKey("Detached", "unit", "")])
        XCTAssertEqual(copy.records.map(\.title), ["Selected", "Linked", "Detached", "Plan", "Outside pointer"])
        XCTAssertEqual(copy.records[1].sourceID, copy.records[0].id)
        XCTAssertEqual(copy.records[1].sourcePage, 2)
        XCTAssertNil(copy.records[2].sourceID)
        XCTAssertNil(copy.records[2].sourcePage)
        XCTAssertNil(copy.records[3].nextID)
        XCTAssertNil(copy.records[4].nextID)
        XCTAssertTrue(copy.records.allSatisfy { $0.personID == a.id && $0.deleted == nil })
        let manifest = try await verified.read()
        let directory = try JSONDecoder().decode(SegmentDirectory.self, from: manifest.dropFirst(4))
        XCTAssertNotEqual(directory.blocks.first?.id, mixed.blocks.first?.id)
        let ids = try await verified.attachmentIDs()
        let chosen = try XCTUnwrap(copy.records.first?.document)
        XCTAssertEqual(ids, Set(directory.blocks.map(\.id)).union([chosen.id]))
        var visible = manifest
        for block in directory.blocks {
            let bytes = try await verified.attachment(block.id)
            visible.append(try (bytes as NSData).decompressed(using: .lzfse) as Data)
        }
        let forbidden = [b.name, c.name, b.id.uuidString, c.id.uuidString, "private_scan_128",
                         "private_notes_D48", "hidden_visit_M12", "deleted_metric_G68",
                         "deleted_scan_P58", "Deleted occurrence", source.library.records[4].id.uuidString,
                         source.library.records[5].id.uuidString]
        for value in forbidden { XCTAssertNil(visible.range(of: Data(value.utf8)), "Unexpected \(value)") }
        let recipient = Repository(directory: root.appendingPathComponent("restored"))
        let restored = try await recipient.restore(verified: verified)
        XCTAssertFalse(try VaultStore.needsPassword(at: XCTUnwrap(restored.url)))
        let bytes = try await restored.original(chosen)
        XCTAssertEqual(bytes, Data(repeating: 0x33, count: 2 * VaultObject.chunkBytes + 17))
        XCTAssertEqual(restored.library.records, copy.records)
        XCTAssertEqual(try VaultFiles.path(of: XCTUnwrap(repo.current())), try VaultFiles.path(of: sourceURL))
        XCTAssertNotNil(source.library.records[7].sourceID)
        XCTAssertNotNil(source.library.records[9].nextID)
        await restored.store?.close()
        await verified.close()
        await store.close()
    }

    func testMultipleProfilesPreserveChosenTrashAndArchivedStatus() async throws {
        let source = try await fixture()
        let plan = try await source.backupPlan(.selected([c.id, a.id], includeDeleted: true))
        XCTAssertEqual(plan.originalCount, 3)
        XCTAssertEqual(plan.detachedLinks, 1)
        XCTAssertNil(plan.activatedName)
        try await plan.write(to: target)
        XCTAssertFalse(try VaultStore.needsPassword(at: target))
        let (copy, verified) = try await Repository.preview(source: target, password: "")
        XCTAssertEqual(copy.people.map(\.id), [a.id, c.id])
        XCTAssertEqual(copy.people.map(\.archived), [false, true])
        XCTAssertEqual(copy.people.first?.pins.count, 3)
        XCTAssertEqual(copy.people.first?.pins.last?.documentID, source.library.records[5].id)
        XCTAssertEqual(copy.records.filter { $0.deleted != nil }.count, 3)
        XCTAssertFalse(copy.records.contains { $0.personID == b.id })
        XCTAssertEqual(copy.records.first { $0.title == "Detached" }?.sourceID, source.library.records[5].id)
        XCTAssertEqual(copy.records.first { $0.title == "Plan" }?.nextID, source.library.records[8].id)
        XCTAssertNil(copy.records.first { $0.title == "Outside pointer" }?.nextID)
        let archived = try XCTUnwrap(copy.records.first { $0.personID == c.id }?.document)
        let archivedBytes = try await verified.attachment(archived.id)
        XCTAssertEqual(archivedBytes, Data("Archived synthetic data".utf8))
        await verified.close()
        await source.store?.close()
    }

    func testArchivedOnlyExportActivatesFirstChosenInCopyAndAllowsEmptyProfile() async throws {
        let empty = try await repo.create(a)
        var archived = b, other = c
        archived.archived = true
        other.archived = true
        let source = try await empty.replacing(Library(people: [a, archived, other]))
        let plan = try await source.backupPlan(.selected([b.id, c.id], includeDeleted: false))
        XCTAssertEqual(plan.activatedName, b.name)
        try await plan.write(to: target)
        let (copy, reader) = try await Repository.preview(source: target, password: "")
        XCTAssertEqual(copy.people.map(\.id), [b.id, c.id])
        XCTAssertEqual(copy.active.map(\.id), [b.id])
        XCTAssertEqual(source.library.active.map(\.id), [a.id])
        XCTAssertEqual(copy.records.count, 0)
        XCTAssertEqual(try tokens(target).count, 1)
        await reader.close()
        await source.store?.close()
    }

    func testDefaultIncludesAllProfilesAndDeletedItems() async throws {
        let source = try await fixture()
        let plan = try await source.backupPlan()
        XCTAssertEqual(plan.scope, .all)
        XCTAssertEqual(plan.people, source.library.people)
        XCTAssertEqual(plan.recordCount, source.library.records.count)
        XCTAssertEqual(plan.originalCount, 4)
        try await plan.write(to: target)
        let (copy, reader) = try await Repository.preview(source: target, password: "")
        XCTAssertEqual(copy.people, source.library.people)
        XCTAssertEqual(copy.records, source.library.records)
        XCTAssertEqual(copy.attachmentIDs, source.library.attachmentIDs)
        await reader.close()
        await source.store?.close()
    }

    func testStalePlansUnknownProfilesCancelledWorkAndCollisionsCannotPublish() async throws {
        let source = try await repo.create(a)
        for ids: Set<UUID> in [[], [UUID()], [a.id, b.id]] {
            do {
                _ = try await source.backupPlan(.selected(ids, includeDeleted: false))
                XCTFail("Accepted a missing profile")
            } catch is LibraryError {}
        }
        let sample = LoadedLibrary(library: source.library)
        do {
            _ = try await sample.backupPlan()
            XCTFail("Sample cannot publish a backup")
        } catch is LibraryError {}
        let whole = try await source.backupPlan()
        let selected = try await source.backupPlan(.selected([a.id], includeDeleted: false))
        do {
            try await selected.write(to: target, password: "short")
            XCTFail("Accepted a short password")
        } catch VaultError.invalidPassword {}
        XCTAssertEqual(try contents(), [])
        let outputURL = target
        let job = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await selected.write(to: outputURL)
        }
        do {
            try await job.value
            XCTFail("Cancelled export was published")
        } catch is CancellationError {}
        XCTAssertEqual(try contents(), [])
        let sentinel = Data("keep existing file".utf8)
        try sentinel.write(to: target)
        do {
            try await selected.write(to: target)
            XCTFail("Overwrote an existing file")
        } catch VaultError.alreadyExists {}
        XCTAssertEqual(try Data(contentsOf: target), sentinel)
        var library = source.library
        library.people.append(b)
        let latest = try await source.replacing(library)
        let live = try XCTUnwrap(latest.store)
        do {
            try await live.verify(expectedRevision: whole.revision, originals: [:])
            XCTFail("Verified a different revision from the reviewed metadata")
        } catch VaultError.conflict {}
        for plan in [whole, selected] {
            do {
                try await plan.write(to: output.appendingPathComponent("stale.mendgrove"))
                XCTFail("Stale profile selection was published")
            } catch VaultError.conflict {}
        }
        XCTAssertEqual(try contents(), ["copy.mendgrove"])
        await latest.store?.close()
    }

    func testLegacyLibraryExportsFreshBlocksWithoutMigratingSource() async throws {
        let oldURL = root.appendingPathComponent("legacy.mendgrove")
        let bytes = Data("old attachment".utf8)
        let doc = Document(filename: "earlier.pdf", data: bytes)
        var file = Record(.document, "Original", person: a.id)
        file.document = doc
        var recurring = Record(.reminder, "First", person: a.id)
        let next = Record(.reminder, "Next", person: a.id)
        recurring.nextID = next.id
        let legacy = Library(people: [a, b], records: [file, Record(.note, "Private", person: b.id), recurring, next])
        let old = try LibraryCodec.encode(legacy)
        let initial = try await VaultStore.create(at: oldURL, data: old)
        try await initial.commit(old, adding: [doc.id: bytes], removing: [])
        await initial.close()
        let source = try await repo.open(oldURL)
        let choice = try await source.backupPlan(.selected([a.id], includeDeleted: false))
        try await choice.write(to: target)
        let store = try XCTUnwrap(source.store)
        let unmodified = try await store.read()
        XCTAssertEqual(old, unmodified)
        let (copy, reader) = try await Repository.preview(source: target, password: "")
        let manifest = try await reader.read()
        XCTAssertTrue(manifest.starts(with: SegmentDirectory.magic))
        XCTAssertEqual(copy.records, [file, recurring, next])
        XCTAssertEqual(copy.people, [a])
        let original = try await reader.attachment(doc.id)
        XCTAssertEqual(original, bytes)
        await reader.close()
        await store.close()
    }

    func testWrongAuthenticatedOriginalDigestRollsBackAndCleansAllTemporaryFiles() async throws {
        let location = root.appendingPathComponent("incorrect.mendgrove")
        let length = VaultObject.chunkBytes * 2 + 11
        let doc = Document(filename: "example.pdf", data: Data(repeating: 0x4a, count: length))
        var record = Record(.document, "Bad digest", person: a.id)
        record.document = doc
        let data = try LibraryCodec.encode(Library(people: [a, b], records: [record]))
        // Simulate an old import where the bytes and metadata were independently
        // authenticated, yet the same-size original belonged to another record.
        let initial = try await VaultStore.create(at: location, data: data)
        try await initial.commit(data, adding: [doc.id: Data(repeating: 0x30, count: length)], removing: [])
        try await initial.verify()
        await initial.close()
        let source = try await repo.open(location)
        try await assertMismatchRejected(in: source)
        // Migrate the metadata without replacing the original. A segmented
        // library also contains metadata blocks alongside its documents.
        let upgraded = try await source.replacing(source.library)
        try await assertMismatchRejected(in: upgraded)
        let copy = try await upgraded.backupPlan(.selected([a.id], includeDeleted: false))
        do {
            try await copy.write(to: target)
            XCTFail("Exported incorrect document bytes")
        } catch VaultError.corrupted {}
        XCTAssertEqual(try contents(), [])
        let unaffected = try await upgraded.backupPlan(.selected([b.id], includeDeleted: false))
        try await unaffected.write(to: target)
        let (value, verified) = try await Repository.preview(source: target, password: "")
        XCTAssertTrue(value.records.isEmpty)
        XCTAssertEqual(value.people, [b])
        XCTAssertEqual(try contents(), ["copy.mendgrove"])
        await verified.close()
        await source.store?.close()
    }

    private func assertMismatchRejected(in source: LoadedLibrary) async throws {
        let location = try XCTUnwrap(source.url)
        let store = try XCTUnwrap(source.store)
        do {
            _ = try await Repository.check(store)
            XCTFail("Library check accepted mismatched document bytes")
        } catch VaultError.corrupted {}
        do {
            let (_, reader) = try await Repository.preview(source: location, password: "")
            await reader.close()
            XCTFail("Backup preview accepted mismatched document bytes")
        } catch VaultError.corrupted {}
        do {
            let (_, reader) = try await Repository.overview(source: location, password: "")
            await reader.close()
            XCTFail("Restore overview accepted mismatched document bytes")
        } catch VaultError.corrupted {}
        let plan = try await source.backupPlan()
        for protection in ["", password] {
            do {
                try await plan.write(to: target, password: protection)
                XCTFail("Full backup published mismatched document bytes")
            } catch VaultError.corrupted {}
            XCTAssertEqual(try contents(), [])
        }
        let recipient = Repository(directory: output)
        do {
            let restored = try await recipient.restore(verified: store)
            await restored.store?.close()
            XCTFail("Restore published a library with mismatched document bytes")
        } catch VaultError.corrupted {}
        XCTAssertNil(try recipient.current())
        XCTAssertEqual(try contents(), [])
    }
}
