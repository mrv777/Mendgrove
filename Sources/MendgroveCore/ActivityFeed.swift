import Foundation

/// A lightweight presentation for an unfiltered timeline. All underlying
/// records remain individually searchable, selectable and exportable.
public struct ActivityFeed: Sendable {
    public enum Group:Sendable {
        case lab(anchor:UUID,source:String,results:Int,panels:Int,outside:Int)
        case study(files:Int)
        case watch(count:Int)
    }
    public let records:[Record]
    public let groups:[UUID:Group]
    public let total:Int

    public init(_ rows:[Record],index:RecordsIndex,group:Bool,includeReadings:Bool) throws {
        total = rows.count
        guard group, !rows.isEmpty else { records = rows; groups = [:]; return }
        let calendar = Calendar(identifier:.gregorian)
        var summaries = [UUID:Group](), hidden = Set<UUID>()
        let ids = Set(rows.map(\.id))
        if includeReadings {
            let labs = LabReportIndex(index:index)
            for report in labs.reports {
                try Task.checkCancellation()
                guard let anchor = report.records.first, ids.contains(anchor.id),
                      report.records.allSatisfy({ ids.contains($0.id) }) else { continue }
                let bundled = report.documents.filter {
                    ids.contains($0.id) && $0.detail?.keyForm == "lab report" &&
                    calendar.isDate($0.date,inSameDayAs:report.date)
                }
                guard report.records.count + bundled.count > 1 else { continue }
                summaries[anchor.id] = .lab(anchor:report.id,source:report.source,results:report.records.count,
                                            panels:report.panelCount,outside:report.outsideCount)
                hidden.formUnion(report.records.dropFirst().map(\.id))
                hidden.formUnion(bundled.map(\.id))
            }
        }
        var studies = [UUID:Int]()
        var days = [Date:(first:UUID,count:Int)]()
        for (i,row) in rows.enumerated() {
            if i & 1023 == 0 { try Task.checkCancellation() }
            if row.kind == .document, let parent = row.sourceID, ids.contains(parent),
               let study = index.byID[parent], study.document?.study != nil,
               calendar.isDate(row.date,inSameDayAs:study.date) {
                studies[parent,default:0] += 1
                hidden.insert(row.id)
            } else if includeReadings, WatchReport.contains(row), !hidden.contains(row.id), summaries[row.id] == nil {
                let date = calendar.startOfDay(for:row.date)
                if let previous = days[date] {
                    hidden.insert(row.id)
                    days[date] = (previous.first,previous.count+1)
                } else { days[date] = (row.id,1) }
            }
        }
        for (id,count) in studies { summaries[id] = .study(files:count) }
        for (_,day) in days where day.count > 1 { summaries[day.first] = .watch(count:day.count) }
        records = rows.filter { !hidden.contains($0.id) }
        groups = summaries
    }
}

/// Keep comparisons out of sparklines unless the metric, source and unit
/// agree. Pinned readings always have priority over automatic suggestions.
public struct OverviewDigest:Sendable {
    public let indexID:UUID
    public let recentLabs:[LabReport]
    public let readings:[Series]
    public let studies:[Record]
    public let showLabsFirst:Bool
    public let day:DayReadings?
    public init(index:RecordsIndex,pins:[MetricKey]) {
        indexID = index.id
        let labs = LabReportIndex(index:index)
        recentLabs = Array(labs.reports.prefix(2))
        studies = index.documents.filter { $0.document?.study != nil }
        var values = [Series]()
        let saved = Set(pins)
        day = DayReadings(index:index,pins:pins)
        for series in index.series {
            if saved.contains(series.id) || series.rows.count >= 2 || !LabReportIndex.includes(series.latest,in:index) {
                values.append(series)
                if values.count >= 3 { break }
            }
        }
        readings = values
        showLabsFirst = !recentLabs.isEmpty && (values.isEmpty || (pins.isEmpty &&
            (values.first?.latest.date ?? .distantPast) < (recentLabs.first?.date ?? .distantPast)))
    }
}
