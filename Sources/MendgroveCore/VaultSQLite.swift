import CSQLite
import Darwin
import Foundation

private func vaultSQLError(_ status: Int32) -> Error {
    switch status & 0xff {
    case SQLITE_BUSY, SQLITE_LOCKED: return VaultError.busy
    case SQLITE_READONLY: return VaultError.readOnly
    case SQLITE_FULL: return VaultError.storageFull
    case SQLITE_CANTOPEN, SQLITE_PERM: return VaultError.unavailable
    case SQLITE_NOTADB, SQLITE_AUTH: return VaultError.invalidVault
    case SQLITE_CORRUPT, SQLITE_SCHEMA, SQLITE_CONSTRAINT, SQLITE_ERROR: return VaultError.corrupted
    case SQLITE_TOOBIG: return VaultError.tooLarge
    case SQLITE_INTERRUPT: return CancellationError()
    default: return VaultError.storageFailure
    }
}

private func vaultCheck(_ status: Int32) throws {
    guard status == SQLITE_OK else { throw vaultSQLError(status) }
}

private func vaultFileError() -> VaultError {
    switch errno {
    case EEXIST: return .alreadyExists
    case ENOSPC, EDQUOT: return .storageFull
    default: return .unavailable
    }
}

/// Never use SQLite's OPEN_EXCLUSIVE as a creation guard. It has no effect in sqlite3_open_v2.
/// Publish a complete, closed database with a single no-replace rename in the chosen directory.
enum VaultFiles {
    static func path(of url: URL) throws -> String {
        guard url.isFileURL, !url.hasDirectoryPath, !url.path.utf8.contains(0),
              [nil, "", "localhost"].contains(url.host), !url.lastPathComponent.isEmpty else {
            throw VaultError.unavailable
        }
        // URL.resolvingSymlinksInPath() can abbreviate /private/var back to its /var symlink.
        // Use POSIX realpath on the parent only. SQLite rejects symlinks in any path component.
        guard let parent = realpath(url.deletingLastPathComponent().path, nil) else { throw vaultFileError() }
        defer { free(parent) }
        return URL(fileURLWithPath: String(cString: parent), isDirectory: true)
            .appendingPathComponent(url.lastPathComponent, isDirectory: false).path
    }

    private static func checkDestination(_ path: String) throws {
        for suffix in ["", "-wal", "-journal", "-shm"] {
            var info = stat()
            guard lstat(path + suffix, &info) != 0 else { throw VaultError.alreadyExists }
            guard errno == ENOENT else { throw vaultFileError() }
        }
    }

    static func writeNew(to url: URL, build: (VaultDatabase) throws -> Void) throws {
        let path = try path(of: url)
        try checkDestination(path)
        let temporary = URL(fileURLWithPath: path).deletingLastPathComponent()
            .appendingPathComponent(".mendgrove-" + UUID().uuidString + ".partial").path
        let fd = Darwin.open(temporary, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw vaultFileError() }
        var reserved = stat()
        let result = fstat(fd, &reserved)
        let closed = Darwin.close(fd)
        guard result == 0, closed == 0 else { throw VaultError.storageFailure }
        var published = false
        defer {
            if !published, matches(temporary, reserved) { _ = Darwin.unlink(temporary) }
        }
        let db = try VaultDatabase(at: URL(fileURLWithPath: temporary), readOnly: false, fresh: true)
        defer { db.close() }
        guard matches(temporary, reserved), !db.readOnly else { throw VaultError.unavailable }
        try build(db)
        db.close()
        try Task.checkCancellation()
        guard matches(temporary, reserved) else { throw VaultError.conflict }
        try checkDestination(path)
        guard renamex_np(temporary, path, UInt32(RENAME_EXCL)) == 0 else { throw vaultFileError() }
        published = true
    }

    static func matches(_ path: String, _ previous: stat) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && info.st_ino == previous.st_ino && info.st_dev == previous.st_dev
            && info.st_nlink == 1 && (info.st_mode & S_IFMT) == S_IFREG
    }
}

/// Only fixed, app-owned SQL is compiled. All contents are bound, never interpolated.
final class VaultStatement {
    private let statement: OpaquePointer

    init(_ sql: String, db: OpaquePointer) throws {
        var prepared: OpaquePointer?
        try vaultCheck(sqlite3_prepare_v3(db, sql, -1, UInt32(SQLITE_PREPARE_NO_VTAB), &prepared, nil))
        guard let prepared else { throw VaultError.storageFailure }
        self.statement = prepared
    }

    deinit { sqlite3_finalize(statement) }

    func reset() throws {
        try vaultCheck(sqlite3_reset(statement))
        try vaultCheck(sqlite3_clear_bindings(statement))
    }

    func bind(_ index: Int32, _ number: Int) throws {
        try vaultCheck(sqlite3_bind_int64(statement, index, Int64(number)))
    }

