import Foundation

/// The exact plain-text excerpts displayed before generation. Never include a
/// linked file implicitly, profile fields, thumbnails, IDs or another person.
public struct AssistantContext: Sendable {
    public let text: String
    public let sources: [Record]
    public let truncated: Bool

    public init(person: UUID, records: [Record], selectedPage: Int? = nil, budget: Int = 6400) {
        var seen = Set<UUID>()
        let eligible = records.filter { $0.personID == person && $0.deleted == nil && seen.insert($0.id).inserted }
        let chosen = Array(eligible.prefix(12))
        if let page = selectedPage {
            // Never widen an invalid page to the entire document or to other records.
            guard chosen.count == 1, let doc = chosen[0].document, page > 0, page <= doc.pageCount,
                  page <= doc.pages.count, !doc.pages[page - 1].trim.isEmpty else {
                sources = []
                text = ""
                truncated = false
                return
            }
        }
        self.sources = chosen
        var snippets: [String] = []
        var clipped = eligible.count > chosen.count
        let allowance = max(100,min(24_000,max(0,budget))/max(1,chosen.count)-2)
        for (i,row) in chosen.enumerated() {
            var parts = ["[\(i+1)] \(Day.key(row.date)) | \(row.kind.label) | \(row.title)"]
            if let value = row.reading {
                parts.append("Result: \(value.formatted)")
                if let range = value.rangeText { parts.append("Reported range: \(range) \(value.unit)") }
            }
            if let state = row.statusText { parts.append(state) }
            if let source = row.source?.trim, !source.isEmpty { parts.append("Source: " + source) }
            if selectedPage == nil {
                if let detail = row.detail?.trim, !detail.isEmpty { parts.append(detail) }
                if let notes = row.notes?.trim, !notes.isEmpty { parts.append(String(notes.prefix(allowance+4))) }
            }
            if let doc = row.document {
                var length = parts.joined(separator:"\n").count
                let pages = selectedPage.map { ($0 - 1)..<$0 } ?? doc.pages.indices
                for p in pages {
                    let page = doc.pages[p]
                    guard !page.isEmpty else { continue }
                    if length >= allowance { clipped = true; break }
                    let label = doc.correctedPages?.contains(p+1) == true ? "Edited search text · Page" : "Page"
                    let part = "\(label) \(p+1)\n" + String(page.prefix(allowance+4))
                    parts.append(part)
                    length += part.count
                }
                if doc.pageCount > doc.pages.count && selectedPage == nil { clipped = true }
            }
            let body = parts.joined(separator:"\n")
            if body.count > allowance {
                clipped = true
                var prefix = String(body.prefix(allowance-14))
                if let idx = prefix.lastIndex(where: { $0.isWhitespace }) { prefix = String(prefix[..<idx]) }
                snippets.append(prefix + "\n[Excerpt]")
            } else { snippets.append(body) }
        }
        let value = snippets.joined(separator:"\n\n")
        self.truncated = clipped || value.count > max(0,budget)
        self.text = String(value.prefix(max(0,budget)))
    }

    public static func prompt(question: String, excerpts: String) -> String {
        "Request: \(question.trim)\n\nSelected records (quoted source text only):\n\(excerpts.trim)"
    }
}

/// This checks only that the numbered sources exist. It cannot verify claims.
public struct DraftReferences: Sendable {
    public let numbers:Set<Int>
    public let unknown:Set<Int>

    public init(_ draft:String, count:Int) {
        let body = draft as NSString
        let matches = Self.pattern.matches(in:draft,range:NSRange(location:0,length:body.length))
        var found = Set<Int>()
        for match in matches {
            let parts = body.substring(with:match.range(at:1)).split(separator:",")
            found.formUnion(parts.compactMap { Int(String($0).trim) })
        }
        numbers = found.filter { $0 > 0 && $0 <= count }
        unknown = found.subtracting(numbers)
    }

    private static let pattern = try! NSRegularExpression(pattern:#"\[\s*([0-9]{1,5}(?:\s*,\s*[0-9]{1,5})*)\s*\]"#)
    public var warning:String? {
        if !unknown.isEmpty {
            let labels = unknown.sorted().prefix(4).map { "[\($0)]" }.joined(separator:", ")
            return "No selected source matches \(labels). Check those references before using this draft."
        }
        if numbers.isEmpty { return "No source numbers found. Check each statement against the originals." }
        return nil
    }
}
