import CSQLite
import Foundation
import XCTest
@testable import MendgroveCore

final class VaultStoreTests: XCTestCase {
    private var root: URL!
    private var file: URL { root.appendingPathComponent("Local library.mendgrove") }
    private let password = "A private test phrase 🍋"
    private let metadata = Data("Sample-only family chart • 742".utf8)

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("Mendgrove-tests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        if let root { try FileManager.default.removeItem(at: root) }
    }

    private func expect<T>(_ error: VaultError, file: StaticString = #filePath, line: UInt = #line,
                           _ action: () async throws -> T) async {
        do {
            _ = try await action()
            XCTFail("Expected \(error)", file: file, line: line)
        } catch let actual as VaultError {
            XCTAssertEqual(actual, error, file: file, line: line)
        } catch let actual {
            XCTFail("Unexpected error \(actual)", file: file, line: line)
        }
    }

    private func sql(_ text: String, at url: URL? = nil) throws {
        var db: OpaquePointer?
        let status = sqlite3_open_v2((url ?? file).path, &db, SQLITE_OPEN_READWRITE, nil)
        defer { sqlite3_close_v2(db) }
        guard status == SQLITE_OK, sqlite3_exec(db, text, nil, nil, nil) == SQLITE_OK else {
            throw NSError(domain: "VaultStoreTests.fixture", code: Int(sqlite3_errcode(db)))
        }
    }

