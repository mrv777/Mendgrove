import Foundation

/// All imports, including watch files, produce the same reviewable items as a
/// lab export. Nothing in here can commit a record or choose a person.
final class WearableImport {
    let drafts: ImportDrafts
    private var current = FITSegment()
    private var daily = [DayKey:DaySamples]()
    private var sampleCount = 0
    private var fitProfileCount = 0
    // File ownership is recorded only for loose collections of FIT/TCX files.
    var inputIndex:Int?
    private(set) var summarySources = [Int:Int]()
    private(set) var combinedSummaryCount = 0
    private let localZone = TimeZone.current
    private var warnedAboutZone = false
    private var dailyOrder = [DayKey]()
    var summaryProfiles = [String:Int]()
    var usedJSON = false
    init(_ drafts:ImportDrafts) { self.drafts = drafts }

    private enum Measure: String {
        case pulse = "Heart rate · daily mean"
        case resting = "Resting heart rate"
        case stress = "Stress score · daily mean"
        case oxygen = "Oxygen saturation · daily mean"
        case breathing = "Respiratory rate · daily mean"
        case hrv = "Heart rate variability · daily mean"
        case night = "Overnight HRV"
        case walking = "Walking step counter · daily maximum"
        case running = "Running step counter · daily maximum"
        var unit:String {
            switch self {
            case .pulse,.resting: "bpm"
            case .stress: "points"
            case .oxygen: "%"
            case .breathing: "breaths/min"
            case .hrv,.night: "ms"
            case .walking,.running: "steps"
            }
        }
    }
    private struct DayKey:Hashable {
        let day:Int
        let metric:Measure
        let source:String
    }
    private final class DaySamples {
        var values = [Int:Double]()
        var conflict = false
        var owner:Int?
    }

    private struct FITSegment {
        var fileType:Int?
        var source = "Watch FIT"
        var ignore = false
        var clock:Int?
        var offset:Int?
        var sawFile = false
        var sawValues = false
        var sawSession = false
        var sawSleep = false
        var profiles = [Int:String]()
        var firstTrack:Int?
        var lastTrack:Int?
        var trackHeartRate = WatchAggregate()
        var lastDistance:Double?
        var timer:Double?
        private static let names = [1:"Garmin",2:"Garmin",23:"Suunto",32:"Wahoo",69:"Stages",123:"Polar",129:"COROS",
                                    144:"Zwift",260:"Zwift",265:"Strava",267:"Bryton",289:"Hammerhead",294:"COROS",305:"WHOOP"]
        static func label(_ manufacturer:Int?,_ product:Int?) -> String {
            let brand = names[manufacturer ?? -1] ?? manufacturer.map { "Manufacturer \($0)" } ?? "Watch"
            let model = product.flatMap { $0 > 0 ? " · model \($0)" : nil } ?? ""
            return "\(brand) FIT\(model)"
        }
    }

    func readFIT(_ data:Data) throws {
        try FITStream.read(data,begin:{ current = FITSegment() },message:consume,end:closeSegment)
    }

    /// A monitor's slot is local to a single FIT segment. Identical slot
    /// numbers on different devices or in another file don't establish identity.
    private func fitPatient(_ index:Int?) throws -> String {
        guard let index else { return "" }
        if let label = current.profiles[index] { return label }
        guard fitProfileCount < 500 else { throw ImportIssue.limit }
        fitProfileCount += 1
        let label = "FIT profile \(fitProfileCount)"
        current.profiles[index] = label
        if fitProfileCount == 1 {
            drafts.warn("FIT profiles are numbered for this review only. Check who used the device before importing.")
        } else {
            // A skipped measurement can still belong to another person.
            drafts.flagPatientConflict()
        }
        return label
    }