    func bind(_ index: Int32, _ bytes: Data) throws {
        // SQLITE_TRANSIENT copies before the Data buffer's lifetime ends.
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        try bytes.withUnsafeBytes { buffer in
            try vaultCheck(sqlite3_bind_blob(statement, index, buffer.baseAddress, Int32(buffer.count), transient))
        }
    }

    func next() throws -> Bool {
        let result = sqlite3_step(statement)
        switch result {
        case SQLITE_ROW: return true
        case SQLITE_DONE: return false
        default: throw vaultSQLError(result)
        }
    }

    func finish() throws {
        guard try !next() else { throw VaultError.corrupted }
    }

    func int(_ column: Int32 = 0) throws -> Int64 {
        guard sqlite3_column_type(statement, column) == SQLITE_INTEGER else { throw VaultError.corrupted }
        return sqlite3_column_int64(statement, column)
    }

    func data(_ column: Int32, maximum: Int) throws -> Data {
        guard sqlite3_column_type(statement, column) == SQLITE_BLOB else { throw VaultError.corrupted }
        let length = Int(sqlite3_column_bytes(statement, column))
        guard length > 0, length <= maximum, let bytes = sqlite3_column_blob(statement, column) else {
            throw VaultError.corrupted
        }
        return Data(bytes: bytes, count: length)
    }

    func text(_ column: Int32 = 0) throws -> String {
        guard sqlite3_column_type(statement, column) == SQLITE_TEXT,
              sqlite3_column_bytes(statement, column) <= 1024,
              let value = sqlite3_column_text(statement, column) else { throw VaultError.corrupted }
        let bytes = UnsafeBufferPointer(start: value, count: Int(sqlite3_column_bytes(statement, column)))
        return String(decoding: bytes, as: UTF8.self)
    }
}

/// Confined to one VaultStore actor after opening. Each call completes its transaction before
/// control returns, so suspension can never interleave two units of work on this connection.
final class VaultDatabase {
    private static let applicationID = 0x4c494e44 // LIND
    private static let envelopeSQL =
        "CREATE TABLE envelope (id INTEGER PRIMARY KEY CHECK(id = 1), slot BLOB NOT NULL, catalog BLOB NOT NULL) STRICT"
    private static let piecesSQL =
        "CREATE TABLE pieces (token BLOB NOT NULL, part INTEGER NOT NULL, box BLOB NOT NULL, PRIMARY KEY(token, part)) STRICT"
    private let path: String
    private let identity: stat
    private let db: OpaquePointer
    private var isClosed = false
    let readOnly: Bool

    init(at url: URL, readOnly: Bool, fresh: Bool = false) throws {
        let path = try VaultFiles.path(of: url)
        var info = stat()
        guard lstat(path, &info) == 0, info.st_nlink == 1, (info.st_mode & S_IFMT) == S_IFREG else {
            throw VaultError.unavailable
        }
        guard fresh ? info.st_size == 0 : info.st_size >= 4096 else { throw VaultError.invalidVault }
        var connection: OpaquePointer?
        let flags = (readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE)
            | SQLITE_OPEN_NOFOLLOW | SQLITE_OPEN_PRIVATECACHE | SQLITE_OPEN_FULLMUTEX
        let status = sqlite3_open_v2(path, &connection, flags, nil)
        guard status == SQLITE_OK, let connection else {
            sqlite3_close_v2(connection)
            throw vaultSQLError(status)
        }
        self.path = path
        self.identity = info
        self.db = connection
        self.readOnly = sqlite3_db_readonly(connection, "main") != 0
        try configure(fresh: fresh)
    }

    deinit { close() }

    func close() {
        if !isClosed {
            sqlite3_close_v2(db)
            isClosed = true
        }
    }

