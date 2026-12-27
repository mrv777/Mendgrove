import Foundation

/// Retain only the explicit fields of one top-level Workout. A direct total
/// takes precedence over a statistic, never the sum of both. Metadata, events,
/// route files and per-segment quantities do not enter the working set.
final class StructuredHealthWorkout {
    struct SessionKey: Hashable {
        let source: String
        let date: Date
    }

    private enum Field: String, CaseIterable {
        case duration = "Workout duration"
        case distance = "Workout distance"
        case energy = "Workout energy"
        case average = "Workout average heart rate"
        case peak = "Workout peak heart rate"
        case power = "Workout average power"
    }

    private struct Quantity: Equatable {
        let value: Double
        let unit: String
        let statistic: String?
        let conversion: String
    }

    private let drafts: ImportDrafts
    private let source, sport, stamp: String
    private let start: Date
    private var values = [Field: Quantity]()
    private var conflicts = Set<Field>()

    init?(_ attributes: [String: String], drafts: ImportDrafts) throws {
        self.drafts = drafts
        let name = attributes["sourceName"] ?? ""
        let identifier = attributes["workoutActivityType"] ?? ""
        stamp = attributes["startDate"] ?? ""
        let end = attributes["endDate"] ?? ""
        guard name.utf8.count <= 2048, identifier.utf8.count <= 256,
              stamp.utf8.count <= 48, end.utf8.count <= 48 else { throw ImportIssue.limit }
        guard let date = Self.instant(stamp), end.isEmpty || Self.instant(end).map({ $0 >= date }) == true else {
            drafts.count("Skipped Apple workouts without valid start and end times or offsets")
            return nil
        }
        start = date
        let prefix = "HKWorkoutActivityType"
        let raw = String(identifier.dropFirst(prefix.count))
        if identifier.hasPrefix(prefix), !raw.isEmpty, raw.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) }) {
            sport = raw.replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression)
        } else {
            sport = "Other"
            drafts.count("Apple workouts without a recognized activity label")
        }
        source = (name.isEmpty ? "Apple Health" : name) + " · " + sport
        guard source.utf8.count <= 2048 else { throw ImportIssue.limit }
        try take(.duration, raw: attributes["duration"], unit: attributes["durationUnit"])
        try take(.distance, raw: attributes["totalDistance"], unit: attributes["totalDistanceUnit"])
        try take(.energy, raw: attributes["totalEnergyBurned"], unit: attributes["totalEnergyBurnedUnit"])
    }

    private static func instant(_ stamp: String) -> Date? {
        guard stamp.count >= 16, stamp.hasSuffix("Z") || stamp.dropFirst(10).contains(where: { $0 == "+" || $0 == "-" })
        else { return nil }
        return ImportField.date(stamp)
    }

    func statistic(_ attributes: [String: String]) throws {
        let type = attributes["type"] ?? "", unit = attributes["unit"]
        guard type.utf8.count <= 512 else { throw ImportIssue.limit }
        let prefix = "HKQuantityTypeIdentifier"
        guard type.hasPrefix(prefix) else { return }
        let key = String(type.dropFirst(prefix.count))
        switch key {
        case "DistanceWalkingRunning", "DistanceCycling", "DistanceSwimming", "DistanceWheelchair",
             "DistanceCrossCountrySkiing", "DistanceDownhillSnowSports", "DistancePaddleSports",
             "DistanceRowing", "DistanceSkatingSports":
            try take(.distance, raw: attributes["sum"], unit: unit, statistic: key)
        case "ActiveEnergyBurned":
            try take(.energy, raw: attributes["sum"], unit: unit, statistic: key)
        case "HeartRate":
            try take(.average, raw: attributes["average"], unit: unit, statistic: key)
            try take(.peak, raw: attributes["maximum"], unit: unit, statistic: key)
        case "RunningPower", "CyclingPower":
            try take(.power, raw: attributes["average"], unit: unit, statistic: key)
        default: break
        }
    }

    private func take(_ field: Field, raw: String?, unit: String?, statistic: String? = nil) throws {
        guard let raw, !conflicts.contains(field) else { return }
        if let existing = values[field], existing.statistic == nil { return }
        guard raw.utf8.count <= 96, (unit?.utf8.count ?? 0) <= 512 else { throw ImportIssue.limit }
        var unit = ImportField.trimmed(unit)
        guard var value = ImportField.number(raw), value >= 0, !unit.isEmpty, !unit.contains(where: \.isNewline),
              value > 0 || (field != .duration && field != .average && field != .peak) else {
            drafts.count("Skipped invalid or unitless Apple workout values")
            return
        }
        var conversion = ""
        if field == .duration {
            switch unit {
            case "min": break
            case "s", "sec": value /= 60
            case "ms": value /= 60_000
            case "h", "hr": value *= 60
            default:
                drafts.count("Skipped Apple workout durations with unknown units")
                return
            }
            if unit != "min" { conversion = "Duration converted from \(raw) \(unit) to minutes." }
            unit = "min"
        }
        let quantity = Quantity(value: value, unit: unit, statistic: statistic, conversion: conversion)
        if let existing = values[field], existing != quantity {
            conflicts.insert(field)
            values.removeValue(forKey: field)
            drafts.count("Skipped conflicting Apple workout statistics")
        } else {
            values[field] = quantity
        }
    }

    func finish(seen: inout Set<SessionKey>) throws {
        if let mean = values[.average], let peak = values[.peak], mean.unit != peak.unit || mean.value > peak.value {
            values.removeValue(forKey: .average)
            values.removeValue(forKey: .peak)
            drafts.count("Skipped inconsistent Apple workout heart rate statistics")
        }
        guard !values.isEmpty else {
            drafts.count("Skipped Apple workouts without supported measurements")
            return
        }
        // The session table groups by source, sport and start instant. If a
        // second session is indistinguishable, do not splice its fields into
        // the first or use an arbitrary field from each.
        guard seen.count < ImportDrafts.maxItems else { throw ImportIssue.limit }
        guard seen.insert(SessionKey(source: source.keyForm, date: start)).inserted else {
            drafts.count("Skipped additional Apple workouts with the same source, sport and start time")
            return
        }
        drafts.warn("Apple workouts use reported totals or direct statistics. Daily readings can include the same activity. Routes and workout segments are excluded.")
        for field in Field.allCases {
            guard let quantity = values[field] else { continue }
            let notes = ImportField.joined(["Apple Health · Workout · " + sport, "Recorded time " + stamp,
                quantity.statistic.map { "Workout statistic · " + $0 } ?? "Reported workout total", quantity.conversion])
            try drafts.add(StructuredItem(title: field.rawValue, date: start, value: quantity.value,
                                          unit: quantity.unit, source: source, notes: notes))
        }
    }
}
