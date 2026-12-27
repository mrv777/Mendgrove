import Foundation

/// In-memory search over an explicitly supplied scope. No file lookups, linked
/// document traversal, persistent index, network calls or model downloads.
public enum PassageSearch {
    public static func find(_ question: String, in records: [Record], person: UUID,
                            summary: Bool = false, limit: Int = 8, semantic: Bool = false) async throws -> [AskSource] {
        try Task.checkCancellation()
        guard limit > 0, !records.isEmpty else { return [] }
        let query = PassageQuery(question, summary: summary)
        guard summary || query.hasTerms else { return [] }
        var engine = Engine(query: query, limit: min(limit, 64))
        try engine.collect(records, person: person)
        try Task.checkCancellation()
        if semantic && query.hasTerms { try await engine.pool.refine(question) }
        let sources = engine.pool.select()
        try Task.checkCancellation()
        return sources
    }

    private struct Series: Hashable {
        let title, unit, source: String
    }

    private struct Engine {
        typealias Hit = PassageQuery.Hit
        let query: PassageQuery
        var pool: Pool
        private var cache: [String: Hit] = [:]
        private var draftTags = [String: Bool]()

        init(query: PassageQuery, limit: Int) {
            self.query = query
            pool = Pool(query: query, limit: limit)
        }

        mutating func collect(_ records: [Record], person: UUID) throws {
            // Keep just one representative per repetitive, unannotated sensor
            // series. Format only the retained values, never 100,000 readings.
            var representative = [Series: Int]()
            for (index,row) in records.enumerated() {
                if index.isMultiple(of: 128) { try Task.checkCancellation() }
                guard row.personID == person, row.deleted == nil, !isDraft(row) else { continue }
                if row.kind == .measurement, let reading = row.reading, row.lab == nil,
                   row.detail?.isEmpty != false, Self.isProvenance(row.notes) {
                    let key = Series(title: row.title, unit: reading.unit, source: row.source ?? "")
                    if let other = representative[key] {
                        if query.prefersEarlier ? row.date < records[other].date : row.date > records[other].date {
                            representative[key] = index
                        }
                        continue
                    }
                    if representative.count < 2048 {
                        representative[key] = index
                        continue
                    }
                }
                try consider(row)
            }
            for index in representative.values.sorted() {
                try Task.checkCancellation()
                try consider(records[index])
            }
        }

        private static func isProvenance(_ notes: String?) -> Bool {
            guard let notes, !notes.isEmpty else { return true }
            guard notes.utf8.count <= 96, notes.hasPrefix("Imported from ") else { return false }
            return provenance.contains(notes)
        }

        private static let provenance = Set([
            "Apple Health","CSV","TSV","FIT","TCX","Garmin Connect","Garmin Connect CSV","Fitbit","Fitbit CSV",
            "Oura CSV","WHOOP CSV","Blood pressure CSV","C-CDA","FHIR"
        ].map { "Imported from " + $0 })

        private mutating func isDraft(_ row: Record) -> Bool {
            for tag in row.tags ?? [] {
                if let result = draftTags[tag] {
                    if result { return true }
                    continue
                }
                let key = tag.keyForm.filter { $0.isLetter || $0.isNumber }
                let result = key == "aidraft" || key == "assistantdraft"
                if draftTags.count < 64 { draftTags[tag] = result }
                if result { return true }
            }
            return row.kind == .note && row.title.hasPrefix("Assistant draft · ")
        }

        private mutating func hit(_ text: String) -> Hit {
            if text.isEmpty { return Hit() }
            if let hit = cache[text] { return hit }
            let hit = query.hit(text)
            if cache.count < 512 && text.utf8.count <= 220 { cache[text] = hit }
            return hit
        }

        private mutating func consider(_ row: Record) throws {
            let title = String(row.title.prefix(200)).trim
            let kind = row.kind.label
            let source = String((row.source ?? "").prefix(128)).trim
            let titleHint = hit([title,kind,source].joined(separator: " "))
            if let document = row.document {
                var context = query.contextOnly(titleHint)
                if let first = document.pages.first {
                    context |= query.contextOnly(query.hit(String(first.prefix(360))))
                }
                for (offset,page) in document.pages.enumerated() {
                    try Task.checkCancellation()
                    if !page.isEmpty {
                        try scan(page, row: row, page: offset + 1, title: titleHint, context: context)
                    }
                }
                if let notes = row.notes, !notes.trim.isEmpty {
                    try scan(notes, row: row, page: nil, title: titleHint)
                }
                return
            }

            var label = title
            if let state = row.statusText { label += " · " + state }
            var details = [String]()
            if let lab = row.lab {
                if lab.panel != title { details.append(lab.panel) }
                if let printed = lab.printedName, printed != title { details.append(printed) }
            }
            if let reading = row.reading {
                details.append(reading.formatted)
                if let range = reading.rangeText { details.append("Reported range " + range + " " + reading.unit) }
            }
            if let detail = row.detail, !detail.trim.isEmpty { details.append(detail) }
            if let value = row.lab?.referenceText, !value.isEmpty { details.append("Reference " + value) }
            if !source.isEmpty, hit(source).all != 0 { details.append(source) }
            if let notes = row.notes, !Self.isProvenance(notes), !notes.trim.isEmpty { details.append(notes) }
            let content = details.joined(separator: "\n")
            if content.utf8.count + label.utf8.count < PassageText.limit, !content.contains(where: \.isNewline) {
                let body = content.isEmpty ? label : label + "\n" + content
                guard !body.isEmpty, let score = query.score(body: hit(body), heading: Hit(), title: titleHint, context: 0) else { return }
                pool.offer(row: row, page: nil, section: 0, excerpt: body, score: score + (row.reading == nil ? 2 : 0))
            } else {
                let body = label + "\n" + content
                try scan(body, row: row, page: nil, title: titleHint)
            }
        }

