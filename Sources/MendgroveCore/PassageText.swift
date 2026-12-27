import Foundation

/// Split each physical page independently. Repeating a local heading or table
/// header is safe. Borrowing one from another page would misattribute a quote.
struct PassageText {
    static let limit = 470
    struct Piece {
        let heading: String
        let body: String
        let quality: Int
        let section: Int
        var excerpt: String { heading.isEmpty ? body : heading + "\n" + body }
    }

    private let summary: Bool
    private var section = 0
    private var heading = "", tableHeader = ""
    private var importance = 0
    private var buffer = ""
    private var inTable = false
    private var previous = ""
    private var currentSize = 0

    init(summary: Bool) { self.summary = summary }

    private var prefix: String {
        if heading.isEmpty { return tableHeader }
        if tableHeader.isEmpty { return heading }
        return heading + "\n" + tableHeader
    }
    private var capacity: Int { Self.limit - (prefix.isEmpty ? 0 : prefix.count + 1) }

    mutating func scan(_ page: String, emit: (Piece) -> Void) throws {
        let lines = page.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        for index in lines.indices {
            try Task.checkCancellation()
            let line = String(lines[index]).trim
            if line.isEmpty || Self.divider(line) {
                flush(emit)
                if inTable && !line.contains("|") { tableHeader = ""; inTable = false }
                continue
            }
            let delimited = line.contains("|") || line.contains("\t")
            if inTable && !delimited {
                flush(emit)
                tableHeader = ""
                inTable = false
            }
            if line.utf8.count < 600 {
                let key = line.keyForm.trimmingCharacters(in: Self.decoration)
                if Self.boilerplate(key) {
                    flush(emit)
                    continue
                }
                if delimited && !inTable {
                    let next = index + 1 < lines.count ? lines[index + 1] : ""
                    let hasRule = next.contains("|") && Self.divider(String(next).trim)
                    let header = hasRule || key.contains("result") && (key.contains("test") || key.contains("unit") || key.contains("range"))
                    if header && line.count <= 152 {
                        flush(emit)
                        section += 1
                        tableHeader = line
                        inTable = true
                        continue
                    }
                }
                if !delimited, let role = Self.role(line, key: key) {
                    flush(emit)
                    section += 1
                    importance = role.score
                    heading = role.onlyHeading ? line : ""
                    if role.onlyHeading { continue }
                }
            }
            // Individual table rows make better focused citations. For a
            // summary keep several neighboring results together with one header.
            if delimited && !summary { flush(emit) }
            try append(line, emit: emit)
            if delimited && !summary { flush(emit) }
        }
        flush(emit)
    }

    private mutating func append(_ line: String, emit: (Piece) -> Void) throws {
        let length = line.count
        let maxLength = capacity
        if length > maxLength {
            flush(emit)
            // Split dense OCR into overlapping windows at sentence or word
            // boundaries. A test name, negation or unit can straddle a window.
            var rest = line[...]
            while !rest.isEmpty {
                try Task.checkCancellation()
                guard let end = rest.index(rest.startIndex, offsetBy: maxLength - 2, limitedBy: rest.endIndex),
                      end < rest.endIndex else {
                    buffer = "…" + String(rest)
                    currentSize = buffer.count
                    flush(emit)
                    break
                }
                let chunk = rest[..<end]
                let tail = chunk.suffix(maxLength / 4)
                let cut = tail.lastIndex(where: \.isWhitespace) ?? end
                buffer = (rest.startIndex == line.startIndex ? "" : "…") + String(rest[..<cut]) + "…"
                currentSize = buffer.count
                flush(emit)
                let overlap = rest[..<cut].suffix(min(96, maxLength / 3))
                let restart = overlap.firstIndex(where: \.isWhitespace) ?? overlap.startIndex
                rest = rest[restart...].drop(while: \.isWhitespace)
            }
            return
        }
        if currentSize + length + 1 > maxLength {
            let carry = !inTable && previous.count + length + 1 <= maxLength ? previous : ""
            flush(emit)
            buffer = carry
            currentSize = carry.count
        }
        if !buffer.isEmpty { buffer += "\n"; currentSize += 1 }
        buffer += line
        currentSize += length
        previous = length <= 90 ? line : ""
    }

    private mutating func flush(_ emit: (Piece) -> Void) {
        guard !buffer.isEmpty else { return }
        defer { buffer = ""; currentSize = 0; previous = "" }
        guard buffer.contains(where: { $0.isLetter || $0.isNumber }) else { return }
        var quality = importance
        if currentSize > 30 { quality += 1 }
        if summary && currentSize > 100 { quality += 2 }
        if inTable { quality += 1 }
        if buffer.contains(where: \.isNumber) { quality += 2 }
        emit(Piece(heading: prefix, body: buffer, quality: quality, section: section))
    }

    private static let decoration = CharacterSet(charactersIn: "#*_> \t")
    private static func divider(_ line: String) -> Bool {
        guard let first = line.first, "|*_-:=~\u{60}".contains(first) else { return false }
        return line.allSatisfy { $0.isWhitespace || "|*_-:=~\u{60}".contains($0) }
    }

    private static func boilerplate(_ line: String) -> Bool {
        if line.hasPrefix("page "), line.dropFirst(5).first?.isNumber == true { return true }
        return ignored.contains { line.hasPrefix($0) }
    }

    private static let ignored = [
        "confidential", "this report is confidential", "this document is confidential",
        "this message is intended", "this communication is intended", "all rights reserved",
        "if you are not the intended", "if you received this", "electronically signed", "digitally signed",
        "signed electronically", "printed on ", "print date:", "generated by ", "downloaded from ",
        "end of report", "end of document", "patient name:", "patient id:", "mrn:", "dob:", "date of birth:",
        "medical record number:", "fax:", "www.", "https://", "http://"
    ]

    private static let roles: [String: Int] = {
        var result = [String: Int]()
        for (weight, values) in [
            (10, ["impression", "impressions", "conclusion", "conclusions", "final diagnosis", "assessment and plan",
                  "assessment & plan", "summary", "diagnostic impression", "recommendations", "recommendation"]),
            (8, ["assessment", "plan", "follow-up", "follow up", "next steps", "diagnosis", "clinical impression",
                 "treatment plan", "discharge instructions", "instructions", "key findings", "action items"]),
            (6, ["findings", "results", "lab results", "laboratory results", "interpretation", "medications",
                 "allergies", "current medications", "diagnoses", "problems", "active problems"]),
            (2, ["history", "indication", "clinical history", "reason for visit", "examination", "comparison",
                 "family history", "medical history", "history of present illness"]),
            (-3, ["technique", "methodology", "method", "protocol", "procedure details", "references"])
        ] {
            for value in values { result[value] = weight }
        }
        return result
    }()

    private static func role(_ line: String, key: String) -> (score: Int, onlyHeading: Bool)? {
        let parts = key.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        guard let first = parts.first else { return nil }
        let name = first.trimmingCharacters(in: decoration)
        if let score = roles[name] {
            return (score, line.count <= 96 && (parts.count == 1 || parts[1].trimmingCharacters(in: decoration).isEmpty))
        }
        guard line.count <= 96 else { return nil }
        if line.hasPrefix("#") && line.drop(while: { $0 == "#" }).first?.isWhitespace == true { return (3,true) }
        if line.last == ":", !line.contains(where: \.isNumber), line.count < 64 { return (2,true) }
        return nil
    }
}
