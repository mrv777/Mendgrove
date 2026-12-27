import Foundation

/// A proposed correction belongs to one immutable snapshot. Related entries move in
/// one transaction, including any in the trash, so no cross-person links are created.
public struct TransferPlan: Sendable {
    public let origin: Person
    public let record: Record
    public let source: Record?
    public let grouped: Bool
    public let entries: [Record]
    public let archivedCount: Int
    public let separatesRecurrence: Bool
    private let snapshot: Library
    private let ids: Set<UUID>
    public var detaching: Bool { record.sourceID.map { !ids.contains($0) } ?? false }

    public init(in library:Library, id:UUID, withSource:Bool) throws {
        try Task.checkCancellation()
        guard let record = library.record(id), record.deleted == nil,
              let owner = library.person(record.personID), !owner.archived else { throw LibraryError.stale }
        var document = record.document != nil ? record : library.record(record.sourceID)
        if withSource, document?.sourceID != nil {
            // Resolve a chain of attached reports without scanning the library for each ancestor.
            var originals = [UUID: Record]()
            for row in library.records where row.personID == owner.id && row.document != nil {
                originals[row.id] = row
            }
            var seen = Set<UUID>()
            while let id = document?.sourceID {
                guard seen.insert(id).inserted, let parent = originals[id] else { throw LibraryError.link }
                document = parent
            }
        }
        if record.sourceID != nil {
            guard let document, document.personID == owner.id, document.document != nil else { throw LibraryError.link }
        }
        let grouped = record.document != nil || (document != nil && withSource)
        var entries = [record]
        if grouped, let document {
            entries = [document]
            // A CT study may own reports that have their own notes.
            var children = [UUID:[Record]]()
            for (index, row) in library.records.enumerated() {
                if index.isMultiple(of: 1024) { try Task.checkCancellation() }
                if let parent = row.sourceID, row.personID == owner.id || parent == document.id {
                    children[parent, default: []].append(row)
                }
            }
            var seen:Set<UUID> = [document.id]
            var cursor = 0
            while cursor < entries.count {
                if cursor.isMultiple(of: 1024) { try Task.checkCancellation() }
                let item = entries[cursor]
                cursor += 1
                guard item.document != nil,let links = children[item.id] else { continue }
                for row in links {
                    guard row.personID == owner.id,seen.insert(row.id).inserted else { throw LibraryError.link }
                    entries.append(row)
                }
            }
        }
        let ids = Set(entries.map(\.id))
        self.origin = owner
        self.record = record
        self.source = document
        self.snapshot = library
        self.grouped = grouped
        self.entries = entries
        self.ids = ids
        self.archivedCount = entries.lazy.filter { $0.deleted != nil }.count
        self.separatesRecurrence = entries.contains { $0.nextID.map { !ids.contains($0) } == true } ||
            library.records.contains { row in row.nextID.map { ids.contains($0) && !ids.contains(row.id) } == true }
    }

    public func moving(to destination: UUID, at date:Date = .now) throws -> Library {
        guard destination != origin.id, snapshot.person(destination)?.archived == false else { throw LibraryError.stale }
        let hashes = Set(entries.compactMap { $0.document?.digest })
        var next = snapshot
        // Chart preferences belong to the person. Only reconcile them when
        // measurements leave, and never copy a pin to the destination.
        let checkPins = !origin.pins.isEmpty && entries.contains { $0.reading != nil }
        var pins = RetainedMeasurementPins(checkPins ? [origin] : [])
        for i in next.records.indices {
            if i.isMultiple(of: 1024) { try Task.checkCancellation() }
            let row = next.records[i]
            if grouped, row.personID == destination, let file = row.document, hashes.contains(file.digest) {
                if row.deleted != nil {
                    throw LibraryError.invalid("That profile has a copy in Recently deleted. Review it before moving this file.")
                }
                throw LibraryError.invalid("That profile already contains this document. Check its copy before moving any linked records.")
            }
            let moving = row.personID == origin.id && ids.contains(row.id)
            if checkPins && !moving && row.personID == origin.id { pins.keep(row, detachedFrom: nil) }
            let split = row.nextID.map { ids.contains($0) != moving } == true
            guard moving || split else { continue }
            if moving {
                next.records[i].personID = destination
                if let source = row.sourceID, !ids.contains(source) {
                    next.records[i].sourceID = nil
                    next.records[i].sourcePage = nil
                }
            }
            if split {
                // A completed parent mustn't regenerate the moved occurrence.
                next.records[i].nextID = nil
                next.records[i].recurrence = .never
            }
            next.records[i].updated = date
        }
        if checkPins { pins.apply(to: &next.people) }
        return next
    }
}
