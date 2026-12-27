import Foundation

struct QuantityFacts {
    typealias Point = QuantityAnswer.Observation
    typealias Group = QuantityAnswer.Group
    let request: QuantityQuestion
    let limit: Int
    let periodDays:Int?
    private let calendar = Calendar(identifier:.gregorian)

    func answer(_ rows: [Point]) throws -> [AnswerFact] {
        switch request.operation {
        case .labs: return try labResults(rows)
        case .list:
            let count = min(request.lastCount ?? rows.count, rows.count)
            return listing(Array(rows.prefix(min(count,limit))), total:count)
        case .earliest,.latest,.previous: return try singleValues(rows)
        case .trend,.compare,.statistics: return try bySeries(rows)
        }
    }

    private func singleValues(_ rows: [Point]) throws -> [AnswerFact] {
        var chosen = [String:Date](), skipped = [String:Date](), values = [Point]()
        var count = 0
        // A broad question can have multiple analytes. Keep same-instant
        // ties and never manufacture a BP pair from separate observations.
        for i in rows.indices {
            if i & 511 == 0 { try Task.checkCancellation() }
            let point = rows[request.operation == .earliest ? rows.count - 1 - i : i]
            let key = point.context.group.measure
            if request.operation == .previous {
                if skipped[key] == nil { skipped[key] = point.row.date }
                if skipped[key] == point.row.date { continue }
            }
            if chosen[key] == nil { chosen[key] = point.row.date }
            guard chosen[key] == point.row.date else { continue }
            if values.count < limit { values.append(point) }
            count += 1
        }
        return listing(values,total:count)
    }

    private func labResults(_ rows: [Point]) throws -> [AnswerFact] {
        guard let newest = rows.first else { return [] }
        var values = [Point](), assessed = [Point](), total = 0, reviewed = 0
        for (i,point) in rows.enumerated() {
            if i & 255 == 0 { try Task.checkCancellation() }
            if request.recentDay && !calendar.isDate(point.row.date,inSameDayAs:newest.row.date) { break }
            reviewed += 1
            if let filter = request.flag {
                guard let status = point.row.reading?.status, [.above,.below,.inside].contains(status) else { continue }
                assessed.append(point)
                guard filter.accepts(status) else { continue }
            }
            if values.count < limit { values.append(point) }
            total += 1
        }
        if let flag = request.flag, (values.isEmpty || request.countFlags), !assessed.isEmpty {
            let condition: String
            switch flag {
            case .above: condition = "above"
            case .below: condition = "below"
            case .outside: condition = "outside"
            case .inside: condition = "within"
            }
            let count = assessed.count
            let open = reviewed-count
            let excluded = open > 0 ? " \(amount(open, "other result")) could not be checked against numeric limits." : ""
            let matching = request.countFlags ? "\(total) of" : "None of the"
            let text = "\(matching) \(amount(count,"numeric result")) \(span(assessed)) fell \(condition) the reported limits." + excluded
            return [fact(text,rows:assessed,anchors:[values.first],metric:nil)]
        }
        return listing(values,total:total)
    }

    private func listing(_ rows: [Point], total: Int) -> [AnswerFact] {
        rows.enumerated().map { i,point in
            let prefix = i == 0 && total > rows.count ? "Showing \(rows.count) of \(total) results. " : ""
            return pointFact(point,prefix:prefix)
        }
    }

