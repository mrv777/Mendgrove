import Foundation

/// An overview for a small set of same-day, non-lab measurements.
/// Only align exact timestamps from one source. No interpolation,
/// blood pressure pairing, or time inference from nearby entries.
public struct DayReadings:Sendable {
    public struct Line:Identifiable,Sendable {
        public let id:MetricKey
        public let name:String
        public let entries:[Date:Record]
    }
    public let times:[Date]
    public let lines:[Line]
    public let date:Date
    public let source:String
    public let linked:Bool
    public let visit:Record?

    public init?(index:RecordsIndex,pins:[MetricKey] = [],calendar:Calendar = .current) {
        var times = Set<Date>()
        var entries = [Line]()
        var origin:Record?
        var attached = false
        for group in index.series {
            if LabReportIndex.includes(group.latest,in:index) { continue }
            guard !WatchReport.contains(group.latest),group.rows.count <= 3 else { return nil }
            if origin == nil { origin = group.latest }
            guard let anchor = origin,let key = anchor.metric,
                  group.id.source == key.source,group.id.documentID == key.documentID else { return nil }
            var keyed = [Date:Record]()
            for row in group.rows {
                guard row.kind == .measurement,row.reading != nil,!row.dateOnly,
                      calendar.isDate(row.date,inSameDayAs:anchor.date),
                      !LabReportIndex.includes(row,in:index), !WatchReport.contains(row),
                      keyed.updateValue(row,forKey:row.date) == nil else { return nil }
                if row.sourceID != nil { attached = true }
                times.insert(row.date)
            }
            entries.append(Line(id:group.id,name:group.title,entries:keyed))
            if times.count > 3 || entries.count > 12 { return nil }
        }
        guard let anchor = origin,entries.count >= 2,times.count >= 2,
              Set(pins).isSubset(of:Set(entries.map(\.id))) else { return nil }
        let ordered = times.sorted()
        // The UI uses minute precision. Repeated civil minutes could give two
        // different columns an identical header, including during clock changes.
        let clock = ordered.map { calendar.component(.hour,from:$0)*60 + calendar.component(.minute,from:$0) }
        guard Set(clock).count == times.count else { return nil }
        let order = ["systolic blood pressure","diastolic blood pressure","heart rate","pulse","respiratory rate","oxygen saturation","temperature","body temperature","weight","height"]
        lines = entries.sorted {
            let pinA = pins.firstIndex(of:$0.id) ?? .max,pinB = pins.firstIndex(of:$1.id) ?? .max
            if pinA != pinB { return pinA < pinB }
            let a = order.firstIndex(of:$0.id.title) ?? .max, b = order.firstIndex(of:$1.id.title) ?? .max
            if a != b { return a < b }
            if $0.id.title != $1.id.title { return $0.id.title < $1.id.title }
            return $0.id.unit < $1.id.unit
        }
        self.times = ordered
        date = anchor.date
        linked = attached
        source = anchor.source?.trim ?? ""
        let visits = (index.byKind[.visit] ?? []).filter { calendar.isDate($0.date,inSameDayAs:anchor.date) }
        visit = visits.count == 1 ? visits.first:nil
    }
}
