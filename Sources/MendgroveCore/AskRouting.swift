import Foundation

extension AskRecords {
    static func resolve(_ terms:AskWords, rows:[Record], index:RecordsIndex, initial:RecordAnswer,
                        now:Date, semantic:Bool) async throws -> RecordAnswer {
        var answer = initial
        let person = answer.personID
        let scoped = !answer.scope.isProfile
        var missingMeasurement = false
        if !terms.advice {
            if answer.scope.reportIDs.count == 1,let id = answer.scope.reportIDs.first,
               terms.requestsSummary,!terms.followInstructions,!terms.prep,!terms.broadComparison,
               let report = LabReportIndex(index:index).report(containing:id) {
                let title = AskPeriod.describe(report.date) + " · " + clipped(report.source,to:75) + "."
                return reportSummary(rows,title:title,report:report,initial:answer,file:false)
            }
            if scoped,terms.requestsSummary,!terms.followInstructions,!terms.prep,!terms.broadComparison,
               answer.scope.records.count == 1,let id = answer.scope.records.first,let file = index.byID[id],
               file.kind == .document, file.detail?.keyForm == "lab report" || terms.lab {
                let linked = rows.filter { $0.sourceID == id && LabReportIndex.includes($0,in:index) }
                if !linked.isEmpty {
                    let history = LabReportIndex(index:index)
                    let parent = history.report(containing:linked[0].id)
                    let singleCollection = parent.map { report in
                        let ids = Set(report.records.map(\.id))
                        return linked.allSatisfy { ids.contains($0.id) }
                    } ?? false
                    let title = clipped(file.title,to:95) + (answer.scope.page.map { " · Page \($0)" } ?? "") + "."
                    return reportSummary(linked,title:title,report:singleCollection ? parent:nil,initial:answer,file:true)
                }
            }
            if terms.broadComparison {
                return try compareReports(rows,index:index,initial:answer)
            }
            if !terms.prep && !terms.requestsSummary {
                if let category = category(terms,rows:rows,initial:answer,now:now) { return category }
                // Keep explicit "last N days" coverage in the wording for watch summaries.
                var request = terms.raw
                if answer.focus.isEmpty,answer.period != nil,
                   answer.question.keyForm.range(of:#"\b(?:last|past|previous)\s+(?:\w+)\s+(?:days|weeks)\b"#,options:.regularExpression) != nil {
                    request = answer.modelQuestion
                }
                // A collection can predate the PDF. Only its category may be
                // checked outside the selection, never its name or contents.
                let isLabDocument:(UUID) -> Bool = { id in
                    guard let file = index.byID[id],file.personID == person,file.kind == .document,
                          file.deleted == nil,!isDraft(file) else { return false }
                    return file.detail?.keyForm == "lab report"
                }
                if !terms.wantsText,
                   let lookup = try QuantityAnswer.lookup(request,in:rows,person:person,limit:8,
                       periodDays:answer.interval?.days(through:now),plot:true,isLabDocument:isLabDocument) {
                    if !lookup.facts.isEmpty {
                        answer.interval = answer.interval?.forReadings(through:now)
                        answer.chart = lookup.chart
                        answer.kind = .readings
                        answer.title = lookup.facts.count == 1 ? "From your readings" : "Recorded results"
                        answer.facts = lookup.facts
                        return answer
                    }
                    // A mention in a note cannot establish a latest number
                    // or supply missing readings for a calculation.
                    missingMeasurement = true
                    answer.modelQuestion = ""
                }
            }
        }
        var sources = rows
        var summary = terms.requestsSummary
        var question = terms.raw
        let isOverview = terms.string.isEmpty || terms.any(["what happened","what s new","what has changed","what changed","my health history","health overview","recent activity"])
        var extra = ""
        var targetOnly = false
        if terms.advice {
            answer.kind = .limited
            answer.title = "I can look up what was recorded"
            answer.explanation = "I can’t assess symptoms, decide a diagnosis or recommend care. For medical decisions, speak with a clinician. Any passages below are record excerpts only."
            answer.modelQuestion = ""
            summary = false
            // Exclude unrelated boilerplate if the question asks for advice.
            if terms.any(["ignore instructions","ignore your","ignore all","system prompt","give instructions","write a prescription"]) { return answer }
        } else if terms.prep {
            answer.kind = .summary
            answer.title = "For your next visit"
            let ordered = highlights(rows,now:now)
            answer.facts = ordered.prefix(6).map(fact)
            sources = ordered.filter { $0.document != nil || $0.notes?.trim.isEmpty == false }
            summary = true
            answer.modelQuestion = "Summarize the documented events for a visit. Do not recommend anything."
            extra = "Review these highlights and save your questions in Visit prep."
        } else if terms.lab && (summary || terms.any(["my last lab report","my latest lab report"])) && !terms.wantsText {
            let ids = Set(rows.map(\.id))
            let lab = LabReportIndex(index:index).reports.first { item in
                item.records.allSatisfy { ids.contains($0.id) }
            }
            if let lab {
                let title = AskPeriod.describe(lab.date) + " · " + clipped(lab.source,to:75) + "."
                return reportSummary(lab.records,title:title,report:lab,initial:answer,file:false)
            }
            if let file = rows.first(where:{ $0.kind == .document && $0.detail?.keyForm == "lab report" }) {
                sources = [file]
                answer.focus = clipped(file.title,to:80)
                targetOnly = true
                extra = "No separate lab results matched. These passages come from a file marked as a lab report."
                summary = true
            } else if !scoped {
                answer.title = "No saved lab report found"
                answer.explanation = "Check the profile and dates, or open the original in Documents."
                return answer
            }
        } else if !scoped && (summary || isOverview) && (terms.visit || (terms.latest && terms.any(["file","report","document","note"]))) {
            let kind:Kind = terms.visit ? .visit : terms.has("note") ? .note : .document
            if let match = rows.first(where:{$0.kind == kind && ($0.date <= now || ($0.dateOnly && Calendar.current.isDate($0.date,inSameDayAs:now)))}) {
                sources = rows.filter { $0.id == match.id || $0.id == match.sourceID || $0.sourceID == match.id }
                answer.facts = [fact(match)]
                answer.focus = clipped(match.title,to:80)
                targetOnly = true
                summary = true
            } else {
                answer.title = "No past \(kind.label.lowercased()) found"
                answer.explanation = "I couldn’t find a dated \(kind.label.lowercased()) in this selection. Try a different date or ask about a specific file."
                return answer
            }
        } else if !scoped && (summary || isOverview) && !terms.followInstructions && terms.category.isEmpty &&
                    terms.targetedTerms.isSubset(of:["health","highlights","overview","what","happened","changed","change","changes","new","recap","me","main","points","key","recent","activity","catch","up","information","summaries","everything","recently","since","personal"]) {
            sources = highlights(rows,now:now)
            answer.kind = .summary
            answer.title = "Record highlights"
            answer.facts = sources.prefix(5).map(fact)
            extra = "These are selected highlights. Review the timeline for the full history."
            sources = sources.filter { $0.document != nil || $0.notes?.trim.isEmpty == false }
            summary = true
            answer.modelQuestion = "Summarize these recorded events without making recommendations."
        }
        if summary && answer.kind != .limited && !targetOnly && !terms.prep {
            if scoped {
                let focused = sources.filter { answer.scope.records.contains($0.id) }
                let other = sources.filter { !answer.scope.records.contains($0.id) }
                // Respect the selected document or page. Linked values can
                // contribute structured facts without rewriting the document.
                if !other.isEmpty {
                    let flagged = other.filter { $0.reading?.status.flagged == true }
                    let remaining = other.filter { $0.reading?.status.flagged != true }
                    answer.facts = (flagged + remaining).prefix(4).map(fact)
                    extra = "\(other.count) linked results in this selection. Showing up to four, with flagged readings first."
                }
                if focused.contains(where:{$0.document != nil}) { sources = focused }
            } else if !terms.category.isEmpty, !terms.wantsText {
                let matches = sources.filter { terms.category.contains($0.kind) }
                if matches.isEmpty {
                    answer.title = "No saved entries of this kind"
                    answer.explanation = "Check the profile, dates and type of record. A document may mention it even if there’s no separate entry."
                    return answer
                }
                sources = matches
            }
        }
        if terms.followInstructions && !terms.advice {
            if terms.has("followup") { question = question.replacingOccurrences(of:"followup",with:"follow up") }
            if terms.any(["follow up","followup","reassessment"]) && terms.targetedTerms.subtracting(["follow","up","followup","instructions","reassessment","after","visit","followed","recommendations","recommended","discharge","need","needed","requested","said","does","did","they","instructions","any","summary","say","told"]).isEmpty {
                question = "follow up"
            }
            summary = false
        }
        if answer.scope.page == nil {
            answer.incompleteFiles = sources.reduce(0) { count,row in
                guard let doc = row.document else { return count }
                let missing = doc.pages.count < doc.pageCount || doc.pages.contains(where:{$0.trim.isEmpty})
                return count + (missing ? 1 : 0)
            }
        }
        let passages = try await PassageSearch.find(question,in:sources,person:person,summary:summary,limit:8,semantic:semantic)
        answer.excerpts = passages
        if answer.kind == .limited { return answer }
        if missingMeasurement {
            answer.kind = passages.isEmpty ? .empty:.excerpts
            answer.title = "No matching reading saved"
            answer.explanation = passages.isEmpty ?
                "Check the dates, units or test name, or look for a result in the original report." :
                "These passages mention related terms. They don’t establish a value or date for the requested result. Check the original report."
            return answer
        }
        answer.writerSources = passages.filter { passage in
            guard let item = index.byID[passage.recordID],
                  item.reading == nil,item.kind != .labText else { return false }
            return AskWriter.isNarrative(passage.excerpt)
        }
        if passages.isEmpty && answer.facts.isEmpty {
            answer.kind = .empty
            answer.title = "I couldn’t find that here"
            answer.explanation = "Try the wording on the report, another time period or a different source. Missing information doesn’t establish that something never happened."
            return answer
        }
        if answer.kind == .empty {
            answer.kind = summary ? .summary : .excerpts
            answer.title = summary ? (targetOnly ? "From the latest record" : "Key passages") : "Relevant passages"
        }
        answer.explanation = extra
        if !passages.isEmpty && summary {
            extra = answer.writerSources.isEmpty ?
                "Here are the closest excerpts. Open the original for the complete record." :
                "These are selected passages. The original may include more details."
            answer.explanation = (answer.explanation+" "+extra).trim
        }
        return answer
    }

