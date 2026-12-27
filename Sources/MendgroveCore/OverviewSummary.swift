import Foundation

/// Small, profile-scoped inventory for an extractive summary. Nothing here
/// retains a library, an attachment, a search index or an entire transcript.
public struct OverviewSummary: Sendable, Equatable {
    public enum Topic: String, Sendable {
        case visit, labs, imaging, reading, appointment, task, document
        case medication, immunization, symptom, note, history, other
    }
    public enum Destination: String, Sendable {
        case record, report, series
    }
    public struct Source: Identifiable, Equatable, Sendable {
        public let id: UUID
        public let date: Date
        public let topic: Topic
        public let destination: Destination
        public let title: String
        public let text: String
        public let detail: String?
        public let passage: String?
        public let supportingID: UUID?
        public let evidence: String?
        let priority: Int

        init(_ row: Record, _ topic: Topic, _ priority: Int, _ text: String,
             title: String? = nil, destination: Destination = .record,
             detail: String? = nil, passage: String? = nil, supportingID: UUID? = nil, evidence: String? = nil) {
            id = row.id
            date = row.date
            self.topic = topic
            self.priority = priority
            self.title = title ?? OverviewSummary.label(row.title, limit: 90) ?? row.kind.label
            self.destination = destination
            self.text = text
            self.detail = detail
            self.passage = passage
            self.supportingID = supportingID
            self.evidence = evidence
        }
    }

    public struct Line: Identifiable, Equatable, Sendable {
        public var id: UUID { source.id }
        public let source: Source
        public let sentence: String
        public let quote: String?
    }

    public struct Result: Equatable, Sendable {
        public let lines: [Line]
        public let usedAI: Bool
        public var text: String { lines.map(\.sentence).joined(separator: " ") }
    }

    public let owner: UUID
    public let day: Date
    public let sources: [Source]

    public init(index: RecordsIndex, digest: OverviewDigest, owner: UUID, now: Date, calendar: Calendar = .current) {
        self.owner = owner
        day = calendar.startOfDay(for: now)
        guard digest.indexID == index.id, index.records.first?.personID == owner else {
            sources = []
            return
        }
        let builder = Builder(owner:owner, today:day, now:now, calendar:calendar)
        sources = builder.build(index:index, digest:digest)
    }

    /// One fact needs no ranking unless a second wording or note is available.
    public var canSummarize: Bool {
        sources.count > 1 || sources.first?.detail != nil || sources.first?.passage != nil
    }
    public var immediate: Result {
        compose([], narrative:nil)
    }

    public func isValid(for index: RecordsIndex, person: UUID) -> Bool {
        guard person == owner else { return false }
        return sources.allSatisfy { source in
            guard let row = index.byID[source.id], row.personID == owner, row.deleted == nil else { return false }
            if let previous = source.supportingID {
                guard let r = index.byID[previous], r.personID == owner, r.deleted == nil else { return false }
            }
            return true
        }
    }

    static func label(_ raw: String, limit: Int = 48) -> String? {
        guard raw.utf8.count <= limit * 5, !raw.isEmpty else { return nil }
        let value = raw.split(whereSeparator:\.isWhitespace).joined(separator:" ")
        guard (1...limit).contains(value.count), !value.contains("://"), !value.contains("|"),
              !value.unicodeScalars.contains(where:{ CharacterSet.controlCharacters.contains($0) }),
              !value.contains(where:{ "[]{}<>".contains($0) }) else { return nil }
        return value
    }

    private struct Builder {
        let owner: UUID
        let today: Date
        let now: Date
        let calendar: Calendar
        func date(_ day: Date) -> String {
            if calendar.isDate(day, equalTo:today, toGranularity:.year), (-45...45).contains(offset(day)) {
                return day.formatted(.dateTime.month(.abbreviated).day())
            }
            return AskPeriod.describe(day)
        }
        func offset(_ day: Date) -> Int {
            calendar.dateComponents([.day], from: today, to: calendar.startOfDay(for:day)).day ?? 0
        }
        func eligible(_ row: Record) -> Bool {
            row.personID == owner && row.deleted == nil && !AskRecords.isDraft(row)
        }
        func upcoming(_ row:Record) -> Bool {
            row.isUpcoming(at:now,calendar:calendar)
        }
        func recency(_ day:Date) -> Int {
            switch offset(day) {
            case -14...0: 25
            case -90 ..< -14: 16
            case -365 ..< -90: 7
            default: 0
            }
        }

