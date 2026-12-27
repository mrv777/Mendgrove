import Foundation

/// Recognize specific English export layouts by their columns, never the filename.
/// Timed events stay distinct. Daily reports use the same overlap keys as FIT and JSON.
final class WearableCSV {
    private enum Layout {
        case activities, weight, pressure, fitbit, body, oura, whoop

        init?(_ names: Set<String>) {
            func all(_ keys: String...) -> Bool { names.isSuperset(of: keys) }
            func any(_ keys: String...) -> Bool { !names.isDisjoint(with: keys) }
            if all("activitytype", "date", "time"), any("favorite", "avghr", "maxhr") || all("distance", "calories"),
               any("distance", "calories", "avgpower", "avghr") { self = .activities }
            else if all("weight", "bmi"), any("time", "date"), any("change", "skeletalmusclemass", "bodywater", "bodyfat") {
                self = .weight
            } else if any("time", "date"), all("systolic", "diastolic") || all("bloodpressure", "pulse") {
                self = .pressure
            } else if all("date", "steps", "caloriesburned"), any("minuteslightlyactive", "minutesfairlyactive", "activitycalories") {
                self = .fitbit
            } else if all("date", "weight", "bmi", "fat") { self = .body }
            else if all("date", "readinessscore", "sleepscore"), any("activityscore", "totalsleepduration", "averagerestingheartrate") {
                self = .oura
            } else if all("cyclestarttime", "cycletimezone", "recoveryscore", "restingheartrate", "heartratevariability") {
                self = .whoop
            } else { return nil }
        }

        var daily: Bool { self == .fitbit || self == .body || self == .oura || self == .whoop }
        var source: String {
            switch self {
            case .activities, .weight: "Garmin Connect"
            case .pressure: "Blood pressure"
            case .fitbit, .body: "Fitbit"
            case .oura: "Oura"
            case .whoop: "WHOOP"
            }
        }

        /// The third field gives a documented unit for an otherwise bare column.
        /// Empty means units must appear in the header or in the individual value.
        var metrics: [String: (String, String, String)] {
            switch self {
            case .activities: [
                "time": ("Workout duration", "min", ""),
                "distance": ("Workout distance", "km", ""),
                "calories": ("Workout energy", "kcal", "kcal"),
                "avghr": ("Workout average heart rate", "bpm", "bpm"),
                "maxhr": ("Workout peak heart rate", "bpm", "bpm"),
                "totalascent": ("Workout ascent", "m", ""),
                "avgpower": ("Workout average power", "W", "w")
            ]
            case .weight, .body: [
                "weight": ("Weight", "kg", ""), "bmi": ("BMI", "kg/m²", "kg/m²"),
                "bodyfat": ("Body fat", "%", ""), "fat": ("Body fat", "%", "%"),
                "bodywater": ("Body water", "%", ""), "bonemass": ("Bone mass", "kg", ""),
                "skeletalmusclemass": ("Skeletal muscle mass", "kg", "")
            ]
            case .pressure: ["pulse": ("Heart rate", "bpm", "bpm")]
            case .fitbit: [
                "steps": ("Steps", "steps", "steps"), "floors": ("Floors climbed", "floors", "floors"),
                "distance": ("Daily distance", "km", ""), "caloriesburned": ("Total energy", "kcal", "kcal"),
                "activitycalories": ("Active energy", "kcal", "kcal"),
                "minutessedentary": ("Sedentary time", "min", "min"),
                "minuteslightlyactive": ("Lightly active time", "min", "min"),
                "minutesfairlyactive": ("Fairly active time", "min", "min"),
                "minutesveryactive": ("Very active time", "min", "min")
            ]
            case .oura: [
                "steps": ("Steps", "steps", "steps"), "readinessscore": ("Readiness score", "points", "points"),
                "sleepscore": ("Sleep score", "points", "points"), "activityscore": ("Activity score", "points", "points"),
                "totalsleepduration": ("Sleep", "hr", "s"), "deepsleepduration": ("Deep sleep", "min", "s"),
                "remsleepduration": ("REM sleep", "min", "s"), "lightsleepduration": ("Light sleep", "min", "s"),
                "averagerestingheartrate": ("Resting heart rate · sleep mean", "bpm", "bpm"),
                "lowestrestingheartrate": ("Resting heart rate · sleep minimum", "bpm", "bpm"),
                "averagehrv": ("Overnight HRV", "ms", "ms"), "respiratoryrate": ("Respiratory rate · sleep mean", "breaths/min", "breaths/min")
            ]
            case .whoop: [
                "recoveryscore": ("Recovery score", "%", ""), "restingheartrate": ("Resting heart rate", "bpm", ""),
                "heartratevariability": ("Overnight HRV", "ms", ""), "bloodoxygen": ("Oxygen saturation", "%", ""),
                "sleepperformance": ("Sleep performance", "%", ""), "asleepduration": ("Sleep", "hr", ""),
                "lightsleepduration": ("Light sleep", "min", ""), "deepsleepswsduration": ("Deep sleep", "min", ""),
                "remduration": ("REM sleep", "min", ""), "respiratoryrate": ("Respiratory rate · sleep mean", "breaths/min", "")
            ]
            }
        }
    }