    func testDefaultUnprotectedLibraryRoundTrip() async throws {
        let app = try await VaultStore.create(at: file, password: "", data: metadata)
        XCTAssertFalse(app.isReadOnly)
        XCTAssertFalse(try VaultStore.needsPassword(at: file))
        let id = UUID()
        let original = Data(repeating: 0x42, count: VaultObject.chunkBytes * 2 + 17)
        let revised = Data("revised records".utf8)
        try await app.commit(revised, adding: [id: original], removing: [])
        try await app.verify()
        await app.close()
        await app.close()
        await expect(.closed) { try await app.read() }
        let reopened = try await VaultStore.open(at: file)
        let loaded = try await reopened.read()
        let copied = try await reopened.attachment(id)
        let loadedIDs = try await reopened.attachmentIDs()
        XCTAssertEqual(loaded, revised)
        XCTAssertEqual(copied, original)
        XCTAssertEqual(loadedIDs, [id])
        try await reopened.commit(metadata, removing: [id])
        await expect(.attachmentMissing) { try await reopened.attachment(id) }
        try await reopened.verify()
        await reopened.close()
        let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
        XCTAssertEqual(attrs[.posixPermissions] as? Int, 0o600)
        XCTAssertLessThan((attrs[.size] as? Int) ?? Int.max, 128 * 1024)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), [file.lastPathComponent])
    }

    func testProtectedExportAndUnprotectedRestore() async throws {
        let app = try await VaultStore.create(at: file, data: metadata)
        let id = UUID()
        let original = Data("imaginary report attachment — no patient data".utf8)
        try await app.commit(metadata, adding: [id: original])
        let backup = root.appendingPathComponent("Protected.mendgrove")
        try await app.backup(to: backup, password: password)
        XCTAssertTrue(try VaultStore.needsPassword(at: backup))
        XCTAssertFalse(try VaultStore.needsPassword(at: file))
        let bytes = try Data(contentsOf: backup)
        XCTAssertNil(bytes.range(of: original))
        XCTAssertNil(bytes.range(of: metadata))
        XCTAssertNil(bytes.range(of: Data(password.utf8)))
        await expect(.cannotUnlock) { try await VaultStore.open(at: backup) }
        await expect(.cannotUnlock) { try await VaultStore.open(at: backup, password: "A different passphrase") }
        let snapshot = try await VaultStore.open(at: backup, password: password, readOnly: true)
        XCTAssertTrue(snapshot.isReadOnly)
        await expect(.readOnly) { try await snapshot.commit(Data()) }
        await expect(.readOnly) { try await snapshot.changePassword(self.password, to: "") }
        try await snapshot.verify()
        let restored = root.appendingPathComponent("Restored.mendgrove")
        try await snapshot.backup(to: restored, password: "")
        await snapshot.close()
        XCTAssertFalse(try VaultStore.needsPassword(at: restored))
        let recovered = try await VaultStore.open(at: restored, password: "")
        let restoredData = try await recovered.read()
        let restoredFile = try await recovered.attachment(id)
        XCTAssertEqual(restoredData, metadata)
        XCTAssertEqual(restoredFile, original)
        try await recovered.verify()
        try await app.commit(Data(), removing: [id])
        let invariant = try await recovered.attachment(id)
        XCTAssertEqual(invariant, original)
        await app.close()
        await recovered.close()
    }

    func testSnapshotKeepsTheOriginalPasswordAndIsPortableAlone() async throws {
        let live = try await VaultStore.create(at: file, password: password, data: Data())
        let id = UUID()
        try await live.commit(metadata, adding: [id: Data()])
        let copy = root.appendingPathComponent("Snapshot.mendgrove")
        try await live.backup(to: copy)
        try await live.commit(Data("newer".utf8), removing: [id])
        await live.close()
        let elsewhere = root.appendingPathComponent("Moved 🗂 – 备份.mendgrove")
        try FileManager.default.moveItem(at: copy, to: elsewhere)
        XCTAssertTrue(try VaultStore.needsPassword(at: elsewhere))
        let restored = try await VaultStore.open(at: elsewhere, password: password, readOnly: true)
        let bytes = try await restored.read()
        let original = try await restored.attachment(id)
        XCTAssertEqual(bytes, metadata)
        XCTAssertEqual(original, Data())
        try await restored.verify()
        let second = root.appendingPathComponent("Second.mendgrove")
        try await restored.backup(to: second)
        await restored.close()
        let secondCopy = try await VaultStore.open(at: second, password: password)
        try await secondCopy.verify()
        await secondCopy.close()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path).count, 3)
    }

    func testInvalidPasswordsNeverLeaveArtifactsAndUnicodeNormalizes() async throws {
        let target = file
        for invalid in ["too short", String(repeating: " ", count: 12), String(repeating: "é", count: 513)] {
            await expect(.invalidPassword) {
                try await VaultStore.create(at: target, password: invalid, data: Data())
            }
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), [])
        let composed = "Un café, bitte!"
        let app = try await VaultStore.create(at: file, password: composed, data: metadata)
        let bad = root.appendingPathComponent("Too short.mendgrove")
        await expect(.invalidPassword) { try await app.backup(to: bad, password: "too short") }
        XCTAssertFalse(FileManager.default.fileExists(atPath: bad.path))
        await app.close()
        let reopened = try await VaultStore.open(at: file, password: composed.decomposedStringWithCanonicalMapping)
        let body = try await reopened.read()
        XCTAssertEqual(body, metadata)
        await reopened.close()
    }

    func testChangePasswordAndRemoveProtection() async throws {
        let app = try await VaultStore.create(at: file, data: metadata)
        let id = UUID()
        let original = Data(repeating: 0x71, count: VaultObject.chunkBytes + 5)
        try await app.commit(metadata, adding: [id: original])
        try await app.changePassword("", to: password)
        XCTAssertTrue(try VaultStore.needsPassword(at: file))
        await expect(.cannotUnlock) { try await app.changePassword("wrong", to: "") }
        try await app.verify()
        let another = "Second testing passphrase"
        try await app.changePassword(password, to: another)
        await app.close()
        await expect(.cannotUnlock) { try await VaultStore.open(at: self.file, password: self.password) }
        let updated = try await VaultStore.open(at: file, password: another)
        let bytes = try await updated.attachment(id)
        XCTAssertEqual(bytes, original)
        try await updated.changePassword(another, to: "")
        await updated.close()
        let local = try await VaultStore.open(at: file)
        try await local.verify()
        XCTAssertFalse(try VaultStore.needsPassword(at: file))
        await local.close()
    }

    func testOverwritesAndSymlinksAreRefused() async throws {
        let app = try await VaultStore.create(at: file, data: metadata)
        let target = root.appendingPathComponent("Keep this.mendgrove")
        let untouched = Data("unrelated data".utf8)
        try untouched.write(to: target)
        await expect(.alreadyExists) { try await app.backup(to: target) }
        await expect(.alreadyExists) { try await app.backup(to: self.file) }
        await expect(.alreadyExists) { try await VaultStore.create(at: target, data: Data()) }
        XCTAssertEqual(try Data(contentsOf: target), untouched)
        let alias = root.appendingPathComponent("Alias.mendgrove")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: file)
        await expect(.alreadyExists) { try await app.backup(to: alias) }
        await expect(.unavailable) { try await VaultStore.open(at: alias) }
        let collision = root.appendingPathComponent("Sidecar.mendgrove")
        try untouched.write(to: URL(fileURLWithPath: collision.path + "-wal"))
        await expect(.alreadyExists) { try await app.backup(to: collision) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: collision.path))
        try await app.verify()
        await app.close()
    }

    func testRejectedAttachmentMutationsPreserveCommittedState() async throws {
        let app = try await VaultStore.create(at: file, data: Data())
        let first = UUID(), second = UUID(), missing = UUID()
        let original = Data(repeating: 38, count: 700)
        try await app.commit(metadata, adding: [first: original, second: Data()])
        await expect(.invalidChange) { try await app.commit(Data(), adding: [first: Data()]) }
        await expect(.invalidChange) { try await app.commit(Data(), adding: [first: Data()], removing: [first]) }
        await expect(.invalidChange) { try await app.commit(Data(), removing: [first, missing]) }
        let data = try await app.read()
        let attachment = try await app.attachment(first)
        let ids = try await app.attachmentIDs()
        XCTAssertEqual(data, metadata)
        XCTAssertEqual(attachment, original)
        XCTAssertEqual(ids, [first, second])
        let newID = UUID()
        try await app.commit(Data(), adding: [newID: metadata], removing: [first, second])
        let finalIDs = try await app.attachmentIDs()
        XCTAssertEqual(finalIDs, [newID])
        try await app.verify()
        await app.close()
    }

    func testAnotherWriterAndReplacedFilesAreDetected() async throws {
        let app = try await VaultStore.create(at: file, data: Data())
        let stale = try await VaultStore.open(at: file)
        try await app.commit(metadata)
        await expect(.conflict) { try await stale.commit(Data()) }
        await expect(.conflict) { try await stale.read() }
        await expect(.conflict) { try await stale.backup(to: self.root.appendingPathComponent("Stale.mendgrove")) }
        let latest = try await app.read()
        XCTAssertEqual(latest, metadata)
        await stale.close()
        let moved = root.appendingPathComponent("Old location.mendgrove")
        try FileManager.default.moveItem(at: file, to: moved)
        let replacement = try await VaultStore.create(at: file, data: Data([0x99]))
        await expect(.conflict) { try await app.commit(Data()) }
        await app.close()
        let actual = try await replacement.read()
        XCTAssertEqual(actual, Data([0x99]))
        await replacement.close()
    }

    func testCompetingDraftsCannotOverwriteEachOtherOrOrphanFiles() async throws {
        let app = try await VaultStore.create(at: file, data: metadata)
        let snapshot = try await app.readWithRevision()
        XCTAssertEqual(snapshot.data, metadata)
        @Sendable func save(_ value: UInt8, id: UUID) async throws -> UUID? {
            do {
                return try await app.commit(Data([value]), adding: [id: Data([value])],
                                            expectedRevision: snapshot.revision)
            } catch VaultError.conflict {
                return nil
            }
        }
        let leftID = UUID(), rightID = UUID()
        async let left = save(1, id: leftID)
        async let right = save(2, id: rightID)
        let choices = try await (left, right)
        XCTAssertNotEqual(choices.0 == nil, choices.1 == nil)
        let winner = try XCTUnwrap(choices.0 ?? choices.1)
        let current = try await app.readWithRevision()
        XCTAssertEqual(winner, current.revision)
        XCTAssertNotEqual(winner, snapshot.revision)
        let ids = try await app.attachmentIDs()
        XCTAssertEqual(ids, [choices.0 == nil ? rightID : leftID])
        let original = try await app.attachment(XCTUnwrap(ids.first))
        XCTAssertEqual(original, current.data)
        await expect(.invalidChange) {
            try await app.commit(Data(), removing: [UUID()], expectedRevision: winner)
        }
        let final = try await app.commit(Data(), removing: ids, expectedRevision: winner)
        XCTAssertNotEqual(final, winner)
        await app.close()
        let reopened = try await VaultStore.open(at: file)
        await expect(.conflict) { try await reopened.commit(Data(), expectedRevision: final) }
        try await reopened.verify()
        await reopened.close()
    }

    func testConcurrentCreationPublishesOneCompleteFile() async throws {
        let target = file
        @Sendable func create(_ bytes: Data) async throws -> Data? {
            do {
                let store = try await VaultStore.create(at: target, data: bytes)
                await store.close()
                return bytes
            } catch VaultError.alreadyExists {
                return nil
            }
        }
        async let left = create(Data([1]))
        async let right = create(Data([2]))
        let outcomes = try await (left, right)
        XCTAssertNotEqual(outcomes.0 == nil, outcomes.1 == nil)
        let actual = try await VaultStore.open(at: target)
        let saved = try await actual.read()
        XCTAssertEqual(saved, outcomes.0 ?? outcomes.1)
        try await actual.verify()
        await actual.close()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), [file.lastPathComponent])
    }

    func testCancelledTransactionsAndBackupsLeaveNoPartialFiles() async throws {
        let app = try await VaultStore.create(at: file, data: metadata)
        let initial = try await app.readWithRevision()
        let copy = root.appendingPathComponent("Cancelled.mendgrove")
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            do {
                try await app.commit(Data([42]), adding: [UUID(): Data()], expectedRevision: initial.revision)
                return false
            } catch is CancellationError {
                do {
                    try await app.backup(to: copy)
                    return false
                } catch is CancellationError {
                    return true
                }
            }
        }
        let stopped = try await cancelled.value
        XCTAssertTrue(stopped)
        let current = try await app.readWithRevision()
        XCTAssertEqual(current.revision, initial.revision)
        XCTAssertEqual(current.data, initial.data)
        try await app.verify()
        await app.close()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), [file.lastPathComponent])
    }

    func testTransactionRollsBackOnFailure() async throws {
        let app = try await VaultStore.create(at: file, data: metadata)
        await app.close()
        let fixture = try VaultDatabase(at: file, readOnly: false)
        let limit = try fixture.integer("PRAGMA page_count") + 2
        try fixture.run("PRAGMA max_page_count=\(limit)")
        XCTAssertThrowsError(try fixture.transaction(writing: true) {
            try fixture.run("DELETE FROM pieces")
            try fixture.run("DELETE FROM envelope")
            // Force SQLite itself to report SQLITE_FULL without filling the machine's disk.
            try fixture.run("INSERT INTO pieces VALUES(randomblob(16), 0, zeroblob(524288))")
        }) { error in
            XCTAssertEqual(error as? VaultError, .storageFull)
        }
        fixture.close()
        let reopened = try await VaultStore.open(at: file)
        let data = try await reopened.read()
        XCTAssertEqual(data, metadata)
        try await reopened.verify()
        await reopened.close()
    }

    func testMalformedSchemaAndVersionsAreRejectedBeforeUse() async throws {
        let wrong = root.appendingPathComponent("Unrelated.mendgrove")
        try Data(repeating: 32, count: 8192).write(to: wrong)
        await expect(.invalidVault) { try await VaultStore.open(at: wrong) }
        let live = try await VaultStore.create(at: file, data: metadata)
        await live.close()
        try sql("PRAGMA user_version=999")
        await expect(.unsupportedVersion) { try await VaultStore.open(at: self.file) }
        try sql("PRAGMA user_version=1; CREATE VIEW extra AS SELECT 1")
        await expect(.invalidVault) { try await VaultStore.open(at: self.file, readOnly: true) }
        try sql("DROP VIEW extra; CREATE TRIGGER unexpected AFTER INSERT ON pieces BEGIN SELECT 1; END")
        await expect(.invalidVault) { try VaultStore.needsPassword(at: self.file) }
        try sql("DROP TRIGGER unexpected; UPDATE envelope SET slot=zeroblob(8)")
        await expect(.corrupted) { try await VaultStore.open(at: self.file) }
    }

    func testDamagedManifestAndCatalogAreRejected() async throws {
        let live = try await VaultStore.create(at: file, data: metadata)
        let other = root.appendingPathComponent("Other.mendgrove")
        try await live.backup(to: other)
        await live.close()
        try sql("UPDATE envelope SET catalog=zeroblob(length(catalog))")
        try sql("UPDATE pieces SET box=zeroblob(length(box))", at: other)
        await expect(.corrupted) { try await VaultStore.open(at: self.file) }
        await expect(.corrupted) { try await VaultStore.open(at: other) }
    }

    func testTruncatedOrExtendedCopiesAreRejected() async throws {
        let live = try await VaultStore.create(at: file, data: metadata)
        await live.close()
        let original = try Data(contentsOf: file)
        let short = root.appendingPathComponent("Short.mendgrove")
        let extended = root.appendingPathComponent("Long.mendgrove")
        try original.dropLast(4096).write(to: short)
        try (original + Data(repeating: 0, count: 4096)).write(to: extended)
        for copy in [short, extended] {
            await expect(.corrupted) { try await VaultStore.open(at: copy, readOnly: true) }
        }
        let good = try await VaultStore.open(at: file)
        try await good.verify()
        await good.close()
    }

    func testChunkGapsAndUnexpectedRowsAreRejectedAtOpen() async throws {
        let live = try await VaultStore.create(at: file, data: metadata)
        try await live.commit(metadata, adding: [UUID(): Data(repeating: 55, count: 2 * VaultObject.chunkBytes + 1)])
        let missingLast = root.appendingPathComponent("Missing last.mendgrove")
        let extra = root.appendingPathComponent("Unexpected.mendgrove")
        try await live.backup(to: missingLast)
        try await live.backup(to: extra)
        await live.close()
        try sql("DELETE FROM pieces WHERE part=1")
        try sql("DELETE FROM pieces WHERE part=2", at: missingLast)
        try sql("INSERT INTO pieces VALUES(randomblob(16),0,zeroblob(28))", at: extra)
        for url in [file, missingLast, extra] {
            await expect(.corrupted) { try await VaultStore.open(at: url) }
        }
    }

    func testCorruptOriginalCannotBeReadOrExported() async throws {
        let live = try await VaultStore.create(at: file, data: metadata)
        let id = UUID()
        let length = 2 * VaultObject.chunkBytes
        try await live.commit(metadata, adding: [id: Data(repeating: 42, count: length)])
        await live.close()
        // Two equally sized chunks are still position-bound.
        try sql("UPDATE pieces SET box=(SELECT box FROM pieces WHERE part=1) WHERE part=0 AND length(box)>1000")
        let damaged = try await VaultStore.open(at: file)
        await expect(.corrupted) { try await damaged.attachment(id) }
        await expect(.corrupted) { try await damaged.verify() }
        let rejected = root.appendingPathComponent("Rejected.mendgrove")
        await expect(.corrupted) { try await damaged.backup(to: rejected) }
        await expect(.corrupted) { try await damaged.backup(to: rejected, password: self.password) }
        await damaged.close()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), [file.lastPathComponent])
    }

    func testCatalogBoundsAndDuplicateIDs() throws {
        let manifest = VaultObject(size: 18)
        let bytes = VaultCatalog(manifest: manifest, attachments: [UUID(): VaultObject(size: 10)]).encode()
        XCTAssertThrowsError(try VaultCatalog(decoding: Data(bytes.dropLast())))
        XCTAssertThrowsError(try VaultCatalog(decoding: bytes + bytes.suffix(40)))
        var wrongSize = bytes
        wrongSize[16] = 0xff
        XCTAssertThrowsError(try VaultCatalog(decoding: wrongSize))
        let duplicate = VaultCatalog(manifest: manifest, attachments: [UUID(): manifest]).encode()
        XCTAssertThrowsError(try VaultCatalog(decoding: duplicate))
    }

    func testSlicedBuffersAndLargeOriginal() async throws {
        let sizeMiB = ProcessInfo.processInfo.environment["MENDGROVE_TEST_LARGE"] == "1" ? 208 : 5
        let count = (sizeMiB << 20) + 33
        var source = Data(repeating: 0x6d, count: count + 9)
        for index in stride(from: 9, to: source.count, by: 1 << 20) {
            source[index] = UInt8(truncatingIfNeeded: index >> 20)
        }
        let original = source.dropFirst(9)
        XCTAssertNotEqual(original.startIndex, 0)
        let manifest = Data(repeating: 0x7e, count: (2 << 20) + 128).dropFirst(11)
        let app = try await VaultStore.create(at: file, data: Data())
        let id = UUID()
        try await app.commit(manifest, adding: [id: original])
        let backup = root.appendingPathComponent("Stress.mendgrove")
        try await app.backup(to: backup, password: password)
        await app.close()
        let portable = try await VaultStore.open(at: backup, password: password, readOnly: true)
        let body = try await portable.read()
        let bytes = try await portable.attachment(id)
        XCTAssertEqual(body, manifest)
        XCTAssertEqual(bytes, original)
        await portable.close()
    }

    func testEditsLeaveOriginalChunksUntouched() async throws {
        let benchmark = ProcessInfo.processInfo.environment["MENDGROVE_BENCHMARK_STORAGE"] == "1"
        let count = benchmark ? 2_000 : 80
        let largeBytes = (benchmark ? 208 : 2) << 20
        let smallBytes = 32 << 10
        let body = Data(repeating: 0x76, count: 250_000)
        let large = UUID()
        let ids = (0..<count).map { _ in UUID() }
        let first = try await VaultStore.create(at: file, data: body)
        try await first.commit(body, adding: [large: Data(repeating: 0x34, count: largeBytes)])
        let adding = Dictionary(uniqueKeysWithValues: ids.map { ($0, Data(repeating: 0x65, count: smallBytes)) })
        try await first.commit(body, adding: adding)
        await first.close()
        let bytes = try XCTUnwrap(file.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        let input = body.count + largeBytes + count * smallBytes
        XCTAssertLessThan(bytes, input + input / 10)

        func nonces() throws -> [Data] {
            let db = try VaultDatabase(at: file, readOnly: true)
            defer { db.close() }
            let rows = try db.prepare("SELECT substr(box,1,12) FROM pieces WHERE length(box) != ? ORDER BY token,part")
            try rows.bind(1, body.count + VaultCipher.overhead)
            var results = [Data]()
            while try rows.next() { results.append(try rows.data(0, maximum: 12)) }
            return results
        }

        let initial = try nonces()
        XCTAssertEqual(initial.count, count + largeBytes / VaultObject.chunkBytes)
        let start = ContinuousClock.now
        let current = try await VaultStore.open(at: file)
        let data = try await current.read()
        let opened = ContinuousClock.now
        XCTAssertEqual(data, body)
        for _ in 0..<20 { try await current.commit(body) }
        let saved = ContinuousClock.now
        XCTAssertEqual(try nonces(), initial)
        let sample = try await current.attachment(XCTUnwrap(ids.first))
        XCTAssertEqual(sample, adding[try XCTUnwrap(ids.first)])
        let snapshot = root.appendingPathComponent("Protected snapshot.mendgrove")
        let beforeExport = ContinuousClock.now
        try await current.backup(to: snapshot, password: password)
        let exported = ContinuousClock.now
        if benchmark {
            print("Synthetic storage bytes", bytes, "input", input,
                  "open and read", start.duration(to: opened),
                  "20 commits", opened.duration(to: saved),
                  "protected export and verify", beforeExport.duration(to: exported))
        }
        await current.close()
    }
}