    private func consume(_ type:Int,_ fields:[Int:Int]) throws {
        // An activity file can have hundreds of thousands of position records.
        // Never retain the track or identify its starting coordinates.
        if type == 0 {
            guard !current.sawFile, let file = fields[0] else { throw ImportIssue("Invalid FIT file identity.") }
            current.sawFile = true
            current.fileType = file
            current.source = FITSegment.label(fields[1],fields[2])
            current.ignore = [1,2,3,5,6,7,10,11,34,35,40].contains(file)
            return
        }
        if let stamp = fields[253] {
            current.clock = FITStream.date(stamp) == nil ? nil : stamp
        }
        if current.ignore { return }
        if type == 20 {
            guard let time = fields[253], FITStream.date(time) != nil else { return }
            if current.firstTrack == nil { current.firstTrack = time }
            if let hr = fields[3], hr > 0 { current.trackHeartRate.add(Double(hr)) }
            if time >= (current.lastTrack ?? 0) {
                if let distance = fields[5],distance >= 0 { current.lastDistance = Double(distance)/100 }
                current.lastTrack = time
            }
            return
        }
        var instant = fields[253]
        if type == 55,instant == nil {
            if let previous = current.clock,let suffix = fields[26],(0...65535).contains(suffix) {
                instant = previous + ((suffix-previous) & 0xffff)
                current.clock = instant
            } else if fields[25] != nil {
                drafts.count("Skipped monitoring data with only a short minute clock")
                return
            }
        }
        if type == 103 || type == 55 {
            if let local = fields[type == 55 ? 11:0],let absolute = instant,
               FITStream.date(absolute) != nil,abs(local-absolute) <= 14*3600 {
                current.offset = local-absolute
            }
        }
        let patient = type == 30 || type == 51 ? try fitPatient(fields[type == 30 ? 12:9]) : ""
        switch type {
        case 34:
            if let value = fields[0],value >= 0 { current.timer = Double(value)/1000 }
            return
        case 18:
            let start = FITStream.date(fields[2]), end = FITStream.date(fields[253])
            guard let date = start ?? end else { drafts.count("Skipped activities without a usable time"); return }
            let sport = fields[5].map(Self.sport) ?? "Other"
            if start == nil { drafts.count("Workouts dated by end time because start time was absent") }
            let source = current.source + " · " + sport
            let extra = start == nil ? "End time" : "Start time"
            let entries:[(Int,String,String,Double)] = [
                (8,"Workout duration","min",60_000),(9,"Workout distance","km",100_000),
                (11,"Workout energy","kcal",1),(16,"Workout average heart rate","bpm",1),
                (17,"Workout peak heart rate","bpm",1),(20,"Workout average power","W",1),
                (22,"Workout ascent","m",1)
            ]
            for (key,label,unit,scale) in entries {
                guard let value = fields[key],value >= 0,unit != "bpm" || value > 0 else { continue }
                try drafts.add(.init(title:label,date:date,value:Double(value)/scale,unit:unit,source:source,
                                    notes:"FIT session · \(sport) · \(extra)"))
                current.sawValues = true
            }
            if fields[8] == nil,let elapsed = fields[7],elapsed >= 0 {
                try drafts.add(.init(title:"Workout elapsed time",date:date,value:Double(elapsed)/60_000,unit:"min",source:source,
                                     notes:"FIT session · \(sport) · \(extra) · Includes pauses"))
                current.sawValues = true
            }
            current.sawSession = true
            return
        case 227: instant = fields[1] ?? instant
        case 275,346:
            if !current.sawSleep {
                drafts.warn("FIT sleep stages have no reliable nightly total here. Use Garmin’s sleepData JSON to review sleep duration.")
            }
            current.sawSleep = true
            return
        case 30,51,55,211,269,297,370,371: break
        default: return
        }
        guard let stamp = instant,let date = FITStream.date(stamp) else {
            drafts.count("Skipped watch messages without a usable time")
            return
        }
        let source = current.source
        let messageIndex = drafts.items.count
        func deviceReading(_ title:String,_ value:Double,_ unit:String,_ notes:String) throws {
            var item = StructuredItem(title:title,date:date,value:value,unit:unit,source:source,
                                      notes:notes,patient:patient)
            // Keep all parts of an unassigned BP or scale reading together
            // if a different reading in this file has a known profile.
            if patient.isEmpty { item.anonymousGroup = messageIndex }
            try drafts.add(item)
        }
        switch type {
        case 30:
            let entries:[(Int,String,String,Double)] = [
                (0,"Weight","kg",100),(1,"Body fat","%",100),(2,"Body water","%",100),
                (4,"Bone mass","kg",100),(5,"Muscle mass","kg",100),(13,"BMI","kg/m²",10)
            ]
            for (key,label,unit,scale) in entries {
                guard let raw = fields[key],raw > 0,raw != 65534 else { continue }
                let value = Double(raw)/scale
                guard unit != "%" || value <= 100 else { continue }
                try deviceReading(label,value,unit,"FIT scale measurement")
                current.sawValues = true
            }
        case 51:
            guard fields[8] ?? 0 == 0,let upper = fields[0],let lower = fields[1], upper > 0, lower > 0 else {
                drafts.count("Skipped incomplete or device-flagged blood pressure readings")
                return
            }
            for (key,title) in [(0,"Systolic blood pressure"),(1,"Diastolic blood pressure"),(6,"Heart rate")] {
                if let value = fields[key],value > 0 {
                    try deviceReading(title,Double(value),key == 6 ? "bpm":"mmHg","FIT blood pressure reading")
                }
            }
            current.sawValues = true
        case 55:
            if let pulse = fields[27],pulse > 0 { try add(.pulse,Double(pulse),stamp) }
            // Field 3 is steps only for explicit walking/running activity types.
            // It is a cumulative counter. Never sum multiple snapshots.
            // current_activity_type_intensity packs the activity in the low
            // five bits. The remaining bits are intensity, never a step scale.
            let packed = fields[24].map { $0 & 31 }
            if let count = fields[3],count >= 0,let activity = fields[5] ?? packed,[1,6].contains(activity) {
                guard packed == nil || packed == activity else {
                    drafts.count("Skipped step counters with conflicting activity types")
                    return
                }
                try add(activity == 1 ? .running:.walking,Double(count),stamp)
            }
        case 211:
            // Field 0 is a rolling week. Only field 1 is today's resting pulse.
            if let value = fields[1],value > 0 { try add(.resting,Double(value),stamp) }
        case 227:
            if let value = fields[0],(0...100).contains(value) { try add(.stress,Double(value),stamp) }
        case 269:
            if let value = fields[0],(1...100).contains(value) { try add(.oxygen,Double(value),stamp) }
        case 297:
            if let value = fields[0],value > 0 { try add(.breathing,Double(value)/100,stamp) }
        case 370:
            if let value = fields[1],value > 0 { try add(.night,Double(value)/128,stamp) }
        case 371:
            if let value = fields[0],value > 0 { try add(.hrv,Double(value)/128,stamp) }
        default: break
        }
    }

