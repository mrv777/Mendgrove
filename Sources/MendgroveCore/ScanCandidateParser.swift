import Foundation

extension ScanReader {
    /// Suggest individual source rows. No free-form guesses, unit conversions, implicit
    /// reference intervals or association of isolated numbers across lines/pages.
    public static func candidates(in pages: [String]) -> [ScanCandidate] {
        var remaining = maxTextBytes
        var output: [ScanCandidate] = []
        for (page, source) in pages.prefix(maxPages).enumerated() {
            guard !Task.isCancelled, remaining > 0, output.count < maxCandidates else { break }
            source.enumerateLines { raw, stop in
                guard !Task.isCancelled, output.count < maxCandidates else { stop = true; return }
                let count = raw.utf8.count
                guard count <= remaining else { remaining = 0; stop = true; return }
                remaining -= count
                guard let reading = ReadingParser.parse(raw, page: page + 1) else { return }
                output.append(reading)
            }
        }
        return output
    }
}

/// All regular expressions are static and bounded to short rows. Start with the most
/// constrained format first so a preceding interval cannot become a second result.
private enum ReadingParser {
    private static let number = #"[+\-]?(?:[0-9]{1,10}(?:\.[0-9]{1,8})?|\.[0-9]{1,8})"#
    private static let qualifier = #"([<>]=?|[≤≥])?"#
    private static let separator = #"(?:\s*[:=]\s*|\s+)"#
    private static let mark = #"(?:\s*[\[(]?(?:HIGH|LOW|H|L|A|[*↑↓])[\])]?)?"#
    private static let interval = #"("# + number + #")\s*(?:-|to)\s*("# + number + #")"#
    private static let reference = #"(?:(?:ref(?:erence)?\.?|normal|standard)\s*(?:range|interval)?|range)?\s*:?\s*"#
    private static let numerator = #"(?:[fpnumkµμ]?g|[pnumkµμ]?mol|[pnumkµμ]?(?:IU|U|Eq|Osm)|[kM]|cells?|copies|[x×]?\s*10(?:\^|[*]|E)?(?:[369]|12|³|⁶|⁹|¹²))"#
    private static let denominator = #"(?:[pnumdckµμ]?L|[umkµμ]?g|[munµμ]?mol|[hL]pf)"#
    private static let unit = #"(?:mL\s*/\s*min(?:\s*/\s*1\.73\s*m(?:2|²|\^2))?|"# +
        numerator + #"\s*/\s*"# + denominator + #"(?:\s+(?:FEU|DDU))?|%|fL|pg|mm\s*Hg|mm\s*/\s*hr?|bpm)"#

    private static func regex(_ pattern: String) -> NSRegularExpression {
        // Literals containing no external input, exercised by the scan fixtures.
        try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }

