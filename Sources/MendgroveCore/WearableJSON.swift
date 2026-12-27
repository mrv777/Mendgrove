import Foundation

/// Process each top-level day or sample separately. A large export must not
/// materialize a second graph of all of its JSON values in memory.
enum WatchJSON {
    typealias Object = [String:Any]
    static func isArray(_ data:Data) -> Bool {
        let start = data.starts(with:[239,187,191]) ? 3:0
        return data.dropFirst(start).first(where:{ ![9,10,13,32].contains($0) }) == 91
    }

    static func rows(_ data:Data, consume:(Object) throws -> Void) throws {
        let malformed = ImportIssue("The watch JSON must contain a complete array of daily records.")
        guard !data.isEmpty,data.count <= (64<<20) else { throw ImportIssue.limit }
        try data.withUnsafeBytes { (raw:UnsafeRawBufferPointer) in
            let bytes = raw.bindMemory(to:UInt8.self)
            var p = data.starts(with:[239,187,191]) ? 3:0
            func skipBlank() throws {
                while p < bytes.count && (bytes[p] == 32 || bytes[p] == 9 || bytes[p] == 13 || bytes[p] == 10) {
                    if p & 0xffff == 0 { try Task.checkCancellation() }
                    p += 1
                }
            }
            try skipBlank()
            guard p < bytes.count,bytes[p] == 91 else { throw malformed }
            p += 1; try skipBlank()
            if p < bytes.count,bytes[p] != 93 {
                var count = 0
                repeat {
                    try Task.checkCancellation()
                    count += 1
                    guard count <= 1_000_000 else { throw ImportIssue.limit }
                    guard p < bytes.count,bytes[p] == 123 else { throw malformed }
                    let start = p
                    var quoted = false, escaped = false, depth = 0, tokens = 0
                    repeat {
                        guard p < bytes.count else { throw malformed }
                        let byte = bytes[p]
                        p += 1
                        if p & 0xffff == 0 { try Task.checkCancellation() }
                        if quoted {
                            if escaped { escaped = false }
                            else if byte == 92 { escaped = true }
                            else if byte == 34 { quoted = false }
                        } else {
                            if byte == 34 { quoted = true }
                            else if byte == 123 || byte == 91 { depth += 1; tokens += 1 }
                            else if byte == 125 || byte == 93 { depth -= 1 }
                            else if byte == 44 || byte == 58 { tokens += 1 }
                        }
                        guard depth <= 48,tokens <= 300_000,p-start <= 4_194_304 else { throw ImportIssue.limit }
                    } while depth > 0
                    try autoreleasepool {
                        let row = data.subdata(in:(data.startIndex+start)..<(data.startIndex+p))
                        guard let object = try? JSONSerialization.jsonObject(with:row) as? Object else { throw malformed }
                        try consume(object)
                    }
                    try skipBlank()
                    if p < bytes.count,bytes[p] == 93 { break }
                    guard p < bytes.count,bytes[p] == 44 else { throw malformed }
                    p += 1; try skipBlank()
                } while true
            }
            guard p < bytes.count,bytes[p] == 93 else { throw malformed }
            p += 1; try skipBlank()
            guard p == bytes.count else { throw malformed }
        }
    }

    static func number(_ raw:Any?) -> Double? {
        if let n = raw as? NSNumber,CFGetTypeID(n) != CFBooleanGetTypeID(),
           Reading.isSupportedNumber(n.doubleValue) { return n.doubleValue }
        if let text = raw as? String { return ImportField.number(text.trim) }
        return nil
    }
}

