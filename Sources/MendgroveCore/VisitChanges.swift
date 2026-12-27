import Foundation

/// A read-only view of a single profile. No notes, document contents or source
/// links are searched to decide whether a record belongs in this review.
public struct VisitChanges: Sendable {
    public enum Boundary: Hashable, Sendable {
        case visit(UUID)
        case day(Date)
    }

    public struct Comparison: Identifiable, Sendable {
        public var id: UUID { recent.id }
        public let before: Record?
        public let recent: Record
        public let count: Int
        public var ids: [UUID] { before.map { [$0.id, recent.id] } ?? [recent.id] }
    }

    public struct Rows: Sendable {
        public let events: [Record]
        public let comparisons: [Comparison]
        public var isEmpty: Bool { events.isEmpty && comparisons.isEmpty }
    }

    /// Existing choices stay locked. A pair takes only missing slots and always
    /// succeeds or fails as a whole, even when there is one slot left.
    public struct Selection: Sendable {
        public static let limit = 800
        public let existing: Set<UUID>
        public private(set) var additions = Set<UUID>()
        public var total: Int { existing.count + additions.count }
        public init(existing: Set<UUID>) { self.existing = existing }
        public mutating func clear() { additions.removeAll() }
        public func included(_ ids: [UUID]) -> Bool { ids.allSatisfy(existing.contains) }
        public func staged(_ ids: [UUID]) -> Bool {
            !included(ids) && ids.allSatisfy { additions.contains($0) || existing.contains($0) }
        }
        @discardableResult
        public mutating func toggle(_ ids: [UUID]) -> Bool {
            let missing = Set(ids).subtracting(existing)
            guard !missing.isEmpty else { return false }
            if additions.isSuperset(of: missing) { additions.subtract(missing); return true }
            guard total + missing.subtracting(additions).count <= Self.limit else { return false }
            additions.formUnion(missing)
            return true
        }
    }

    public let visits: [Record]
    public let anchor: Record?
    public let start: Date
    public let today: Date
    public let rows: Rows
    /// Counts visible events or measurement series, not the number of records
    /// that selecting them would add.
    public let counts: [Kind: Int]

    public init(index: RecordsIndex, personID: UUID, boundary: Boundary? = nil,
                now: Date = .now, calendar: Calendar = .current) throws {
        try Task.checkCancellation()
        guard index.records.first.map({ $0.personID == personID }) != false else { throw LibraryError.stale }
        let today = calendar.startOfDay(for: now)
        guard let end = calendar.date(byAdding: .day, value: 1, to: today),
              let fallback = calendar.date(byAdding: .day, value: -89, to: today) else { throw LibraryError.corrupt }
        func occurred(_ row: Record) -> Bool {
            guard !AskRecords.isDraft(row) else { return false }
            if row.kind.isPlanned { return row.date <= now && (row.completed ?? .distantFuture) <= now }
            return row.kind != .visit || row.date <= now
        }
        let visits = ((index.byKind[.visit] ?? []) + (index.byKind[.appointment] ?? []))
            .filter(occurred).sorted { $0.date > $1.date }
        let anchor: Record?
        let start: Date
        switch boundary {
        case nil:
            anchor = visits.first
            start = anchor?.date ?? fallback
        case .visit(let id):
            guard let visit = visits.first(where: { $0.id == id }) else { throw LibraryError.stale }
            anchor = visit
            start = visit.date
        case .day(let date):
            guard date.timeIntervalSinceReferenceDate.isFinite, date < end else {
                throw LibraryError.invalid("Choose today or an earlier date.")
            }
            anchor = nil
            start = calendar.startOfDay(for: date)
        }
        func inPeriod(_ date: Date) -> Bool { anchor != nil ? date > start : date >= start }

        // The index is newest first and already excludes Trash. Search within
        // the requested interval, plus the first eligible baseline outside it.
        var events = [Record](), counts = [Kind: Int]()
        for (kind, entries) in index.byKind where kind != .measurement {
            for (i, row) in entries.enumerated() {
                if i.isMultiple(of: 512) { try Task.checkCancellation() }
                if !inPeriod(row.date) { break }
                guard row.date < end, occurred(row) else { continue }
                events.append(row)
                counts[kind, default: 0] += 1
            }
        }
        events.sort { $0.date == $1.date ? $0.updated > $1.updated : $0.date > $1.date }
        var comparisons = [Comparison]()
        for (i, series) in index.series.enumerated() {
            if i.isMultiple(of: 128) { try Task.checkCancellation() }
            let records = series.rows
            func first(where condition: (Date) -> Bool) -> Int {
                var low = 0, high = records.count
                while low < high {
                    let mid = (low + high) / 2
                    if condition(records[mid].date) { high = mid } else { low = mid + 1 }
                }
                return low
            }
            let latest = first { $0 < end }
            guard latest < records.count, inPeriod(records[latest].date) else { continue }
            let older = first { !inPeriod($0) }
            var recent:Record?, count = 0
            for j in latest..<older {
                if j & 511 == 0 { try Task.checkCancellation() }
                guard !AskRecords.isDraft(records[j]) else { continue }
                if recent == nil { recent = records[j] }
                count += 1
            }
            guard let recent else { continue }
            var baseline = older
            while baseline < records.count && AskRecords.isDraft(records[baseline]) {
                if baseline & 511 == 0 { try Task.checkCancellation() }
                baseline += 1
            }
            comparisons.append(Comparison(before:baseline < records.count ? records[baseline] : nil,
                                         recent:recent,count:count))
        }
        comparisons.sort { $0.recent.date > $1.recent.date }
        if !comparisons.isEmpty { counts[.measurement] = comparisons.count }
        self.visits = visits
        self.anchor = anchor
        self.start = start
        self.today = today
        self.rows = Rows(events: events, comparisons: comparisons)
        self.counts = counts
    }

    public func filtered(kind: Kind?, query: String, staged: Set<UUID>? = nil) throws -> Rows {
        let terms = query.keyForm.split(whereSeparator: \.isWhitespace).map(String.init)
        guard kind != nil || !terms.isEmpty || staged != nil else { return rows }
        func matches(_ row: Record) -> Bool {
            if terms.isEmpty { return true }
            let source = (row.source ?? "").trim.or(row.reading == nil ? "" : "Manual")
            let text = "\(row.title) \(row.kind.label) \(source) \(row.reading?.unit ?? "")".keyForm
            return terms.allSatisfy { text.contains($0) }
        }
        var events = [Record](), comparisons = [Comparison]()
        if kind != .measurement {
            for (i, row) in rows.events.enumerated() {
                if i.isMultiple(of: 256) { try Task.checkCancellation() }
                guard kind == nil || row.kind == kind, staged?.contains(row.id) != false, matches(row) else { continue }
                events.append(row)
            }
        }
        if kind == nil || kind == .measurement {
            for (i, pair) in rows.comparisons.enumerated() {
                if i.isMultiple(of: 256) { try Task.checkCancellation() }
                guard staged?.isDisjoint(with: pair.ids) != true, matches(pair.recent) else { continue }
                comparisons.append(pair)
            }
        }
        return Rows(events: events, comparisons: comparisons)
    }
}
