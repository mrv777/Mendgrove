import Foundation

/// The viewer keeps this small result set across tab changes. NSString ranges
/// are in TextKit's UTF-16 coordinates, including on pages with emoji or accents.
package struct ScanSearch: Sendable {
    package struct Match: Equatable, Sendable {
        package let page: Int
        package let range: NSRange
    }

    private static let limit = 10_000
    private var hits: [Match] = []
    package private(set) var selected = 0
    package private(set) var term = ""
    package private(set) var revision: UUID?
    package var count: Int { min(hits.count, Self.limit) }
    package var limited: Bool { hits.count > count }
    package var active: Match? { hits.indices.contains(selected) ? hits[selected] : nil }
    package init() {}

    package static func find(_ term: String, in pages: [String], replacement: (Int, String)?,
                             revision: UUID, page: Int) async -> ScanSearch {
        var result = ScanSearch()
        result.term = term
        result.revision = revision
        guard !term.isEmpty else { return result }
        var numbers = Array(1..<(pages.count + 1))
        if let replacement, replacement.0 > pages.count { numbers.append(replacement.0) }
        for number in numbers {
            guard !Task.isCancelled, !result.limited else { break }
            let source = (number == replacement?.0 ? replacement?.1 ?? "" : pages[number - 1]) as NSString
            var cursor = 0
            while cursor < source.length, !result.limited, !Task.isCancelled {
                let remaining = NSRange(location: cursor, length: source.length - cursor)
                let range = source.range(of: term, options: [.caseInsensitive, .diacriticInsensitive], range: remaining)
                guard range.location != NSNotFound, range.length > 0 else { break }
                result.hits.append(Match(page: number, range: range))
                cursor = NSMaxRange(range)
            }
        }
        guard !Task.isCancelled else { return ScanSearch() }
        result.selected = result.hits.prefix(result.count).firstIndex { $0.page >= page } ?? 0
        return result
    }

    package mutating func synchronize(with page: Int) {
        if active?.page != page, let i = hits.prefix(count).firstIndex(where: { $0.page == page }) { selected = i }
    }

    @discardableResult
    package mutating func step(forward: Bool, from page: Int) -> Match? {
        guard count > 0 else { return nil }
        if active?.page == page {
            selected = (selected + count + (forward ? 1 : -1)) % count
        } else if forward {
            selected = hits.prefix(count).firstIndex(where: { $0.page > page }) ?? 0
        } else {
            selected = hits.prefix(count).lastIndex(where: { $0.page < page }) ?? (count - 1)
        }
        return active
    }

    package func highlights(on page: Int) -> [NSRange] {
        // Highlight a window around the current match. Don't restyle thousands of
        // ranges on each keystroke when a single-character search is in progress.
        let start = max(0, selected / 250 * 250 - 50)
        let end = min(count, start + 350)
        return hits[start..<end].compactMap { $0.page == page ? $0.range : nil }
    }
}
