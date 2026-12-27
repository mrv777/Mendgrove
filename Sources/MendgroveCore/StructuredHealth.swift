import Foundation

/// Stream the primary HealthData records once. Never add across app/device names,
/// units, types or recorded calendar dates. HealthKit's source priorities are absent.
final class StructuredHealth {
    private enum Mode { case sum, mean, peak, glucose, point, sleep, stand }
    private struct Metric {
        let title: String
        let mode: Mode
        init(_ title: String, _ mode: Mode = .point) { self.title = title; self.mode = mode }
    }
    private static let metrics: [String: Metric] = [
        "StepCount": Metric("Steps", .sum),
        "FlightsClimbed": Metric("Flights climbed", .sum),
        "DistanceWalkingRunning": Metric("Walking and running distance", .sum),
        "DistanceCycling": Metric("Cycling distance", .sum),
        "DistanceSwimming": Metric("Swimming distance", .sum),
        "DistanceWheelchair": Metric("Wheelchair distance", .sum),
        "DistanceCrossCountrySkiing": Metric("Cross-country skiing distance", .sum),
        "DistanceDownhillSnowSports": Metric("Downhill snow sports distance", .sum),
        "DistancePaddleSports": Metric("Paddling distance", .sum),
        "DistanceRowing": Metric("Rowing distance", .sum),
        "DistanceSkatingSports": Metric("Skating distance", .sum),
        "SwimmingStrokeCount": Metric("Swimming strokes", .sum),
        "PushCount": Metric("Wheelchair pushes", .sum),
        "ActiveEnergyBurned": Metric("Active energy", .sum),
        "BasalEnergyBurned": Metric("Resting energy", .sum),
        "AppleExerciseTime": Metric("Exercise", .sum),
        "AppleStandTime": Metric("Standing", .sum),
        "AppleMoveTime": Metric("Moving", .sum),
        "TimeInDaylight": Metric("Daylight", .sum),
        "EnvironmentalAudioExposure": Metric("Environmental audio", .peak),
        "EnvironmentalSoundReduction": Metric("Environmental sound reduction", .peak),
        "HeadphoneAudioExposure": Metric("Headphone audio", .peak),
        "PaddleSportsSpeed": Metric("Paddling speed", .mean),
        "RowingSpeed": Metric("Rowing speed", .mean),
        "CrossCountrySkiingSpeed": Metric("Cross-country skiing speed", .mean),
        "ElectrodermalActivity": Metric("Electrodermal activity", .mean),
        "UnderwaterDepth": Metric("Underwater depth", .peak),
        "WaterTemperature": Metric("Water temperature", .mean),
        "DietaryWater": Metric("Water", .sum),
        "DietaryEnergyConsumed": Metric("Energy consumed", .sum),
        "HeartRate": Metric("Heart rate", .mean),
        "HeartRateVariabilitySDNN": Metric("Heart rate variability (SDNN)", .mean),
        "RespiratoryRate": Metric("Respiratory rate", .mean),
        "OxygenSaturation": Metric("Oxygen saturation", .mean),
        "WalkingSpeed": Metric("Walking speed", .mean),
        "WalkingAsymmetryPercentage": Metric("Walking asymmetry", .mean),
        "WalkingDoubleSupportPercentage": Metric("Walking double support", .mean),
        "WalkingStepLength": Metric("Walking step length", .mean),
        "StairAscentSpeed": Metric("Stair ascent speed", .mean),
        "StairDescentSpeed": Metric("Stair descent speed", .mean),
        "RunningSpeed": Metric("Running speed", .mean),
        "RunningPower": Metric("Running power", .mean),
        "RunningGroundContactTime": Metric("Running ground contact time", .mean),
        "RunningStrideLength": Metric("Running stride length", .mean),
        "RunningVerticalOscillation": Metric("Running vertical oscillation", .mean),
        "CyclingSpeed": Metric("Cycling speed", .mean),
        "CyclingPower": Metric("Cycling power", .mean),
        "CyclingCadence": Metric("Cycling cadence", .mean),
        "PhysicalEffort": Metric("Physical effort", .mean),
        "AppleSleepingWristTemperature": Metric("Wrist temperature"),
        "AppleWalkingSteadiness": Metric("Walking steadiness"),
        "AppleSleepingBreathingDisturbances": Metric("Sleep breathing disturbances"),
        "RestingHeartRate": Metric("Resting heart rate"),
        "WalkingHeartRateAverage": Metric("Walking heart rate average"),
        "HeartRateRecoveryOneMinute": Metric("Heart rate recovery (1 min)"),
        "BodyMass": Metric("Weight"), "Height": Metric("Height"),
        "BodyMassIndex": Metric("Body mass index"), "BodyFatPercentage": Metric("Body fat"),
        "LeanBodyMass": Metric("Lean body mass"), "WaistCircumference": Metric("Waist circumference"),
        "BodyTemperature": Metric("Body temperature"), "BasalBodyTemperature": Metric("Basal body temperature"),
        "BloodPressureSystolic": Metric("Systolic blood pressure"),
        "BloodPressureDiastolic": Metric("Diastolic blood pressure"),
        "BloodGlucose": Metric("Blood glucose", .glucose),
        "VO2Max": Metric("VO₂ max"), "SixMinuteWalkTestDistance": Metric("Six-minute walk distance"),
        "ForcedVitalCapacity": Metric("Forced vital capacity"),
        "ForcedExpiratoryVolume1": Metric("Forced expiratory volume (1 s)"),
        "PeakExpiratoryFlowRate": Metric("Peak expiratory flow")
    ]
    // A multi-year export can repeat the same identifiers millions of times.
    // Resolve the original keys once and reuse the short names in every bin.
    private static let quantityPrefix = "HKQuantityTypeIdentifier"
    private static let quantities = Dictionary(uniqueKeysWithValues: metrics.map {
        (quantityPrefix + $0.key, (type:$0.key, metric:$0.value))
    })

