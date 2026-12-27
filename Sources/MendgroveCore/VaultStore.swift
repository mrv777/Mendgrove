import CryptoKit
import Foundation

public enum VaultError: Error, LocalizedError, Equatable, Sendable {
    case invalidPassword, cannotUnlock, alreadyExists, unavailable, invalidVault, unsupportedVersion
    case corrupted, closed, conflict, busy, readOnly, attachmentMissing, invalidChange, tooLarge
    case storageFull, storageFailure

    public var errorDescription: String? {
        switch self {
        case .invalidPassword: return "Use at least 12 characters for the password, up to 1,024 UTF-8 bytes."
        case .cannotUnlock: return "The password did not unlock this file. Check the password or try another backup."
        case .alreadyExists: return "A file already exists there. Choose a new name to keep both copies."
        case .unavailable: return "Mendgrove can’t access this file. Choose an available local folder and try again."
        case .invalidVault: return "This file isn’t a supported Mendgrove library."
        case .unsupportedVersion: return "This library uses a different format. Check for a compatible version of Mendgrove."
        case .corrupted: return "The file is incomplete or damaged. Keep the original and try another backup."
        case .closed: return "This library is closed. Open it again to continue."
        case .conflict: return "This library changed elsewhere. Reopen it before making more changes."
        case .busy: return "The library is in use. Wait a moment and try again."
        case .readOnly: return "This copy is read-only. Restore it to a writable location to make changes."
        case .attachmentMissing: return "The original file is missing from this library."
        case .invalidChange: return "These file changes conflict with an existing record. Reopen the library and try again."
        case .tooLarge: return "The library or an attachment exceeds the supported size."
        case .storageFull: return "There isn’t enough disk space. Free up space and try again."
        case .storageFailure: return "Mendgrove couldn’t complete the file operation. Check your storage and try again."
        }
    }
}

