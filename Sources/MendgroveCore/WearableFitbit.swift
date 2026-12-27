import Foundation

/// JSON arrays from Fitbit's Physical Activity or Google Takeout
/// Global Export Data folders. Scalar step values have no unit in the row,
/// so never infer the file type from the JSON payload alone.
enum FitbitImport {
    private static let identities: Set<String> = {
        var names: Set<String> = ["userprofileid", "fitbituserid", "googleaccountid", "email", "familymemberid"]
        for kind in ["user", "patient", "person", "account", "member", "profile", "subject", "wearer", "owner"] {
            for suffix in ["", "name", "id", "email"] { names.insert(kind + suffix) }
        }
        return names
    }()

    static func isIdentityKey(_ key: String) -> Bool {
        guard key.utf8.count <= 128 else { return false }
        return identities.contains(key.lowercased().filter { $0.isLetter || $0.isNumber })
    }

    enum Series: String {
        case pulse = "heart_rate", steps, sleep

        init?(filename: String) {
            let name = (filename as NSString).lastPathComponent.lowercased()
            guard name.hasSuffix(".json"), let separator = name.firstIndex(of: "-"),
                  let series = Series(rawValue: String(name[..<separator])) else { return nil }
            let day = name[name.index(after: separator)...].dropLast(5)
            guard day.hasPrefix("20"), Day.date(String(day)) != nil else { return nil }
            self = series
        }
    }

    static func readIfRecognized(_ data: Data, filename: String) throws -> StructuredResult? {
        guard let series = Series(filename: filename), WatchJSON.isArray(data) else { return nil }
        try Task.checkCancellation()
        guard data.count <= 32 << 20 else { throw ImportIssue.textSize }
        guard let bracket = data.firstIndex(of: 91),
              data[data.index(after: bracket)...].first(where: { ![9, 10, 13, 32].contains($0) }) == 123 else { return nil }
        let reader = Reader(archive: false)
        guard try reader.add(data, series: series) else { return nil }
        return try reader.finish()
    }

    /// One accumulator for the selection, even when several members straddle
    /// the same midnight. Only the sample timestamp identifies its day.
    final class Reader {
        private struct Key: Hashable {
            let day: Int
            let series: Series
        }

        private let drafts = ImportDrafts()
        private let archive: Bool
        private var samples = [Key: Samples]()
        private var dates = Set<Int>()
        private var sleep = SleepLogs()
        private var present = Set<Series>()
        private var google = Set<Series>()
        private var noConfidenceColumn = false
        private var rows = 0

        init(archive: Bool) {
            self.archive = archive
            if archive {
                drafts.disallowOriginal()
                drafts.warn("Only supported Fitbit files were read. The full Takeout archive stays outside the library. Check that the records belong to one person.")
            }
        }

        func repeatedFile() { drafts.count("Skipped identical copies of Fitbit files") }

        func warnLegacyOverlap() {
            drafts.warn("Google Health spreadsheets and older Fitbit JSON contain the same measurement. Only the spreadsheets were used for that measurement. Check the covered dates before saving.")
        }

        private func append(_ value: Int, day: Int, second: Int, series: Series) throws {
            dates.insert(day)
            guard dates.count <= 4096 else { throw Self.limit }
            let key = Key(day: day, series: series)
            samples[key, default: Samples()].add(value, at: second, pulse: series == .pulse)
        }

        @discardableResult
        func addCSV(_ text: String, series: Series) throws -> Bool {
            enum Unrecognized: Error { case header }
            try Task.checkCancellation()
            guard text.utf8.count <= 32 << 20 else { throw ImportIssue.textSize }
            var columns: GoogleCSV?
            var current = 0
            do {
                try StructuredCSV.rows(text) { row in
                    if row.count == 1 && row[0].isEmpty { return }
                    guard let layout = columns else {
                        guard let layout = try GoogleCSV(row, series: series) else { throw Unrecognized.header }
                        columns = layout
                        if series == .pulse && !layout.filtersConfidence { noConfidenceColumn = true }
                        return
                    }
                    rows += 1
                    current += 1
                    guard rows <= 10_000_000, current <= 1_000_000 else { throw Self.limit }
                    switch try layout.read(row) {
                    case .sample(let day, let second, let value):
                        try append(value, day: day, second: second, series: series)
                    case .sleep(let fields, let id):
                        try sleep.add(fields, drafts, googleID: id)
                        if archive && sleep.overArchiveLimit { throw Self.limit }
                    case .skip(let message): drafts.count(message)
                    }
                }
            } catch Unrecognized.header { return false }
            guard columns != nil else { return false }
            google.insert(series)
            present.insert(series)
            return true
        }