        private mutating func scan(_ text: String, row: Record, page: Int?, title: Hit,
                                   context: PassageQuery.Mask = 0) throws {
            var scanner = PassageText(summary: query.summary)
            try scanner.scan(text) { part in
                let body = hit(part.body)
                let heading = hit(part.heading)
                guard let score = query.score(body: body, heading: heading, title: title, context: context) else { return }
                pool.offer(row: row, page: page, section: part.section,
                           excerpt: part.excerpt, score: score + part.quality)
            }
        }
    }

    private struct Candidate {
        struct Section: Hashable {
            let record: UUID
            let page: Int?
            let ordinal: Int
        }
        let section: Section
        let date: Date
        let order: Int
        let source: AskSource
        var score: Double
    }

    /// Retain a bounded reservoir. Preserve different records and sections at
    /// each compaction so a very long first page cannot fill every slot.
    private struct Pool {
        let query: PassageQuery
        let limit: Int
        private var candidates: [String: Candidate] = [:]
        private var ordinal = 0
        private var capacity: Int { max(96, limit * 12) }

        init(query: PassageQuery, limit: Int) {
            self.query = query
            self.limit = limit
        }

        mutating func offer(row: Record, page: Int?, section: Int, excerpt: String, score: Int) {
            let normalized = excerpt.keyForm
            guard let adjustment = query.adjustment(normalized, kind: row.kind) else { return }
            let key = normalized.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard !key.isEmpty else { return }
            let part = Candidate.Section(record: row.id, page: page, ordinal: section)
            let source = AskSource(recordID: row.id, page: page, excerpt: excerpt)
            let item = Candidate(section: part, date: row.date, order: ordinal, source: source, score: Double(score + adjustment))
            ordinal += 1
            if let old = candidates[key], !preferred(item, old) { return }
            candidates[key] = item
            if candidates.count >= capacity * 2 { compact() }
        }

        private func preferred(_ a: Candidate, _ b: Candidate) -> Bool {
            if a.score != b.score { return a.score > b.score }
            if a.date != b.date { return query.prefersEarlier ? a.date < b.date : a.date > b.date }
            return a.order < b.order
        }

        private mutating func compact() {
            let ordered = candidates.sorted { preferred($0.value, $1.value) }
            candidates.removeAll(keepingCapacity: true)
            var sections = Set<Candidate.Section>(), records = Set<UUID>()
            for (key,item) in ordered where records.insert(item.section.record).inserted {
                candidates[key] = item
                if candidates.count >= capacity / 3 { break }
            }
            for (key,item) in ordered where sections.insert(item.section).inserted {
                candidates[key] = item
                if candidates.count >= 2 * capacity / 3 { break }
            }
            for (key,item) in ordered {
                candidates[key] = item
                if candidates.count == capacity { return }
            }
        }

        mutating func refine(_ question: String) async throws {
            let best = candidates.sorted { preferred($0.value, $1.value) }.prefix(12)
            guard best.count > 1, Set(best.map(\.value.score)).count < best.count else { return }
            let adjustments = try await PassageModel.shared.bonuses(question: question, excerpts: best.map(\.value.source.excerpt))
            for (item, adjustment) in zip(best, adjustments) { candidates[item.key]?.score += adjustment }
        }

        func select() -> [AskSource] {
            var sorted = candidates.values.sorted(by: preferred)
            if !query.summary, let top = sorted.first, top.score > 20 {
                sorted.removeAll { $0.score < 0.46 * top.score }
            }
            var sections = [Candidate.Section: Int]()
            var records = [UUID: Int]()
            var sources = [AskSource]()
            while sources.count < limit && !sorted.isEmpty {
                var choice = 0, best = -Double.infinity
                for (index, item) in sorted.enumerated() {
                    let docCount = Double(records[item.section.record, default: 0])
                    let sectionCount = Double(sections[item.section, default: 0])
                    var score = item.score
                    if docCount > 0 { score -= query.summary ? 13 + 2 * docCount : 1.5 * docCount }
                    if sectionCount > 0 { score -= query.summary ? 12 + 3 * sectionCount : 3 * sectionCount }
                    if score > best { best = score; choice = index }
                }
                let picked = sorted.remove(at: choice)
                records[picked.section.record, default: 0] += 1
                sections[picked.section, default: 0] += 1
                sources.append(picked.source)
            }
            return sources
        }
    }
}