    private func configure(fresh: Bool) throws {
        // Cap allocations and schema complexity *before* the first statement touches this file.
        sqlite3_limit(db, SQLITE_LIMIT_LENGTH, 4 * 1024 * 1024)
        sqlite3_limit(db, SQLITE_LIMIT_SQL_LENGTH, 4096)
        sqlite3_limit(db, SQLITE_LIMIT_COLUMN, 16)
        sqlite3_limit(db, SQLITE_LIMIT_VARIABLE_NUMBER, 8)
        sqlite3_limit(db, SQLITE_LIMIT_ATTACHED, 0)
        sqlite3_limit(db, SQLITE_LIMIT_TRIGGER_DEPTH, 0)
        sqlite3_limit(db, SQLITE_LIMIT_EXPR_DEPTH, 32)
        sqlite3_limit(db, SQLITE_LIMIT_COMPOUND_SELECT, 4)
        try vaultCheck(sqlite3_busy_timeout(db, 1500))
        try vaultCheck(sqlite3_set_authorizer(db, { _, action, _, _, _, source in
            if source != nil { return SQLITE_DENY } // Never run code from a trigger or view.
            switch action {
            case SQLITE_ATTACH, SQLITE_DETACH, SQLITE_CREATE_VTABLE, SQLITE_DROP_VTABLE,
                 SQLITE_CREATE_TRIGGER, SQLITE_CREATE_VIEW, SQLITE_ALTER_TABLE:
                return SQLITE_DENY
            default: return SQLITE_OK
            }
        }, nil))
        sqlite3_progress_handler(db, 16_384, { _ in Task.isCancelled ? 1 : 0 }, nil)
        try run("PRAGMA trusted_schema=OFF")
        try run("PRAGMA cell_size_check=ON")
        try run("PRAGMA mmap_size=0")
        try run("PRAGMA temp_store=MEMORY")
        try run("PRAGMA cache_size=-4096")
        if fresh {
            try run("PRAGMA page_size=4096")
            try run("PRAGMA auto_vacuum=FULL")
            try run("PRAGMA journal_mode=DELETE")
        }
        if readOnly {
            try run("PRAGMA query_only=ON")
        } else {
            try run("PRAGMA synchronous=EXTRA")
            try run("PRAGMA secure_delete=ON")
        }
    }

    func prepare(_ sql: String) throws -> VaultStatement {
        guard !isClosed else { throw VaultError.closed }
        return try VaultStatement(sql, db: db)
    }

    func run(_ sql: String) throws {
        let query = try prepare(sql)
        while try query.next() { }
    }

    func integer(_ sql: String) throws -> Int64 {
        let query = try prepare(sql)
        guard try query.next() else { throw VaultError.corrupted }
        return try query.int()
    }

    private func value(_ sql: String) throws -> String {
        let query = try prepare(sql)
        guard try query.next() else { throw VaultError.corrupted }
        let result = try query.text()
        try query.finish()
        return result
    }

    func transaction<T>(writing: Bool = false, _ work: () throws -> T) throws -> T {
        if writing && readOnly { throw VaultError.readOnly }
        guard VaultFiles.matches(path, identity) else { throw VaultError.conflict }
        try Task.checkCancellation()
        try run(writing ? "BEGIN IMMEDIATE" : "BEGIN")
        do {
            let result = try work()
            try Task.checkCancellation()
            guard VaultFiles.matches(path, identity) else { throw VaultError.conflict }
            try run("COMMIT")
            return result
        } catch {
            try? run("ROLLBACK")
            throw error
        }
    }

    func createTables() throws {
        try run("PRAGMA application_id=\(Self.applicationID)")
        try run("PRAGMA user_version=1")
        try run(Self.envelopeSQL)
        try run(Self.piecesSQL)
    }

    func validateSchema() throws {
        guard try integer("PRAGMA application_id") == Self.applicationID else { throw VaultError.invalidVault }
        guard try integer("PRAGMA user_version") == 1 else { throw VaultError.unsupportedVersion }
        guard try integer("PRAGMA page_size") == 4096,
              try integer("PRAGMA auto_vacuum") == 1,
              try value("PRAGMA journal_mode") == "delete" else { throw VaultError.invalidVault }
        let query = try prepare("SELECT type,name,tbl_name,ifnull(sql,'') FROM sqlite_schema LIMIT 4")
        var allowed: [String: [String]] = [
            "envelope": ["table", "envelope", Self.envelopeSQL],
            "pieces": ["table", "pieces", Self.piecesSQL],
            "sqlite_autoindex_pieces_1": ["index", "pieces", ""]
        ]
        while try query.next() {
            guard try allowed.removeValue(forKey: query.text(1)) == [query.text(0), query.text(2), query.text(3)]
            else { throw VaultError.invalidVault }
        }
        guard allowed.isEmpty else { throw VaultError.invalidVault }
        var info = stat()
        let pages = try integer("PRAGMA page_count")
        guard lstat(path, &info) == 0, info.st_size % 4096 == 0, pages == info.st_size / 4096,
              try value("PRAGMA quick_check('envelope')") == "ok" else { throw VaultError.corrupted }
    }

    func checkIntegrity() throws {
        guard try value("PRAGMA integrity_check(1)") == "ok" else { throw VaultError.corrupted }
    }

    func copySnapshot(to destination: VaultDatabase) throws {
        guard let handle = sqlite3_backup_init(destination.db, "main", db, "main") else {
            throw vaultSQLError(sqlite3_errcode(destination.db))
        }
        var status: Int32
        repeat {
            status = sqlite3_backup_step(handle, 512)
        } while status == SQLITE_OK && !Task.isCancelled
        let finish = sqlite3_backup_finish(handle)
        try Task.checkCancellation()
        guard status == SQLITE_DONE else { throw vaultSQLError(status) }
        try vaultCheck(finish)
    }
}