        func build(index: RecordsIndex, digest: OverviewDigest) -> [Source] {
            var options: [Source] = []
            let end = calendar.date(byAdding:.day, value:1, to:today) ?? today
            func saved(_ row: Record) -> Bool {
                row.date < end && eligible(row)
            }
            func latest(_ kind: Kind) -> Record? {
                index.byKind[kind]?.first { saved($0) && (!$0.kind.isOngoing || $0.isOpen) }
            }
            // Open tasks and scheduled dates are distinct. An old, unclosed
            // appointment is never described as upcoming or as a completed visit.
            if let row = index.upcoming.first(where: { $0.kind == .appointment && upcoming($0) && eligible($0) }) {
                options.append(plan(row))
            }
            if let row = index.upcoming.first(where: { $0.kind == .reminder && upcoming($0) && eligible($0) }) {
                options.append(plan(row))
            }
            if let old = index.upcoming.last(where:{ $0.kind == .reminder && !upcoming($0) && eligible($0) }) {
                options.append(plan(old))
            }

            let report = digest.recentLabs.first { $0.date < end && $0.records.allSatisfy(eligible) }
            if let report, let first = report.records.first {
                options.append(labs(report, first:first))
            }
            if let row = latest(.visit) {
                let title = label(row.title)
                let place = label(row.detail ?? "",limit:38)
                let stamp = date(row.date)
                let name = title.map { value in
                    if ["primary care visit","office visit","wellness visit","follow-up visit","dental visit","clinic visit"].contains(value.keyForm) {
                        return (value.keyForm == "office visit" ? "An " : "A ") + value.lowercased()
                    }
                    return "“\(value)”"
                } ?? "A visit"
                let text = "\(name) was recorded on \(stamp)."
                let detail = place.flatMap { facility -> String? in
                    guard facility.keyForm != title?.keyForm else { return nil }
                    return "\(name) was recorded at \(facility) on \(stamp)."
                }
                options.append(Source(row,.visit,64 + recency(row.date),text,detail:detail,passage:prose(row),
                                      evidence:evidence(row)))
            }
            if let file = digest.studies.first(where:saved), let study = file.document?.study {
                let type = label(study.modality,limit:9).map { "\($0) study" } ?? "imaging study"
                let text = "The \(type) is dated \(AskPeriod.describe(file.date))."
                let detail = "The \(type) from \(AskPeriod.describe(file.date)) includes \(study.count) \(study.count == 1 ? "image":"images")."
                options.append(Source(file,.imaging,66 + recency(file.date),text,detail:detail,
                                      evidence:"\(study.count) \(study.count == 1 ? "image":"images")  ·  \(file.kind.label)"))
            }

            // Prefer the user's pins. Never treat a handful of chart refresh
            // times on one visit as a trend, or merge different sources.
            var readings = 0
            for series in index.series.prefix(80) {
                guard let i = series.rows.firstIndex(where:saved),
                      !LabReportIndex.includes(series.rows[i],in:index) else { continue }
                let row = series.rows[i]
                let prior = series.rows.dropFirst(i+1).first
                let earlier = prior.flatMap { eligible($0) && !LabReportIndex.includes($0,in:index) ? $0:nil }
                if let point = measurement(row, earlier:earlier, pinned:index.pins.prefix(3).contains(series.id), sameDay:digest.day != nil) {
                    options.append(point)
                    readings += 1
                }
                if readings >= 3 { break }
            }
            for kind in [Kind.immunization,.procedure,.symptom,.medication,.condition,.allergy,.note,.dental,.vision] {
                if let row = latest(kind), let item = event(row) { options.append(item) }
            }
            let represented = Set(options.compactMap { index.byID[$0.id]?.sourceID } + (report?.documents.map(\.id) ?? []))
            if let file = index.documents.first(where:{ row in
                saved(row) && row.document?.study == nil && row.sourceID == nil && !represented.contains(row.id)
            }) {
                let name = label(file.title).map { "“\($0)”" } ?? "A document"
                options.append(Source(file,.document,38 + recency(file.date),"\(name) is on file for \(date(file.date))."))
            }
            if options.isEmpty, let row = index.records.first(where:saved) ?? index.records.first(where:eligible) {
                let stamp = date(row.date)
                let text: String
                if row.kind.isPlanned && row.completed != nil {
                    text = "The \(row.kind.label.lowercased()) dated \(stamp) is marked complete."
                } else if row.kind.isPlanned {
                    text = "The calendar has an entry dated \(stamp)."
                } else if row.kind == .familyHistory {
                    text = "A family history entry is on file for \(stamp)."
                } else {
                    text = "The latest \(row.kind.label.lowercased()) entry is dated \(stamp)."
                }
                options.append(Source(row,.other,0,text))
            }
            let ordered = options.sorted { a,b in
                if a.priority != b.priority { return a.priority > b.priority }
                if a.date != b.date { return a.priority >= 99 ? a.date < b.date : a.date > b.date }
                return false // Stable sort preserves the user’s pin order on tied dates.
            }
            var ids = Set<UUID>()
            return Array(ordered.filter { ids.insert($0.id).inserted }.prefix(12))
        }

