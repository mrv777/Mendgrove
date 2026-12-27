import Foundation

/// The displayed scope and the records to write are captured together. A changed
/// source revision invalidates the plan before the destination can be published.
public struct LibraryBackup: Sendable {
    public enum Scope: Hashable, Sendable {
        case all
        case selected(Set<UUID>, includeDeleted: Bool)

        public var includesDeleted: Bool {
            switch self {
            case .all: return true
            case .selected(_, let includeDeleted): return includeDeleted
            }
        }
    }

    public let scope: Scope
    public let revision: UUID
    public let people: [Person]
    public let recordCount: Int
    public let originalCount: Int
    public let originalBytes: Int
    public let detachedLinks: Int
    public let activatedName: String?
    private let store: VaultStore
    private let selection: Library?
    private let originals: [UUID: SegmentOriginal]

    init(_ source: LoadedLibrary, scope: Scope, store: VaultStore, revision: UUID,
         inventory: [UUID: SegmentOriginal]) throws {
        try Task.checkCancellation()
        self.scope = scope
        self.revision = revision
        self.store = store
        guard case .selected(let ids, let includeDeleted) = scope else {
            people = source.library.people
            recordCount = source.library.records.count
            originalCount = source.family.originalCount
            originalBytes = source.family.originalBytes
            activatedName = nil
            detachedLinks = 0
            selection = nil
            originals = inventory
            return
        }

        guard !ids.isEmpty else { throw LibraryError.invalid("Choose at least one profile.") }
        var profiles = source.library.people.filter { ids.contains($0.id) }
        guard profiles.count == ids.count else { throw LibraryError.stale }
        // A restorable library needs an active profile. Never add an unrelated person.
        if profiles.allSatisfy(\.archived) {
            profiles[0].archived = false
            activatedName = profiles[0].name
        } else { activatedName = nil }

        var records: [Record] = []
        var targets: [UUID: (owner: UUID, kind: Kind)] = [:]
        var files: [UUID: SegmentOriginal] = [:]
        var size = 0
        // Pin labels can contain a source name. Drop orphaned pins in a filtered copy.
        var pins = RetainedMeasurementPins(profiles)
        for row in source.library.records {
            try Task.checkCancellation()
            guard ids.contains(row.personID), includeDeleted || row.deleted == nil else { continue }
            records.append(row)
            if row.kind.isPlanned || row.kind == .document { targets[row.id] = (row.personID, row.kind) }
            if let file = row.document {
                let original = SegmentOriginal(file)
                guard inventory[file.id] == original, files.updateValue(original, forKey: file.id) == nil else {
                    throw LibraryError.missing
                }
                size += file.size
            }
        }
        var detached = 0
        for i in records.indices {
            if i & 511 == 0 { try Task.checkCancellation() }
            var previous: MetricKey?
            if let file = records[i].sourceID,
               targets[file]?.owner != records[i].personID || targets[file]?.kind != .document {
                previous = records[i].metric
                records[i].sourceID = nil
                records[i].sourcePage = nil
                detached += 1
            }
            if let next = records[i].nextID,
               next == records[i].id || !records[i].kind.isPlanned ||
                targets[next]?.owner != records[i].personID || targets[next]?.kind != records[i].kind {
                records[i].nextID = nil
                detached += 1
            }
            // Match against the exported row after detaching excluded files.
            // Even a pin must not retain an excluded document's identifier.
            pins.keep(records[i], detachedFrom: previous)
        }
        pins.apply(to: &profiles)
        try Task.checkCancellation()
        let filtered = Library(people: profiles, records: records)
        try filtered.validate()
        selection = filtered
        people = profiles
        recordCount = records.count
        detachedLinks = detached
        originals = files
        originalCount = files.count
        originalBytes = size
    }

    /// An empty password creates a local-style unprotected file. Every selected
    /// export uses a new vault, including when all visible profiles were checked.
    public func write(to url: URL, password: String = "") async throws {
        try Task.checkCancellation()
        guard let selection else {
            try await store.backup(to: url, password: password.isEmpty ? nil : password,
                                   expectedRevision: revision, originals: originals)
            return
        }
        // Never reuse an existing block. Neighbouring rows in the same block can
        // belong to excluded people, and the source SQLite file can have free pages.
        let empty = SegmentLayout(records: [], blocks: [], originals: [:])
        let fresh = try await SegmentCodec.prepare(selection, previous: empty, originals: originals, adding: [:])
        try await store.writeSelected(to: url, password: password, metadata: fresh, expectedRevision: revision)
    }
}