    private struct Field {
        let index: Int
        let key: String
        let unit: String

        init(_ raw: String, index: Int) {
            self.index = index
            var label = raw.keyForm
            if let start = label.lastIndex(where: { $0 == "(" || $0 == "[" }), label.last == ")" || label.last == "]" {
                unit = String(label[label.index(after: start)...].dropLast()).trim
                label = String(label[..<start])
            } else if label.last == "%" {
                unit = "%"
                label.removeLast()
            } else if let suffix = label.split(separator: " ").last,
                      ["kg", "lbs", "lb", "km", "mi", "m", "ft", "mmhg", "bpm", "ms"].contains(String(suffix)) {
                unit = String(suffix)
                label.removeLast(suffix.count)
            } else { unit = "" }
            let name = label.filter { $0.isLetter || $0.isNumber }
            switch name {
            case "patientname", "person", "personname", "member", "membername", "profile", "profilename",
                 "username", "user", "familymember", "subject": key = "patient"
            case "memberid", "profileid", "personid", "userid", "accountid", "subjectid", "mrn": key = "patientid"
            case "systolicbp", "systolicbloodpressure": key = "systolic"
            case "diastolicbp", "diastolicbloodpressure": key = "diastolic"
            case "heartrate", "pulserate": key = "pulse"
            case "bp": key = "bloodpressure"
            case "datetime", "timestamp": key = "date"
            default: key = name
            }
        }
    }

    private let drafts: ImportDrafts
    private let layout: Layout
    private let width: Int
    private let fields: [String: Field]
    private let metrics: [(field: Field, title: String, unit: String, fallback: String)]
    private var groupDay: String?
    private var firstPatient: String?
    var format: String { layout.source + " CSV" }

    init?(header: [String], drafts: ImportDrafts, preamble: String? = nil) throws {
        guard header.allSatisfy({ $0.utf8.count <= 512 }) else { return nil }
        let fields = header.enumerated().map { Field($0.element, index: $0.offset) }
        guard let layout = Layout(Set(fields.map(\.key))) else { return nil }
        if let preamble, layout != (preamble == "body" ? .body : .fitbit) { return nil }
        let specs = layout.metrics
        var selected = Set(specs.keys)
        selected.formUnion(["time", "date", "patient", "patientid", "activitytype", "cyclestarttime", "cycletimezone"])
        if layout == .pressure { selected.formUnion(["systolic", "diastolic", "bloodpressure"]) }
        var byKey = [String: Field]()
        for field in fields where selected.contains(field.key) {
            guard byKey.updateValue(field, forKey: field.key) == nil else {
                throw ImportIssue("The watch export contains two columns for the same field. Keep only one before importing.")
            }
        }
        if layout == .pressure, byKey["bloodpressure"] != nil, byKey["systolic"] != nil || byKey["diastolic"] != nil {
            throw ImportIssue("Choose either a single blood pressure column or separate systolic and diastolic columns.")
        }
        if byKey["bodyfat"] != nil && byKey["fat"] != nil { throw ImportIssue("Keep only one body fat column.") }
        self.drafts = drafts
        self.layout = layout
        self.width = header.count
        self.fields = byKey
        self.metrics = fields.compactMap { field in
            guard let (title, unit, fallback) = specs[field.key] else { return nil }
            return (field, title, unit, fallback)
        }
        drafts.warn("\(format) detected. Review the profile and dates. Only supported measurements are included.")
        if layout == .activities { drafts.warn("Workout duration uses Time (hours, minutes and seconds). Moving time, elapsed time and splits are omitted.") }
        if layout == .whoop { drafts.warn("WHOOP summaries use the cycle start day shown in the file, without shifting time zones.") }
        if layout == .oura { drafts.warn("Oura sleep durations without labels use the export’s standard seconds.") }
    }

