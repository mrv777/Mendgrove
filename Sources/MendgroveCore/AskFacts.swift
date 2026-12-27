import Foundation

extension AskRecords {
    static func clipped(_ raw:String, to max:Int = 245) -> String {
        let sample = String(raw.prefix(max+5)).split(whereSeparator:\.isWhitespace).joined(separator:" ")
        if sample.count <= max && raw.utf8.count <= sample.utf8.count + 4 { return sample }
        if raw.count <= max { return sample }
        var prefix = String(sample.prefix(max))
        if let space = prefix.lastIndex(of:" "), prefix.distance(from:space,to:prefix.endIndex) < 35 { prefix = String(prefix[..<space]) }
        return prefix + "…"
    }
    static func source(_ row:Record) -> AskSource {
        var parts = [AskPeriod.describe(row.date), row.title]
        if row.kind.isPlanned { parts.append(row.kind.label) }
        if let v = row.reading {
            parts.append(v.label(for:row.title))
            if let range = v.rangeText { parts.append("Reported range " + range + " " + v.unit) }
        }
        if let status = row.statusText { parts.append(status) }
        if let detail = row.detail?.trim, !detail.isEmpty { parts.append(detail) }
        if let name = row.source?.trim, !name.isEmpty { parts.append(name) }
        return AskSource(recordID:row.id,excerpt:clipped(parts.joined(separator:" · "),to:450))
    }

    static func fact(_ row:Record) -> AnswerFact {
        let date = row.displaysTime ? row.date.formatted(date:.abbreviated,time:.shortened) : AskPeriod.describe(row.date)
        var parts = [clipped(row.title,to:120)]
        if row.kind.isPlanned { parts.append(row.kind.label) }
        if let v = row.reading { parts.append(v.label(for:row.title)) }
        if let detail = row.detail?.trim, !detail.isEmpty { parts.append(clipped(detail,to:160)) }
        if let status = row.statusText { parts.append(status) }
        if let label = row.source?.trim, !label.isEmpty && row.document == nil { parts.append(clipped(label,to:70)) }
        parts.append(date)
        return AnswerFact(text:parts.joined(separator:" · "),sources:[source(row)],metric:row.metric)
    }

    static func compareReports(_ rows:[Record], index:RecordsIndex, initial:RecordAnswer) throws -> RecordAnswer {
        var answer = initial
        let ids = Set(rows.map(\.id))
        let selection = LabReportIndex(index:index).reports.filter {
            $0.records.allSatisfy { ids.contains($0.id) && $0.personID == answer.personID }
        }
        guard selection.count >= 2 else {
            answer.title = selection.isEmpty ? "No complete lab collection in this selection" : "One lab collection in this selection"
            answer.explanation = "A comparison needs results from two collections. Check the selected dates or choose the full profile."
            if let available = selection.first {
                answer.reports = [available.id]
                answer.facts = available.records.prefix(1).map(fact)
            }
            return answer
        }
        let new = selection[0], prior = selection[1]
        answer.kind = .report
        answer.reports = [new.id,prior.id]
        let table = LabResultsTable(primary:new,comparison:prior)
        let paired = table.count(.matched)
        var changes = [LabResultsTable.Line]()
        var excluded = 0
        for (i,line) in table.lines.enumerated() {
            if i.isMultiple(of:256) { try Task.checkCancellation() }
            guard let a = line.first, let b = line.second else { continue }
            if line.repeated || line.differences || line.panelMismatch || a.row.reading?.qualifier.isEmpty == false ||
               b.row.reading?.qualifier.isEmpty == false { excluded += 1; continue }
            if a.row.reading?.value != b.row.reading?.value || (line.text && a.value.keyForm != b.value.keyForm) { changes.append(line) }
        }
        let compared = paired-excluded
        answer.title = compared > 0 ? "\(changes.count) of \(compared) matched \(compared == 1 ? "result" : "results") changed" : "No unambiguous pairs to compare"
        let period = "\(AskPeriod.describe(prior.date)) (\(clipped(prior.source,to:80))) to \(AskPeriod.describe(new.date)) (\(clipped(new.source,to:80)))."
        let notes = [
            excluded == 0 ? nil : "\(excluded) pairs need a format or method check.",
            table.count(.single) == 0 ? nil : "\(table.count(.single)) results appeared in one report only.",
            changes.count <= 8 ? nil : "Showing 8 changes, starting with flagged results.",
            "Values are shown as reported. The labs may use different methods or limits."
        ].compactMap { $0 }
        answer.explanation = ([period]+notes).joined(separator:" ")
        let selected = changes.filter(\.outside) + changes.filter { !$0.outside }
        for line in selected.prefix(8) {
            guard let a = line.first, let b = line.second else { continue }
            let title = clipped(a.row.title,to:100)
            let text = "\(title) changed from \(clipped(b.value,to:90)) to \(clipped(a.value,to:90))."
            answer.facts.append(AnswerFact(text:text,sources:[source(b.row),source(a.row)],
                                          metric:a.row.metric == b.row.metric ? a.row.metric : nil))
        }
        return answer
    }