    private func add(_ metric:Measure,_ value:Double,_ stamp:Int) throws {
        guard let date = FITStream.date(stamp) else { return }
        let offset = current.offset ?? localZone.secondsFromGMT(for:date)
        if current.offset == nil && !warnedAboutZone {
            drafts.warn("Some FIT daily summaries use this Mac’s time zone because a watch offset wasn’t supplied.")
            warnedAboutZone = true
        }
        let day = (stamp + FITStream.epoch + offset) / 86_400
        let key = DayKey(day:day,metric:metric,source:current.source)
        let samples:DaySamples
        if let existing = daily[key] { samples = existing }
        else {
            guard dailyOrder.count < ImportDrafts.maxItems else { throw ImportIssue.limit }
            dailyOrder.append(key)
            samples = DaySamples()
            daily[key] = samples
        }
        if let inputIndex {
            if let existing = samples.owner, existing != inputIndex { samples.owner = -1 }
            else { samples.owner = inputIndex }
        }
        if let old = samples.values[stamp] {
            if old != value { samples.conflict = true }
            else { drafts.count("Skipped identical watch samples") }
        } else {
            guard sampleCount < 2_000_000 else { throw ImportIssue.limit }
            sampleCount += 1
            samples.values[stamp] = value
        }
        current.sawValues = true
    }