    func add(_ row: [String]) throws {
        func cell(_ name: String) -> String {
            guard let field = fields[name], row.indices.contains(field.index) else { return "" }
            return row[field.index]
        }
        let grouped = (layout == .weight || layout == .pressure) && fields["date"] == nil
        let clock = grouped && row.count == 1 ? row[0] : cell("time")
        if row.count == 1, ["activities", "body", "sleep", "foods", "water"].contains(row[0].keyForm) {
            throw ImportIssue("Choose one watch report at a time. Split the sections and keep their column headers.")
        }
        let person = cell("patient"), key = cell("patientid")
        let label = ImportField.joined([person, key.isEmpty ? "" : "[\(key)]"], with: " ")
        if !label.isEmpty || !grouped || clock.contains(":"), fields["patient"] != nil || fields["patientid"] != nil {
            if let firstPatient, firstPatient != label { drafts.flagPatientConflict() }
            else { firstPatient = label }
        }
        if grouped && !clock.contains(":") {
            // Garmin places a heading before one or more time-only rows. A bad
            // heading must invalidate the previous date, including on a short row.
            if ["average", "daily average", "avg"].contains(clock.keyForm) {
                drafts.count("Skipped average rows")
                return
            }
            groupDay = Self.day(clock)
            if groupDay == nil { drafts.count("Skipped unclear date headings or summaries. Use YYYY-MM-DD for ambiguous dates") }
            else if row.filter({ !$0.isEmpty }).count > 1 { drafts.count("Ignored values on date headings") }
            return
        }
        guard row.count == width else {
            if grouped { groupDay = nil }
            if fields["patient"] != nil || fields["patientid"] != nil { drafts.disallowOriginal() }
            drafts.count("Skipped rows with the wrong number of columns")
            return
        }
        let dateColumn = layout == .whoop ? "cyclestarttime" : "date"
        let separateClock = layout == .weight || layout == .pressure
        if separateClock, fields["time"] != nil, clock.isEmpty {
            drafts.count("Skipped summary rows or readings missing a time")
            return
        }
        let complete = grouped && (clock.contains("-") || clock.contains("/") || clock.contains(","))
        let date = grouped ? (complete ? clock : groupDay ?? "") : cell(dateColumn)
        guard let stamp = Self.stamp(date, clock: separateClock && !complete ? clock : "", daily: layout.daily) else {
            if complete { groupDay = nil }
            drafts.count("Skipped watch rows with missing or unclear dates or times. Use YYYY-MM-DD for ambiguous dates")
            return
        }
        if complete { groupDay = stamp.day }
        if !layout.daily && !date.contains(":") && (!separateClock || clock.isEmpty) {
            drafts.warn("Measurements with only a date use noon on that day.")
        }
        if !layout.daily && (clock.contains(":") || date.contains(":")) && !date.hasSuffix("Z") && !date.contains("+") && !date.dropFirst(10).contains("-") {
            drafts.warn("Times without a time zone use this Mac’s local time.")
        }
        let sport = cell("activitytype")
        if layout == .activities, ["average", "avg", "total", "totals", "summary"].contains(sport.keyForm) {
            drafts.count("Skipped activity summaries")
            return
        }
        if layout == .activities, sport.isEmpty || sport.utf8.count > 120 || sport.contains(where: \.isNewline) {
            drafts.count("Skipped activities without an activity type")
            return
        }
        let source = layout == .activities ? layout.source + " · " + sport : layout.source
        let count = drafts.items.count
        func emit(_ title: String, _ unit: String, _ value: Double) throws {
            let notes = layout.daily ? WearableImport.notes(title, day: stamp.day) : format
            var item = StructuredItem(title: title, date: stamp.date, value: value, unit: unit, source: source, notes: notes, patient: label)
            item.patientKey = key
            try drafts.add(item)
        }
        if layout == .pressure {
            guard let pair = pressure(row) else {
                drafts.count("Skipped incomplete blood pressure pairs or readings without mmHg units")
                return
            }
            try emit("Systolic blood pressure", "mmHg", pair.0)
            try emit("Diastolic blood pressure", "mmHg", pair.1)
        }
        for metric in metrics {
            let raw = row[metric.field.index]
            if ["", "--", "–", "—", "-"].contains(raw) { continue }
            let result: Double?
            if metric.field.key == "time", raw.contains(":") {
                result = ["", "h:mm:ss", "hh:mm:ss"].contains(metric.field.unit) ? Self.duration(raw) : nil
            }
            else { result = quantity(raw, header: metric.field.unit, fallback: metric.fallback, target: metric.unit) }
            guard let result, result >= 0, result <= 1e8,
                  result > 0 || (metric.field.key != "time" && !["bpm", "kg", "kg/m²", "breaths/min", "hr"].contains(metric.unit)),
                  !["%", "points"].contains(metric.unit) || result <= 100,
                  metric.unit != "hr" || result <= 24,
                  !layout.daily || metric.unit != "min" || result <= 1440,
                  !["steps", "floors"].contains(metric.unit) || result.rounded() == result else {
                drafts.count("Skipped invalid watch values or unsupported units")
                continue
            }
            try emit(metric.title, metric.unit, result)
        }
        if count == drafts.items.count { drafts.count("Skipped watch rows without supported measurements") }
    }