    private static func unit(_ raw: String?) -> String {
        guard let raw, !raw.isEmpty else { return "" }
        // The overwhelmingly common case is a plain unit like count/min.
        // Defer Unicode whitespace handling until a boundary could need it.
        if let a = raw.utf8.first, let b = raw.utf8.last, (33...126).contains(a), (33...126).contains(b) {
            return raw
        }
        return ImportField.trimmed(raw)
    }

    private struct Key: Hashable {
        let type: String
        let source: String
        let unit: String
        let day: String
    }
    private enum SleepStage: String, CaseIterable {
        case core = "AsleepCore", deep = "AsleepDeep", rem = "AsleepREM"
        var title: String {
            switch self {
            case .core: "Core sleep"
            case .deep: "Deep sleep"
            case .rem: "REM sleep"
            }
        }
    }
    private struct SleepInterval {
        let start, end: Date
        let stage: SleepStage?
    }
    private final class Bucket {
        let date: Date
        let metric: Metric
        var count = 0
        var total = 0.0
        var error = 0.0
        var minimum = Double.infinity
        var maximum = -Double.infinity
        var sparseGlucose: [(String, Double)] = []
        var intervals: [SleepInterval] = []
        var stoodHours = Set<String>()
        init(date: Date, metric: Metric) { self.date = date; self.metric = metric }
    }

    private let drafts: ImportDrafts
    private var bins: [Key: Bucket] = [:]
    private var keys: [Key] = []
    private var retainedSamples = 0
    private var meSeen = false
    private var keyBytes = 0
    private var workout: StructuredHealthWorkout?
    private var workoutStarts = Set<StructuredHealthWorkout.SessionKey>()
    private struct PressureKey: Hashable {
        let title, source, unit: String
        let date: Date
        let value: Double
    }
    private var pressures: [PressureKey: (offset: Int, paired: Bool)] = [:]
    private var pairSource: String?
    private var pair: [StructuredItem] = []
    private static let systolic = "BloodPressureSystolic", diastolic = "BloodPressureDiastolic"