extension WearableImport {
    private enum GarminSummary { case wellness, sleep }
    private static func recognize(_ item:WatchJSON.Object) -> GarminSummary? {
        guard item["calendarDate"] is String else { return nil }
        if ["deepSleepSeconds","remSleepSeconds","lightSleepSeconds","sleepScores","sleepTimeSeconds","sleepStartTimestampGMT","spo2SleepSummary","sleepWindowConfirmationType"].contains(where:{ item[$0] != nil }) { return .sleep }
        if ["totalSteps","totalKilocalories","activeKilocalories","totalDistanceMeters","restingHeartRate",
            "averageSpo2Value","allDayStress","floorsAscendedInMeters","dailyStepGoal"].contains(where:{ item[$0] != nil }) { return .wellness }
        return nil
    }

    static func readJSONIfRecognized(_ data:Data) throws -> StructuredResult? {
        guard WatchJSON.isArray(data) else { return nil }
        let drafts = ImportDrafts()
        let reader = WearableImport(drafts)
        var found = false
        try WatchJSON.rows(data) { row in
            guard let type = recognize(row) else { drafts.count("Skipped unrecognized watch entries"); return }
            found = true
            try reader.addGarmin(row,sleep:type == .sleep)
        }
        guard found else { return nil }
        try reader.finish()
        var result = try drafts.result()
        result.sourceFormat = "Garmin Connect"
        return result
    }

    func readGarminSummary(_ data:Data, sleep:Bool) throws {
        try WatchJSON.rows(data) { row in
            try self.addGarmin(row,sleep:sleep)
        }
    }