    private func closeSegment() throws {
        if !current.sawSession,current.fileType == 4,let start = FITStream.date(current.firstTrack) {
            let pulse = current.trackHeartRate
            let entries:[(String,Double?,String)] = [
                ("Workout duration",current.timer.map { $0/60 },"min"),
                ("Workout last recorded distance",current.lastDistance.map { $0/1000 },"km"),
                ("Workout sampled heart rate",pulse.mean,"bpm")
            ]
            for (name,v,unit) in entries {
                guard let v else { continue }
                try drafts.add(.init(title:name,date:start,value:v,unit:unit,source:current.source + " · Activity",
                                     notes:"FIT track · No session summary" + (unit == "bpm" ? " · \(pulse.description)" : "")))
                current.sawValues = true
            }
        }
        if !current.sawValues { drafts.count("FIT segments without supported readings") }
    }

    func finish() throws {
        try Task.checkCancellation()
        if !dailyOrder.isEmpty {
            drafts.warn("Daily means use distinct recorded samples. Gaps may affect results. Step counters show the highest recorded value for each activity, which can differ from daily steps.")
        }
        var utc = Calendar(identifier:.gregorian)
        utc.timeZone = TimeZone(secondsFromGMT:0)!
        for key in dailyOrder {
            try Task.checkCancellation()
            guard let group = daily.removeValue(forKey:key), !group.values.isEmpty else { continue }
            if group.conflict {
                drafts.count("Skipped daily series with conflicting values for one timestamp")
                continue
            }
            let value:Double, detail:String
            switch key.metric {
            case .resting,.night:
                let last = group.values.keys.max()!
                value = group.values[last]!
                detail = "Latest daily value from the device"
            case .walking,.running:
                value = group.values.values.max()!
                detail = "Highest recorded counter · \(group.values.count) samples"
            default:
                var stats = WatchAggregate()
                // Use a stable order even if ZIP entries are rearranged. Rounding
                // in a mean must not create a false overlap on reimport.
                if key.metric == .breathing {
                    for stamp in group.values.keys.sorted() { stats.add(group.values[stamp]!) }
                } else {
                    // Remaining samples are exact integers or multiples of 1/128.
                    for sample in group.values.values { stats.add(sample) }
                }
                guard let mean = stats.mean else { continue }
                value = mean
                detail = stats.description
            }
            let day = utc.dateComponents([.year,.month,.day],from:Date(timeIntervalSince1970:Double(key.day*86400)))
            let label = String(format:"%04d-%02d-%02d",day.year!,day.month!,day.day!)
            guard let date = Day.date(label) else { continue }
            if let index = group.owner {
                if index >= 0 { summarySources[drafts.items.count] = index }
                else { combinedSummaryCount += 1 }
            }
            try drafts.add(.init(title:key.metric.rawValue,date:date,value:value,unit:key.metric.unit,source:key.source,
                notes:Self.notes(key.metric.rawValue,day:label,detail:detail)))
        }
    }

    static func notes(_ title:String,day:String,detail:String = "") -> String {
        ImportField.joined(["Watch summary · " + title,"Recorded day " + day,detail])
    }
    static func sport(_ id:Int) -> String {
        let sports = [0:"Other",1:"Running",2:"Cycling",3:"Transition",4:"Fitness equipment",5:"Swimming",
                      6:"Basketball",7:"Soccer",8:"Tennis",9:"Football",10:"Training",11:"Walking",
                      12:"Cross-country skiing",13:"Downhill skiing",14:"Snowboarding",15:"Rowing",16:"Mountaineering",
                      17:"Hiking",18:"Multisport",19:"Paddling",21:"E-bike",25:"Golf",31:"Climbing",41:"Kayaking",62:"HIIT"]
        return sports[id] ?? "Sport \(id)"
    }
}

struct WatchAggregate {
    var count = 0
    private var sum:Double = 0
    private var low = Double.infinity
    private var high = -Double.infinity
    mutating func add(_ v:Double) {
        count += 1
        sum += v
        low = min(low,v)
        high = max(high,v)
    }
    var mean:Double? { count == 0 ? nil:sum / Double(count) }
    var description:String { "\(count) samples · Low \(low.display) · High \(high.display)" }
}