    static func changes(_ review:VisitChanges, anchor:Record, answer initial:RecordAnswer) throws -> RecordAnswer {
        var answer = initial
        answer.kind = .changes
        let entries = review.rows.events.filter { !isDraft($0) }
        let comparisons = review.rows.comparisons
        answer.title = "Since " + AskPeriod.describe(anchor.date)
        answer.explanation = "\(entries.count) other records and \(comparisons.count) measurement series through \(AskPeriod.describe(review.today))."
        answer.facts = [AnswerFact(text:"Starting visit · "+clipped(anchor.title,to:90),sources:[source(anchor)])]
        let ordered = entries.sorted { a,b in
            let weight:(Record)->Int = { [.visit,.procedure,.medication,.symptom,.document].contains($0.kind) ? 0 : 1 }
            return weight(a) == weight(b) ? a.date > b.date : weight(a) < weight(b)
        }
        answer.facts += ordered.prefix(4).map(fact)
        for pair in comparisons.prefix(4) {
            let recent = pair.recent
            if let earlier = pair.before, let a = earlier.reading, let b = recent.reading, let metric = recent.metric,
               earlier.metric == metric, earlier.lab?.method == recent.lab?.method, earlier.lab?.calculated == recent.lab?.calculated {
                let text = "\(clipped(recent.title,to:90)) · \(a.formatted) on \(AskPeriod.describe(earlier.date)), then \(b.formatted) on \(AskPeriod.describe(recent.date))."
                answer.facts.append(AnswerFact(text:text,sources:[source(earlier),source(recent)],metric:metric))
            } else { answer.facts.append(fact(recent)) }
        }
        if entries.count > 4 || comparisons.count > 4 { answer.explanation += " Highlights are shown here. Review the full list in Visit prep." }
        return answer
    }

