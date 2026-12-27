import Foundation

/// Built once per library snapshot. Only plans are retained as rows. Large
/// measurement imports contribute to the counts without another copy of the index.
public struct FamilySummary: Sendable {
    public struct Member: Sendable {
        public fileprivate(set) var recordCount = 0
        public fileprivate(set) var fileCount = 0
        public fileprivate(set) var upcoming: [Record] = []
        public fileprivate(set) var completed: [Record] = []
    }

    private let members: [UUID: Member]
    public let upcoming: [Record]
    public let completed: [Record]
    /// The physical inventory includes archived profiles and items in the trash.
    public let originalCount: Int
    public let originalBytes: Int

    public subscript(_ person: UUID) -> Member { members[person] ?? Member() }

    init(_ library: Library) {
        var profiles: [UUID: Member] = [:]
        for person in library.people where !person.archived { profiles[person.id] = Member() }
        var upcoming: [Record] = []
        var completed: [Record] = []
        var files = 0
        var bytes = 0
        // Health exports append many adjacent readings for the same person.
        // Count each run locally to avoid a dictionary mutation per reading.
        var owner: UUID?
        var runCount = 0
        for row in library.records {
            if row.kind == .document, let file = row.document {
                files += 1
                bytes += file.size
            }
            guard row.deleted == nil else { continue }
            if owner != row.personID {
                if let owner { profiles[owner]?.recordCount += runCount }
                owner = row.personID
                runCount = 0
            }
            runCount += 1
            if row.kind == .document { profiles[row.personID]?.fileCount += 1 }
            guard row.kind.isPlanned, profiles[row.personID] != nil else { continue }
            if row.isOpen { upcoming.append(row) }
            else { completed.append(row) }
        }
        if let owner { profiles[owner]?.recordCount += runCount }
        upcoming.sort { $0.date < $1.date }
        completed.sort { ($0.completed ?? .distantPast) > ($1.completed ?? .distantPast) }
        for row in upcoming { profiles[row.personID]?.upcoming.append(row) }
        for row in completed { profiles[row.personID]?.completed.append(row) }
        self.members = profiles
        self.upcoming = upcoming
        self.completed = completed
        self.originalCount = files
        self.originalBytes = bytes
    }
}

/// The two limits checked by the library codec. Original files are stored separately.
public struct MetadataUsage: Equatable, Sendable {
    public static let plainLimit = LibraryCodec.limit
    public static let packedLimit = VaultStore.maximumMetadataBytes
    public let plainBytes: Int
    public let packedBytes: Int
    public var fraction: Double {
        max(Double(plainBytes) / Double(Self.plainLimit), Double(packedBytes) / Double(Self.packedLimit))
    }
}
