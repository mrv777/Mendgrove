import Foundation
import Compression
import CryptoKit
import Darwin

public enum LibraryCodec {
    // LND1, little-endian uncompressed length, SHA-256, LZFSE-compressed UTF-8 JSON.
    static let limit = 384 * 1_024 * 1_024
    static let header = Data("LND1".utf8)
    public static func encode(_ library: Library) throws -> Data {
        try library.validate()
        let plain = try JSONEncoder().encode(library)
        guard plain.count <= limit else { throw LibraryError.tooLarge }
        var result = header
        var length = UInt32(plain.count).littleEndian
        withUnsafeBytes(of: &length) { result.append(contentsOf: $0) }
        result.append(contentsOf: SHA256.hash(data: plain))
        result.append(try (plain as NSData).compressed(using: .lzfse) as Data)
        return result
    }
    public static func decode(_ data: Data) throws -> Library {
        guard data.count > 40, data.prefix(4) == header else { throw LibraryError.unsupported }
        let count = Int(UInt32(littleEndian: data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self) }))
        guard count > 0, count <= limit else { throw LibraryError.corrupt }
        var plain = Data(count: count + 1)
        let decoded = plain.withUnsafeMutableBytes { dest in data.withUnsafeBytes { src in
            compression_decode_buffer(dest.bindMemory(to: UInt8.self).baseAddress!, count + 1,
                                      src.bindMemory(to: UInt8.self).baseAddress! + 40, data.count - 40, nil, COMPRESSION_LZFSE)
        }}
        guard decoded == count else { throw LibraryError.corrupt }
        plain.count = count
        guard data.dropFirst(8).prefix(32).elementsEqual(SHA256.hash(data: plain)),
              let library = try? JSONDecoder().decode(Library.self, from: plain) else { throw LibraryError.corrupt }
        try library.validate()
        return library
    }
}

public struct Series: Identifiable, Sendable {
    public let id: MetricKey
    public let rows: [Record] // newest first
    fileprivate var linkedLabel: String?
    public var latest: Record { rows[0] }
    public var title: String { latest.title }
    public var displaySource: String { latest.measurementSource(linkedLabel:linkedLabel) }
    public var precise: [Record] { rows.filter { $0.reading?.qualifier == "" } }
    public init(id: MetricKey, rows: [Record]) { self.id = id; self.rows = rows }

    /// Fold search terms independently so "watch heart" and "heart watch"
    /// produce the same list. Units in the chart identity remain case-sensitive.
    public static func matching(_ series:[Series],query:String,excluding:MetricKey? = nil,unit:String? = nil) -> [Series] {
        let terms = query.keyForm.split(whereSeparator: \.isWhitespace).map(String.init)
        if terms.isEmpty, excluding == nil, unit == nil { return series }
        return series.filter { item in
            guard item.id != excluding, unit == nil || item.id.unit == unit else { return false }
            if terms.isEmpty { return true }
            let text = item.id.title + " " + item.id.unit.keyForm + " " + item.displaySource.keyForm
            return terms.allSatisfy { text.contains($0) }
        }
    }
}