    private func bySeries(_ rows: [Point]) throws -> [AnswerFact] {
        var groups = [[Point]](), slots = [Group:Int]()
        var recent = [String:(count:Int, date:Date)]()
        let maximum = request.lastCount ?? (request.operation == .compare ? 2 : nil)
        for (i,point) in rows.enumerated() {
            if i & 511 == 0 { try Task.checkCancellation() }
            let group = point.context.group
            // Choose the requested last N results before partitioning by
            // assay or source. Do not silently reach further back for a match.
            if let maximum {
                let current = recent[group.measure]
                if let current, current.count >= maximum && current.date != point.row.date { continue }
                recent[group.measure] = ((current?.count ?? 0)+1,point.row.date)
            }
            if let index = slots[group] {
                groups[index].append(point)
            } else {
                slots[group] = groups.count
                groups.append([point])
            }
        }
        var facts = [AnswerFact]()
        for rows in groups {
            try Task.checkCancellation()
            if facts.count >= limit { break }
            switch request.operation {
            case .statistics(let requests):
                let context = rows[0].context
                let applicable = requests.filter { operation in
                    if let reported = context.reportedExtreme { return reported == operation }
                    return !context.isDailyMean || (operation != .highest && operation != .lowest)
                }
                guard !applicable.isEmpty else { continue }
                let answers = try statistics(applicable, rows:rows)
                facts.append(contentsOf:answers.prefix(limit-facts.count))
            case .compare: facts.append(try trend(rows, lastTwo:true))
            case .trend: facts.append(try trend(rows, lastTwo:false))
            default: break
            }
        }
        return facts
    }

    private func trend(_ rows:[Point], lastTwo:Bool) throws -> AnswerFact {
        let recent = rows[0]
        guard rows.count >= 2 else { return pointFact(recent, suffix:" Only one reading in this series.") }
        let points = lastTwo ? Array(rows.prefix(2)) : rows
        let first = points[points.count-1]
        let sameDay = calendar.isDate(first.row.date,inSameDayAs:recent.row.date)
        var ambiguous = sameDay && (first.row.dateOnly == true || recent.row.dateOnly == true)
        let tiedBeginning = lastTwo ? (rows.count > 2 && first.row.date == rows[2].row.date) :
            first.row.date == rows[rows.count-2].row.date
        if recent.row.date == rows[1].row.date || tiedBeginning {
            ambiguous = true
        }
        if ambiguous {
            let text = "\(label(recent)) has tied collection times \(span(points)). A chronological change can’t be determined."
            return fact(text,rows:points,metric:recent.context.metric)
        }
        let from = date(first, includeTime:sameDay)
        let to = date(recent, includeTime:sameDay)
        var text = "\(label(recent)) was \(value(first)) on \(from) and \(value(recent)) on \(to)."
        if let a = first.row.reading, let b = recent.row.reading, a.qualifier.isEmpty, b.qualifier.isEmpty {
            let difference = b.value - a.value
            if difference == 0 { text += " The two values were equal." }
            else { text += " The net change was \(difference > 0 ? "+" : "")\(computed(difference,b.unit,title:recent.row.title))." }
        }
        if points.count > 2 { text += " This covers \(points.count) readings." }
        return fact(text,rows:points,anchors:[first,recent],metric:recent.context.metric)
    }

    /// Compensated addition preserves small values in a mix of positive
    /// and negative measurements. No qualified value enters the calculation.
    private struct Accumulator {
        var sum = 0.0, correction = 0.0
        var minPoint:Point?, maxPoint:Point?, qualified:Point?, repeated:Point?
        var exact = 0

        mutating func add(_ point:Point) {
            guard let r = point.row.reading, r.qualifier.isEmpty else {
                if qualified == nil { qualified = point }
                return
            }
            let x = r.value, next = sum+x
            correction += abs(sum) >= abs(x) ? (sum-next) + x : (x-next) + sum
            sum = next
            exact += 1
            if x < (minPoint?.row.reading?.value ?? .infinity) { minPoint = point }
            if x > (maxPoint?.row.reading?.value ?? -.infinity) { maxPoint = point }
        }
    }