    private func addGarmin(_ row:WatchJSON.Object, sleep:Bool) throws {
        // Inspect identifiers before skipping unsupported dates or statuses.
        // Even those entries would be present if a full file were attached.
        func identifier(_ raw:Any?) throws -> String? {
            if let n = raw as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
               n.doubleValue > 0, n.doubleValue.rounded() == n.doubleValue { return n.stringValue }
            if let text = raw as? String {
                guard text.utf8.count <= 256 else { throw ImportIssue.limit }
                return text.trim.isEmpty || text.trim == "0" || text.trim == "-1" ? nil : text.trim
            }
            return nil
        }
        let oxygen = sleep ? row["spo2SleepSummary"] as? WatchJSON.Object : nil
        let user = try identifier(row["userProfileId"]) ?? identifier(row["userProfilePk"])
        let nested = try identifier(oxygen?["userProfilePk"])
        if let user, let nested, user != nested {
            drafts.flagPatientConflict()
            drafts.count("Skipped sleep records with conflicting profile labels")
            return
        }
        let group = try user ?? nested ?? identifier(row["userId"]) ?? ""
        if !group.isEmpty && summaryProfiles[group] == nil {
            guard summaryProfiles.count < 500 else { throw ImportIssue.limit }
            summaryProfiles[group] = summaryProfiles.count + 1
            if summaryProfiles.count > 1 { drafts.flagPatientConflict() }
        }
        guard let key = row["calendarDate"] as? String, let date = Day.date(key) else {
            drafts.count("Skipped Garmin summaries without a valid calendar date")
            return
        }
        if !usedJSON {
            drafts.warn("Garmin daily readings use the dates and units in the export. Sleep totals can differ from app displays. Readings from other sources may overlap.")
            usedJSON = true
        }
        // Account IDs are only grouping aids. Never use them as a patient name.
        let label = group.isEmpty ? "" : "Garmin account \(summaryProfiles[group]!)"
        let first = drafts.items.count
        func emit(_ name:String,_ unit:String,_ number:Double?,min:Double = 0,max:Double = 1e8,detail:String = "") throws {
            guard let number else { return }
            guard number >= min && number <= max && number.isFinite else {
                drafts.count("Skipped invalid or unavailable Garmin values")
                return
            }
            var item = StructuredItem(title:name,date:date,value:number,unit:unit,source:"Garmin Connect",
                                      notes:Self.notes(name,day:key,detail:detail),patient:label)
            item.anonymousGroup = 0
            try drafts.add(item)
        }
        func value(_ name:String) -> Double? { WatchJSON.number(row[name]) }
        if sleep {
            if let status = row["sleepWindowConfirmationType"] as? String,
               ["OFF_WRIST","UNCONFIRMED","NO_SLEEP_DATA"].contains(status.trim.uppercased()) {
                drafts.count("Skipped unconfirmed or off-wrist sleep records")
                return
            }
            let deep = value("deepSleepSeconds"), light = value("lightSleepSeconds"), rem = value("remSleepSeconds")
            let duration = value("sleepTimeSeconds")
            if let duration, duration > 0 {
                try emit("Sleep","hr",duration/3600,max:24,detail:"Sleep time reported by Garmin")
            } else if let deep,let light,let rem,deep >= 0,light >= 0,rem >= 0,deep+light+rem > 0 {
                try emit("Sleep","hr",(deep+light+rem)/3600,max:24,detail:"Deep, light and REM stages combined · Excludes awake and unmeasured time")
            } else { drafts.count("No complete sleep duration for this date") }
            // An empty night can carry zero-filled stage placeholders.
            if [duration,deep,light,rem].contains(where: { ($0 ?? 0) > 0 && ($0 ?? 0) <= 86_400 }) {
                for (label,seconds) in [("Deep sleep",deep),("Light sleep",light),("REM sleep",rem),("Awake during sleep",value("awakeSleepSeconds"))] {
                    try emit(label,"min",seconds.map { $0/60 },max:1440)
                }
            }
            if let scores = row["sleepScores"] as? WatchJSON.Object {
                try emit("Sleep score","points",WatchJSON.number(scores["overallScore"]),max:100)
            }
            try emit("Stress score · sleep mean","points",value("avgSleepStress"),max:100)
            try emit("Respiratory rate · sleep mean","breaths/min",value("averageRespiration"),min:0.01)
            if let oxygen {
                try emit("Oxygen saturation · sleep mean","%",WatchJSON.number(oxygen["averageSPO2"]),min:1,max:100)
                try emit("Oxygen saturation · sleep minimum","%",WatchJSON.number(oxygen["lowestSPO2"]),min:1,max:100)
                try emit("Heart rate · sleep mean","bpm",WatchJSON.number(oxygen["averageHR"]),min:1)
            }
        } else {
            if let steps = value("totalSteps"),steps.rounded() == steps {
                try emit("Steps","steps",steps)
            }
            try emit("Daily distance","km",value("totalDistanceMeters").map { $0/1000 })
            try emit("Total energy","kcal",value("totalKilocalories"))
            try emit("Active energy","kcal",value("activeKilocalories"))
            try emit("Resting heart rate","bpm",value("restingHeartRate"),min:1)
            try emit("Lowest heart rate","bpm",value("minHeartRate"),min:1)
            try emit("Highest heart rate","bpm",value("maxHeartRate"),min:1)
            try emit("Oxygen saturation · daily mean","%",value("averageSpo2Value"),min:1,max:100)
            try emit("Ascent","m",value("floorsAscendedInMeters"))
            if let day = row["allDayStress"] as? WatchJSON.Object {
                // Do not turn separate awake and asleep averages into an
                // unweighted daily mean. Only use an explicit full-day value.
                var stress = Set<Double>()
                func consider(_ summary:WatchJSON.Object) {
                    if let mean = WatchJSON.number(summary["averageStressLevel"]), (0...100).contains(mean) {
                        stress.insert(mean)
                    }
                }
                consider(day)
                if let parts = day["aggregatorList"] as? [Any] {
                    for case let part as WatchJSON.Object in parts
                    where (part["type"] as? String)?.uppercased() == "TOTAL" {
                        consider(part)
                    }
                }
                if stress.count > 1 { drafts.count("Skipped conflicting full-day stress scores") }
                else { try emit("Stress score · daily mean","points",stress.first,max:100) }
            }
            if let v = value("averageRespirationValue") {
                try emit("Respiratory rate · daily mean","breaths/min",v,min:0.01)
            }
        }
        if drafts.items.count == first { drafts.count("Skipped Garmin days without supported values") }
    }
}