public struct Trend: Sendable {
    public let points: [Record] // oldest first
    public let min: Double?
    public let max: Double?
    public let mean: Double?
    public let change: Double?
    public let lower: Double?
    public let upper: Double?
    public let excluded: Int
    public let withLimits: Int
    public let outside: Int
    public var domain: ClosedRange<Double> {
        let limits = [min,max,lower,upper].compactMap { $0 }
        guard let bottom = limits.min(), let top = limits.max(), bottom.isFinite, top.isFinite else { return -1...1 }
        let distance = top-bottom
        let pad = distance == 0 ? (bottom == 0 ? 1 : abs(bottom)*0.075) : distance*0.16
        let start = bottom-pad, end = top+pad
        return start.isFinite && end.isFinite && start < end ? start...end : -1...1
    }
    public init(rows: [Record]) {
        let valid = rows.filter { $0.reading?.qualifier == "" && $0.reading?.value.isFinite == true }.sorted {
            $0.date == $1.date ? $0.updated < $1.updated : $0.date < $1.date
        }
        points = valid
        var count = 0, flags = 0
        for row in valid {
            guard let reading = row.reading, reading.low != nil || reading.high != nil else { continue }
            count += 1
            if reading.status.flagged { flags += 1 }
        }
        withLimits = count
        outside = flags
        excluded = rows.count - valid.count
        let values = valid.compactMap { $0.reading?.value }
        min = values.min(); max = values.max()
        if let first = values.first, let last = values.last, values.count > 1 {
            let diff = last - first
            // Edited timestamps determine display order only. Every exact
            // observation at each endpoint must agree before claiming change.
            let start = valid[0].date, end = valid[valid.count-1].date
            let tiedStart = valid.prefix { $0.date == start }.contains { $0.reading?.value != first }
            let tiedEnd = valid.reversed().prefix { $0.date == end }.contains { $0.reading?.value != last }
            change = diff.isFinite && !tiedStart && !tiedEnd ? diff : nil
        } else { change = nil }
        var total = 0.0, correction = 0.0
        for x in values {
            let next = total + x
            correction += abs(total) >= abs(x) ? (total-next)+x : (x-next)+total
            total = next
        }
        let average = (total+correction) / Double(Swift.max(1,values.count))
        mean = average.isFinite && !values.isEmpty ? average : nil
        if let first = valid.first?.reading,
           valid.allSatisfy({ $0.reading?.low == first.low && $0.reading?.high == first.high &&
                             $0.reading?.lowerExclusive == first.lowerExclusive && $0.reading?.upperExclusive == first.upperExclusive }) {
            lower = first.low; upper = first.high
        } else { lower = nil; upper = nil }
    }
    /// Keep actual time-ordered extrema in each bucket. Arithmetic uses the full series.
    public func sampled(maxCount: Int) -> [Record] {
        guard maxCount >= 4, points.count > maxCount else { return points }
        let buckets = (maxCount - 2) / 2
        var result = [points[0]]
        for i in 0..<buckets {
            let start = 1 + (points.count - 2) * i / buckets
            let end = 1 + (points.count - 2) * (i + 1) / buckets
            var low = start, high = start
            for position in start..<end {
                let item = points[position].reading!.value
                if item < points[low].reading!.value { low = position }
                if item >= points[high].reading!.value { high = position }
            }
            result.append(points[Swift.min(low, high)])
            if low != high { result.append(points[Swift.max(low, high)]) }
        }
        result.append(points[points.count - 1])
        return result
    }
    public func nearest(_ date: Date) -> Record? {
        guard !points.isEmpty else { return nil }
        var lower = 0, upper = points.count - 1
        while lower < upper {
            let mid = (lower + upper) / 2
            if points[mid].date < date { lower = mid + 1 } else { upper = mid }
        }
        let candidate = points[lower]
        if lower > 0 && date.timeIntervalSince(points[lower-1].date) < candidate.date.timeIntervalSince(date) {
            return points[lower-1]
        }
        return candidate
    }
}

public struct Match: Identifiable, Sendable {
    public var id: UUID { record.id }
    public let record: Record
    public let page: Int?
    fileprivate let matchTerm: String?

    /// Build snippets for visible search hits only. Timelines and selection lists
    /// never need to copy or run locale-aware matching on an entire matched page.
    public var excerpt: String {
        guard let term = matchTerm else { return "" }
        guard let page, let doc = record.document, doc.pages.indices.contains(page-1) else { return record.summary }
        let original = doc.pages[page-1]
        var start = original.startIndex
        if let range = original.range(of:term,options:[.caseInsensitive,.diacriticInsensitive,.widthInsensitive]) {
            start = original.index(range.lowerBound,offsetBy:-35,limitedBy:original.startIndex) ?? original.startIndex
        }
        let text = String(original[start...].prefix(150)).trim.replacingOccurrences(of:"\n",with:" ")
        return (start == original.startIndex ? "" : "…") + text
    }
}

/// NSCache provides thread-safe lookups and eviction under memory pressure.
/// Compare the original page on reuse in case its transcript has been corrected.
private final class SearchPages: @unchecked Sendable {
    private final class Value {
        let original:String
        let folded:String
        init(_ text:String) { original = text; folded = text.keyForm }
    }
    private let items = NSCache<NSString,Value>()
    init() {
        items.countLimit = 20_000
        items.totalCostLimit = 32 << 20
    }
    func folded(_ text:String, id:String, page:Int) -> String {
        let key = "\(id):\(page)" as NSString
        if let value = items.object(forKey:key), value.original == text { return value.folded }
        let value = Value(text)
        items.setObject(value,forKey:key,cost:128+value.original.utf8.count+value.folded.utf8.count)
        return value.folded
    }
}