    static func category(_ terms:AskWords, rows:[Record], initial:RecordAnswer, now:Date) -> RecordAnswer? {
        var kinds = terms.category
        guard !kinds.isEmpty && !terms.wantsText && !terms.prep else { return nil }
        let vaccinePlan = terms.immunization && terms.any(["next","upcoming","coming up","scheduled","due","planned"])
        if vaccinePlan && kinds == [.immunization] { kinds = [.appointment,.reminder] }
        let planned = kinds.allSatisfy(\.isPlanned)
        if !planned && terms.has("next") {
            var answer = initial
            answer.title = "No scheduled date established"
            answer.explanation = "A past entry doesn’t establish the next date. Check your saved appointments and reminders."
            return answer
        }
        var chosen = rows.filter { kinds.contains($0.kind) }
        let focused = terms.targetedTerms
        if vaccinePlan {
            // An immunization history cannot predict a due date. Only show
            // real calendar entries whose own title identifies this purpose.
            chosen = chosen.filter { item in
                let title = AskWords(item.title)
                return title.immunization && focused.isSubset(of:title.words)
            }
        } else if !focused.isEmpty {
            chosen = chosen.filter { item in
                let words = AskWords(item.title + " " + (item.detail ?? "") + " " + (item.source ?? ""))
                return focused.isSubset(of:words.words)
            }
            if chosen.isEmpty { return nil }
        }
        let active = kinds.allSatisfy(\.isOngoing)
        let past = terms.any(["previous","last","past","completed"])
        let upcoming = planned && !past && (vaccinePlan || terms.any(["next","upcoming","coming up"]))
        let onlyCurrent = upcoming || !terms.any(["past","previous","history","all","inactive","discontinued","old","completed","prior"])
        let originalCount = chosen.count
        if planned {
            if past {
                chosen = chosen.filter { $0.completed != nil && $0.date <= now }
            } else if onlyCurrent {
                let today = Calendar.current.startOfDay(for:now)
                chosen = chosen.filter { row in
                    if upcoming { return row.isUpcoming(at:now) }
                    return row.isOpen && (row.date >= today || row.kind == .reminder)
                }.sorted { $0.date < $1.date }
            }
        } else if active {
            if terms.any(["inactive","discontinued"]) { chosen = chosen.filter { !$0.isOpen } }
            else if onlyCurrent { chosen = chosen.filter(\.isOpen) }
        }
        guard !chosen.isEmpty else {
            if vaccinePlan && !past {
                var answer = initial
                answer.title = "No matching vaccine appointment or reminder found"
                answer.explanation = "I checked upcoming calendar titles in this selection. A vaccination record alone doesn’t establish a future date."
                return answer
            }
            // An old entry can mention a medication or appointment. It is
            // never evidence of current treatment or a future booking.
            guard (active || planned) && (originalCount > 0 || (initial.scope.isProfile && focused.isEmpty)) else { return nil }
            var answer = initial
            let noun = kinds.count == 1 ? (kinds.first?.plural.lowercased() ?? "records") : "calendar items"
            let state = active ? (onlyCurrent ? "active" : "inactive") : past ? "completed" : upcoming ? "upcoming" : "open"
            answer.title = "No \(state) \(noun) found"
            answer.explanation = "This checks saved entries in the selected records. A document may contain details that haven’t been entered separately."
            if originalCount > 0 {
                let historical = active && onlyCurrent ? "marked inactive" : "outside that status or time"
                answer.explanation = "\(originalCount) \(originalCount == 1 ? "entry is":"entries are") \(historical). " + answer.explanation
            }
            return answer
        }
        let single = (terms.latest || terms.has("next")) && !terms.has("how many")
        let displayed = chosen.prefix(single ? 1 : 8)
        var answer = initial
        answer.kind = .list
        let label = kinds.count == 1 ? (kinds.first?.label.lowercased() ?? "record") : "calendar item"
        let state = onlyCurrent && active ? "active " : planned && past ? "completed " : onlyCurrent && planned ? "open " : ""
        if single {
            answer.title = (terms.has("next") ? "Next " : "Latest ") + state + label
        } else {
            let plural = label == "allergy" ? "allergies" : label == "family history" ? "family history entries" :
                label == "insurance" ? "insurance records" : label + "s"
            answer.title = "\(chosen.count) " + state + (chosen.count == 1 ? label : plural)
        }
        if displayed.count < chosen.count && !single { answer.explanation = "Showing \(displayed.count) of \(chosen.count) saved entries." }
        if vaccinePlan && !past { answer.explanation += " Dates come from saved calendar entries. A reminder doesn’t confirm a booking or a medical due date." }
        if onlyCurrent && active { answer.explanation += " Active means marked active in the library." }
        if planned && onlyCurrent && chosen.first.map({$0.date < Calendar.current.startOfDay(for:now)}) == true {
            answer.explanation += " Includes earlier tasks still marked open."
        }
        answer.explanation = answer.explanation.trim
        answer.facts = displayed.map(fact)
        return answer
    }
}