    init(drafts: ImportDrafts) { self.drafts = drafts }

    func start(_ name: String, attributes a: [String: String], depth: Int) throws {
        if depth == 3, name == "WorkoutStatistics" {
            try workout?.statistic(a)
            return
        }
        let nestedPressure = pairSource != nil && depth == 3 && name == "Record"
        guard depth == 2 || nestedPressure else {
            if name == "Record" { drafts.count("Ignored nested Apple records to avoid counting readings twice") }
            if name == "WorkoutStatistics" { drafts.count("Ignored statistics inside workout segments") }
            return
        }
        switch name {
        case "Me":
            guard !meSeen else { throw ImportIssue("Multiple Apple Health profiles found. Export one at a time.") }
            meSeen = true
            return
        case "ExportDate": return
        case "Workout":
            workout = try StructuredHealthWorkout(a, drafts: drafts)
            return
        case "Correlation" where a["type"] == "HKCorrelationTypeIdentifierBloodPressure":
            pairSource = a["sourceName"] ?? ""
            pair.removeAll(keepingCapacity: true)
            return
        case "Record": break
        default: drafts.count("Skipped Apple entries outside the supported record types"); return
        }
        let kind = a["type"] ?? "", stamp = a["startDate"] ?? ""
        let source = a["sourceName"] ?? pairSource ?? ""
        let unit = Self.unit(a["unit"])
        let raw = a["value"] ?? ""
        guard kind.utf8.count <= 512, source.utf8.count <= 2048, unit.utf8.count <= 512,
              stamp.utf8.count <= 48 else { throw ImportIssue.limit }
        if nestedPressure && !["HKQuantityTypeIdentifierBloodPressureSystolic",
                               "HKQuantityTypeIdentifierBloodPressureDiastolic"].contains(kind) {
            drafts.count("Ignored non-pressure samples inside blood pressure pairs")
            return
        }
        if kind == "HKCategoryTypeIdentifierSleepAnalysis" {
            let stage: SleepStage?
            switch raw {
            case "HKCategoryValueSleepAnalysisAsleep","HKCategoryValueSleepAnalysisAsleepUnspecified": stage = nil
            case "HKCategoryValueSleepAnalysisAsleepCore": stage = .core
            case "HKCategoryValueSleepAnalysisAsleepDeep": stage = .deep
            case "HKCategoryValueSleepAnalysisAsleepREM": stage = .rem
            default:
                drafts.count("Ignored wake, in-bed or unsupported sleep states")
                return
            }
            try addSleep(start: stamp, end: a["endDate"] ?? "", source: source, stage: stage)
            return
        }
        if kind == "HKCategoryTypeIdentifierAppleStandHour" {
            if raw == "HKCategoryValueAppleStandHourStood" {
                try addStandHour(stamp,source:source)
            } else if raw != "HKCategoryValueAppleStandHourIdle" {
                drafts.count("Ignored unknown Apple stand hour states")
            }
            return
        }
        let type:String, metric:Metric
        if let known = Self.quantities[kind] {
            (type,metric) = known
        } else {
            let prefix = Self.quantityPrefix
            guard kind.hasPrefix(prefix), kind.count > prefix.count else {
                drafts.count("Skipped unsupported Apple record categories")
                return
            }
            type = String(kind.dropFirst(prefix.count))
            metric = Metric(type, type.hasPrefix("Dietary") ? .sum : .point)
        }
        guard var value = ImportField.number(raw) else {
            drafts.count("Skipped invalid Apple quantities")
            return
        }
        var conversion = ""
        if unit == "%" {
            guard (0...1).contains(value) else {
                drafts.count("Skipped Apple percent values outside the 0–1 scale")
                return
            }
            value *= 100
            if metric.mode == .point { conversion = "HealthKit fraction \(raw) multiplied by 100 for display." }
            drafts.warn("Apple Health fractions were multiplied by 100 for percentage display.")
        }
        if metric.mode == .point {
            let date = ImportField.date(stamp)
            let item = StructuredItem(title: metric.title, date: date, value: value, unit: unit,
                                      source: source, notes: ImportField.joined(["Apple Health · \(type)",
                                          ImportField.labeled("Recorded time", stamp), conversion]))
            if nestedPressure {
                // Retain no more than three entries. A third value makes the pair ambiguous.
                if pair.count < 3 { pair.append(item) }
            } else if type == Self.systolic || type == Self.diastolic {
                try addPressure(item, pairedWith: nil)
            } else {
                try drafts.add(item)
            }
            return
        }
        guard Self.validTimestamp(stamp) else {
            drafts.count("Skipped Apple summaries with unreadable dates")
            return
        }
        let key = Key(type: type, source: source, unit: unit, day: String(stamp.prefix(10)))
        guard let bin = try bucket(key, metric) else { return }
        bin.count += 1
        // Compensated summation limits accumulation error in dense exports.
        let delta = value - bin.error
        let updated = bin.total + delta
        bin.error = (updated - bin.total) - delta
        bin.total = updated
        bin.minimum = min(bin.minimum, value)
        bin.maximum = max(bin.maximum, value)
        if metric.mode == .glucose {
            if bin.count <= 24 {
                bin.sparseGlucose.append((stamp, value))
                retainedSamples += 1
                guard retainedSamples <= 500_000 else { throw ImportIssue.limit }
            } else if bin.count == 25 {
                retainedSamples -= bin.sparseGlucose.count
                bin.sparseGlucose.removeAll()
            }
        }
    }

