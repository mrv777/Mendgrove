import Foundation

/// Local, cited answers about structured measurements and lab results.
/// Calendar and selection filters are applied by the caller. A nil result
/// leaves unrelated questions for another handler. An empty array means the
/// requested measurement was recognized but has no matching observations.
public enum QuantityAnswer {
    public static func facts(_ question: String, in records: [Record], person: UUID,
                             limit: Int = 8, periodDays:Int? = nil) throws -> [AnswerFact]? {
        try lookup(question,in:records,person:person,limit:limit,periodDays:periodDays,plot:false)?.facts
    }

    struct Lookup {
        let facts:[AnswerFact]
        var chart:AnswerChart? = nil
    }

    static func lookup(_ question:String,in records:[Record],person:UUID,limit:Int,periodDays:Int?,plot:Bool,
                       isLabDocument:((UUID) -> Bool)? = nil) throws -> Lookup? {
        try Task.checkCancellation()
        guard let request = QuantityQuestion(question) else { return nil }
        guard limit > 0 else { return Lookup(facts:[]) }
        let rows = try observations(records, person:person, request:request, isLabDocument:isLabDocument)
        if rows.isEmpty { return request.custom == nil ? Lookup(facts:[]) : nil }
        let facts = try QuantityFacts(request:request,limit:limit,periodDays:periodDays).answer(rows)
        var result = Lookup(facts:facts)
        if plot, facts.count == 1,let fact = facts.first,let key = fact.metric,let first = fact.sources.first,
           let point = rows.first(where:{ $0.row.id == first.recordID }) {
            let single = [.latest,.earliest,.previous].contains(request.operation)
            let group = point.context.group
            let ids = Set(fact.sources.map(\.recordID))
            var matched = [Record]()
            for (i,item) in rows.enumerated() {
                if i & 511 == 0 { try Task.checkCancellation() }
                if item.context.group == group { matched.append(item.row) }
                else if ids.contains(item.row.id) { return result }
            }
            if !single, let requested = fact.sourceCount, requested < matched.count {
                matched = Array(matched.prefix(requested))
            }
            let method = point.context.method
            var details = [point.context.displaySource,point.row.lab?.panel ?? "",method].filter { !$0.isEmpty }
            if group.calculated && method.keyForm != "calculated" { details.append("Calculated") }
            // This is the history within the question's scope, including
            // other dates for context, never a different lab, unit or assay.
            let value = point.row
            let trend = Trend(rows:matched)
            try Task.checkCancellation()
            if single || trend.points.count > 1 {
                result.chart = AnswerChart(key:key,name:value.title,source:details.joined(separator:" · "),
                                           result:single ? value:nil,trend:trend,samples:trend.sampled(maxCount:300))
            }
        }
        return result
    }

    /// Separate nominally similar measurements before doing any arithmetic.
    /// Chart lookup uses the app's original key, including its exact unit.
    struct Group: Hashable {
        let key: MetricKey
        let kind: Kind
        let source, panel, method, measure: String
        let calculated: Bool
        let unnamedDocument: UUID?
    }

    final class Context {
        let group: Group
        let displaySource, method: String
        let isDaily, isDailyMean: Bool
        let reportedExtreme: QuantityQuestion.Statistic?
        var metric: MetricKey? { group.kind == .measurement ? group.key : nil }

        fileprivate init?(_ raw: Label, request: QuantityQuestion) {
            let title = QuantityWords(raw.title)
            guard !title.tokens.isEmpty, title.tokens.first != "workout" else { return nil }
            let printed = QuantityWords(raw.printed ?? "")
            let panel = QuantityWords(raw.panel ?? "")
            let source = QuantityWords(raw.source)
            if let named = request.namedSource, !source.has(named) { return nil }
            if !request.brands.isEmpty {
                let named = request.brands.contains { source.has($0) || ($0 == "apple health" && raw.apple) }
                guard named else { return nil }
            }
            if let unit = request.unit {
                let match = unit == "lb" ? ["lb","lbs"].contains(raw.unit) : raw.unit == unit
                guard match else { return nil }
            }
            let modifiers = QuantityWords([raw.title, raw.printed ?? "", raw.method ?? ""].joined(separator:" "))
            let calc = raw.calculated || modifiers.any(["calculated","calculation","calc","calcu"])
            if request.calculated && !calc { return nil }
            if request.direct && !modifiers.has("direct") { return nil }
            let reportedMethod = raw.method?.trim ?? ""
            method = reportedMethod.or(modifiers.has("direct") ? "direct" : "")
            let isPercent = raw.unit.contains("%") || raw.unit.contains("％") || raw.unit.keyForm == "percent" ||
                (raw.unit.isEmpty && modifiers.any(["pct","percent","percentage"]))
            if request.percent && !isPercent || request.absolute && isPercent { return nil }
            var code = QuantityNames.recordKey(title) ?? QuantityNames.recordKey(printed)
            // Some watches report daily extrema in addition to an average.
            // A mean cannot answer a question about the highest raw pulse.
            isDailyMean = title.has("daily mean") || title.has("sleep mean")
            if !request.broad && (title.phrase == "highest heart rate" || title.phrase == "lowest heart rate") {
                guard case .statistics(let stats) = request.operation else { return nil }
                let extreme:QuantityQuestion.Statistic = title.phrase == "highest heart rate" ? .highest : .lowest
                guard stats.contains(extreme) else { return nil }
                code = "heart rate"
                reportedExtreme = extreme
            } else { reportedExtreme = nil }
            let urine = panel.any(["urinalysis","urine","urinary","ua"]) || modifiers.any(["urine","urinary","ua"])
            if urine, let analyte = code, !analyte.hasPrefix("urine ") {
                code = "urine " + analyte
            }
            if let key = code, QuantityNames.differential.contains(key) {
                if request.absolute && raw.unit.isEmpty && !modifiers.any(["anc","absolute","abs","count"]) { return nil }
            }
            if let custom = request.custom {
                func matches(_ name:QuantityWords) -> Bool {
                    if name.phrase == custom { return true }
                    if let last = name.tokens.last, ["result","test","level"].contains(last) {
                        return name.tokens.dropLast().joined(separator:" ") == custom
                    }
                    return false
                }
                guard matches(title) || matches(printed) else { return nil }
            } else if !request.broad {
                let hasPanel = !request.keys.isDisjoint(with:QuantityNames.panels)
                if hasPanel {
                    let matchesPanel = (request.keys.contains("cbc") && panel.any(["cbc","complete blood count","full blood count"])) ||
                        (request.keys.contains("cmp") && panel.any(["cmp","comprehensive metabolic panel"])) ||
                        (request.keys.contains("bmp") && panel.any(["bmp","basic metabolic panel"])) ||
                        (request.keys.contains("metabolic panel") && panel.has("metabolic panel")) ||
                        (request.keys.contains("urinalysis") && urine)
                    guard matchesPanel else { return nil }
                }
                if !hasPanel || !request.keys.isSubset(of:QuantityNames.panels) {
                    guard let code, request.keys.contains(code) else { return nil }
                }
            }
            var measure = code ?? title.phrase
            if QuantityNames.differential.contains(measure) { measure += isPercent ? " percent" : " count" }
            displaySource = raw.source.trim
            isDaily = raw.daily || title.any(["daily total","daily mean","daily maximum"])
            let key = MetricKey(raw.title,raw.unit,raw.rawSource,panel:raw.panel,method:raw.method,
                                calculated:raw.calculated,documentID:raw.unnamedDocument)
            group = Group(key:key,kind:raw.kind,source:displaySource.keyForm,panel:panel.phrase,
                          method:method.keyForm,measure:measure,calculated:calc,unnamedDocument:raw.unnamedDocument)
        }
    }