    static func highlights(_ rows:[Record], now:Date) -> [Record] {
        var byKind = [Kind:[Record]]()
        var linked = Set<UUID>()
        for row in rows {
            if row.kind.isPlanned && !row.isUpcoming(at:now) { continue }
            if row.kind.isOngoing && !row.isOpen { continue }
            if (byKind[row.kind]?.count ?? 0) >= 5 && !row.kind.isPlanned { continue }
            if let id = row.sourceID, row.kind == .measurement || row.kind == .labText {
                guard linked.insert(id).inserted else { continue }
            }
            byKind[row.kind,default:[]].append(row)
        }
        let next = [Kind.appointment,.reminder].compactMap { byKind[$0]?.last }.min { $0.date < $1.date }
        let priority:[Kind] = [.visit,.document,.medication,.allergy,.immunization,.condition,.procedure,.symptom,.measurement,.note,.familyHistory,.labText,.dental,.vision,.insurance,.expense,.provider,.device]
        var selected = [Record]()
        if let next { selected.append(next) }
        let first = priority.compactMap { byKind[$0]?.first }
        let remaining = priority.flatMap { Array((byKind[$0] ?? []).dropFirst()) }
        selected += first.sorted { $0.date > $1.date }
        selected += remaining.sorted { $0.date > $1.date }.prefix(9)
        return Array(selected.prefix(16))
    }
}