    func end(_ name: String, depth: Int) throws {
        if depth == 2, name == "Workout" {
            defer { workout = nil }
            try workout?.finish(seen: &workoutStarts)
            return
        }
        guard depth == 2, name == "Correlation", let source = pairSource else { return }
        defer { pairSource = nil; pair.removeAll(keepingCapacity: true) }
        guard pair.count == 2, pair[0].title != pair[1].title,
              pair[0].date != nil, pair[0].date == pair[1].date,
              pair[0].source == pair[1].source, source.isEmpty || source == pair[0].source,
              !pair[0].unit.isEmpty, pair[0].unit == pair[1].unit else {
            drafts.count("Skipped incomplete or conflicting blood pressure pairs")
            return
        }
        try addPressure(pair[0], pairedWith: pair[1])
        try addPressure(pair[1], pairedWith: pair[0])
    }

    private func addPressure(_ item: StructuredItem, pairedWith other: StructuredItem?) throws {
        guard let date = item.date, let value = item.value else { try drafts.add(item); return }
        let key = PressureKey(title: item.title, source: item.source, unit: item.unit, date: date, value: value)
        let index: Int
        if let match = pressures[key], other != nil || match.paired {
            guard !match.paired else { return }
            index = match.offset
        } else {
            index = drafts.items.count
            try drafts.add(item)
        }
        if let other, let reading = other.value {
            try drafts.annotate(index, with: "Paired with \(other.title.lowercased()) \(reading) \(other.unit).")
        }
        pressures[key] = (index, other != nil)
    }

    /// Bucket creation checks the calendar day once. Validate every time and
    /// offset without constructing millions of Calendar and Date objects.
    private static func validTimestamp(_ stamp: String) -> Bool {
        guard stamp.utf8.count == 25 else { return ImportField.date(stamp) != nil }
        let valid = stamp.utf8.withContiguousStorageIfAvailable { b -> Bool? in
            guard b[10] == 32, b[13] == 58, b[16] == 58, b[19] == 32,
                  b[20] == 43 || b[20] == 45 else { return nil }
            func number(_ i: Int) -> Int {
                guard (48...57).contains(b[i]), (48...57).contains(b[i + 1]) else { return 99 }
                return (Int(b[i]) - 48) * 10 + Int(b[i + 1]) - 48
            }
            let offset = number(21), minutes = number(23)
            return number(11) < 24 && number(14) < 60 && number(17) < 60 &&
                offset <= 14 && minutes < 60 && (offset < 14 || minutes == 0)
        }
        return (valid ?? nil) ?? (ImportField.date(stamp) != nil)
    }