        @discardableResult
        func add(_ data: Data, series: Series) throws -> Bool {
            try Task.checkCancellation()
            let start = rows
            var recognized = false
            try WatchJSON.rows(data) { row in
                rows += 1
                guard rows <= 10_000_000 else { throw Self.limit }
                let sample = series != .sleep && row.count == 2 && row["dateTime"] != nil && row["value"] != nil
                guard sample || (row["resourceType"] == nil && row["calendarDate"] == nil &&
                    !row.keys.contains(where: isIdentityKey)) else {
                    if archive {
                        throw ImportIssue("The Fitbit ZIP contains a different record type or account identity. Choose a single person’s unmodified export.")
                    }
                    drafts.disallowOriginal()
                    drafts.count("Skipped entries with another format or account identity")
                    return
                }
                if series == .sleep {
                    guard row["dateOfSleep"] is String, row["minutesAsleep"] != nil else {
                        drafts.disallowOriginal()
                        drafts.count("Skipped unrecognized sleep entries")
                        return
                    }
                    recognized = true
                    try sleep.add(row, drafts)
                    if archive && sleep.overArchiveLimit { throw Self.limit }
                    return
                }
                guard row.count == 2, let text = row["dateTime"] as? String,
                      let raw = row["value"], let stamp = timestamp(text) else {
                    drafts.disallowOriginal()
                    drafts.count("Skipped entries without a Fitbit timestamp and value")
                    return
                }
                let value: Int
                if series == .pulse {
                    guard let pulse = raw as? WatchJSON.Object, pulse["bpm"] != nil,
                          pulse.keys.allSatisfy({ $0 == "bpm" || $0 == "confidence" }) else {
                        drafts.disallowOriginal()
                        drafts.count("Skipped unrecognized heart rate entries")
                        return
                    }
                    recognized = true
                    guard let confidence = whole(pulse["confidence"], 0...3), confidence >= 2 else {
                        drafts.count("Skipped low, missing or invalid Fitbit confidence")
                        return
                    }
                    guard let bpm = whole(pulse["bpm"], 1...300) else {
                        drafts.count("Skipped invalid Fitbit heart rate samples")
                        return
                    }
                    value = bpm
                } else {
                    guard raw is String || raw is NSNumber, stamp.second.isMultiple(of: 60) else {
                        drafts.disallowOriginal()
                        drafts.count("Skipped unrecognized step intervals")
                        return
                    }
                    recognized = true
                    guard let steps = whole(raw, 0...1_000_000) else {
                        drafts.count("Skipped invalid Fitbit step counts")
                        return
                    }
                    value = steps
                }
                try append(value, day: stamp.day, second: stamp.second, series: series)
            }
            if recognized { present.insert(series) }
            if archive, rows != start, !recognized {
                throw ImportIssue("A dated Fitbit file in the ZIP has an unsupported layout. Choose the individual supported JSON files.")
            }
            return recognized
        }

        private static let limit = ImportIssue("This Fitbit history exceeds the review limit. Choose a smaller export or individual JSON files.")