public struct RecordsIndex: Sendable {
    public internal(set) var id = UUID()
    public let records: [Record]
    public let series: [Series]
    public let pins:[MetricKey]
    public let documents: [Record]
    public let medications: [Record]
    public let upcoming: [Record]
    public let history: [Record]
    public let byKind: [Kind: [Record]]
    public let trash: [Record]
    public let byID: [UUID: Record]
    public let recent: [Record]
    private let entries: [Entry]
    private let searchPages:SearchPages
    private struct Entry: Sendable {
        let key: MetricKey?
        let text: String
    }
    private struct RawKey: Hashable {
        let title: String
        let unit: String
        let source: String
        let panel,method:String?
        let calculated:Bool
        let documentID:UUID?
    }
    public init(_ library: Library, person: Person, previous: RecordsIndex? = nil) {
        searchPages = previous?.searchPages ?? SearchPages()
        let scoped = library.records.filter { $0.personID == person.id }
        let rows = scoped.filter { $0.deleted == nil }.sorted {
            $0.date == $1.date ? $0.updated > $1.updated : $0.date > $1.date
        }
        records = rows
        byID = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
        trash = scoped.filter { $0.deleted != nil }.sorted { ($0.deleted ?? .distantPast) > ($1.deleted ?? .distantPast) }
        byKind = Dictionary(grouping: rows, by: \.kind)
        documents = byKind[.document] ?? []
        medications = byKind[.medication] ?? []
        upcoming = rows.reversed().filter { $0.kind.isPlanned && $0.isOpen }
        history = rows.filter { !($0.kind.isPlanned && $0.isOpen) }
        var lookup = [UUID: Int]()
        if let previous {
            lookup.reserveCapacity(previous.records.count)
            for (i,r) in previous.records.enumerated() { lookup[r.id] = i }
        }
        var normalized: [RawKey:MetricKey] = [:]
        var indexed = [Entry]()
        indexed.reserveCapacity(rows.count)
        var groups: [MetricKey:[Record]] = [:]
        var candidates = [Record]()
        for row in rows {
            let entry: Entry
            if let previous, let i = lookup[row.id],previous.records[i] == row {
                entry = previous.entries[i]
            } else {
                var metric: MetricKey?
                if let reading = row.reading {
                    let key = RawKey(title:row.title,unit:reading.unit,source:row.source ?? "",
                                     panel:row.lab?.panel,method:row.lab?.method,calculated:row.lab?.calculated == true,
                                     documentID:row.sourceID)
                    if let match = normalized[key] { metric = match }
                    else {
                        let canonical = MetricKey(key.title,key.unit,key.source,panel:key.panel,method:key.method,
                                                  calculated:key.calculated,documentID:key.documentID)
                        normalized[key] = canonical
                        metric = canonical
                    }
                }
                var text = row.title + " " + row.kind.label
                if let detail = row.detail { text += " " + detail }
                if let source = row.source { text += " " + source }
                if let notes = row.notes { text += " " + notes }
                if let name = row.document?.filename { text += " " + name }
                if let lab = row.lab {
                    text += " " + lab.panel + " " + (lab.printedName ?? "") + " " + (lab.referenceText ?? "")
                    if let method = lab.method { text += " " + method }
                    if lab.calculated { text += " calculated" }
                }
                if let tags = row.tags { text += " " + tags.joined(separator:" ") }
                if let point = row.reading {
                    text += " " + point.qualifier + String(point.value) + " " + point.unit
                }
                entry = Entry(key:metric,text:text.keyForm)
            }
            indexed.append(entry)
            if let key = entry.key { groups[key,default:[]].append(row) }
            if candidates.count < 5 && entry.key == nil && row.kind != .labText && !(row.kind.isPlanned && row.isOpen) {
                // Linked files, lab observations and same-day report summaries
                // are available from their parent. Keep unrelated visits visible.
                if let source = row.sourceID, let file = byID[source], (row.kind == .document || row.kind == .note || row.kind == .familyHistory),
                   Calendar.current.isDate(row.date,inSameDayAs:file.date) { continue }
                candidates.append(row)
            }
        }
        entries = indexed
        var ordered = groups.map { Series(id:$0.key,rows:$0.value) }
        // Use person-local, human-readable labels. Keep original IDs and raw
        // filenames out of charts, including when two reports share a date.
        if ordered.contains(where:{ $0.id.documentID != nil }) {
            let linked = Set(ordered.compactMap { $0.id.documentID })
            var labels = [UUID:String]()
            for document in documents.reversed() where linked.contains(document.id) {
                let suffix = linked.count > 1 ? " \(labels.count + 1)" : ""
                if let name = document.source?.trim, !name.isEmpty {
                    labels[document.id] = linked.count > 1 ? name + " · Document" + suffix : name
                } else {
                    labels[document.id] = "Linked document" + suffix
                }
            }
            for i in ordered.indices {
                if let id = ordered[i].id.documentID { ordered[i].linkedLabel = labels[id] }
            }
        }
        // Early pins lack a lab context or a document scope. Resolve each
        // missing key to one series only, without editing the stored library.
        var fallback = [MetricKey:Series]()
        let unresolved = Set(person.pins.filter { $0.documentID == nil && groups[$0] == nil })
        if !unresolved.isEmpty {
            func consider(_ value:Series,for base:MetricKey) {
                guard unresolved.contains(base) else { return }
                if let current = fallback[base] {
                    if current.latest.date > value.latest.date { return }
                    if current.latest.date == value.latest.date && current.latest.id.uuidString < value.latest.id.uuidString { return }
                }
                fallback[base] = value
            }
            for value in ordered {
                if value.id.documentID != nil { consider(value,for:value.id.beforeDocumentScope) }
                if value.id.lab != nil { consider(value,for:value.id.legacy) }
            }
        }
        // Look up each pin once instead of scanning every pin during every comparison.
        var ranks = [MetricKey: Int]()
        var resolved = [MetricKey]()
        for pin in person.pins {
            let key = fallback[pin]?.id ?? pin
            guard ranks[key] == nil else { continue }
            ranks[key] = resolved.count
            resolved.append(key)
        }
        pins = resolved
        ordered.sort { a, b in
            let ai = ranks[a.id] ?? .max, bi = ranks[b.id] ?? .max
            if ai != bi { return ai < bi }
            if a.latest.date != b.latest.date { return a.latest.date > b.latest.date }
            let name = a.title.localizedStandardCompare(b.title)
            if name != .orderedSame { return name == .orderedAscending }
            let left = a.displaySource, right = b.displaySource
            if left != right { return left < right }
            if a.id.unit != b.id.unit { return a.id.unit < b.id.unit }
            // Equal labels from distinct methods must not drift between rebuilds.
            return a.latest.id.uuidString < b.latest.id.uuidString
        }
        series = ordered
        // The top three series already have cards. Prefer the source document
        // to repeating each of its linked results in the activity list.
        let covered = Set(ordered.prefix(3).map(\.id))
        let values = ordered.lazy.filter { !covered.contains($0.id) && $0.latest.sourceID == nil }
            .map(\.latest).sorted { $0.date > $1.date }
        var visible = candidates
        visible.append(contentsOf:values.prefix(Swift.max(1,5-visible.count)))
        if visible.count < 5 {
            visible.append(contentsOf:ordered.prefix(3).map(\.latest).filter { $0.sourceID == nil }.prefix(5-visible.count))
        }
        recent = Array(visible.sorted { $0.date > $1.date }.prefix(5))
    }

