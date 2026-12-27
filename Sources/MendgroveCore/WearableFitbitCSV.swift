import Foundation

/// A narrow subset of the newer Google Health Takeout layout. Both an
/// unmodified dated filename and the corresponding column names are needed.
extension FitbitImport.Series {
    init?(googleCSV filename: String) {
        let name = filename.lowercased()
        guard name.hasSuffix(".csv"), let separator = name.lastIndex(of: "_") else { return nil }
        let day = String(name[name.index(after: separator)...].dropLast(4))
        guard day.hasPrefix("20"), Day.date(day) != nil else { return nil }
        switch name[..<separator] {
        case "steps": self = .steps
        case "heart_rate": self = .pulse
        case "usersleeps": self = .sleep
        default: return nil
        }
    }

    func acceptsGoogleFolder(_ folder: String, subfolder: String?) -> Bool {
        switch self {
        case .steps:
            return folder == "physical activity_googledata" && (subfolder == nil || subfolder == "steps")
        case .pulse:
            return folder == "physical activity_googledata" &&
                (subfolder == nil || subfolder == "heart rate" || subfolder == "heart_rate")
        case .sleep:
            return folder == "health fitness data_googledata" &&
                (subfolder == nil || subfolder == "usersleeps" || subfolder == "sleep")
        }
    }
}

extension FitbitImport {
    static func readCSVIfRecognized(_ text: String, filename: String) throws -> StructuredResult? {
        guard let series = Series(googleCSV: filename) else { return nil }
        let reader = Reader(archive: false)
        guard try reader.addCSV(text, series: series) else { return nil }
        var result = try reader.finish()
        if result.warnings.contains(where: { $0.hasPrefix("Skipped") }) {
            result.excludeOriginal = true
        }
        return result
    }

    struct GoogleCSV {
        enum Value {
            case sample(day: Int, second: Int, value: Int)
            case sleep(WatchJSON.Object, id: String)
            case skip(String)
        }

        let series: Series
        let width: Int
        private let timestamp: Int
        private let measurement: Int
        private let confidence: Int?
        private let sleepEnd: Int?
        private let sleepOffset: Int?
        private let sleepID: Int?
        private let awake: Int?
        var filtersConfidence: Bool { confidence != nil }

        init?(_ header: [String], series: Series) throws {
            let names = header.map { $0.keyForm.replacingOccurrences(of: "_", with: " ") }
            let clock = series == .sleep ? "sleep start" : "timestamp"
            let field = series == .sleep ? "minutes asleep" : series == .steps ? "steps" : "beats per minute"
            guard let time = names.firstIndex(of: clock), let value = names.firstIndex(of: field),
                  !names.contains("title"), !names.contains("measurement") else { return nil }
            guard Set(names).count == names.count, !names.contains(where: isIdentityKey) else {
                throw ImportIssue("The Google Health spreadsheet includes account labels or duplicate columns. Choose one person’s original export.")
            }
            if series != .sleep {
                let metadata = ["source", "source type", "device", "device id", "device name", "device type",
                                "data source", "recording method", "origin", "data origin"]
                let allowed = Set(metadata + [clock, field] + (series == .pulse ? ["confidence"] : []))
                guard names.allSatisfy(allowed.contains) else { return nil }
            }
            self.series = series
            self.width = names.count
            self.timestamp = time
            self.measurement = value
            confidence = names.firstIndex(of: "confidence")
            sleepEnd = names.firstIndex(of: "sleep end")
            sleepOffset = names.firstIndex(of: "end utc offset")
            sleepID = names.firstIndex(of: "sleep id")
            awake = names.firstIndex(of: "minutes awake")
            if series == .sleep && (sleepEnd == nil || sleepOffset == nil || sleepID == nil) { return nil }
        }

        func read(_ row: [String]) throws -> Value {
            guard row.count == width else {
                throw ImportIssue("The Google Health spreadsheet has inconsistent columns. Choose an unmodified export.")
            }
            if series == .sleep { return sleep(row) }
            guard let time = Self.sampleTime(row[timestamp]), series != .steps || time.second.isMultiple(of: 60) else {
                return .skip("Skipped Google Health samples without a supported UTC timestamp")
            }
            if let confidence, ![2, 3].contains(Self.integer(row[confidence])) {
                return .skip("Skipped low, missing or invalid Fitbit confidence")
            }
            let limits = series == .pulse ? 1...300 : 0...1_000_000
            guard let value = Self.integer(row[measurement]), limits.contains(value) else {
                return .skip("Skipped invalid Google Health sample values")
            }
            return .sample(day: time.day, second: time.second, value: value)
        }