/// A standalone SQLite document. Empty passwords explicitly select unprotected storage.
/// All SQLite and cryptographic work is isolated from the main actor.
public actor VaultStore {
    public static let minimumPasswordLength = 12
    public static let maximumPasswordBytes = 1024
    public static let maximumMetadataBytes = 128 << 20
    public static let maximumAttachmentBytes = 512 << 20

    public nonisolated let isReadOnly: Bool
    private var session: VaultSession?
    private var revision = UUID()

    private init(_ session: VaultSession) {
        self.session = session
        self.isReadOnly = session.db.readOnly
    }

    public static func needsPassword(at url: URL) throws -> Bool {
        let db = try VaultDatabase(at: url, readOnly: true)
        defer { db.close() }
        return try db.transaction {
            try db.validateSchema()
            return try VaultCipher.needsPassword(db.envelope().slot)
        }
    }

    public static func create(at url: URL, password: String = "", data: Data) async throws -> VaultStore {
        guard data.count <= maximumMetadataBytes else { throw VaultError.tooLarge }
        let cipher = try VaultCipher(password: password)
        let catalog = VaultCatalog(manifest: VaultObject(size: data.count))
        let box = try cipher.sealCatalog(catalog)
        try VaultFiles.writeNew(to: url) { db in
            try db.transaction(writing: true) {
                try db.createTables()
                try db.insert(data, as: catalog.manifest, using: cipher)
                try db.saveEnvelope(slot: cipher.slot, catalog: box)
            }
        }
        let db = try VaultDatabase(at: url, readOnly: false)
        return try VaultStore(VaultSession(db: db, cipher: cipher, expectedBox: box))
    }

    public static func open(at url: URL, password: String = "", readOnly: Bool = false) async throws -> VaultStore {
        let db = try VaultDatabase(at: url, readOnly: readOnly)
        let pair = try db.transaction {
            try db.validateSchema()
            return try db.envelope()
        }
        // Never hold a database lock during password derivation.
        let cipher = try VaultCipher(slot: pair.slot, password: password)
        return try VaultStore(VaultSession(db: db, cipher: cipher, expectedBox: pair.catalog))
    }

    public func read() throws -> Data {
        let current = try active()
        return try current.transaction { try current.read(current.catalog.manifest) }
    }

    /// Keep the revision alongside the decoded app state and pass it on the next commit.
    /// Returning both in one actor call prevents an edit between reading the data and the token.
    public func readWithRevision() throws -> (data: Data, revision: UUID) {
        (try read(), revision)
    }

    /// Resolve the app's metadata blocks against the same inventory and SQLite snapshot
    /// as the manifest. The parser requests only metadata, never large original files.
    /// Keep CPU-heavy block decoding out of the transaction and off this actor.
    func readSnapshot<Header: Sendable>(
        _ parse: @Sendable (Data) throws -> (Header, [UUID])
    ) throws -> (header: Header, blocks: [Data], originals: [UUID: Int], revision: UUID) {
        let current = try active()
        return try current.transaction {
            let manifest = try current.read(current.catalog.manifest)
            let (header, ids) = try parse(manifest)
            var available = current.catalog.attachments
            var remaining = Self.maximumMetadataBytes - manifest.count
            var parts = [Data]()
            parts.reserveCapacity(ids.count)
            for id in ids {
                try Task.checkCancellation()
                guard let object = available.removeValue(forKey: id), object.size > 0 else { throw VaultError.corrupted }
                guard object.size <= remaining else { throw VaultError.tooLarge }
                remaining -= object.size
                parts.append(try current.read(object))
            }
            return (header, parts, available.mapValues(\.size), revision)
        }
    }

    /// Adding an existing ID is an error. Replace a file by removing its ID and adding a new ID.
    /// The app manifest, originals and inventory change together, or none of them changes.
    @discardableResult
    public func commit(_ data: Data, adding: [UUID: Data] = [:], removing: Set<UUID> = [],
                       expectedRevision: UUID? = nil) throws -> UUID {
        var current = try active()
        if let expectedRevision, expectedRevision != revision { throw VaultError.conflict }
        let db = current.db
        guard data.count <= Self.maximumMetadataBytes,
              adding.values.allSatisfy({ $0.count <= Self.maximumAttachmentBytes }) else {
            throw VaultError.tooLarge
        }
        var next = current.catalog
        guard adding.keys.allSatisfy({ next.attachments[$0] == nil }),
              removing.allSatisfy({ next.attachments[$0] != nil }) else { throw VaultError.invalidChange }
        guard next.attachments.count - removing.count + adding.count <= VaultCatalog.maximumEntries else {
            throw VaultError.tooLarge
        }
        let box = try current.transaction(writing: true) {
            try db.remove(next.manifest)
            for id in removing {
                guard let file = next.attachments.removeValue(forKey: id) else { throw VaultError.invalidChange }
                try db.remove(file)
            }
            for (id, bytes) in adding {
                let file = VaultObject(size: bytes.count)
                try db.insert(bytes, as: file, using: current.cipher)
                next.attachments[id] = file
            }
            next.manifest = VaultObject(size: data.count)
            try db.insert(data, as: next.manifest, using: current.cipher)
            let sealed = try current.cipher.sealCatalog(next)
            try db.saveEnvelope(slot: current.cipher.slot, catalog: sealed)
            return sealed
        }
        current.catalog = next
        current.box = box
        session = current
        revision = UUID()
        return revision
    }

    public func attachment(_ id: UUID) throws -> Data {
        let current = try active()
        return try current.transaction {
            guard let object = current.catalog.attachments[id] else { throw VaultError.attachmentMissing }
            return try current.read(object)
        }
    }

    public func attachmentIDs() throws -> Set<UUID> {
        let current = try active()
        return try current.transaction { Set(current.catalog.attachments.keys) }
    }

    /// Nil retains current protection. An explicit password always builds an independent file
    /// with a new random key. Passing "" explicitly makes the new copy unprotected.
    public func backup(to url: URL, password: String? = nil, expectedRevision: UUID? = nil) throws {
        try backup(to: url, password: password, expectedRevision: expectedRevision, originals: [:])
    }

    /// A library copy pins its original-file inventory to the metadata revision.
    /// Check that inventory on the staged output before publishing the file.
    func backup(to url: URL, password: String?, expectedRevision: UUID?,
                originals: [UUID: SegmentOriginal]) throws {
        let current = try active()
        if let expectedRevision, revision != expectedRevision { throw VaultError.conflict }
        let cipher = try password.map { try VaultCipher(password: $0) } ?? current.cipher
        let box = try password == nil ? current.box : cipher.sealCatalog(current.catalog)
        try VaultFiles.writeNew(to: url) { output in
            try current.transaction {
                if password == nil {
                    try current.db.copySnapshot(to: output)
                } else {
                    try output.transaction(writing: true) {
                        try output.createTables()
                        try current.reseal(into: output, with: cipher)
                        try output.saveEnvelope(slot: cipher.slot, catalog: box)
                    }
                }
            }
            let snapshot = try VaultSession(db: output, cipher: cipher, expectedBox: box)
            try snapshot.verify(originals: originals)
        }
    }

    /// Build only the filtered manifest, its new blocks and the originals it
    /// names. No source database pages or old physical tokens enter the copy.
    func writeSelected(to url: URL, password: String, metadata: SegmentUpdate, expectedRevision: UUID) throws {
        let current = try active()
        guard revision == expectedRevision else { throw VaultError.conflict }
        try Task.checkCancellation()
        let originals = metadata.layout.originals
        let blocks = metadata.adding
        guard metadata.manifest.count <= Self.maximumMetadataBytes,
              metadata.removing.isEmpty, blocks.count + originals.count <= VaultCatalog.maximumEntries,
              Set(metadata.layout.blocks.map(\.id)) == Set(blocks.keys),
              blocks.keys.allSatisfy({ originals[$0] == nil }) else { throw VaultError.invalidChange }
        let cipher = try VaultCipher(password: password)
        try VaultFiles.writeNew(to: url) { output in
            let box = try current.transaction {
                try output.transaction(writing: true) {
                    try output.createTables()
                    var catalog = VaultCatalog(manifest: VaultObject(size: metadata.manifest.count))
                    try output.insert(metadata.manifest, as: catalog.manifest, using: cipher)
                    for (id, bytes) in blocks {
                        let object = VaultObject(size: bytes.count)
                        try output.insert(bytes, as: object, using: cipher)
                        catalog.attachments[id] = object
                    }
                    for (id, original) in originals {
                        guard let file = current.catalog.attachments[id], file.size == original.size else {
                            throw VaultError.attachmentMissing
                        }
                        catalog.attachments[id] = try current.copyOriginal(file, digest: original.digest,
                                                                        into: output, with: cipher)
                    }
                    let sealed = try cipher.sealCatalog(catalog)
                    try output.saveEnvelope(slot: cipher.slot, catalog: sealed)
                    return sealed
                }
            }
            let snapshot = try VaultSession(db: output, cipher: cipher, expectedBox: box)
            try snapshot.verify()
        }
    }

    /// Scans the SQLite structure and authenticates every object, including every original page.
    public func verify() throws { try active().verify() }

    func verify(expectedRevision: UUID, originals: [UUID: SegmentOriginal]) throws {
        let current = try active()
        guard revision == expectedRevision else { throw VaultError.conflict }
        try current.verify(originals: originals)
    }

    /// Rotates the content key in the same transaction as the new password slot.
    public func changePassword(_ old: String, to new: String) throws {
        var current = try active()
        if current.db.readOnly { throw VaultError.readOnly }
        let previous = try VaultCipher(slot: current.cipher.slot, password: old)
        guard previous.key == current.cipher.key else { throw VaultError.cannotUnlock }
        let replacement = try VaultCipher(password: new)
        let box = try replacement.sealCatalog(current.catalog)
        try current.transaction(writing: true) {
            try current.reseal(into: current.db, with: replacement)
            try current.db.saveEnvelope(slot: replacement.slot, catalog: box)
        }
        current.cipher = replacement
        current.box = box
        session = current
        revision = UUID()
    }

    public func close() {
        session?.db.close()
        session = nil
    }

    private func active() throws -> VaultSession {
        guard let session else { throw VaultError.closed }
        return session
    }
}

