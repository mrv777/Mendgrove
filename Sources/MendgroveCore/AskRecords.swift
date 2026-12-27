import Foundation

/// Empty identifiers mean the active profile. Once explicitly scoped to a record
/// or page, an invalid ID cannot fall back to a broader search.
public struct AskScope: Hashable, Sendable {
    public let records: Set<UUID>
    public let page: Int?
    public let reportIDs:[UUID]
    public var isProfile: Bool { records.isEmpty && page == nil && reportIDs.isEmpty }
    public init(records:Set<UUID> = [], page:Int? = nil) {
        self.records = records
        self.page = page
        self.reportIDs = []
    }
    public init(report:LabReport, comparison:LabReport? = nil) {
        let items = [report,comparison].compactMap { $0 }
        self.reportIDs = items.map(\.id)
        self.records = Set(items.flatMap { $0.records.map(\.id) })
        self.page = nil
    }
}

public struct RecordAnswer: Identifiable, Sendable {
    public enum Kind: Sendable { case readings, list, report, excerpts, summary, changes, limited, empty, definition }
    public let id = UUID()
    public let personID: UUID
    public let revision: UUID
    public let question: String
    public let scope: AskScope
    public var kind: Kind
    public var title: String
    public var explanation: String = ""
    public var focus: String = ""
    public var period: String? { interval?.label }
    public var facts: [AnswerFact] = []
    public var excerpts: [AskSource] = []
    public var reports: [UUID] = []
    public var term: HealthTerm?
    public var chart: AnswerChart?
    public var labSummary:LabSummary?
    public var reportContext = ""
    public var reportNote = ""
    public var incompleteFiles: Int = 0
    public var selectedCount: Int = 0
    public var citations: [AskSource] {
        var seen = Set<AskSource>()
        return (facts.flatMap(\.sources) + excerpts).filter { seen.insert($0).inserted }
    }
    /// Model input is a subset of the shown citations. Tables and numeric
    /// records stay in their original form or are handled by exact calculations.
    public var input: AskInput? {
        guard !writerSources.isEmpty, !modelQuestion.isEmpty, kind != .limited && kind != .empty else { return nil }
        return AskInput(question:modelQuestion,excerpts:writerSources)
    }
    var writerSources:[AskSource] = []
    var modelQuestion: String = ""
    var interval: AskPeriod?
    var subject: String = ""

    public func isCurrent(_ index:RecordsIndex, person:UUID) -> Bool {
        personID == person && revision == index.id &&
        citations.allSatisfy { source in
            guard let row = index.byID[source.recordID], row.personID == personID, row.deleted == nil else { return false }
            if let page = source.page {
                guard let file = row.document, page > 0, page <= file.pageCount else { return false }
                if let limit = scope.page, page != limit { return false }
            }
            if scope.isProfile || scope.records.contains(row.id) { return true }
            guard let link = row.sourceID, scope.records.contains(link) else { return false }
            return scope.page == nil || row.sourcePage == scope.page
        }
    }
}