    func finish() throws {
        try Task.checkCancellation()
        if drafts.items.isEmpty {
            drafts.warn("Check the date columns and units before trying again.")
        }
    }

    private static let months = [
        "january","february","march","april","may","june","july","august","september","october","november","december"
    ]

    private static func day(_ raw: String) -> String? {
        guard raw.utf8.count <= 48 else { return nil }
        if raw.utf8.count == 10, raw.contains("-"), ImportField.date(raw) != nil { return raw }
        let y: Int, m: Int, d: Int
        if raw.contains("/") {
            let parts = raw.split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count == 3, parts.allSatisfy({ $0.allSatisfy(\.isNumber) }),
                  let first = Int(parts[0]), let middle = Int(parts[1]), let last = Int(parts[2]) else { return nil }
            if parts[0].count == 4 { (y,m,d) = (first,middle,last) }
            else if parts[2].count == 4 && (middle > 12 || first == middle) { (y,m,d) = (last,first,middle) }
            else if parts[2].count == 4 && first > 12 { (y,m,d) = (last,middle,first) }
            else { return nil } // 02/03 may be either February 3 or March 2.
        } else {
            var parts = raw.lowercased().split(separator: " ").map(String.init)
            guard parts.count == 3, parts[2].count == 4 else { return nil }
            if parts[1].last == "," { parts[1].removeLast() }
            if parts[1].first?.isLetter == true { parts.swapAt(0, 1) }
            guard let named = months.firstIndex(where: { $0 == parts[0] || $0.prefix(3) == parts[0] }),
                  parts[2].allSatisfy(\.isNumber), parts[1].allSatisfy(\.isNumber),
                  let year = Int(parts[2]), let day = Int(parts[1]) else { return nil }
            (y,m,d) = (year,named+1,day)
        }
        guard (1...9999).contains(y), (1...12).contains(m), (1...31).contains(d) else { return nil }
        let key = String(format: "%04d-%02d-%02d", y, m, d)
        return ImportField.date(key) == nil ? nil : key
    }

    private static func stamp(_ raw: String, clock: String, daily: Bool) -> (date: Date, day: String)? {
        guard raw.utf8.count <= 64, clock.utf8.count <= 32 else { return nil }
        if clock.isEmpty, let date = ImportField.date(raw) {
            let key = String(raw.prefix(10))
            if !daily || raw.utf8.count == 10 { return (date, key) }
            return ImportField.date(key).map { ($0, key) }
        }
        var date = raw, time = clock.uppercased()
        if time.isEmpty, let colon = raw.firstIndex(of: ":"),
           let space = raw[..<colon].lastIndex(of: " ") {
            date = String(raw[..<space])
            time = String(raw[raw.index(after: space)...]).uppercased()
        }
        guard let key = day(date) else { return nil }
        if time.isEmpty { return ImportField.date(key).map { ($0, key) } }
        let am = time.hasSuffix("AM"), pm = time.hasSuffix("PM")
        if am || pm { time = String(time.dropLast(2)).trim }
        let fields = time.split(separator: ":", omittingEmptySubsequences: false)
        guard (2...3).contains(fields.count), (1...2).contains(fields[0].count),
              fields[0].allSatisfy(\.isNumber), var h = Int(fields[0]), (0...23).contains(h) else { return nil }
        if am || pm {
            guard (1...12).contains(h) else { return nil }
            h = h % 12 + (pm ? 12 : 0)
        }
        let stamp = key + String(format: " %02d:", h) + fields.dropFirst().joined(separator: ":")
        guard let value = ImportField.date(stamp) else { return nil }
        return daily ? ImportField.date(key).map { ($0, key) } : (value, key)
    }