private struct VaultSession {
    let db: VaultDatabase
    let dataVersion: Int64
    var cipher: VaultCipher
    var catalog: VaultCatalog
    var box: Data

    init(db: VaultDatabase, cipher: VaultCipher, expectedBox: Data) throws {
        self.db = db
        self.cipher = cipher
        self.box = expectedBox
        (catalog, dataVersion) = try db.transaction {
            try db.validateSchema()
            let pair = try db.envelope()
            guard pair.slot == cipher.slot, pair.catalog == expectedBox else { throw VaultError.conflict }
            let catalog = try cipher.openCatalog(pair.catalog)
            try db.validateInventory(catalog)
            // Authenticating the app manifest here catches damage before the UI opens. Original
            // files are read lazily and receive an exhaustive pass on verify and every backup.
            try db.chunks(of: catalog.manifest, using: cipher) { _, _ in }
            return (catalog, try db.integer("PRAGMA data_version"))
        }
    }

    func transaction<T>(writing: Bool = false, _ work: () throws -> T) throws -> T {
        try db.transaction(writing: writing) {
            // BEGIN IMMEDIATE serializes writers before the stale-document check.
            guard try dataVersion == db.integer("PRAGMA data_version") else { throw VaultError.conflict }
            let current = try db.envelope()
            guard current.slot == cipher.slot, current.catalog == box else { throw VaultError.conflict }
            return try work()
        }
    }

