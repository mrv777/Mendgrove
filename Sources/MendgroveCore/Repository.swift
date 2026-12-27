import Foundation

public struct LibraryLocation: Sendable, Identifiable {
    public let url: URL
    public let created: Date
    public let bytes: Int
    public var id: String { url.lastPathComponent }
    public var display: String { url.deletingPathExtension().lastPathComponent }
}

/// The restore sheet keeps only its visible fields while the backup is open.
public struct BackupOverview: Sendable {
    public let people: [Person]
    public let recordCount: Int
    public let originalCount: Int
}

public struct LoadedLibrary: Sendable {
    public let store: VaultStore?
    public var url: URL?
    public let revision: UUID?
    public let library: Library
    public let family: FamilySummary
    public private(set) var selected: Person
    public private(set) var index: RecordsIndex
    public var demoData: [UUID: Data]
    public var isSample: Bool { store == nil }
    public var metadataUsage: MetadataUsage? { saved?.usage }
    fileprivate var saved: SegmentLayout?
    // A cache belongs only to this immutable library revision. A write constructs
    // a fresh snapshot and drops it, including when working on the sample family.
    private var lastProfile: (id: UUID, index: RecordsIndex)?

    public init(library: Library, selectedID: UUID? = nil, store: VaultStore? = nil, url: URL? = nil,
                revision: UUID? = nil, demoData: [UUID: Data] = [:], previousIndex: RecordsIndex? = nil) {
        self.library = library
        self.family = FamilySummary(library)
        self.store = store; self.url = url; self.revision = revision; self.demoData = demoData
        self.selected = library.active.first { $0.id == selectedID } ?? library.active[0]
        self.index = RecordsIndex(library, person: selected, previous: previousIndex)
    }
    public func replacing(_ library: Library, selecting: UUID? = nil, adding: [UUID: Data] = [:]) async throws -> LoadedLibrary {
        try Task.checkCancellation()
        try library.validate()
        var layout = saved
        // A caller may have constructed LoadedLibrary directly around an existing store.
        // Never create a new layout against an unknown or out-of-date inventory.
        if let store, layout == nil {
            let snapshot = try await SegmentCodec.read(store)
            guard snapshot.revision == revision else { throw VaultError.conflict }
            layout = snapshot.layout
        }
        let previousFiles = layout?.originals ?? SegmentOriginal.inventory(self.library)
        let originals = SegmentOriginal.inventory(library)
        var newFiles = 0
        for (id, file) in originals {
            if let old = previousFiles[id] {
                guard old == file else { throw LibraryError.missing }
            } else {
                guard let blob = adding[id], file.size == blob.count,
                      Document.hash(blob) == file.digest else { throw LibraryError.missing }
                newFiles += 1
            }
        }
        guard newFiles == adding.count else { throw LibraryError.missing }
        var blobs = demoData
        var revision = revision
        if let store {
            guard let currentRevision = revision, let previous = layout else { throw VaultError.conflict }
            let update = try await SegmentCodec.prepare(library, previous: previous, originals: originals, adding: adding)
            revision = try await store.commit(update.manifest, adding: update.adding, removing: update.removing,
                                              expectedRevision: currentRevision)
            layout = update.layout
        } else {
            blobs.merge(adding) { _, new in new }
            for id in previousFiles.keys where originals[id] == nil { blobs.removeValue(forKey: id) }
        }
        var result = LoadedLibrary(library: library, selectedID: selecting ?? selected.id, store: store,
                                   url: url, revision: revision, demoData: blobs, previousIndex: index)
        result.saved = layout
        return result
    }
    public func selecting(_ id: UUID) async -> LoadedLibrary {
        guard id != selected.id else { return self }
        let active = library.active
        let person = active.first { $0.id == id } ?? active[0]
        guard person.id != selected.id else { return self }
        var result = self
        result.selected = person
        if let cached = lastProfile, cached.id == person.id {
            result.index = cached.index
            // UI tasks carry this identity to detect an intervening profile switch.
            result.index.id = UUID()
        } else {
            result.index = RecordsIndex(library, person: person)
        }
        result.lastProfile = (selected.id, index)
        return result
    }
    /// Freeze the exact selection that the export sheet will present before a file is chosen.
    public func backupPlan(_ scope: LibraryBackup.Scope = .all) async throws -> LibraryBackup {
        guard let store, let revision, let saved else {
            throw LibraryError.invalid("Open a saved library before exporting.")
        }
        return try LibraryBackup(self, scope: scope, store: store, revision: revision, inventory: saved.originals)
    }
    public func original(_ doc: Document) async throws -> Data {
        if let saved, saved.originals[doc.id] != SegmentOriginal(doc) { throw LibraryError.missing }
        let content: Data
        if let store { content = try await store.attachment(doc.id) }
        else if let bytes = demoData[doc.id] { content = bytes }
        else { throw LibraryError.missing }
        guard content.count == doc.size, Document.hash(content) == doc.digest else { throw LibraryError.missing }
        return content
    }
}