    /// Promote selections without moving rows under the pointer on every click.
    /// Open plans show in due order, with recent history within easy reach.
    public func browse(kind:Kind? = nil, promoting preferred:Set<UUID> = [], limit:Int = .max) -> [Record] {
        guard limit > 0 else { return [] }
        let front = preferred.compactMap { byID[$0] }.filter { kind == nil || $0.kind == kind }
            .sorted { $0.date == $1.date ? $0.updated > $1.updated : $0.date > $1.date }
        var result = Array(front.prefix(limit))
        if result.count >= limit { return result }
        func eligible(_ row:Record) -> Bool { (kind == nil || row.kind == kind) && !preferred.contains(row.id) }
        if let kind {
            let filter = (byKind[kind] ?? []).lazy.filter(eligible)
            if kind.isPlanned {
                let open = filter.reversed().filter { $0.isOpen }
                result.append(contentsOf:open.prefix(limit-result.count))
                if result.count < limit { result.append(contentsOf:filter.filter { !$0.isOpen }.prefix(limit-result.count)) }
            } else { result.append(contentsOf:filter.prefix(limit-result.count)) }
            return result
        }
        let plans = upcoming.lazy.filter(eligible)
        result.append(contentsOf:plans.prefix(Swift.min(2,limit-result.count)))
        guard result.count < limit else { return result }
        let past = history.lazy.filter(eligible)
        result.append(contentsOf:past.prefix(Swift.min(8,limit-result.count)))
        if result.count < limit { result.append(contentsOf:plans.dropFirst(2).prefix(limit-result.count)) }
        if result.count < limit { result.append(contentsOf:past.dropFirst(8).prefix(limit-result.count)) }
        return result
    }