    func read(_ object: VaultObject) throws -> Data {
        var bytes = Data(capacity: object.size)
        try db.chunks(of: object, using: cipher) { _, chunk in bytes.append(chunk) }
        return bytes
    }

    func verify(originals: [UUID: SegmentOriginal] = [:]) throws {
        try transaction {
            try db.validateSchema()
            try db.checkIntegrity()
            let decoded = try cipher.openCatalog(box)
            try db.validateInventory(decoded)
            try db.chunks(of: decoded.manifest, using: cipher) { _, _ in }
            var checked = 0
            for (id, file) in decoded.attachments {
                if let original = originals[id] {
                    guard file.size == original.size else { throw VaultError.corrupted }
                    try checkedChunks(of: file, digest: original.digest) { _, _ in }
                    checked += 1
                } else {
                    try db.chunks(of: file, using: cipher) { _, _ in }
                }
            }
            guard checked == originals.count else { throw VaultError.corrupted }
        }
    }

    private func digestString(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Match the stored bytes to the document described by the library. Both
    /// verification and selected copies reuse the existing bounded read stream.
    private func checkedChunks(of original: VaultObject, digest: String,
                               consume: (Int, Data) throws -> Void) throws {
        var hash = SHA256()
        try db.chunks(of: original, using: cipher) { part, bytes in
            hash.update(data: bytes)
            try consume(part, bytes)
        }
        guard digestString(hash.finalize()) == digest else { throw VaultError.corrupted }
    }

    func copyOriginal(_ original: VaultObject, digest: String, into output: VaultDatabase,
                      with replacement: VaultCipher) throws -> VaultObject {
        let target = VaultObject(size: original.size)
        let token = Data(vaultToken: target.token)
        let statement = try output.prepare("INSERT INTO pieces(token,part,box) VALUES(?,?,?)")
        try checkedChunks(of: original, digest: digest) { part, bytes in
            try statement.reset()
            try statement.bind(1, token)
            try statement.bind(2, part)
            try statement.bind(3, replacement.sealChunk(bytes, object: target, part: part))
            try statement.finish()
        }
        return target
    }

    func reseal(into target: VaultDatabase, with replacement: VaultCipher) throws {
        let sameFile = db === target
        let write = try target.prepare(sameFile
            ? "UPDATE pieces SET box=?3 WHERE token=?1 AND part=?2"
            : "INSERT INTO pieces(token, part, box) VALUES(?1, ?2, ?3)")
        let read = try db.prepare("SELECT box FROM pieces WHERE token=?1 AND part=?2")
        func copy(_ object: VaultObject) throws {
            let token = Data(vaultToken: object.token)
            for part in 0..<object.chunkCount {
                try Task.checkCancellation()
                try autoreleasepool {
                    try read.reset()
                    try read.bind(1, token)
                    try read.bind(2, part)
                    guard try read.next() else { throw VaultError.corrupted }
                    let box = try read.data(0, maximum: VaultObject.chunkBytes + VaultCipher.overhead)
                    try read.finish() // Complete the read before an in-place rewrite.
                    let bytes = try cipher.openChunk(box, object: object, part: part)
                    try write.reset()
                    try write.bind(1, token)
                    try write.bind(2, part)
                    try write.bind(3, replacement.sealChunk(bytes, object: object, part: part))
                    try write.finish()
                }
            }
        }
        try copy(catalog.manifest)
        for file in catalog.attachments.values { try copy(file) }
    }
}

private extension VaultDatabase {
    func envelope() throws -> (slot: Data, catalog: Data) {
        let row = try prepare("SELECT id,slot,catalog FROM envelope LIMIT 2")
        guard try row.next(), try row.int() == 1 else { throw VaultError.corrupted }
        let slot = try row.data(1, maximum: VaultCipher.maximumSlotBytes)
        let catalog = try row.data(2, maximum: VaultCatalog.maximumBoxBytes)
        try row.finish()
        return (slot, catalog)
    }