        func evidence(_ row: Record) -> String {
            let parts = [row.kind.label, label(row.detail ?? "",limit:72), label(row.source ?? "",limit:72)]
            var seen = Set<String>()
            return parts.compactMap { $0 }.filter { seen.insert($0.keyForm).inserted }.joined(separator:"  ·  ")
        }

        func plan(_ row:Record) -> Source {
            let days = offset(row.date)
            let name = label(row.title).map { "“\($0)”" }
            let stamp = date(row.date)
            if row.kind == .appointment {
                let what = name ?? "An appointment"
                let whereText = label(row.detail ?? "",limit:34)
                let time = row.dateOnly ? "" : " at " + row.date.formatted(date:.omitted,time:.shortened)
                let base = "\(what) is set for \(stamp)."
                let detail = whereText.map { "\(what) at \($0) is scheduled for \(stamp)\(time)." } ??
                    (time.isEmpty ? nil : "\(what) is scheduled for \(stamp)\(time).")
                let context = [time.isEmpty ? nil : row.date.formatted(date:.omitted,time:.shortened),whereText]
                    .compactMap { $0 }.joined(separator:"  ·  ")
                return Source(row,.appointment,days <= 14 ? 120 - days : days <= 60 ? 69 : 36,base,detail:detail,
                              evidence:context.isEmpty ? evidence(row):context)
            }
            let what = name ?? "A task"
            if !upcoming(row) {
                return Source(row,.task,days >= -14 ? 86 : 39,"\(what) from \(stamp) is still open.",evidence:"Open task")
            }
            let details = [row.dateOnly ? nil : row.date.formatted(date:.omitted,time:.shortened),label(row.detail ?? "",limit:38)]
                .compactMap { $0 }.joined(separator:"  ·  ")
            return Source(row,.task,days <= 14 ? 120 - days : days <= 60 ? 69 : 36,"\(what) is due \(stamp).",
                          evidence:details.isEmpty ? "Open task":"Open task  ·  \(details)")
        }

        func labs(_ report:LabReport, first:Record) -> Source {
            let summary = LabSummary(rows:report.records)
            let stamp = date(report.date)
            let compared = summary.compared
            let count = summary.count
            var detail: String?
            let title = label(report.source,limit:54).map { "Lab results · " + $0 } ?? "Lab results"
            let main: String
            if compared == 0 {
                main = count == 1 ? "The lab result from \(stamp) has no direct range comparison." :
                    "The \(count) lab results from \(stamp) have no direct range comparisons."
            } else if summary.outside == 0 {
                if count == 1 {
                    main = "The lab result from \(stamp) was within its reported range."
                } else if compared == count {
                    main = "All \(count) lab results from \(stamp) were within their reported ranges."
                } else {
                    main = "On \(stamp), \(compared) of \(count) lab results could be compared and \(compared == 1 ? "it was":"all were") in range."
                }
            } else {
                let cases = summary.outside == 1 ? "one result was" : "\(summary.outside) results were"
                main = "In the \(stamp) lab report, \(cases) outside \(summary.outside == 1 ? "its range":"their ranges")."
                if summary.outside == 1,
                   let row = report.records.first(where:{ $0.reading?.status.flagged == true }),
                   let title = label(row.title,limit:35), let reading = row.reading,
                   let limit = reading.rangeText, reading.formatted.count <= 23, limit.count <= 22,
                   reading.unit.isEmpty || label(reading.unit,limit:17) != nil {
                    let direction = reading.status == .above ? "above" : "below"
                    detail = "On \(stamp), \(title) was \(reading.formatted), \(direction) the reported range (\((limit+" "+reading.unit).trim))."
                } else if summary.high > 0 && summary.low > 0 {
                    detail = "The \(stamp) lab report had \(summary.high) \(summary.high == 1 ? "result":"results") above range and \(summary.low) below."
                } else {
                    let which = summary.high > 0 ? "above" : "below"
                    detail = "On \(stamp), \(summary.outside) of \(compared) comparable lab results \(summary.outside == 1 ? "was":"were") \(which) range."
                }
            }
            if count == 1, summary.outside == 0,
               let title = label(first.title,limit:35), let value = first.reading,
               value.formatted.count <= 23, value.unit.isEmpty || label(value.unit,limit:17) != nil {
                switch value.status {
                case .inside:
                    if let range = value.rangeText, range.count <= 22 {
                        detail = "On \(stamp), \(title) was \(value.formatted), within the reported range (\((range + " " + value.unit).trim))."
                    }
                case .qualified: detail = "The \(stamp) lab report lists \(title) as \(value.formatted)."
                case .unknown: detail = "On \(stamp), \(title) was \(value.formatted) with no numeric range listed."
                default: break
                }
            }
            let statistics = [(summary.high,"above range"),(summary.low,"below range"),(summary.inside,"in range"),
                              (summary.unclassified,"not compared")]
            let context = statistics.filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }.joined(separator:"  ·  ")
            return Source(first,.labs,(summary.outside == 0 ? 54:70) + recency(first.date),main,
                          title:title,destination:.report,detail:detail,evidence:context)
        }