    // Text is already case- and accent-folded. Search UTF-8 directly without
    // invoking Foundation's locale-aware matching for every row and every term.
    private static func contains(_ text: String, _ term: String) -> Bool {
        if term.isEmpty { return true }
        return text.utf8.withContiguousStorageIfAvailable { haystack in
            guard let first = haystack.baseAddress, haystack.count >= term.utf8.count else { return false }
            return term.utf8.withContiguousStorageIfAvailable { bytes in
                guard let p = bytes.baseAddress else { return false }
                return memmem(first,haystack.count,p,bytes.count) != nil
            } ?? text.contains(term)
        } ?? text.contains(term)
    }

    public func search(_ query: String, kind: Kind? = nil, limit: Int = 100, excerpts: Bool = true, documentCategory:String? = nil) -> [Match] {
        guard limit > 0, documentCategory == nil || kind == nil || kind == .document else { return [] }
        let terms = query.keyForm.split(whereSeparator: \.isWhitespace).map(String.init)
        if terms.isEmpty {
            let rows: [Record]
            if let documentCategory {
                rows = Array(documents.lazy.filter { $0.detail == documentCategory }.prefix(limit))
            } else { rows = browse(kind:kind,limit:limit) }
            return rows.map { Match(record:$0,page:nil,matchTerm:excerpts ? "" : nil) }
        }
        var result = [Match]()
        for (offset, row) in records.enumerated() {
            guard result.count < limit, !Task.isCancelled else { break }
            if let kind, kind != row.kind { continue }
            if let documentCategory, row.kind != .document || row.detail != documentCategory { continue }
            // The common non-document path needs no temporary array of missing terms.
            let text = entries[offset].text
            if terms.allSatisfy({ Self.contains(text, $0) }) {
                result.append(Match(record: row, page: nil, matchTerm: excerpts ? "" : nil))
            } else if let document = row.document {
                let missing = terms.filter { !Self.contains(text, $0) }
                let identity = document.id.uuidString
                for (idx, page) in document.pages.enumerated() {
                    if Task.isCancelled { return result }
                    if page.isEmpty { continue }
                    let key = searchPages.folded(page,id:identity,page:idx)
                    if missing.allSatisfy({ Self.contains(key,$0) }) {
                        result.append(Match(record: row, page: idx + 1, matchTerm: excerpts ? missing[0] : nil))
                        break
                    }
                }
            }
        }
        return result
    }
}

public extension Library {
    func agenda(person id: UUID? = nil) -> [Record] {
        let included = Set(active.map(\.id))
        return records.filter { ($0.personID == id || id == nil) && included.contains($0.personID) && $0.isOpen && $0.kind.isPlanned }
            .sorted { $0.date < $1.date }
    }
}

public extension Record {
    var measurementSource:String {
        measurementSource(linkedLabel:nil)
    }
    func measurementSource(linkedLabel:String?) -> String {
        let missing = sourceID != nil ? linkedLabel ?? "Linked document" : lab == nil ? "Manual" : "Source not recorded"
        let origin = source?.trim.or(missing) ?? missing
        guard let lab else { return origin }
        var context = [String]()
        if let method = lab.method?.trim,!method.isEmpty { context.append(method) }
        if lab.calculated,lab.method?.keyForm != "calculated" { context.append("Calculated") }
        if lab.panel.keyForm != origin.keyForm { context.append(lab.panel) }
        context.append(origin)
        return context.joined(separator:" · ")
    }
}
