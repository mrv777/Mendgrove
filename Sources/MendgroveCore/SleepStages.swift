import Foundation

/// A chart of the stage values supplied by a single device. No sleep total is
/// inferred, and stage names marked by the device are preserved exactly.
public struct SleepStages: Sendable, Identifiable {
    public struct Segment: Sendable, Identifiable {
        public let stage: Stage
        public let point: WatchMetric.Point
        public let lowerMinutes: Double
        public var upperMinutes: Double { lowerMinutes + point.value }
        public var id: UUID { point.record.id }
    }
    public enum Stage:String, CaseIterable, Identifiable, Sendable {
        case deep = "Deep", core = "Core", light = "Light", rem = "REM"
        public var id: Self { self }
        public var title: String { rawValue + " sleep" }
    }
    public var id:String { source }
    public let source: String
    public let stages: [Stage]
    public let metrics: [Stage:WatchMetric]
    public let segments: [Segment]
    public let coverage: Int
    public let omitted: Int
    public let days: Int
    public let start: Date

    private struct Device:Hashable {
        let source:String
        let document:UUID?
        init(_ key:MetricKey) {
            source = key.source
            document = key.documentID
        }
    }

    public static func groups(_ report:WatchReport) -> [Self] {
        var output = [Self]()
        let candidates = report.metrics.filter { $0.id.unit == "min" && $0.id.title.hasSuffix(" sleep") }
        let stageNames = Set(Stage.allCases.map { $0.title.keyForm })
        let totalNames:Set<String> = ["sleep","sleep · daily total"]
        for (device,series) in Dictionary(grouping:candidates,by:{ Device($0.id) }) {
            guard let source = series.first?.source else { continue }
            var chosen = [Stage:WatchMetric]()
            for metric in series {
                if let stage = Stage.allCases.first(where:{ $0.title.keyForm == metric.id.title }) {
                    chosen[stage] = metric
                }
            }
            let stages = Stage.allCases.filter { chosen[$0] != nil }
            guard stages.count >= 2 else { continue }
            // A device can supply both Apple Health and native watch summaries.
            // Check all totals *on each day* before using any of them as a limit.
            var totals = [Int:Double](), conflicts = Set<Int>()
            // A disputed stage or total can have no point at all in WatchReport.
            // Treat it as a known conflict rather than as an absent reading.
            for (key,slots) in report.conflictSlots where Device(key) == device &&
                (stageNames.contains(key.title) || totalNames.contains(key.title)) {
                conflicts.formUnion(slots)
            }
            for metric in report.metrics where Device(metric.id) == device && totalNames.contains(metric.id.title) {
                let scale = Reading.durationSecondsPerUnit(metric.id.unit)
                for point in metric.points {
                    guard let scale else { conflicts.insert(point.slot); continue }
                    let minutes = point.value * (scale / 60)
                    guard (0...1500).contains(minutes) else { conflicts.insert(point.slot); continue }
                    if let other = totals[point.slot], abs(minutes - other) > 0.000001 {
                        conflicts.insert(point.slot)
                    }
                    totals[point.slot] = minutes
                }
            }
            let points = chosen.mapValues { Dictionary(uniqueKeysWithValues:$0.points.map { ($0.slot,$0) }) }
            var bars = [Segment](), coverage = 0, omitted = 0
            for slot in 0..<report.days {
                var parts = [Segment]()
                var minutes = 0.0
                for stage in stages {
                    guard let point = points[stage]?[slot] else { continue }
                    parts.append(Segment(stage:stage,point:point,lowerMinutes:minutes))
                    minutes += point.value
                }
                guard !parts.isEmpty else { continue }
                // Multiple exports may describe the same day. Avoid a misleading
                // stack if categories overlap or exceed the reported sleep total.
                let both = parts.contains { $0.stage == .core } && parts.contains { $0.stage == .light }
                // Allow a minute of rounding for independently rounded stages.
                let limit = totals[slot].map { $0 > 0 ? $0 + 1 : 0 }
                guard !both, !conflicts.contains(slot), parts.allSatisfy({ $0.point.value.isFinite && $0.point.value >= 0 }),
                      minutes <= min(limit ?? 1500,1500) else { omitted += 1; continue }
                bars.append(contentsOf:parts)
                coverage += 1
            }
            guard coverage > 0 else { continue }
            output.append(Self(source:source,stages:stages,metrics:chosen,segments:bars,coverage:coverage,
                               omitted:omitted,days:report.days,start:report.start))
        }
        return output.sorted { $0.source < $1.source }
    }
}