    private func bucket(_ key: Key, _ metric: Metric) throws -> Bucket? {
        if let b = bins[key] { return b }
        guard let date = ImportField.date(key.day) else {
            drafts.count("Skipped Apple summaries with unreadable dates")
            return nil
        }
        keyBytes += key.type.utf8.count + key.unit.utf8.count + key.source.utf8.count
        guard bins.count + drafts.items.count < ImportDrafts.maxItems, keyBytes < 48 * 1024 * 1024 else {
            throw ImportIssue.limit
        }
        let b = Bucket(date: date, metric: metric)
        keys.append(key)
        bins[key] = b
        return b
    }

    /// The ring counts distinct qualifying hours (including roll hours).
    /// AppleStandTime is a separate quantity in minutes. Keep the recorded
    /// offset so two occurrences of the same fall-back hour remain distinct.
    private func addStandHour(_ stamp: String, source: String) throws {
        guard stamp.utf8.count >= 16, Self.validTimestamp(stamp) else {
            drafts.count("Skipped Apple stand hours without a usable time")
            return
        }
        let key = Key(type:"AppleStandHour", source:source, unit:"count", day:String(stamp.prefix(10)))
        guard let b = try bucket(key, Metric("Stand or roll hours",.stand)), b.stoodHours.count <= 25 else { return }
        let time = stamp.dropFirst(11)
        var zone = time.drop { $0 != "+" && $0 != "-" && $0 != "Z" }.replacingOccurrences(of:":",with:"")
        if zone == "Z" || zone == "-0000" { zone = "+0000" }
        b.stoodHours.insert(String(time.prefix(2)) + zone)
    }

    private func addSleep(start: String, end: String, source: String, stage: SleepStage?) throws {
        guard start.utf8.count > 10, end.utf8.count > 10,
              let s = ImportField.date(start), let e = ImportField.date(end),
              e > s, e.timeIntervalSince(s) <= 86400 else {
            drafts.count("Skipped invalid sleep intervals")
            return
        }
        let first = String(start.prefix(10)), last = String(end.prefix(10))
        func save(_ day: String, from: Date, to: Date) throws {
            guard to > from else { return }
            let key = Key(type: "SleepAnalysis", source: source, unit: "h", day: day)
            guard let b = try bucket(key, Metric("Sleep", .sleep)) else { return }
            retainedSamples += 1
            guard retainedSamples <= 500_000 else { throw ImportIssue.limit }
            b.intervals.append(SleepInterval(start: from, end: to, stage: stage))
        }
        if first == last {
            try save(first, from: s, to: e)
        } else {
            // Apple writes a numeric UTC offset. Preserve civil dates even when
            // the Mac currently uses a different time zone from the recording.
            let zone = start.hasSuffix("Z") ? "Z" : String(start.suffix(6)).replacingOccurrences(of: ":", with: "").suffix(5)
            guard (zone == "Z" || zone.first == "+" || zone.first == "-"),
                  let day1 = ImportField.date(first + "T00:00:00Z"), let day2 = ImportField.date(last + "T00:00:00Z"),
                  day2.timeIntervalSince(day1) == 86_400,
                  let midnight = ImportField.date("\(last) 00:00:00 \(zone)"), midnight >= s, midnight <= e else {
                drafts.count("Skipped sleep across ambiguous day boundaries")
                return
            }
            try save(first, from: s, to: midnight)
            try save(last, from: midnight, to: e)
        }
    }