    private static func duration(_ raw: String) -> Double? {
        guard raw.utf8.count <= 24 else { return nil }
        let parts = raw.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].allSatisfy(\.isNumber), parts[1].count == 2,
              parts[1].allSatisfy(\.isNumber), parts[2].prefix(while: \.isNumber).count == 2,
              parts[2].allSatisfy({ $0.isNumber || $0 == "." }), let h = Int(parts[0]), h >= 0,
              let m = Int(parts[1]), (0..<60).contains(m),
              let s = ImportField.number(String(parts[2])), (0..<60).contains(s) else { return nil }
        return Double(h) * 60 + Double(m) + s / 60
    }

    private func pressure(_ row: [String]) -> (Double, Double)? {
        var a: Double?, b: Double?
        if let pair = fields["bloodpressure"] {
            let raw = row[pair.index]
            guard raw.utf8.count <= 64 else { return nil }
            let parts = raw.split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count == 2 else { return nil }
            let fallback = raw.lowercased().filter { !$0.isWhitespace }.hasSuffix("mmhg") ? "mmhg" : ""
            a = quantity(String(parts[0]).trim, header: pair.unit, fallback: fallback, target: "mmHg")
            b = quantity(String(parts[1]).trim, header: pair.unit, fallback: fallback, target: "mmHg")
        } else if let upper = fields["systolic"], let lower = fields["diastolic"] {
            a = quantity(row[upper.index], header: upper.unit, fallback: "", target: "mmHg")
            b = quantity(row[lower.index], header: lower.unit, fallback: "", target: "mmHg")
        }
        guard let a, let b, a > 0, b > 0 else { return nil }
        return (a,b)
    }

    private func quantity(_ raw: String, header: String, fallback: String, target: String) -> Double? {
        guard raw.utf8.count <= 96 else { return nil }
        let prefix = raw.prefix { $0.isNumber || $0 == "." || $0 == "," }
        let suffix = String(raw.dropFirst(prefix.count)).trim.lowercased()
        var digits = String(prefix)
        if digits.contains(",") {
            let groups = digits.split(separator: ",", omittingEmptySubsequences: false)
            guard ["steps", "floors", "kcal"].contains(target), (1...3).contains(groups[0].count),
                  !digits.contains("."), groups.dropFirst().allSatisfy({ $0.count == 3 }) else { return nil }
            digits = groups.joined()
        }
        guard let n = ImportField.number(digits) else { return nil }
        func normalized(_ unit: String) -> String {
            switch unit {
            case "lbs", "pounds", "pound": "lb"
            case "miles", "mile": "mi"
            case "meters", "metres": "m"
            case "feet": "ft"
            case "minutes": "min"
            case "seconds", "sec": "s"
            case "rpm": "breaths/min"
            case "kg/m2": "kg/m²"
            case "mm hg": "mmhg"
            default: unit
            }
        }
        guard header.isEmpty || suffix.isEmpty || normalized(header) == normalized(suffix) else { return nil }
        let unit = normalized(suffix.or(header.or(fallback)))
        if unit == target.lowercased() { return n }
        switch (unit, target) {
        case ("mi", "km"): return n * 1.609344
        case ("yd", "km"): return n * 0.0009144
        case ("m", "km"): return n / 1000
        case ("ft", "m"): return n * 0.3048
        case ("lb", "kg"): return n * 0.45359237
        case ("s", "min"), ("min", "hr"): return n / 60
        case ("s", "hr"): return n / 3600
        default:
            if unit.isEmpty {
                switch target {
                case "km": drafts.warn("Skipped distances without units. Label Distance with km, mi, m or yd.")
                case "m": drafts.warn("Skipped ascent without units. Label Total Ascent with m or ft.")
                case "kg": drafts.warn("Skipped weight or mass without units. Label each column with kg or lb.")
                case "%": drafts.warn("Skipped percentages without a % label.")
                default: break
                }
            }
            return nil
        }
    }
}