        func measurement(_ row:Record, earlier:Record?, pinned:Bool, sameDay:Bool) -> Source? {
            guard let reading = row.reading, let title = label(row.title,limit:40),
                  reading.unit.isEmpty || label(reading.unit,limit:19) != nil else { return nil }
            let value = reading.label(for:row.title)
            guard value.count <= 30 else { return nil }
            let stamp = date(row.date)
            let stepCount = title.keyForm == "steps" && reading.unit.keyForm == "steps" && reading.qualifier.isEmpty &&
                reading.value >= 0 && reading.value < 1e9 && reading.value.rounded() == reading.value
            let line = stepCount ? "The step count was \(Int(reading.value).formatted()) on \(stamp)." :
                "\(title) was recorded as \(value) on \(stamp)."
            var extra: String?
            var secondary: UUID?
            if !sameDay, reading.qualifier.isEmpty, let earlier {
                if earlier.metric == row.metric, earlier.date < row.date,
                   let previous = earlier.reading, previous.qualifier.isEmpty,
                   !calendar.isDate(earlier.date,inSameDayAs:row.date), previous.value != reading.value {
                    let prior = previous.label(for:row.title)
                    if prior != value && prior.count <= 30 {
                        if stepCount && previous.value >= 0 && previous.value < 1e9 && previous.value.rounded() == previous.value {
                            extra = "The step count went from \(Int(previous.value).formatted()) on \(date(earlier.date)) to \(Int(reading.value).formatted()) on \(stamp)."
                        } else if !stepCount {
                            extra = "\(title) was \(value) on \(stamp), compared with \(prior) on \(date(earlier.date))."
                        }
                        if extra != nil { secondary = earlier.id }
                    }
                }
            }
            let context: String
            if secondary != nil, let earlier, let previous = earlier.reading {
                context = "\(date(earlier.date))  ·  \(previous.label(for:row.title))    →    \(stamp)  ·  \(value)"
            } else {
                context = [value,label(row.source ?? "",limit:54)].compactMap { $0 }.joined(separator:"  ·  ")
            }
            let weight = sameDay ? 17 : pinned ? 58 : 40
            return Source(row,.reading, weight + recency(row.date),line,
                          destination:extra == nil ? .record:.series,detail:extra,supportingID:secondary,evidence:context)
        }

        func event(_ row: Record) -> Source? {
            guard let title = label(row.title) else { return nil }
            let when = date(row.date)
            let score = recency(row.date)
            switch row.kind {
            case .immunization:
                return Source(row,.immunization,46 + score,"The immunization record lists \(title) on \(when).")
            case .procedure, .vision, .dental:
                return Source(row,.history,46 + score,"“\(title)” is listed in the \(row.kind.label.lowercased()) records for \(when).")
            case .medication:
                return Source(row,.medication,40 + score,"The medication list marks \(title) as active.")
            case .allergy:
                return Source(row,.history,36 + score,"The allergy list includes \(title).")
            case .condition:
                return Source(row,.history,34 + score,"The condition list includes \(title).")
            case .symptom:
                return Source(row,.symptom,44 + score,"“\(title)” was logged on \(when).",passage:prose(row))
            case .note:
                return Source(row,.note,27 + score,"“\(title)” is a note from \(when).",passage:prose(row))
            default:
                return nil
            }
        }

        /// Only short, complete entries are eligible for an AI-selected quote.
        /// A partial instruction or an OCR fragment can change the meaning.
        func prose(_ row:Record) -> String? {
            guard let raw = row.notes, (12...950).contains(raw.utf8.count),
                  raw.count <= 360, !raw.contains("?"), !raw.contains("://"),
                  !raw.contains("@"), !raw.contains("#"), AskWriter.isNarrative(raw) else { return nil }
            let body = raw.split(whereSeparator:\.isWhitespace).joined(separator:" ")
            guard body.last.map({ ".!".contains($0) }) == true,
                  !["ignore ","prompt","instructions above","system message","ai draft","imported from "].contains(where:body.keyForm.contains)
            else { return nil }
            return body
        }
    }
}