        func finish() throws -> StructuredResult {
            try Task.checkCancellation()
            if !google.isDisjoint(with: [.pulse, .steps]) {
                drafts.warn("Google Health spreadsheets use UTC days for heart rate and steps. Totals may differ from your watch’s local calendar days or cover a partial day.")
            }
            if !present.subtracting(google).isDisjoint(with: [.pulse, .steps]) {
                drafts.warn("Fitbit days use the dates written in the samples. No time zone was assumed. This selection can contain partial days that overlap other exports.")
            }
            if present.contains(.pulse) {
                let filter = noConfidenceColumn ? "Some spreadsheets lack a confidence column. Where supplied, only confidence 2 or 3 was kept." :
                    "Only confidence 2 or 3 was kept."
                drafts.warn("Heart rate uses an arithmetic mean of distinct samples. \(filter) Gaps and uneven intervals can affect the mean.")
            }
            if present.contains(.steps) {
                drafts.warn("Steps are summed across distinct recorded minute intervals. Missing intervals can change the total.")
            }
            let ordered = samples.keys.sorted { $0.day == $1.day ? $0.series.rawValue < $1.series.rawValue : $0.day < $1.day }
            for key in ordered {
                try Task.checkCancellation()
                let day = String(format: "%04d-%02d-%02d", key.day / 10000, (key.day / 100) % 100, key.day % 100)
                guard let date = Day.date(day) else {
                    drafts.count("Skipped invalid Fitbit dates")
                    continue
                }
                guard var group = samples.removeValue(forKey: key) else { continue }
                try group.finish(pulse: key.series == .pulse, date: date, day: day, drafts: drafts,
                                 utc: google.contains(key.series), confidenceMissing: noConfidenceColumn)
            }
            if present.contains(.sleep) { try sleep.finish(drafts, google: google.contains(.sleep)) }
            var result = try drafts.result()
            result.sourceFormat = "Fitbit"
            return result
        }
    }

    private static func whole(_ raw: Any?, _ bounds: ClosedRange<Int>) -> Int? {
        guard let value = WatchJSON.number(raw), let integer = Int(exactly: value), bounds.contains(integer) else { return nil }
        return integer
    }

    /// Fitbit's slash dates use month/day/year, independent of the Mac's region.
    /// Keep the civil components, including dates on either side of midnight.
    private static func timestamp(_ text: String) -> (day: Int, second: Int)? {
        guard text.utf8.count == 17 || text.utf8.count == 19 else { return nil }
        let bytes = Array(text.utf8), time = bytes.count - 8
        func pair(_ i: Int) -> Int? {
            guard (48...57).contains(bytes[i]), (48...57).contains(bytes[i+1]) else { return nil }
            return (Int(bytes[i])-48) * 10 + Int(bytes[i+1])-48
        }
        guard bytes[2] == 47, bytes[5] == 47, bytes[time-1] == 32,
              bytes[time+2] == 58, bytes[time+5] == 58,
              time == 9 || pair(6) == 20,
              let month = pair(0), (1...12).contains(month),
              let day = pair(3), (1...31).contains(day),
              let year = pair(time-3), let hour = pair(time), hour < 24,
              let minute = pair(time+3), minute < 60, let second = pair(time+6), second < 60 else { return nil }
        return ((2000 + year) * 10000 + month * 100 + day, hour * 3600 + minute * 60 + second)
    }

    /// Ten million four-byte samples fit in 40 MB before array spare capacity.
    /// Store minute + count (11 + 20 bits) or second + bpm (17 + 9 bits).
    /// Input often arrives in order. Sort only a day with out-of-order blocks.
    private struct Samples {
        private var entries = [UInt32]()
        private var ordered = true

        mutating func add(_ value: Int, at second: Int, pulse: Bool) {
            let encoded = UInt32(pulse ? (second << 9) | value : ((second / 60) << 20) | value)
            if let last = entries.last, encoded < last { ordered = false }
            entries.append(encoded)
        }