    private func statistics(_ operations:[QuantityQuestion.Statistic], rows:[Point]) throws -> [AnswerFact] {
        let first = rows[0]
        let unit = first.row.reading?.unit ?? ""
        let group = first.context.group
        let series = first.context.metric
        let checkDays = operations.contains(.total) || request.needsDaily || first.context.isDaily ||
            QuantityNames.additive.contains(group.measure)
        var accumulator = Accumulator()
        for (i,point) in rows.enumerated() {
            if i & 255 == 0 { try Task.checkCancellation() }
            if checkDays && i > 0 && accumulator.repeated == nil &&
                calendar.isDate(rows[i-1].row.date,inSameDayAs:point.row.date) { accumulator.repeated = point }
            accumulator.add(point)
        }
        let dates = span(rows)
        let label = label(first)
        let exact = accumulator.exact
        let skipped = rows.count-exact
        let count = amount(exact,skipped > 0 ? "exact reading" : "reading")
        let expected = periodDays ?? request.expectedDays
        let exclusion = skipped > 0 ? " Excluded \(amount(skipped,"qualified value"))." : ""
        let explanation = "\(amount(rows.count,"reading")) \(dates)"
        var facts = [AnswerFact]()
        for operation in operations {
            if operation == .count {
                facts.append(fact("\(label) had \(explanation).",rows:rows,metric:series))
                continue
            }
            guard exact > 0 else {
                return [pointFact(first,suffix:" No exact numeric values were available for this calculation.")]
            }
            if operation == .total && skipped > 0 {
                return [fact("\(label) had \(explanation), including qualified values. An exact total isn’t available.",
                             rows:rows,anchors:[accumulator.qualified],metric:series)]
            }
            if operation == .total && !QuantityNames.supportsTotal(group.measure,unit:unit) {
                return [pointFact(first,suffix:" The recorded unit doesn’t support this total.")]
            }
            if operation == .average || operation == .total, let duplicate = accumulator.repeated {
                let text = "\(label) had multiple readings on \(date(duplicate)). A single daily value can’t be established."
                return [fact(text,rows:rows,anchors:[duplicate],metric:series)]
            }
            let text:String
            var anchor:Point?
            var stat:AnswerFact.Statistic?
            switch operation {
            case .highest,.lowest:
                let highest = operation == .highest
                guard let point = highest ? accumulator.maxPoint : accumulator.minPoint else { continue }
                anchor = point
                let labelPrefix = point.context.reportedExtreme == nil ? (highest ? "Highest " : "Lowest ") : ""
                let exactLabel = skipped == 0 ? "" : "exact "
                text = "\(labelPrefix)\(exactLabel)\(label) was \(value(point)) on \(date(point)), among \(count) \(dates)."
            case .average:
                let mean = (accumulator.sum+accumulator.correction)/Double(exact)
                let coverage = if checkDays,let expected,exact < expected {
                    " Readings covered \(exact) of \(expected) days."
                } else { "" }
                let output = computed(mean,unit,title:first.row.title,mean:true)
                text = "\(label) averaged \(output) across \(count) \(dates)." + coverage
                let detail = checkDays && expected != nil ?
                    "Recorded on \(exact) of \(expected ?? exact) days." :
                    "Based on \(count)."
                stat = .init(label:"Average",value:output,detail:detail+exclusion)
            case .total:
                let firstDay = calendar.startOfDay(for:rows[rows.count-1].row.date)
                let lastDay = calendar.startOfDay(for:first.row.date)
                let days = (calendar.dateComponents([.day],from:firstDay,to:lastDay).day ?? 0) + 1
                if rows.count != days || rows.count < (expected ?? 0) || rows.count < (request.lastCount ?? 0) {
                    text = "\(label) had \(explanation). Gaps prevent a complete total."
                } else {
                    let output = computed(accumulator.sum+accumulator.correction,unit,title:first.row.title)
                    text = "\(label) totaled \(output) across \(count) \(dates)."
                    stat = .init(label:"Total",value:output,detail:"Across \(count).")
                }
            case .count: continue
            }
            var value = fact(text+exclusion,rows:rows,anchors:[anchor,accumulator.qualified],metric:series)
            value.statistic = stat
            facts.append(value)
        }
        return facts
    }