    struct Observation {
        let row: Record
        let context: Context
    }

    fileprivate struct Label: Hashable {
        let title, rawSource, source, unit: String
        let panel, method, printed: String?
        let calculated, daily, apple: Bool
        let kind: Kind
        let unnamedDocument: UUID?
    }
    private enum Match { case yes(Context), no }

    private static func eligible(_ row: Record, person: UUID) -> Bool {
        guard row.personID == person, row.deleted == nil, row.date.timeIntervalSinceReferenceDate.isFinite else { return false }
        return row.tags?.contains { tag in
            let label = tag.keyForm
            return label == "ai draft" || label == "ai-generated draft" || label == "ai generated draft"
        } != true
    }

    private static func observations(_ records:[Record], person:UUID,
                                     request:QuantityQuestion, isLabDocument:((UUID) -> Bool)?) throws -> [Observation] {
        var documents = [UUID:Record]()
        for (i, row) in records.enumerated() {
            if i & 511 == 0 { try Task.checkCancellation() }
            if row.kind == .document, eligible(row, person:person), row.detail?.keyForm == "lab report" {
                documents[row.id] = row
            }
        }
        var cache = [Label:Match](), rows = [Observation](), seen = Set<UUID>()
        var ordered = true
        for (i, row) in records.enumerated() {
            if i & 255 == 0 { try Task.checkCancellation() }
            guard row.kind == .measurement || row.kind == .labText, eligible(row,person:person) else { continue }
            if row.kind == .measurement {
                guard !request.textOnly, request.resultWord == nil, let reading = row.reading,
                      Reading.isSupportedNumber(reading.value) else { continue }
            } else {
                guard let value = row.detail?.trim, !value.isEmpty else { continue }
                if let word = request.resultWord, value.keyForm != word { continue }
            }
            let document = row.sourceID.flatMap { documents[$0] }
            let tags = row.tags ?? []
            let watch = row.notes?.hasPrefix("Watch summary · ") == true
            if request.labOnly {
                guard !watch, !tags.contains(where:StructuredReviewPlan.watchFormats.contains),
                    row.kind == .labText || row.lab != nil || document != nil ||
                    tags.contains(where:{ $0 == "FHIR" || $0 == "C-CDA" || $0 == "Lab report" }) ||
                    row.sourceID.map({ isLabDocument?($0) == true }) == true else { continue }
            }
            let raw = row.source ?? ""
            let source = raw.trim.or(document?.source?.trim ?? "")
            let label = Label(title:row.title,rawSource:raw,source:source,unit:row.reading?.unit.trim ?? "",
                              panel:row.lab?.panel,method:row.lab?.method,printed:row.lab?.printedName,
                              calculated:row.lab?.calculated == true,daily:watch,apple:tags.contains("Apple Health"),
                              kind:row.kind,unnamedDocument:raw.trim.isEmpty ? row.sourceID : nil)
            let match: Match
            if let previous = cache[label] { match = previous }
            else {
                match = Context(label,request:request).map(Match.yes) ?? .no
                // Reusing a normalized label is valuable for years of the same
                // signal. A collection of unique test titles stays bounded.
                if cache.count < 4096 { cache[label] = match }
            }
            guard case let .yes(context) = match, seen.insert(row.id).inserted else { continue }
            if let last = rows.last, last.row.date < row.date { ordered = false }
            rows.append(.init(row:row,context:context))
        }
        if !ordered {
            var comparisons = 0
            try rows.sort { a,b in
                comparisons += 1
                if comparisons & 4095 == 0 { try Task.checkCancellation() }
                return a.row.date > b.row.date
            }
        }
        try Task.checkCancellation()
        return rows
    }
}
