import Foundation

/// A local reading copy. The indexed transcript remains the authoritative source.
/// Expose only text and styling flags. No attachment, URL or HTML reaches the view.
public struct MarkdownDocument: Sendable {
    public struct Span: Sendable {
        public let value: String
        public let strong, emphasis, code, struck: Bool
    }

    public struct Line: Sendable {
        public let plain: String
        /// Empty for unstyled lines, including almost all numeric table cells.
        public let spans: [Span]

        init(_ source: String) {
            // The inline parser never loads a document from a URL. Retain just
            // characters and four supported styles, never the parsed attributes.
            let options = AttributedString.MarkdownParsingOptions(
                interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .returnPartiallyParsedIfPossible)
            guard source.utf8.count <= 8192,
                  source.utf8.contains(where: { [42,95,96,91,92,126].contains($0) }),
                  let parsed = try? AttributedString(markdown: source, options: options),
                  !parsed.characters.isEmpty else {
                plain = source
                spans = []
                return
            }
            plain = String(parsed.characters)
            spans = parsed.runs.compactMap { run -> Span? in
                let value = String(parsed[run.range].characters)
                guard !value.isEmpty else { return nil }
                let intent = run.inlinePresentationIntent ?? []
                return Span(value: value, strong: intent.contains(.stronglyEmphasized),
                            emphasis: intent.contains(.emphasized), code: intent.contains(.code),
                            struck: intent.contains(.strikethrough))
            }
        }
    }

    public struct Heading: Identifiable, Sendable {
        public let id, level: Int
        public let title: Line
    }

    public struct Block: Identifiable, Sendable {
        public let id: Int
        public let kind: Kind
        public enum Kind: Sendable {
            case heading(Heading)
            case paragraph(Line)
            case list(marker: String, depth: Int, text: Line)
            case quote(title: String?, text: Line)
            case code(String)
            case rule
            case table(Table)
        }
    }

    public struct Table: Sendable {
        public enum Alignment: Sendable { case leading, center, trailing }
        public let alignments: [Alignment]
        /// Includes the header. Every row has exactly the header's column count.
        public let rows: [[Line]]
        private let lengths: [Double]

        init(alignments: [Alignment], rows: [[Line]]) {
            self.alignments = alignments
            self.rows = rows
            // Estimate useful widths once, independent of pane size and zoom.
            // Cap the influence of prose so it wraps before squeezing out numbers.
            var longest = [Double](repeating: 0, count: alignments.count)
            for row in rows {
                for (column, line) in row.enumerated() where longest[column] < 42 {
                    var length = 0.0
                    for scalar in line.plain.unicodeScalars.prefix(42) {
                        if scalar == "\n" { break }
                        length += scalar.value >= 0x2e80 ? 1.8 : 1
                    }
                    longest[column] = max(longest[column], min(42, length))
                }
            }
            lengths = longest
        }

        /// Column widths in points. Only exceed the pane when even the compact
        /// layout would otherwise leave too little space for a legible word.
        public func widths(available: Double, fontSize: Double) -> [Double] {
            let unit = fontSize * 0.55
            let minimum = lengths.map { 20 + unit * min(12, max(5, $0)) }
            let minimumWidth = minimum.reduce(0, +)
            guard available > minimumWidth else { return minimum }
            let flex = lengths.map { min(34, max(2, $0 - 6)) }
            let extra = (available - minimumWidth) / flex.reduce(0, +)
            return zip(minimum, flex).map { $0 + $1 * extra }
        }
    }

    public let blocks: [Block]
    public let headings: [Heading]

