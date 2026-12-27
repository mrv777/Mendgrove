import Foundation

/// Index for one source file. Pass the rows linked to that file only.
/// Build once, off the main actor, when the file has readings to review.
public struct LinkedReadings: Sendable {
    private struct Key: Hashable, Sendable {
        let title: String
        let value: Double
        let unit: String
        let qualifier: String
        var page: Int?

        init(_ title: String, _ value: Double, _ unit: String, _ qualifier: String, _ page: Int?) {
            self.title = title.keyForm
            self.value = value
            // Units are case-sensitive. Never convert between units when identifying a reading.
            self.unit = unit.trim
            let relation = qualifier.trim
            self.qualifier = ImportField.qualifier(relation) ?? relation
            self.page = page
        }
    }

    private var saved: Set<Key> = []

    public init(rows: [Record]) {
        for row in rows {
            guard row.kind == .measurement, row.deleted == nil, let reading = row.reading,
                  reading.value.isFinite else { continue }
            saved.insert(Key(row.title, reading.value, reading.unit, reading.qualifier, row.sourcePage))
        }
    }

    public func contains(_ candidate: ScanCandidate) -> Bool {
        guard !saved.isEmpty else { return false }
        var key = Key(candidate.title, candidate.value, candidate.unit, candidate.qualifier, candidate.page)
        if saved.contains(key) { return true }
        // Older links can identify a file without specifying its page.
        key.page = nil
        return saved.contains(key)
    }

    public func unlinked(_ candidates: [ScanCandidate]) -> [ScanCandidate] {
        saved.isEmpty ? candidates : candidates.filter { !contains($0) }
    }
}