    /// A broad "asleep" interval can span a sequence of finer stages.
    /// Merge the full set for the total, but track named stages independently.
    /// Inconsistent labels retain the union without assigning disputed minutes.
    private func sleepSummary(_ intervals: [SleepInterval]) throws -> (hours: Double, minutes: [SleepStage: Double]) {
        var end = Date.distantPast, seconds = 0.0
        var stageEnd = Date.distantPast, lastStage: SleepStage?
        var minutes = [SleepStage:Double](), conflict = false
        let sorted = try intervals.sorted {
            if Task.isCancelled { throw CancellationError() }
            return $0.start < $1.start
        }
        for (i, interval) in sorted.enumerated() {
            if i & 1023 == 0 { try Task.checkCancellation() }
            if interval.end > end {
                seconds += interval.end.timeIntervalSince(max(interval.start, end))
                end = interval.end
            }
            guard !conflict, let stage = interval.stage else { continue }
            if interval.start < stageEnd && stage != lastStage {
                conflict = true
                minutes.removeAll()
                drafts.count("Kept total sleep but skipped conflicting stages for a source and day")
                continue
            }
            guard interval.end > stageEnd else { continue }
            minutes[stage,default:0] += interval.end.timeIntervalSince(max(interval.start, stageEnd))
            lastStage = stage
            stageEnd = interval.end
        }
        return (seconds / 3600, minutes.mapValues { $0/60 })
    }

    func finish() throws {
        var summarized = false
        for (i, key) in keys.enumerated() {
            if i & 127 == 0 { try Task.checkCancellation() }
            guard let b = bins.removeValue(forKey: key) else { continue }
            if !b.sparseGlucose.isEmpty {
                for (stamp, value) in b.sparseGlucose {
                    let date = ImportField.date(stamp)
                    try drafts.add(StructuredItem(title: b.metric.title, date: date, value: value, unit: key.unit,
                        source: key.source, notes: ImportField.joined(["Apple Health · \(key.type)", "Recorded time " + stamp])))
                }
                continue
            }
            let value: Double, suffix: String, detail: String
            var stages = [SleepStage:Double]()
            switch b.metric.mode {
            case .sum:
                value = b.total
                suffix = "daily total"
                detail = "Sum of \(b.count) records by start date."
            case .mean, .glucose:
                value = b.total / Double(b.count)
                suffix = "daily mean"
                detail = "Arithmetic mean of \(b.count) samples. Minimum \(b.minimum), maximum \(b.maximum)."
            case .peak:
                // In particular, never calculate a simple mean of decibel levels.
                value = b.maximum
                suffix = "daily maximum"
                detail = "Highest recorded value among \(b.count) samples."
            case .sleep:
                (value, stages) = try sleepSummary(b.intervals)
                suffix = "daily total"
                detail = "Merged \(b.intervals.count) asleep intervals within the recorded calendar day."
            case .stand:
                guard b.stoodHours.count <= 25 else {
                    drafts.count("Skipped stand or roll counts with too many different time offsets")
                    continue
                }
                value = Double(b.stoodHours.count)
                suffix = "daily total"
                detail = "Distinct hours Apple marked as stood or rolled. Each qualifying hour counts once."
            case .point: continue
            }
            summarized = true
            let conversion = key.unit == "%" ? "HealthKit fractions multiplied by 100 for display." : ""
            try drafts.add(StructuredItem(title: "\(b.metric.title) · \(suffix)", date: b.date, value: value,
                unit: key.unit, source: key.source,
                notes: ImportField.joined(["Apple Health · \(key.type)", "Recorded day " + key.day, detail, conversion])))
            if !stages.isEmpty {
                drafts.warn("Apple sleep is split at recorded midnight. Stages are part of total sleep and may cover only some of it.")
                for stage in SleepStage.allCases {
                    guard let minutes = stages[stage] else { continue }
                    try drafts.add(StructuredItem(title:stage.title,date:b.date,value:minutes,unit:"min",source:key.source,
                        notes:ImportField.joined(["Apple Health · SleepAnalysis.\(stage.rawValue)", "Recorded day " + key.day,
                            "Merged stage intervals within the recorded calendar day. Included in total sleep."])))
                }
            }
        }
        if summarized {
            drafts.warn("Daily summaries use each source name, unit and recorded date separately. Sources can overlap. Totals may differ from Health.")
        }
    }
}
