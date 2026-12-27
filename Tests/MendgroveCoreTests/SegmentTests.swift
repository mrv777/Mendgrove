import Foundation
import XCTest
@testable import MendgroveCore

final class SegmentTests: XCTestCase {
    private var root: URL!
    private var repo: Repository { Repository(directory: root.appendingPathComponent("Local", isDirectory: true)) }
    private let person = Person("Synthetic profile")
    private let other = Person("Different profile")
    private let date = Date(timeIntervalSinceReferenceDate: 770_012_345)

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("Mendgrove-segments-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        if let root { try FileManager.default.removeItem(at: root) }
    }

    private func library(_ count: Int) -> Library {
        var rows = [Record]()
        rows.reserveCapacity(count)
        for i in 0..<count {
            let value = Reading(Double(i) / 3, "unit", low: -1, high: 500)
            var row = Record(.measurement, "Reading \(i % 7)", person: i.isMultiple(of: 3) ? other.id : person.id,
                             date: date.addingTimeInterval(Double(i)), source: "Test source", reading: value)
            row.updated = date
            rows.append(row)
        }
        return Library(people: [person, other], records: rows)
    }

    private func file(_ bytes: Data, page: String = "Synthetic file text") -> Record {
        var row = Record(.document, "Example file", person: person.id, date: date)
        row.document = Document(filename: "example.pdf", data: bytes, pages: [page], thumbnail: Data([1, 2, 3]))
        return row
    }

    private func directory(_ store: VaultStore) async throws -> SegmentDirectory {
        let data = try await store.read()
        XCTAssertTrue(data.starts(with: SegmentDirectory.magic))
        return try JSONDecoder().decode(SegmentDirectory.self, from: data.dropFirst(4))
    }

    private func rejecting<T>(_ reason: String, _ body: () async throws -> T,
                              file: StaticString = #filePath, line: UInt = #line) async {
        do {
            _ = try await body()
            XCTFail("Unexpectedly accepted \(reason)", file: file, line: line)
        } catch {
            XCTAssertTrue(error is LibraryError || error is VaultError, "\(reason) \(error)", file: file, line: line)
        }
    }

    func testSingleEditReusesUnchangedBlocksAndRestoresOrder() async throws {
        let empty = try await repo.create(person)
        let store = try XCTUnwrap(empty.store)
        let before = library(1_400)
        let initial = try await empty.replacing(before)
        let original = try await directory(store)
        XCTAssertEqual(original.blocks.map(\.count), [512, 512, 376])
        let selected = await initial.selecting(other.id)
        var update = selected.library
        update.records[600].notes = "A new searchable phrase"
        XCTAssertNil(before.records[600].notes)
        let edited = try await selected.replacing(update)
        let after = try await directory(store)
        XCTAssertEqual(edited.index.search("searchable").first?.id, update.records[600].id)
        XCTAssertEqual(edited.selected.id, other.id)
        XCTAssertEqual(after.blocks[0], original.blocks[0])
        XCTAssertNotEqual(after.blocks[1].id, original.blocks[1].id)
        XCTAssertEqual(after.blocks[2], original.blocks[2])
        let inventory = try await store.attachmentIDs()
        XCTAssertEqual(inventory, Set(after.blocks.map(\.id)))

        update.people[0].name = "Changed profile"
        let metadataOnly = try await edited.replacing(update)
        let same = try await directory(store)
        XCTAssertEqual(same.blocks, after.blocks)
        let url = try XCTUnwrap(metadataOnly.url)
        await store.close()
        let reopened = try await repo.open(url, selectedID: other.id)
        XCTAssertEqual(reopened.library.records, update.records)
        XCTAssertEqual(reopened.library.people, update.people)
        XCTAssertEqual(reopened.selected.id, other.id)
        XCTAssertEqual(try repo.current()?.lastPathComponent, url.lastPathComponent)
        await reopened.store?.close()
    }

    func testAppendUsesPartialTailAndPurgeKeepsBoundaries() async throws {
        var state = try await repo.create(person)
        let store = try XCTUnwrap(state.store)
        var current = library(1_536)
        state = try await state.replacing(current)
        let full = try await directory(store)
        for i in 0..<4 {
            current.records.append(Record(.note, "New \(i)", person: person.id))
            state = try await state.replacing(current)
        }
        let expanded = try await directory(store)
        XCTAssertEqual(expanded.blocks.map(\.count), [512, 512, 512, 4])
        XCTAssertEqual(Array(expanded.blocks.prefix(3)), full.blocks)
        current.records[22].deleted = date
        current.purge([current.records[22].id])
        state = try await state.replacing(current)
        let purged = try await directory(store)
        XCTAssertEqual(purged.blocks.map(\.count), [511, 512, 512, 4])
        XCTAssertEqual(purged.blocks.dropFirst(), expanded.blocks.dropFirst())
        current.records.swapAt(20, 1000)
        state = try await state.replacing(current)
        let reordered = try await Repository.read(store)
        XCTAssertEqual(reordered.records, current.records)
        current.records = []
        _ = try await state.replacing(current)
        let ids = try await store.attachmentIDs()
        XCTAssertTrue(ids.isEmpty)
        await store.close()
    }