public enum AskRecords {
    public static func answer(_ raw:String, index:RecordsIndex, person:UUID, scope:AskScope = AskScope(),
                              previous:RecordAnswer? = nil, now:Date = .now,
                              semantic:Bool = false,profileQuestion:String? = nil) async throws -> RecordAnswer {
        try Task.checkCancellation()
        let question = (profileQuestion ?? raw).trim
        guard !question.isEmpty && !raw.trim.isEmpty && question.count <= 600 && raw.count <= 600 else { throw WriterIssue("Enter a question up to 600 characters long.") }
        guard index.records.first.map({$0.personID == person}) != false,
              scope.records.count <= 12 || !scope.reportIDs.isEmpty, scope.records.allSatisfy({ index.byID[$0]?.personID == person }) else {
            throw LibraryError.stale
        }
        var answer = RecordAnswer(personID:person,revision:index.id,question:raw.trim,scope:scope,
                                  kind:.empty,title:"No matching record")
        if !scope.reportIDs.isEmpty {
            let labs = LabReportIndex(index:index)
            let reports = scope.reportIDs.compactMap { labs.report(containing:$0) }
            guard reports.count == scope.reportIDs.count,Set(reports.flatMap { $0.records.map(\.id) }) == scope.records else { throw LibraryError.stale }
        }
        if let page = scope.page {
            guard scope.records.count == 1, let id = scope.records.first, let doc = index.byID[id]?.document,
                  page > 0 && page <= doc.pageCount && page <= 100_000 else { throw WriterIssue("That page isn’t available in the selected document.") }
        }
        if let definition = HealthTerm.definition(question) {
            answer.kind = .definition
            answer.title = definition.title
            answer.explanation = definition.explanation
            answer.term = definition
            return answer
        }
        let query = try AskPeriod.parse(question,now:now)
        var terms = AskWords(query.stripped)
        let old = previous.flatMap { $0.scope == scope && $0.isCurrent(index,person:person) ? $0 : nil }
        var period = query.period
        var matchReading:Record?
        var relativeTo: Date?
        var only: Set<UUID>?
        if let old, !old.citations.isEmpty, terms.followUp {
            let quantities = Set(old.facts.compactMap(\.metric))
            let priorRows = old.citations.compactMap { index.byID[$0.recordID] }
            if terms.any(["source","sources","where did","original","which file","which document","where is that"]) {
                answer.kind = .excerpts
                answer.title = "Sources for the previous answer"
                answer.excerpts = Array(old.citations.prefix(12))
                answer.modelQuestion = ""
                answer.interval = old.interval
                answer.focus = old.subject
                answer.subject = old.subject
                answer.selectedCount = old.selectedCount
                return answer
            }
            if quantities.count == 1, let key = quantities.first,
               let prior = priorRows.first(where:{$0.metric == key}) {
                matchReading = prior
                let subject = prior.title
                if terms.any(["before","prior","previous","earlier","preceding"]) {
                    relativeTo = priorRows.filter({$0.metric == key}).map(\.date).min()
                    terms = AskWords("latest "+subject)
                    answer.focus = subject + " before the previous result"
                } else if terms.any(["compare","changed","change","trend","over time"]) {
                    terms = AskWords("how has "+subject+" changed")
                    answer.focus = subject
                } else {
                    let modifier = terms.any(["range","outside","flagged","limit","high","low"]) ? "reported range for" :
                                  terms.has("average") ? "average" : terms.has("highest") ? "highest" :
                                  terms.has("lowest") ? "lowest" : old.subject
                    terms = AskWords(modifier.contains(subject.keyForm) ? modifier : (modifier+" "+subject))
                    answer.focus = subject
                }
                if period == nil { period = old.interval }
            } else if query.period != nil && !old.subject.isEmpty {
                terms = AskWords(old.subject)
                answer.focus = old.subject
            } else {
                only = Set(priorRows.map(\.id))
                if period == nil { period = old.interval }
                answer.focus = "Previous sources"
                if terms.any(["more","that","summarize","summarise","them","those","it"]) {
                    terms = AskWords("summarize these records")
                }
            }
        }
        if terms.any(["since my last visit","since last visit","since the last visit","since my last appointment","since the last appointment","since last appointment"]) {
            guard scope.isProfile else { throw WriterIssue("Select the full profile to compare records with a past visit.") }
            let review = try VisitChanges(index:index,personID:person,now:now)
            guard let anchor = review.anchor else {
                answer.title = "No past visit found"
                answer.explanation = "I couldn’t find a dated visit or completed appointment to use as the starting point. Try a month or year."
                return answer
            }
            if terms.generalChange {
                return try changes(review,anchor:anchor,answer:answer)
            }
            period = AskPeriod(start:anchor.date,end:Calendar.current.date(byAdding:.day,value:1,to:review.today),
                               label:"Since " + AskPeriod.describe(anchor.date))
            terms = AskWords(terms.string.components(separatedBy:" since ").first ?? terms.string)
        }
        answer.interval = period
        let readingPeriod = period?.forReadings(through:now)
        answer.subject = terms.raw
        answer.modelQuestion = answer.focus.isEmpty ? question : terms.raw
        var candidates = [Record]()
        candidates.reserveCapacity(scope.isProfile ? min(10_000,index.records.count) : 50)
        for (i,row) in index.records.enumerated() {
            if i.isMultiple(of:512) { try Task.checkCancellation() }
            let scopePeriod = row.kind == .measurement || row.kind == .labText ? readingPeriod : period
            guard row.personID == person, row.deleted == nil, !isDraft(row),
                  scopePeriod?.contains(row.date) != false, only?.contains(row.id) != false else { continue }
            if let relativeTo, row.date >= relativeTo { continue }
            if let prior = matchReading {
                guard row.metric == prior.metric, row.lab?.panel.keyForm == prior.lab?.panel.keyForm,
                      row.lab?.method?.keyForm == prior.lab?.method?.keyForm,
                      (row.lab?.calculated ?? false) == (prior.lab?.calculated ?? false) else { continue }
                if prior.source?.trim.isEmpty != false && row.sourceID != prior.sourceID {
                    let oldSource = prior.sourceID.flatMap { index.byID[$0]?.source?.keyForm } ?? ""
                    let source = row.sourceID.flatMap { index.byID[$0]?.source?.keyForm } ?? ""
                    if oldSource.isEmpty || source != oldSource { continue }
                }
            }
            var candidate = row
            if !scope.isProfile {
                if scope.records.contains(row.id) {
                    if let page = scope.page, var doc = row.document {
                        // No title/attachment notes or unrelated page text in page mode.
                        let text = page <= doc.pages.count ? doc.pages[page-1] : ""
                        doc.pages = Array(repeating:"", count:page-1)+[text]
                        candidate.document = doc
                        candidate.detail = nil
                        candidate.notes = nil
                        if text.trim.isEmpty { answer.incompleteFiles += 1 }
                    }
                } else {
                    guard scope.reportIDs.isEmpty,let file = row.sourceID, scope.records.contains(file),
                          [.measurement,.labText].contains(row.kind), scope.page == nil || scope.page == row.sourcePage else { continue }
                }
            }
            candidates.append(candidate)
        }
        answer.selectedCount = candidates.count
        if candidates.isEmpty {
            answer.explanation = relativeTo != nil ? "No earlier reading in this series matched the selected dates." :
                "I couldn’t find saved records in this selection. Check the person, dates or document."
            return answer
        }
        let result = try await resolve(terms, rows:candidates, index:index, initial:answer, now:now, semantic:semantic)
        try Task.checkCancellation()
        guard result.isCurrent(index,person:person) else { throw LibraryError.stale }
        return result
    }

    static func isDraft(_ row:Record) -> Bool {
        if row.kind == .note && row.title.hasPrefix("Assistant draft · ") { return true }
        return row.tags?.contains { tag in
            let folded = tag.keyForm
            guard folded.contains("draft") else { return false }
            let key = folded.filter { $0.isLetter || $0.isNumber }
            return key == "aidraft" || key == "aigenerateddraft" || key == "assistantdraft"
        } == true
    }
}