    private static let nameThenResult = #"^(.{2,96}?)"# + separator + qualifier + #"\s*("# + number + ")" + mark
    private static let standard = regex(nameThenResult + #"\s*("# + unit + #")(.*)$"#)
    private static let unitLast = regex(nameThenResult + #"\s+[\[(]?\s*"# + reference + interval +
                                        #"\s*[\])]?\s*("# + unit + ")" + mark + "$")
    private static let unitInLabel = regex(#"^(.{2,96}?)\s*[\[(]("# + unit + #")[\])]\s*[:=]?\s*"# +
                                          qualifier + #"\s*("# + number + ")" + mark + "(.*)$")
    private static let range = regex(#"^\s*[\[(]?\s*"# + reference + interval + #"\s*("# + unit + #")?\s*[\])]?"# + mark + "$")
    private static let singleLimit = regex(#"^\s*[\[(]?\s*("# + reference + #")([<>]=?|[≤≥])\s*("# +
                                          number + #")\s*("# + unit + #")?\s*[\])]?$"#)
    private static let flag = regex(#"^\s*(?:[\[(]?(?:HIGH|LOW|H|L|A|[*↑↓])[\])]?)(?:\s+|$)"#)
    private static let ambiguous = regex(#"\b(?:reference|ref|normal|standard|expected|range|interval|upper|lower|target|goal|limit|date|age|birth|patient|page|example|take|dose|daily|every|recommended|sample|printed|total cost|fasting for|phone|fax|discount|risk|change|probability|confidence|average|baseline|previous|prior|specimen|billing|account|record|mrn|history|insurance|percentile|between|greater than|less than)\b|(?:^|\s)(?:value|results?|units?|reading|flag|high|low|to|and|or)$"#)
    private static let validLabel = regex(#"^(?:[\p{L}]|[0-9]{1,3}[- ,][\p{L}0-9])[\p{L}\p{M}0-9 ,&.'’()/#%+\[\]_-]{0,95}$"#)
    private static let trailingNumber = regex(#"(?:\s|[./-])[0-9]+(?:\.[0-9]+)?$"#)
    private static let percentLabel = regex(#"\b(?:a1c|hba1c|hgb|hemoglobin|haemoglobin|hct|hematocrit|haematocrit|rdw|neut\w*|lymph\w*|mono\w*|eos\w*|baso\w*|retic\w*|gran\w*|immature|bands?|iron|sat\w*|spo2|oxygen|o2|transferrin|hba|hbf|hb|a1|free psa|fat|ldl|hdl|nrbc|blasts?)\b"#)
    private static let pressureLabel = regex(#"\b(?:systolic|diastolic|map|po2|pco2|pao2|paco2|sbp|dbp)\b"#)
    private static let pulseLabel = regex(#"\b(?:pulse|heart|hr|rate)\b"#)
    private static let whitespace = regex(#"\s+"#)
    // Quickly skip ordinary prose and dates without invoking language-aware substring
    // searches for each abbreviation. A slash between digits is not a concentration.
    private static let possibleUnit = regex(#"(?:[/⁄]\s*[a-zµμ]|%|fL\b|pg\b|hg\b|bpm\b)"#)

    static func parse(_ raw: String, page: Int) -> ScanCandidate? {
        guard !Task.isCancelled, (4...384).contains(raw.utf8.count),
              raw.utf8.contains(where: { (48...57).contains($0) }),
              matches(possibleUnit, raw)
        else { return nil }
        let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = normalize(line)
        if let parts = match(unitLast, text) {
            return candidate(parts[1], parts[2], parts[3], parts[6], parts[4] + " - " + parts[5],
                             page: page, line: line)
        }
        if let parts = match(unitInLabel, text) {
            return candidate(parts[1], parts[3], parts[4], parts[2], parts[5], page: page, line: line)
        }
        if let parts = match(standard, text) {
            return candidate(parts[1], parts[2], parts[3], parts[4], parts[5], page: page, line: line)
        }
        return nil
    }

    private static func candidate(_ title: String, _ qualifier: String, _ exact: String, _ unit: String,
                                  _ tail: String, page: Int, line: String) -> ScanCandidate? {
        let title = title.trimmingCharacters(in: .whitespaces)
        guard let value = Double(exact), value.isFinite, title.count >= 2,
              title.filter(\.isLetter).count >= 2, matches(validLabel, title),
              !matches(ambiguous, title), !matches(trailingNumber, title), !title.hasSuffix("-")
        else { return nil }
        let unit = unit.trimmingCharacters(in: .whitespaces)
        let key = unit.replacingOccurrences(of: " ", with: "").lowercased()
        if key == "%" && !matches(percentLabel, title) { return nil }
        if key == "mmhg" && !matches(pressureLabel, title) { return nil }
        if key == "bpm" && !matches(pulseLabel, title) { return nil }
        var rest = tail.trimmingCharacters(in: .whitespaces)
        if let leading = flag.firstMatch(in: rest, range: NSRange(rest.startIndex..., in: rest)),
           let range = Range(leading.range, in: rest) {
            rest.removeSubrange(range)
        }
        rest = rest.trimmingCharacters(in: .whitespaces)
        var low: Double?
        var high: Double?
        var strictLow = false, strictHigh = false
        if !rest.isEmpty {
            if let bounds = match(range, rest) {
                guard let l = Double(bounds[1]), let h = Double(bounds[2]),
                      l.isFinite, h.isFinite, l < h, bounds[3].isEmpty || bounds[3] == unit else { return nil }
                low = l
                high = h
            } else if let limit = match(singleLimit, rest) {
                guard let bound = Double(limit[3]), bound.isFinite, limit[4].isEmpty || limit[4] == unit else { return nil }
                // A bare comparison might be a prior result. Only use a labeled
                // reference, preserving whether equality is included.
                if limit[1].contains(where: \.isLetter) {
                    switch limit[2] {
                    case ">=", "≥", ">": low = bound; strictLow = limit[2] == ">"
                    case "<=", "≤", "<": high = bound; strictHigh = limit[2] == "<"
                    default: break
                    }
                }
            } else {
                // e.g. an extra column of historical results or a dose schedule
                return nil
            }
        }
        let relation = qualifier == "<=" ? "≤" : qualifier == ">=" ? "≥" : qualifier
        return ScanCandidate(title: title, value: value, qualifier: relation, unit: unit,
                             low: low, high: high, page: page, line: line, lowerExclusive:strictLow, upperExclusive:strictHigh)
    }

    private static func normalize(_ raw: String) -> String {
        var text = raw.replacingOccurrences(of: "|", with: " ")
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "−", with: "-")
            .replacingOccurrences(of: "–", with: "-")
            .replacingOccurrences(of: "—", with: "-")
            .replacingOccurrences(of: "⁄", with: "/")
        text = whitespace.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: " ")
        text = text.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("- ") || text.hasPrefix("• ") { text.removeFirst(2) }
        return text
    }

    private static func matches(_ regex: NSRegularExpression, _ text: String) -> Bool {
        regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    private static func match(_ regex: NSRegularExpression, _ text: String) -> [String]? {
        guard let result = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (0..<result.numberOfRanges).map {
            guard let range = Range(result.range(at: $0), in: text) else { return "" }
            return String(text[range])
        }
    }
}

extension ScanReader {
    /// A report might put a previous result between the current result and the unit.
    /// Only rearrange fields when an unambiguous header establishes their role.
    static func tableCandidates(
        _ rows: [[String]], page: Int, skipping: Set<Int> = [], limit: Int = maxCandidates
    ) -> [ScanCandidate] {
        let names = ["name", "test", "test name", "component", "analyte", "biomarker", "lab test"]
        let values = ["result", "value", "current result", "current value", "your result", "current result and flag"]
        let units = ["unit", "units", "unit of measure"]
        let ranges = ["range", "ref range", "reference range", "reference interval", "standard range", "normal range"]
        var layout: (header: Int, count: Int, columns: [Int], reference: Int?)?
        for (row, cells) in rows.prefix(5).enumerated() {
            let labels = cells.map { $0.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ") }
            let matches = [names, values, units, ranges].map { group in
                labels.indices.filter { group.contains(labels[$0]) }
            }
            guard !matches[0].isEmpty, !matches[1].isEmpty else { continue }
            guard matches.allSatisfy({ $0.count <= 1 }) else { return [] }
            layout = (row, cells.count, matches.compactMap(\.first), matches[3].first)
            break
        }
        var output: [ScanCandidate] = []
        for (row, cells) in rows.enumerated() {
            guard !Task.isCancelled, output.count < limit else { break }
            guard !skipping.contains(row),
                  !cells.contains(where: { $0.contains(where: \.isNewline) }),
                  cells.reduce(0, { $0 + $1.utf8.count }) < 1024 else { continue }
            let original = cells.joined(separator: "\t")
            let normalized: String
            if let layout {
                guard row > layout.header, cells.count == layout.count else { continue }
                let fields = layout.columns.map { column -> String in
                    let value = cells[column].trimmingCharacters(in: .whitespaces)
                    // Keep the reference header's meaning when flattening a row.
                    if column == layout.reference, let first = value.first, "≥≤<>".contains(first) {
                        return "Reference: " + value
                    }
                    return value
                }
                guard !fields[0].isEmpty, !fields[1].isEmpty else { continue }
                normalized = fields.joined(separator: "\t")
            } else {
                normalized = original
            }
            if var item = ReadingParser.parse(normalized, page: page) {
                item.line = original
                output.append(item)
            }
        }
        return output
    }
}