    private func amount(_ count:Int,_ noun:String) -> String { "\(count) \(noun)\(count == 1 ? "" : "s")" }
    private func computed(_ value:Double,_ unit:String,title:String,mean:Bool = false) -> String {
        let sign = value < 0 ? "-" : ""
        if let duration = Reading(abs(value),unit).duration(for:title) { return sign + duration }
        if mean, unit == "hr" || unit == "min" {
            let multiplier:Double = unit == "hr" ? 3600:60
            let rounded = (abs(value)*multiplier).rounded()/multiplier
            if rounded > 0,let duration = Reading(rounded,unit).duration(for:title) {
                return "about " + sign + duration
            }
        }
        var number = value.display
        if mean,abs(value) >= 1e-6,abs(value) <= 1e12,value.rounded() != value {
            let shortened = value.formatted(.number.grouping(.never).precision(.significantDigits(1...5)))
            if shortened != number { number = "about " + shortened }
        }
        return unit.trim.isEmpty ? number : "\(number) \(unit.trim)"
    }

    /// Keep each source excerpt compact and limited to the actual result.
    /// Never include free-form notes, account details, or a linked document.
    private func short(_ text:String, max:Int = 100) -> String {
        let words = text.prefix(max+1).split(whereSeparator:\.isWhitespace).joined(separator:" ")
        return words.count > max ? String(words.prefix(max)) + "…" : words
    }
    private func label(_ point:Point) -> String {
        var info = [String]()
        if !point.context.displaySource.isEmpty { info.append(short(point.context.displaySource)) }
        if !point.context.method.isEmpty { info.append(short(point.context.method)) }
        if point.context.group.calculated && point.context.method.keyForm != "calculated" { info.append("calculated") }
        let title = short(point.row.title)
        return info.isEmpty ? title : "\(title) (\(info.joined(separator:" · ")))"
    }
    private func value(_ point:Point) -> String {
        if let r = point.row.reading { return r.duration(for:point.row.title) ?? (r.number + " " + short(r.unit,max:48)).trim }
        return "“" + short(point.row.detail ?? "",max:180) + "”"
    }
    private func date(_ point:Point, includeTime:Bool = false) -> String {
        let day = Day.key(point.row.date)
        if includeTime && point.row.dateOnly != true {
            return day + " at " + point.row.date.formatted(date:.omitted,time:.shortened)
        }
        return day
    }
    private func span(_ rows:[Point]) -> String {
        let last = date(rows[0]), first = date(rows[rows.count-1])
        return first == last ? "on \(last)" : "from \(first) to \(last)"
    }
    private func reference(_ point:Point) -> String? {
        if let reading = point.row.reading, let range = reading.rangeText {
            return (range + " " + short(reading.unit,max:48)).trim
        }
        if let text = point.row.lab?.referenceText?.trim, !text.isEmpty { return short(text,max:145) }
        return nil
    }
    private func source(_ point:Point) -> AskSource {
        var parts = [label(point),value(point),date(point)]
        if let limits = reference(point) { parts.append("Reference " + limits) }
        return AskSource(recordID:point.row.id,excerpt:parts.joined(separator:" · "))
    }
    private func pointFact(_ point:Point,prefix:String = "",suffix:String = "") -> AnswerFact {
        var text = "\(prefix)\(label(point)) was \(value(point)) on \(date(point))."
        if let limits = reference(point) {
            switch point.row.reading?.status {
            case .above: text += " Above the reported range of \(limits)."
            case .below: text += " Below the reported range of \(limits)."
            case .inside: text += " Within the reported range of \(limits)."
            default: text += " The reported reference was \(limits)."
            }
        } else if request.wantsRange { text += " No reference range was recorded." }
        return AnswerFact(text:text+suffix,sources:[source(point)],metric:point.context.metric)
    }
    private func fact(_ text:String,rows:[Point],anchors:[Point?] = [],metric:MetricKey?) -> AnswerFact {
        var chosen = [AskSource](), used = Set<UUID>()
        func take(_ point:Point?) {
            guard chosen.count < 8, let point, used.insert(point.row.id).inserted else { return }
            chosen.append(source(point))
        }
        for anchor in anchors { take(anchor) }
        take(rows.first)
        take(rows.last)
        if rows.count > 2 {
            let intervals = min(rows.count-1,7)
            for i in 1..<intervals { take(rows[i*(rows.count-1)/intervals]) }
        }
        var fact = AnswerFact(text:text,sources:chosen,metric:metric)
        fact.sourceCount = rows.count
        return fact
    }
}