    public init(_ text: String) throws {
        try Task.checkCancellation()
        guard text.utf8.count <= 2_001_024 else { throw Limit.exceeded }
        let body = text.hasPrefix("\u{feff}") ? text.dropFirst() : text[...]
        let lines = body.split(maxSplits: 100_000, omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        guard lines.count <= 100_000 else { throw Limit.exceeded }
        var reader = Parser(lines: lines)
        try reader.read()
        blocks = reader.blocks
        headings = reader.headings
    }

    private enum Limit: Error { case exceeded }

    private struct Parser {
        let lines: [Substring]
        var blocks = [Block]()
        var headings = [Heading]()
        var pending = [String]()
        var i = 0, cells = 0

        mutating func add(_ kind: Block.Kind) {
            blocks.append(Block(id: blocks.count, kind: kind))
        }

        mutating func finishParagraph() {
            if !pending.isEmpty {
                add(.paragraph(Line(pending.joined(separator: "\n"))))
                pending.removeAll(keepingCapacity: true)
            }
        }

        mutating func heading(_ level: Int, _ title: String) {
            let item = Heading(id: blocks.count, level: level, title: Line(title))
            headings.append(item)
            add(.heading(item))
        }

        mutating func read() throws {
            while i < lines.count {
                try Task.checkCancellation()
                guard blocks.count < 50_000 else { throw Limit.exceeded }
                let source = lines[i]
                let line = source.trimmingCharacters(in: .whitespaces)
                if line.isEmpty {
                    finishParagraph()
                } else if let fence = Self.fence(line) {
                    finishParagraph()
                    let start = i + 1
                    i = start
                    while i < lines.count {
                        try Task.checkCancellation()
                        let marker = lines[i].trimmingCharacters(in: .whitespaces)
                        if marker.count >= fence.count, marker.allSatisfy({ $0 == fence.first }) { break }
                        i += 1
                    }
                    add(.code(lines[start..<i].joined(separator: "\n")))
                } else if let (level,title) = Self.atx(line) {
                    finishParagraph()
                    heading(level,title)
                } else if pending.count == 1, let first = line.first, (first == "=" || first == "-"),
                          line.allSatisfy({ $0 == first }) {
                    let title = pending.removeLast()
                    heading(first == "=" ? 1 : 2, title)
                } else if Self.isRule(line) {
                    finishParagraph()
                    add(.rule)
                } else if line.first == ">" {
                    finishParagraph()
                    try readQuote()
                    continue
                } else if let (marker,text) = Self.list(line) {
                    finishParagraph()
                    let indent = source.prefix(while: \.isWhitespace).reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
                    add(.list(marker: marker, depth: min(4, indent / 2), text: Line(text)))
                } else if line.contains("|"), i + 1 < lines.count,
                          let alignment = Self.alignment(String(lines[i+1])),
                          let header = Self.row(line), header.count == alignment.count {
                    finishParagraph()
                    try readTable(header: header, alignment: alignment)
                    continue
                } else {
                    pending.append(line)
                    if pending.count == 32 { finishParagraph() }
                }
                i += 1
            }
            finishParagraph()
        }

        static func fence(_ line: String) -> Substring? {
            guard let first = line.first, first == "~" || first == "\u{60}" else { return nil }
            let marker = line.prefix { $0 == first }
            return marker.count >= 3 ? marker : nil
        }

        static func atx(_ line: String) -> (Int, String)? {
            guard line.first == "#" else { return nil }
            let depth = line.prefix(while: { $0 == "#" }).count
            var rest = line.dropFirst(depth)
            guard depth <= 6, rest.first?.isWhitespace == true else { return nil }
            if rest.last == "#" {
                let end = rest.lastIndex(where: { $0 != "#" })
                if let end, rest[end].isWhitespace { rest = rest[..<end] }
            }
            let title = rest.trimmingCharacters(in: .whitespaces)
            return title.isEmpty ? nil : (depth,title)
        }

        static func isRule(_ line: String) -> Bool {
            guard let first = line.first, "-*_".contains(first) else { return false }
            let marks = line.filter { !$0.isWhitespace }
            return marks.count >= 3 && marks.allSatisfy { $0 == first }
        }

        static func list(_ line: String) -> (String, String)? {
            guard let first = line.first else { return nil }
            let marker: String
            if "-+*".contains(first) {
                marker = String(first)
            } else {
                let digits = line.prefix(while: { $0.isASCII && $0.isNumber })
                guard (1...9).contains(digits.count), let suffix = line.dropFirst(digits.count).first,
                      suffix == "." || suffix == ")" else { return nil }
                marker = String(digits) + String(suffix)
            }
            let rest = line.dropFirst(marker.count)
            guard rest.first?.isWhitespace == true else { return nil }
            let text = rest.trimmingCharacters(in: .whitespaces)
            if marker.count == 1 {
                if text.hasPrefix("[ ] ") { return ("☐", String(text.dropFirst(4))) }
                if text.hasPrefix("[x] ") || text.hasPrefix("[X] ") { return ("☑︎", String(text.dropFirst(4))) }
                return ("•", text)
            }
            return (marker,text)
        }

        mutating func readQuote() throws {
            var parts: [String] = []
            while i < lines.count {
                try Task.checkCancellation()
                let line = lines[i].trimmingCharacters(in: .whitespaces)
                guard line.first == ">" else { break }
                parts.append(line.dropFirst().trimmingCharacters(in: .whitespaces))
                i += 1
            }
            var title: String?
            if let first = parts.first, ["[!NOTE]","[!TIP]","[!IMPORTANT]","[!WARNING]","[!CAUTION]"].contains(first.uppercased()) {
                title = first.dropFirst(2).dropLast().capitalized
                parts.removeFirst()
            }
            add(.quote(title: title, text: Line(parts.joined(separator: "\n"))))
        }

        static func alignment(_ line: String) -> [Table.Alignment]? {
            guard line.contains("|"), line.allSatisfy({ $0 == "|" || $0 == "-" || $0 == ":" || $0.isWhitespace }),
                  let cells = row(line) else { return nil }
            var result: [Table.Alignment] = []
            for value in cells {
                let left = value.first == ":", right = value.last == ":"
                let dashes = value.dropFirst(left ? 1 : 0).dropLast(right ? 1 : 0)
                guard !dashes.isEmpty, dashes.allSatisfy({ $0 == "-" }) else { return nil }
                result.append(right ? (left ? .center : .trailing) : .leading)
            }
            return result
        }

        /// Split only unescaped pipes outside code spans. Ignore optional edge pipes.
        static func row(_ source: String) -> [String]? {
            let line = source.trimmingCharacters(in: .whitespaces)
            guard line.contains("|") else { return nil }
            var fields = [String](), cell = ""
            var i = line.startIndex, ticks = 0
            if line.first == "|" { i = line.index(after: i) }
            while i < line.endIndex {
                let char = line[i]
                line.formIndex(after: &i)
                if char == "\\", i != line.endIndex, line[i] == "|" || line[i] == "\\" {
                    cell.append(line[i])
                    line.formIndex(after: &i)
                } else if char == "\u{60}" {
                    var count = 1
                    while i != line.endIndex, line[i] == char {
                        count += 1
                        line.formIndex(after: &i)
                    }
                    if ticks == 0 { ticks = count } else if ticks == count { ticks = 0 }
                    cell += String(repeating: char, count: count)
                } else if char == "|", ticks == 0 {
                    fields.append(cell.trimmingCharacters(in: .whitespaces))
                    cell = ""
                    if fields.count > 64 { return nil }
                } else {
                    cell.append(char)
                }
            }
            if !cell.isEmpty || line.last != "|" { fields.append(cell.trimmingCharacters(in: .whitespaces)) }
            return fields.isEmpty || fields.count > 64 ? nil : fields
        }

        mutating func readTable(header: [String], alignment: [Table.Alignment]) throws {
            var rows = [header.map(Line.init)]
            cells += header.count
            i += 2
            while i < lines.count {
                try Task.checkCancellation()
                let source = lines[i].trimmingCharacters(in: .whitespaces)
                guard source.first != ">", Self.atx(source) == nil, Self.fence(source) == nil,
                      var row = Self.row(source) else { break }
                cells += header.count
                guard cells <= 120_000 else { throw Limit.exceeded }
                // Keep unexpected surplus values visible in the last cell.
                if row.count > header.count {
                    let tail = row.dropFirst(header.count - 1).joined(separator: " | ")
                    row = Array(row.prefix(header.count - 1)) + [tail]
                }
                while row.count < header.count { row.append("") }
                rows.append(row.map { text in
                    let value = text.contains("<br") ? text.replacingOccurrences(of: "<br>", with: "\n")
                        .replacingOccurrences(of: "<br/>", with: "\n").replacingOccurrences(of: "<br />", with: "\n") : text
                    return Line(value)
                })
                i += 1
            }
            add(.table(Table(alignments: alignment, rows: rows)))
        }
    }
}
