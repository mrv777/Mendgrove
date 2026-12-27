import Foundation

public struct WatchWorkout: Sendable, Identifiable {
    public let date: Date
    public let device: String
    public let sport: String
    public let rows: [Record]
    public var id:UUID { rows[0].id }

    /// A missing field stays blank. Avoid combining values when two files put
    /// different readings on the very same session.
    public func matches(_ name:String) -> [Record] { rows.filter { $0.title == name } }
}

public struct WatchMetric: Sendable, Identifiable {
    public struct Point: Sendable, Identifiable {
        public let slot: Int
        public let value: Double
        public let day: Date
        public let record: Record
        public var id: Int { slot }
    }
    public let id:MetricKey
    public let title:String
    public let source:String
    public let points:[Point]
    public let mean:Double
    public let previousMean:Double?
    public let previousDays:Int
    public var sortedPriority:Int {
        let key = id.title
        if key == "steps" || key == "steps · daily total" { return 1 }
        if key == "sleep" || key == "sleep · daily total" { return 2 }
        if key == "resting heart rate" { return 3 }
        if key == "heart rate · daily mean" { return 4 }
        if key == "active energy" || key == "active energy · daily total" { return 5 }
        if key == "overnight hrv" { return 6 }
        return 10
    }
}

public struct WatchReport:Sendable {
    public let availableSources:[String]
    public let source:String?
    public let newest:Date?
    public let start:Date
    public let end:Date
    public let days:Int
    public let metrics:[WatchMetric]
    public let workouts:[WatchWorkout]
    public let coverage:Int
    /// Visible days with at least one series omitted due to conflicting readings.
    public let conflictedDays:Int
    let conflictSlots:[MetricKey:Set<Int>]

    private static let formats = StructuredReviewPlan.watchFormats
    public static func contains(_ record:Record) -> Bool {
        guard record.deleted == nil,record.reading != nil else { return false }
        if let tags = record.tags,tags.contains(where:formats.contains) { return true }
        return record.notes?.hasPrefix("Watch summary · ") == true
    }
    private struct ExerciseKey:Hashable {
        let date:Date
        let source:String
        let original: UUID?
    }
    private static func labels(_ series:Series) -> (device:String,sport:String?) {
        let name = series.displaySource
        guard series.id.title.hasPrefix("workout ") else { return (name,nil) }
        guard let split = name.range(of:" · ",options:.backwards) else { return (name,"Workout") }
        return (String(name[..<split.lowerBound]),String(name[split.upperBound...]))
    }

    private static func isSummary(_ row:Record) -> Bool {
        guard let notes = row.notes else { return false }
        return notes.hasPrefix("Watch summary · ") ||
               (notes.hasPrefix("Apple Health · ") && notes.contains("\nRecorded day "))
    }

    /// Show the last exact reading on each recorded day. Keep devices, metrics
    /// and units independent. A conflicting value at the same timestamp or a
    /// revised daily summary cannot be resolved by the most recent edit date.
    public init(index:RecordsIndex,source wanted:String? = nil,through:Date? = nil,days window:Int = 14,now:Date = .now) throws {
        let calendar = Calendar(identifier:.gregorian)
        var labels = [String:Date]()
        var inputs = [(item:Series,device:String,sport:String?)]()
        for series in index.series {
            try Task.checkCancellation()
            guard let latest = series.rows.first(where:Self.contains) else { continue }
            let (device,sport) = Self.labels(series)
            labels[device] = max(labels[device] ?? .distantPast, latest.date)
            inputs.append((series,device,sport))
        }
        let valid = wanted.flatMap { labels.keys.contains($0) ? $0 : nil }
        source = valid
        let latest = valid.flatMap { labels[$0] } ?? labels.values.max()
        availableSources = labels.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        newest = latest
        let length = min(366,max(1,window))
        let endDay = calendar.startOfDay(for:through ?? latest ?? now)
        let from = calendar.date(byAdding:.day,value:1-length,to:endDay) ?? endDay
        let previous = calendar.date(byAdding:.day,value:-length,to:from) ?? from
        let limit = calendar.date(byAdding:.day,value:1,to:endDay) ?? endDay
        days = length; start = from; end = endDay
        var selected = [WatchMetric]()
        var sessions = [ExerciseKey:[Record]]()
        var names = [ExerciseKey:(String,String)]()
        var occupied = Set<Int>()
        var conflicts = [MetricKey:Set<Int>]()
        var disputed = Set<Int>()
        for (series,device,sport) in inputs where valid == nil || device == valid {
            try Task.checkCancellation()
            var latestByDay = [Date:Record]()
            var ambiguous = Set<Date>()
            var earlier = 0.0, earlierCount = 0
            var values = [WatchMetric.Point]()
            for (i,row) in series.rows.enumerated() {
                if i & 511 == 0 { try Task.checkCancellation() }
                if row.date < previous { break }
                guard row.date < limit,Self.contains(row),let reading = row.reading,reading.qualifier.isEmpty else { continue }
                if let sport {
                    guard row.date >= from else { continue }
                    let key = ExerciseKey(date:row.date,source:series.id.source,original:row.sourceID)
                    sessions[key,default:[]].append(row)
                    names[key] = (device,sport)
                    continue
                }
                let day = calendar.startOfDay(for:row.date)
                if let current = latestByDay[day] {
                    if current.reading?.value != reading.value &&
                        (current.date == row.date || (Self.isSummary(current) && Self.isSummary(row))) {
                        ambiguous.insert(day)
                    }
                } else { latestByDay[day] = row }
            }
            for day in latestByDay.keys.sorted() {
                guard let row = latestByDay[day],let reading = row.reading else { continue }
                if day < from {
                    guard !ambiguous.contains(day) else { continue }
                    earlier += reading.value
                    earlierCount += 1
                } else {
                    let slot = calendar.dateComponents([.day],from:from,to:day).day ?? -1
                    guard (0..<length).contains(slot) else { continue }
                    if ambiguous.contains(day) {
                        conflicts[series.id,default:[]].insert(slot)
                        disputed.insert(slot)
                        continue
                    }
                    values.append(.init(slot:slot,value:reading.value,day:day,record:row))
                    occupied.insert(slot)
                }
            }
            guard !values.isEmpty else { continue }
            let average = values.reduce(0.0) { $0 + $1.value } / Double(values.count)
            selected.append(WatchMetric(id:series.id,title:series.title,source:device,points:values,mean:average,
                previousMean:earlierCount > 0 ? earlier/Double(earlierCount):nil,previousDays:earlierCount))
        }
        coverage = occupied.count
        conflictSlots = conflicts
        conflictedDays = disputed.count
        metrics = selected.sorted {
            if $0.sortedPriority != $1.sortedPriority { return $0.sortedPriority < $1.sortedPriority }
            if $0.points.count != $1.points.count { return $0.points.count > $1.points.count }
            if $0.title != $1.title { return $0.title.localizedStandardCompare($1.title) == .orderedAscending }
            return $0.source == $1.source ? $0.id.unit < $1.id.unit : $0.source < $1.source
        }
        var list = [WatchWorkout]()
        for (key,rows) in sessions {
            guard let (device,sport) = names[key] else { continue }
            let ordered = rows.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
            list.append(WatchWorkout(date:key.date,device:device,sport:sport,rows:ordered))
        }
        workouts = list.sorted { $0.date == $1.date ? $0.id.uuidString < $1.id.uuidString : $0.date > $1.date }
    }
}