        private static func integer(_ input: String) -> Int? {
            guard input.utf8.count <= 24 else { return nil }
            if let value = Int(input) { return value }
            guard let value = ImportField.number(input) else { return nil }
            return Int(exactly: value)
        }

        /// The samples use UTC. Parsing the fixed fields avoids calendar
        /// allocation for every second. The reader validates each calendar day.
        private static func sampleTime(_ text: String) -> (day: Int, second: Int)? {
            guard (20...29).contains(text.utf8.count) else { return nil }
            let b = Array(text.utf8)
            func pair(_ i: Int) -> Int? {
                guard (48...57).contains(b[i]), (48...57).contains(b[i+1]) else { return nil }
                return (Int(b[i])-48) * 10 + Int(b[i+1])-48
            }
            guard b[4] == 45, b[7] == 45, b[10] == 84 || b[10] == 32, b[13] == 58, b[16] == 58,
                  pair(0) == 20, let year = pair(2), let month = pair(5), (1...12).contains(month),
                  let day = pair(8), (1...31).contains(day), let hour = pair(11), hour < 24,
                  let minute = pair(14), minute < 60, let second = pair(17), second < 60 else { return nil }
            if b.count == 20 {
                guard b[19] == 90 else { return nil }
            } else {
                let zone = b[19...]
                guard zone.elementsEqual("+0000".utf8) || zone.elementsEqual("+00:00".utf8) ||
                        (zone.first == 46 && zone.last == 90 && zone.count > 2 &&
                         zone.dropFirst().dropLast().allSatisfy { $0 == 48 }) else { return nil }
            }
            return ((2000 + year) * 10000 + month * 100 + day, hour * 3600 + minute * 60 + second)
        }

        private func sleep(_ row: [String]) -> Value {
            guard let sleepEnd, let sleepOffset, let sleepID else { return .skip("Skipped incomplete sleep records") }
            let start = row[timestamp].replacingOccurrences(of: " ", with: "T")
            let end = row[sleepEnd].replacingOccurrences(of: " ", with: "T")
            let id = row[sleepID]
            let zones = ["Z", "+00:00", "+0000"]
            guard !id.isEmpty, id.utf8.count <= 128, zones.contains(where: start.hasSuffix),
                  zones.contains(where: end.hasSuffix), let wake = ImportField.date(end),
                  let offset = Self.wakeOffset(row[sleepOffset]) else {
                return .skip("Skipped Google Health sleep records without an identifier, UTC times or wake offset")
            }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = offset
            let parts = calendar.dateComponents([.year, .month, .day], from: wake)
            let day = String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
            var fields: WatchJSON.Object = ["dateOfSleep": day, "minutesAsleep": row[measurement],
                                            "startTime": start, "endTime": end]
            if let awake, !row[awake].isEmpty { fields["minutesAwake"] = row[awake] }
            return .sleep(fields, id: id)
        }

        private static func wakeOffset(_ raw: String) -> TimeZone? {
            if raw == "Z" { return TimeZone(secondsFromGMT: 0) }
            guard raw.utf8.count == 5 || raw.utf8.count == 6, raw.first == "+" || raw.first == "-" else { return nil }
            let bytes = Array(raw.utf8)
            guard bytes.count == 5 || bytes[3] == 58,
                  let hours = Int(raw.dropFirst().prefix(2)), let minutes = Int(raw.suffix(2)),
                  raw.dropFirst().prefix(2).allSatisfy(\.isNumber), raw.suffix(2).allSatisfy(\.isNumber),
                  hours <= 14, minutes < 60, hours != 14 || minutes == 0 else { return nil }
            return TimeZone(secondsFromGMT: (hours * 3600 + minutes * 60) * (raw.first == "-" ? -1 : 1))
        }
    }
}