    func testOriginalAndLargeOCRPagesSurviveProtectedExportAndRestore() async throws {
        let initial = try await repo.create(person)
        let store = try XCTUnwrap(initial.store)
        let bytes = Data(repeating: 0x51, count: 1_048_581)
        let row = file(bytes, page: String(repeating: "Synthetic page · ", count: 130_000))
        let doc = try XCTUnwrap(row.document)
        var current = library(750)
        current.records.insert(row, at: 0)
        current.records[2].sourceID = row.id
        current.records[2].sourcePage = 1
        let state = try await initial.replacing(current, adding: [doc.id: bytes])
        let manifest = try await directory(store)
        XCTAssertEqual(manifest.blocks.first?.count, 1)
        XCTAssertFalse(manifest.blocks.contains { $0.id == doc.id })
        let password = "Synthetic backup passphrase"
        let url = root.appendingPathComponent("Portable.mendgrove")
        try await store.backup(to: url, password: password)
        let (preview, reader) = try await Repository.preview(source: url, password: password)
        XCTAssertTrue(reader.isReadOnly)
        XCTAssertEqual(preview.records, current.records)
        XCTAssertEqual(preview.attachmentIDs, [doc.id])
        let restored = try await repo.restore(verified: reader)
        let restoredURL = try XCTUnwrap(restored.url)
        XCTAssertNotEqual(restoredURL, state.url)
        XCTAssertEqual(try repo.locations().count, 2)
        XCTAssertTrue(try VaultStore.needsPassword(at: url))
        XCTAssertFalse(try VaultStore.needsPassword(at: restoredURL))
        XCTAssertEqual(restored.library.records, current.records)
        let original = try await restored.original(doc)
        XCTAssertEqual(original, bytes)

        current.records[0].deleted = date
        current.purge([row.id])
        let purged = try await restored.replacing(current)
        let remaining = try await Repository.read(try XCTUnwrap(purged.store))
        XCTAssertTrue(remaining.attachmentIDs.isEmpty)
        XCTAssertNil(remaining.records[1].sourceID)
        await rejecting("purged original") { try await purged.original(doc) }
        let untouched = try await state.original(doc)
        XCTAssertEqual(untouched, bytes)
        await reader.close()
        await restored.store?.close()
        await store.close()
    }

    func testLegacyV1OpensWithoutMutationAndUpgradesOnSuccessfulEdit() async throws {
        let bytes = Data("legacy media".utf8)
        let row = file(bytes)
        let doc = try XCTUnwrap(row.document)
        var original = library(711)
        original.records.append(row)
        let legacy = try LibraryCodec.encode(original)
        let source = root.appendingPathComponent("Legacy.mendgrove")
        let creator = try await VaultStore.create(at: source, data: legacy)
        try await creator.commit(legacy, adding: [doc.id: bytes])
        await creator.close()
        let (preview, reader) = try await Repository.preview(source: source, password: "")
        XCTAssertEqual(preview.records, original.records)
        let restored = try await repo.restore(verified: reader)
        let store = try XCTUnwrap(restored.store)
        let before = try await store.read()
        XCTAssertEqual(before, legacy)
        var invalid = original
        invalid.records[20].title = ""
        await rejecting("invalid migration") { try await restored.replacing(invalid) }
        let untouched = try await store.read()
        XCTAssertEqual(untouched, legacy)
        original.records[200].notes = "Updated after migration"
        let changed = try await restored.replacing(original)
        let upgraded = try await directory(store)
        XCTAssertEqual(upgraded.blocks.map(\.count), [512, 200])
        let decoded = try await Repository.read(store)
        XCTAssertEqual(decoded.records, original.records)
        let content = try await changed.original(doc)
        XCTAssertEqual(content, bytes)
        let stillLegacy = try await reader.read()
        XCTAssertEqual(stillLegacy, legacy)
        await reader.close()
        await store.close()
    }

    func testDraftConflictCannotReplaceNewerLayoutOrCreateOrphans() async throws {
        let empty = try await repo.create(person)
        let store = try XCTUnwrap(empty.store)
        let loaded = try await empty.replacing(library(1_200))
        let otherConnection = try await repo.open(try XCTUnwrap(loaded.url))
        var changed = loaded.library
        changed.records[100].notes = "First writer"
        let fresh = try await loaded.replacing(changed)
        let expected = try await store.attachmentIDs()
        var stale = loaded.library
        stale.records[800].notes = "Competing writer"
        for draft in [loaded, otherConnection] {
            do {
                _ = try await draft.replacing(stale)
                XCTFail("stale write succeeded")
            } catch VaultError.conflict {}
        }
        let actual = try await store.attachmentIDs()
        XCTAssertEqual(actual, expected)
        let decoded = try await Repository.read(store)
        XCTAssertEqual(decoded.records, fresh.library.records)
        try await store.verify()
        await otherConnection.store?.close()
        await store.close()
    }

