import Foundation
import MendgroveCore
import Observation

/// A single export can have more than 100,000 linked records. Keep the ordered
/// references once, render only the current page and index values on demand.
@MainActor @Observable
final class ViewerLinks {
    struct Review: Hashable {
        let revision: UUID
        let batch: UUID
    }

    private var rows: [Record] = []
    private var revision: UUID?
    @ObservationIgnored private var index: LinkedReadings?
    private var checked: (review: Review, pending: [ScanCandidate])?

    var ready: Bool { revision != nil }
    var count: Int { rows.count }
    private(set) var hasLabResults = false

    func load(_ records: RecordsIndex, source: UUID) async {
        revision = nil
        hasLabResults = false
        index = nil
        checked = nil
        let linked = await Self.related(in: records.records, to: source)
        guard !Task.isCancelled else { return }
        rows = linked
        hasLabResults = linked.contains { LabReportIndex.includes($0,in:records) }
        page = 0
        query = ""
        appliedQuery = ""
        narrowed = nil
        revision = records.id
    }

    nonisolated private static func related(in rows: [Record], to source: UUID) async -> [Record] {
        // RecordsIndex already scopes these records to the current profile and excludes trash.
        rows.filter { $0.sourceID == source }
    }

    func review(for suggestions: [ScanCandidate]) -> Review? {
        // Scans return immutable batches with fresh IDs, including for each re-read.
        guard let revision, !rows.isEmpty, let first = suggestions.first else { return nil }
        return Review(revision: revision, batch: first.id)
    }

    /// Nil while checking. Never advertise an unchecked suggestion as a new result.
    func pending(for suggestions: [ScanCandidate]) -> [ScanCandidate]? {
        guard !suggestions.isEmpty else { return [] }
        guard ready else { return nil }
        guard let key = review(for: suggestions) else { return suggestions }
        return checked?.review == key ? checked?.pending : nil
    }

    func check(_ suggestions: [ScanCandidate]) async {
        guard let key = review(for: suggestions), checked?.review != key else { return }
        let result = await Self.match(suggestions, against: rows, index: index)
        guard !Task.isCancelled, key.revision == revision else { return }
        index = result.0
        checked = (key, result.1)
    }

    nonisolated private static func match(_ suggestions: [ScanCandidate], against rows: [Record],
                                          index: LinkedReadings?) async -> (LinkedReadings, [ScanCandidate]) {
        let saved = index ?? LinkedReadings(rows: rows)
        return (saved, saved.unlinked(suggestions))
    }

    let pageSize = 20
    private(set) var page = 0
    var query = ""
    private var appliedQuery = ""
    private var narrowed: [Record]?
    private var matches: [Record] { narrowed ?? rows }
    var filtering: Bool { appliedQuery != query.trim }
    var total: Int { matches.count }
    var pageCount: Int { (total + pageSize - 1) / pageSize }
    var visible: ArraySlice<Record> {
        let start = min(page * pageSize, total)
        return matches[start..<min(start + pageSize, total)]
    }

    func move(to newPage: Int) {
        page = max(0, min(pageCount - 1, newPage))
    }

    func filter() async {
        let text = query.trim
        guard text != appliedQuery else { return }
        let revision = revision
        var result: [Record]?
        if !text.isEmpty {
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            result = await Self.filter(rows, by: text.keyForm)
        }
        guard !Task.isCancelled, revision == self.revision, query.trim == text else { return }
        page = 0
        narrowed = result
        appliedQuery = text
    }

    nonisolated private static func filter(_ rows: [Record], by query: String) async -> [Record] {
        var result: [Record] = []
        for (offset, row) in rows.enumerated() {
            if offset.isMultiple(of: 1024), Task.isCancelled { return [] }
            if row.title.keyForm.contains(query) || row.reading?.unit.keyForm.contains(query) == true {
                result.append(row)
            }
        }
        return result
    }
}