        mutating func finish(pulse: Bool, date: Date, day: String, drafts: ImportDrafts,
                             utc: Bool, confidenceMissing: Bool) throws {
            if !ordered {
                var comparisons = 0
                try entries.sort {
                    comparisons += 1
                    if comparisons & 8191 == 0 { try Task.checkCancellation() }
                    return $0 < $1
                }
            }
            let shift = pulse ? 9 : 20
            let mask = UInt32((1 << shift) - 1)
            var last: UInt32?, total = 0, count = 0
            var stats = WatchAggregate()
            for (index, entry) in entries.enumerated() {
                if index & 2047 == 0 { try Task.checkCancellation() }
                if let last, last >> shift == entry >> shift {
                    guard entry == last else {
                        let metric = pulse ? "heart rate" : "step"
                        drafts.count("Skipped Fitbit \(metric) days with conflicting values for one timestamp")
                        return
                    }
                    drafts.count("Skipped identical Fitbit timestamps")
                    continue
                }
                let value = Int(entry & mask)
                if pulse { stats.add(Double(value)) }
                else { total += value }
                last = entry
                count += 1
            }
            let basis = utc ? " · UTC day" : ""
            if pulse {
                if let mean = stats.mean {
                    let confidence = confidenceMissing ? "Confidence unavailable for some samples" : "Confidence 2–3"
                    try emit("Heart rate · daily mean", mean, "bpm", date, day,
                             "Arithmetic mean · \(stats.description) bpm · \(confidence)\(basis)", drafts)
                }
            } else {
                try emit("Steps", Double(total), "steps", date, day,
                         "Sum of \(count) recorded minute intervals\(basis)", drafts)
            }
        }
    }

    private struct SleepLogs {
        private struct Clock: Hashable {
            let date: Date
            let zoned: Bool
        }
        private struct Episode: Equatable {
            let start: Clock?
            let end: Clock?
            let asleep: Int
            let awake: Int?
            let stages: [Int]?
        }
        private var days: [String: [Episode]] = [:]
        private var byID: [String: (day: String, episode: Episode)] = [:]
        private var startDays: [Clock: String] = [:]
        private var conflicts = Set<String>()
        private var count = 0
        var overArchiveLimit: Bool { count > 32_768 || days.count > 4096 }

        // Comparing two offset-free Fitbit clock strings should give the same
        // ordering on a different Mac, including on daylight saving boundaries.
        private func time(_ raw: Any?) -> Clock? {
            guard let text = raw as? String, text.utf8.count <= 48, text.contains("T") else { return nil }
            let clock = text.dropFirst(10)
            let zoned = clock.contains("+") || clock.contains("-") || clock.hasSuffix("Z")
            guard let date = ImportField.date(zoned ? text : text + "Z") else { return nil }
            return Clock(date: date, zoned: zoned)
        }

        mutating func add(_ row: WatchJSON.Object, _ drafts: ImportDrafts, googleID: String? = nil) throws {
            guard let day = row["dateOfSleep"] as? String, Day.date(day) != nil,
                  let asleep = whole(row["minutesAsleep"], 1...1440) else {
                drafts.count("Skipped invalid Fitbit sleep dates or minutes asleep")
                return
            }
            let inBed = whole(row["timeInBed"], asleep...1440)
            if row["timeInBed"] != nil, inBed == nil {
                drafts.count("Skipped inconsistent Fitbit sleep durations")
                return
            }
            let start = time(row["startTime"]), end = time(row["endTime"])
            if row["startTime"] != nil || row["endTime"] != nil {
                guard let start, let end, start.zoned == end.zoned, start.date < end.date else {
                    drafts.count("Skipped invalid Fitbit sleep intervals")
                    return
                }
            }
            let awake = whole(row["minutesAwake"], 0...((inBed ?? 1440) - asleep))
            if row["minutesAwake"] != nil && awake == nil { drafts.count("Omitted invalid Fitbit awake minutes") }
            var stages: [Int]?
            if let levels = row["levels"] as? WatchJSON.Object, let summary = levels["summary"] as? WatchJSON.Object {
                let values = ["deep", "light", "rem"].compactMap { name in
                    whole((summary[name] as? WatchJSON.Object)?["minutes"], 0...asleep)
                }
                if values.count == 3, values.reduce(0, +) == asleep { stages = values }
                else if !values.isEmpty { drafts.count("Omitted incomplete or inconsistent Fitbit sleep stages") }
            }
            let episode = Episode(start: start, end: end, asleep: asleep, awake: awake, stages: stages)
            var identifier = googleID
            if let raw = row["logId"] {
                let id = (raw as? String) ?? (raw as? NSNumber)?.stringValue ?? ""
                guard !id.isEmpty, id.utf8.count <= 64, id.utf8.allSatisfy({ (48...57).contains($0) }),
                      WatchJSON.number(raw) != nil else {
                    drafts.count("Skipped invalid Fitbit sleep identifiers")
                    return
                }
                identifier = id
            }
            if let id = identifier {
                if let old = byID[id] {
                    if old.day == day && old.episode == episode { drafts.count("Skipped repeated Fitbit sleep logs") }
                    else { conflicts.insert(old.day); conflicts.insert(day) }
                    return
                }
                byID[id] = (day, episode)
            }
            if let start {
                if let date = startDays[start], date != day {
                    conflicts.insert(date)
                    conflicts.insert(day)
                }
                startDays[start] = day
            }
            count += 1
            guard count <= ImportDrafts.maxItems else { throw ImportIssue.limit }
            days[day, default: []].append(episode)
        }