/// The active marker contains only a filename. Restores always create a sibling library.
public struct Repository: Sendable {
    public let directory: URL
    public init(directory: URL? = nil) {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        self.directory = directory ?? folder.appendingPathComponent("Mendgrove/Libraries", isDirectory: true)
    }
    private var marker: URL { directory.appendingPathComponent("Current") }
    public func locations() throws -> [LibraryLocation] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: directory.path) else { return [] }
        let keys: Set<URLResourceKey> = [.creationDateKey, .fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey,
                                         .isAliasFileKey, .linkCountKey]
        let files = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])
        return try files.compactMap { url in
            guard url.pathExtension == "mendgrove" else { return nil }
            let attributes = try url.resourceValues(forKeys: keys)
            guard attributes.isRegularFile == true, attributes.isSymbolicLink != true,
                  attributes.isAliasFile != true, attributes.linkCount == 1 else { return nil }
            return LibraryLocation(url: url, created: attributes.creationDate ?? .distantPast, bytes: attributes.fileSize ?? 0)
        }.sorted { $0.created > $1.created }
    }
    public func current() throws -> URL? {
        try current(in: locations())
    }
    /// The storage page can resolve the current file from the same directory scan.
    public func listing(includeCurrent: Bool) async throws -> (files: [LibraryLocation], current: URL?) {
        let files = try locations()
        return (files, includeCurrent ? try? current(in: files) : nil)
    }
    private func current(in files: [LibraryLocation]) throws -> URL? {
        guard FileManager.default.fileExists(atPath: marker.path) else { return files.first?.url }
        let metadata = try marker.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey, .linkCountKey])
        guard metadata.isRegularFile == true, metadata.isSymbolicLink != true,
              metadata.linkCount == 1, (metadata.fileSize ?? .max) <= 1024 else { throw LibraryError.corrupt }
        let name = try String(contentsOf: marker, encoding: .utf8)
        guard let selected = files.first(where: { $0.id == name }) else {
            throw LibraryError.invalid("The last library is missing. Choose another local library or restore a backup.")
        }
        return selected.url
    }
    private func destination(_ title: String) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let name = "\(title) \(Day.key(.now)) \(UUID().uuidString.prefix(6)).mendgrove"
        return directory.appendingPathComponent(name)
    }
    public func open(_ url: URL, selectedID: UUID? = nil) async throws -> LoadedLibrary {
        let store = try await VaultStore.open(at: url)
        do {
            let snapshot = try await SegmentCodec.read(store)
            var state = LoadedLibrary(library: snapshot.library, selectedID: selectedID, store: store,
                                      url: url, revision: snapshot.revision)
            state.saved = snapshot.layout
            let local = directory.appendingPathComponent(url.lastPathComponent)
            if let path = try? VaultFiles.path(of: local), path == (try VaultFiles.path(of: url)) {
                try url.lastPathComponent.write(to: marker, atomically: true, encoding: .utf8)
            }
            return state
        } catch { await store.close(); throw error }
    }
    public func create(_ first: Person) async throws -> LoadedLibrary {
        let target = try destination("Family")
        let library = Library(people: [first])
        try library.validate()
        let directory = SegmentDirectory(schema: library.version, people: library.people, blocks: [])
        let store = try await VaultStore.create(at: target, data: try directory.encode())
        await store.close()
        return try await open(target)
    }
    public static func read(_ store: VaultStore) async throws -> Library {
        try await SegmentCodec.read(store).library
    }
    public static func preview(source: URL, password: String) async throws -> (Library, VaultStore) {
        let snapshot = try await verifiedSnapshot(source: source, password: password)
        return (snapshot.library, snapshot.store)
    }
    public static func overview(source: URL, password: String) async throws -> (BackupOverview, VaultStore) {
        let snapshot = try await verifiedSnapshot(source: source, password: password)
        return (snapshot.overview, snapshot.store)
    }
    public static func check(_ store: VaultStore) async throws -> BackupOverview {
        try await checkedContents(store).overview
    }
    private static func checkedContents(_ store: VaultStore) async throws -> (library: Library, overview: BackupOverview) {
        let snapshot = try await SegmentCodec.read(store)
        try await store.verify(expectedRevision: snapshot.revision, originals: snapshot.layout.originals)
        return (snapshot.library, BackupOverview(people: snapshot.library.people, recordCount: snapshot.library.records.count,
                                                 originalCount: snapshot.layout.originals.count))
    }
    private static func verifiedSnapshot(source: URL, password: String) async throws
        -> (library: Library, overview: BackupOverview, store: VaultStore) {
        let store = try await VaultStore.open(at: source, password: password, readOnly: true)
        do {
            let contents = try await checkedContents(store)
            return (contents.library, contents.overview, store)
        } catch { await store.close(); throw error }
    }
    public func restore(verified: VaultStore) async throws -> LoadedLibrary {
        // Also check the logical format when a caller supplies a store without first
        // calling preview. Do not publish a malformed sibling in the local chooser.
        let snapshot = try await SegmentCodec.read(verified)
        let target = try destination("Restored")
        try await verified.backup(to: target, password: "", expectedRevision: snapshot.revision,
                                  originals: snapshot.layout.originals)
        return try await open(target)
    }
}