    func saveEnvelope(slot: Data, catalog: Data) throws {
        let row = try prepare("INSERT OR REPLACE INTO envelope(id,slot,catalog) VALUES(1,?,?)")
        try row.bind(1, slot)
        try row.bind(2, catalog)
        try row.finish()
    }

    // Uses the covering index. Opening a multi-gigabyte library does not read the media blobs.
    func validateInventory(_ catalog: VaultCatalog) throws {
        var remaining: [UUID: Int] = [catalog.manifest.token: catalog.manifest.chunkCount]
        for object in catalog.attachments.values { remaining[object.token] = object.chunkCount }
        let rows = try prepare("SELECT token, part FROM pieces ORDER BY token, part")
        var current: UUID?
        var next = 0
        while try rows.next() {
            let token = try rows.data(0, maximum: 16).vaultToken()
            guard let count = remaining[token] else { throw VaultError.corrupted }
            if token != current {
                guard current == nil else { throw VaultError.corrupted }
                current = token
                next = 0
            }
            guard try rows.int(1) == Int64(next) else { throw VaultError.corrupted }
            next += 1
            if next == count {
                remaining.removeValue(forKey: token)
                current = nil
            }
        }
        guard remaining.isEmpty else { throw VaultError.corrupted }
    }

    func insert(_ data: Data, as object: VaultObject, using cipher: VaultCipher) throws {
        let query = try prepare("INSERT INTO pieces(token,part,box) VALUES(?,?,?)")
        let token = Data(vaultToken: object.token)
        for part in 0..<object.chunkCount {
            try Task.checkCancellation()
            try autoreleasepool {
                let start = data.startIndex + part * VaultObject.chunkBytes
                let chunk = data[start..<(start + object.length(of: part))]
                let sealed = try cipher.sealChunk(chunk, object: object, part: part)
                try query.reset()
                try query.bind(1, token)
                try query.bind(2, part)
                try query.bind(3, sealed)
                try query.finish()
            }
        }
    }

    func remove(_ object: VaultObject) throws {
        let query = try prepare("DELETE FROM pieces WHERE token=?")
        try query.bind(1, Data(vaultToken: object.token))
        try query.finish()
        guard try integer("SELECT changes()") == Int64(object.chunkCount) else { throw VaultError.corrupted }
    }

    func chunks(of object: VaultObject, using cipher: VaultCipher, consume: (Int, Data) throws -> Void) throws {
        let rows = try prepare("SELECT part,box FROM pieces WHERE token=? ORDER BY part")
        try rows.bind(1, Data(vaultToken: object.token))
        for index in 0..<object.chunkCount {
            try Task.checkCancellation()
            try autoreleasepool {
                guard try rows.next(), try rows.int() == Int64(index) else { throw VaultError.corrupted }
                let box = try rows.data(1, maximum: VaultObject.chunkBytes + VaultCipher.overhead)
                try consume(index, cipher.openChunk(box, object: object, part: index))
            }
        }
        try rows.finish()
    }
}