        func finish(_ drafts: ImportDrafts, google: Bool) throws {
            let basis = google ? "the wake date in each session’s recorded end offset" : "Fitbit’s reported date"
            drafts.warn("Sleep uses minutes asleep on \(basis), including separate naps. Check for missing sessions and overlap with other exports.")
            for day in days.keys.sorted() {
                try Task.checkCancellation()
                guard let date = Day.date(day), let logs = days[day] else { continue }
                var valid = [Episode]()
                var ambiguous = conflicts.contains(day)
                var comparisons = 0
                let ordered = try logs.sorted {
                    comparisons += 1
                    if comparisons & 8191 == 0 { try Task.checkCancellation() }
                    return ($0.start?.date ?? .distantPast) < ($1.start?.date ?? .distantPast)
                }
                for (index, log) in ordered.enumerated() {
                    if index & 2047 == 0 { try Task.checkCancellation() }
                    if let prior = valid.last {
                        if log.start != nil && log == prior { drafts.count("Skipped repeated Fitbit sleep intervals"); continue }
                        guard let start = log.start, let end = prior.end, end.zoned == start.zoned, end.date <= start.date else {
                            ambiguous = true
                            break
                        }
                    }
                    valid.append(log)
                }
                let minutes = valid.reduce(0) { $0 + $1.asleep }
                guard !ambiguous, (1...1440).contains(minutes) else {
                    drafts.count("Skipped days with conflicting, overlapping or undated sleep intervals")
                    continue
                }
                var detail = valid.count == 1 ? "One recorded sleep session" : "\(valid.count) separate sleep sessions"
                if google { detail += " · Wake date at recorded offset" }
                try emit("Sleep", Double(minutes)/60, "hr", date, day, "\(minutes) minutes asleep · \(detail)", drafts)
                if valid.allSatisfy({ $0.stages != nil }) {
                    for (i, title) in ["Deep sleep", "Light sleep", "REM sleep"].enumerated() {
                        let total = valid.reduce(0) { $0 + ($1.stages?[i] ?? 0) }
                        try emit(title, Double(total), "min", date, day, detail, drafts)
                    }
                }
                let awake = valid.compactMap(\.awake)
                let awakeTotal = awake.reduce(0, +)
                if awake.count == valid.count, awakeTotal + minutes <= 1440 {
                    try emit("Awake during sleep", Double(awakeTotal), "min", date, day, detail, drafts)
                }
            }
        }
    }

    private static func emit(_ title: String, _ value: Double, _ unit: String, _ date: Date,
                             _ day: String, _ detail: String, _ drafts: ImportDrafts) throws {
        var item = StructuredItem(title: title, date: date, value: value, unit: unit, source: "Fitbit",
                                  notes: WearableImport.notes(title, day: day, detail: detail))
        item.anonymousGroup = 0
        try drafts.add(item)
    }
}