    func testSampleAndAttachmentChecksDoNotWriteUnvalidatedState() async throws {
        let initial = try await repo.create(person)
        let bytes = Data("sample original".utf8)
        let row = file(bytes)
        let doc = try XCTUnwrap(row.document)
        var next = initial.library
        next.records = [row]
        await rejecting("missing original") { try await initial.replacing(next) }
        await rejecting("unreferenced original") { try await initial.replacing(next, adding: [UUID(): bytes]) }
        await rejecting("digest mismatch") { try await initial.replacing(next, adding: [doc.id: Data(repeating: 0, count: bytes.count)]) }
        let snapshot = try await Repository.read(try XCTUnwrap(initial.store))
        XCTAssertTrue(snapshot.records.isEmpty)
        await initial.store?.close()

        let sample = LoadedLibrary(library: initial.library)
        let demo = try await sample.replacing(next, adding: [doc.id: bytes])
        XCTAssertTrue(demo.isSample)
        XCTAssertNil(demo.revision)
        let data = try await demo.original(doc)
        XCTAssertEqual(data, bytes)
        let cleared = try await demo.replacing(initial.library)
        XCTAssertTrue(cleared.demoData.isEmpty)
        XCTAssertEqual(try repo.locations().count, 1)
    }

    func testChooserSkipsAliasesAndExternalOpenPreservesCurrent() async throws {
        let initial = try await repo.create(person)
        let local = try XCTUnwrap(initial.url)
        await initial.store?.close()
        let external = root.appendingPathComponent(local.lastPathComponent)
        try FileManager.default.copyItem(at: local, to: external)
        let opened = try await repo.open(external)
        await opened.store?.close()
        XCTAssertEqual(try repo.current()?.lastPathComponent, local.lastPathComponent)
        let symlink = repo.directory.appendingPathComponent("Alias.mendgrove")
        let hardlink = repo.directory.appendingPathComponent("Link.mendgrove")
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: external)
        try FileManager.default.linkItem(at: external, to: hardlink)
        XCTAssertEqual(try repo.locations().map(\.id), [local.lastPathComponent])
        await rejecting("symlink") { try await repo.open(symlink) }
        await rejecting("hard link") { try await repo.open(hardlink) }
        let marker = repo.directory.appendingPathComponent("Current")
        try FileManager.default.removeItem(at: marker)
        try FileManager.default.createSymbolicLink(at: marker, withDestinationURL: external)
        XCTAssertThrowsError(try repo.current())
    }

    func testMalformedBlockDirectoryFailsBeforePublishing() async throws {
        let state = try await repo.create(person)
        let store = try XCTUnwrap(state.store)
        let saved = try await state.replacing(library(7))
        let manifest = try await directory(store)
        let ref = try XCTUnwrap(manifest.blocks.first)
        func modified(id: UUID? = nil, count: Int? = nil, bytes: Int? = nil, packed: Int? = nil) -> SegmentReference {
            SegmentReference(id: id ?? ref.id, count: count ?? ref.count, bytes: bytes ?? ref.bytes,
                             compressedBytes: packed ?? ref.compressedBytes)
        }
        let invalid: [(String, [SegmentReference])] = [
            ("orphan block", []),
            ("missing block", [modified(id: UUID())]),
            ("repeated block", [ref, ref]),
            ("empty block", [modified(count: 0)]),
            ("row count mismatch", [modified(count: 6)]),
            ("oversized row count", [modified(count: Int.max)]),
            ("negative length", [modified(bytes: -1)]),
            ("short stream", [modified(bytes: ref.bytes + 1)]),
            ("long stream", [modified(bytes: ref.bytes - 1)]),
            ("impossible expansion", [modified(bytes: Int.max)]),
            ("compressed length mismatch", [modified(packed: ref.compressedBytes + 1)]),
            ("oversized compressed length", [modified(packed: Int.max)])
        ]
        for (reason, refs) in invalid {
            let malformed = SegmentDirectory(schema: 1, people: manifest.people, blocks: refs)
            // Intentionally bypass the writer's metadata guards to exercise the reader.
            let data = SegmentDirectory.magic + (try JSONEncoder().encode(malformed))
            try await store.commit(data)
            await rejecting(reason) { try await Repository.read(store) }
        }
        let future = SegmentDirectory(schema: 9000, people: manifest.people, blocks: [ref])
        try await store.commit(SegmentDirectory.magic + JSONEncoder().encode(future))
        do {
            _ = try await Repository.read(store)
            XCTFail("Accepted an unknown library schema")
        } catch LibraryError.unsupported {}

        let bad = modified(id: UUID())
        let malformed = SegmentDirectory(schema: 1, people: manifest.people, blocks: [bad])
        try await store.commit(malformed.encode(), adding: [bad.id: Data(repeating: 0, count: bad.compressedBytes)],
                               removing: [ref.id])
        try await store.verify() // Valid sealed objects can still contain malformed app data.
        await rejecting("broken compression stream") { try await Repository.read(store) }
        await rejecting("malformed restore") { try await self.repo.restore(verified: store) }
        XCTAssertEqual(try repo.locations().count, 1)
        let url = try XCTUnwrap(saved.url)
        await store.close()
        await rejecting("malformed preview") { try await Repository.preview(source: url, password: "") }
    }

    func testBlockCannotDoubleAsOriginal() async throws {
        let content = Data("synthetic source".utf8)
        let row = file(content)
        let original = try XCTUnwrap(row.document?.id)
        let library = Library(people: [person], records: [row])
        let previous = SegmentLayout(records: [], blocks: [], originals: [:])
        let encoded = try await SegmentCodec.prepare(library, previous: previous,
                                                    originals: SegmentOriginal.inventory(library), adding: [original: content])
        let ref = try XCTUnwrap(encoded.layout.blocks.first)
        let block = try XCTUnwrap(encoded.adding[ref.id])
        let overlap = SegmentReference(id: original, count: ref.count, bytes: ref.bytes, compressedBytes: ref.compressedBytes)
        let directory = SegmentDirectory(schema: 1, people: [person], blocks: [overlap])
        let source = root.appendingPathComponent("Overlap.mendgrove")
        let store = try await VaultStore.create(at: source, data: directory.encode())
        try await store.commit(directory.encode(), adding: [original: block])
        try await store.verify()
        do {
            _ = try await Repository.read(store)
            XCTFail("Metadata block aliased an original")
        } catch LibraryError.missing {}
        await store.close()
        await rejecting("overlapping file IDs") { try await Repository.preview(source: source, password: "") }
        XCTAssertTrue(try repo.locations().isEmpty)
    }

    func testRenamingOriginalIsAllowedButLengthOrDigestCannotChangeInPlace() async throws {
        let content = Data("Synthetic report".utf8)
        let record = file(content)
        let doc = try XCTUnwrap(record.document)
        var library = Library(people: [person], records: [record])
        let first = try await repo.create(person)
        let initial = try await first.replacing(library, adding: [doc.id: content])
        library.records[0].document?.filename = "Renamed.pdf"
        library.records[0].document?.pages = ["Corrected page"]
        let renamed = try await initial.replacing(library)
        var corrupt = library
        corrupt.records[0].document?.size = 0
        await rejecting("changed original length") { try await renamed.replacing(corrupt) }
        corrupt = library
        corrupt.records[0].document?.digest = Document.hash(Data())
        await rejecting("changed original digest") { try await renamed.replacing(corrupt) }
        await rejecting("in-place replacement") { try await renamed.replacing(library, adding: [doc.id: content]) }
        let published = try await Repository.read(try XCTUnwrap(renamed.store))
        XCTAssertEqual(published.records, library.records)
        await renamed.store?.close()

        let legacy = try LibraryCodec.encode(library)
        let source = root.appendingPathComponent("Wrong size.mendgrove")
        let altered = try await VaultStore.create(at: source, data: legacy)
        try await altered.commit(legacy, adding: [doc.id: Data([0])])
        await rejecting("legacy catalog size mismatch") { try await Repository.read(altered) }
        await altered.close()
    }

    func testCancelledSaveAndDirectConstructionPreserveThePublishedRevision() async throws {
        let empty = try await repo.create(person)
        let stored = try await empty.replacing(library(980))
        let store = try XCTUnwrap(stored.store)
        var edit = stored.library
        edit.records[910].title = "A later edit"
        let change = edit
        let job = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await stored.replacing(change)
        }
        do {
            _ = try await job.value
            XCTFail("Cancelled save completed")
        } catch is CancellationError {}
        let current = try await store.readWithRevision()
        XCTAssertEqual(current.revision, stored.revision)
        let direct = LoadedLibrary(library: stored.library, store: store, url: stored.url, revision: stored.revision)
        let saved = try await direct.replacing(edit)
        let decoded = try await Repository.read(store)
        XCTAssertEqual(saved.library.records, decoded.records)
        XCTAssertEqual(decoded.records[910].title, "A later edit")
        let ids = try await store.attachmentIDs()
        XCTAssertEqual(ids.count, 2)
        await store.close()
    }
}
