import Foundation

extension WearableImport {
    func readTCX(_ data:Data) throws { try TrainingCenterReader(drafts).read(data) }
}

/// Only actual activities and their direct lap measurements are eligible.
/// Courses, training targets, extensions and GPS coordinates are intentionally ignored.
private final class TrainingCenterReader:NSObject, XMLParserDelegate {
    let drafts:ImportDrafts
    init(_ drafts:ImportDrafts) { self.drafts = drafts }
    private var path = [String]()
    private var text = ""
    private var nodes = 0
    private var failure:Error?
    private var foundRoot = false
    private var current = Session()
    private var lap = Lap()
    private var count = 0
    private static let base = ["TrainingCenterDatabase","Activities","Activity"]
    private static let lapBase = base+["Lap"]
    private static let unsupported = ImportIssue("Choose an unmodified TCX activity export, with its activity and lap times.")
    private struct Session {
        var sport = "Other"
        var brand = ""
        var id:Date?
        var laps = [Lap]()
        var track = WatchAggregate()
        var starts = Set<Date>()
        var duplicate = false
    }
    private struct Lap {
        var start:Date?
        var seconds:Double?
        var meters:Double?
        var energy:Double?
        var average:Double?
        var peak:Double?
        var labels = Set<String>()
        var repeated = false
    }
    private static func instant(_ raw:String) -> Date? {
        guard raw.count > 15,raw.contains("T"),raw.last == "Z" || raw.dropFirst(11).contains("+") || raw.dropFirst(11).contains("-") else { return nil }
        return ImportField.date(raw)
    }

    func read(_ data:Data) throws {
        try Task.checkCancellation()
        guard !data.isEmpty, data.count <= 64<<20, !data.contains(0),
              data.range(of:Data("<!DOCTYPE".utf8)) == nil,
              data.range(of:Data("<!ENTITY".utf8)) == nil else { throw Self.unsupported }
        _ = try StructuredXML.rootOffset(Data(data.prefix(128<<10)))
        let parser = XMLParser(data:data)
        parser.externalEntityResolvingPolicy = .never
        parser.shouldResolveExternalEntities = false
        parser.shouldProcessNamespaces = true
        parser.delegate = self
        let success = parser.parse()
        try Task.checkCancellation()
        if let failure { throw failure }
        guard success,parser.parserError == nil,path.isEmpty,foundRoot else { throw Self.unsupported }
        if count == 0 { drafts.count("TCX files with no activities") }
    }

    private func stop(_ parser:XMLParser,_ error:Error) {
        guard failure == nil else { return }
        failure = error
        parser.abortParsing()
    }

    func parser(_ parser:XMLParser,didStartElement name:String,namespaceURI:String?,qualifiedName:String?,
                attributes:[String:String]) {
        guard failure == nil else { return }
        nodes += 1
        if nodes & 255 == 0 && Task.isCancelled { stop(parser,CancellationError());return }
        guard nodes <= 6_000_000,path.count < 48,name.utf8.count <= 255,attributes.count <= 100 else {
            stop(parser,ImportIssue.limit);return
        }
        if path.isEmpty {
            guard name == "TrainingCenterDatabase" else { stop(parser,Self.unsupported);return }
            foundRoot = true
        }
        path.append(name)
        text = ""
        if path == Self.base {
            current = Session()
            switch attributes["Sport"]?.keyForm {
            case "running": current.sport = "Running"
            case "biking","cycling": current.sport = "Cycling"
            case "swimming": current.sport = "Swimming"
            case "walking": current.sport = "Walking"
            default: current.sport = "Other"
            }
        } else if path == Self.lapBase {
            lap = Lap()
            if let raw = attributes["StartTime"] { lap.start = Self.instant(raw) }
            if let date = lap.start,!current.starts.insert(date).inserted { current.duplicate = true }
            if current.laps.count >= 200_000 { stop(parser,ImportIssue.limit) }
        }
    }
    func parser(_ parser:XMLParser,foundCharacters string:String) {
        guard failure == nil, let name = path.last,["Id","Name","Value","DistanceMeters","TotalTimeSeconds","Calories"].contains(name) else { return }
        guard text.utf8.count+string.utf8.count < 2048 else { stop(parser,ImportIssue.limit);return }
        text += string
    }
    func parser(_ parser:XMLParser,foundCDATA data:Data) {
        self.parser(parser,foundCharacters:String(decoding:data,as:UTF8.self))
    }
    func parser(_ parser:XMLParser,didEndElement name:String,namespaceURI:String?,qualifiedName:String?) {
        guard failure == nil,!path.isEmpty else { return }
        defer { path.removeLast(); text = "" }
        guard path.count >= 3,path[2] == "Activity",path[1] == "Activities" else { return }
        let v = text.trim
        if path.count == 4 && name == "Id" {
            current.id = Self.instant(v)
        } else if path.count == 5,path[3] == "Creator",name == "Name" {
            for brand in ["Garmin","Polar","Suunto","Fitbit","COROS","Wahoo","Apple Watch"] where v.keyForm.contains(brand.keyForm) {
                current.brand = brand
                break
            }
        } else if path.count == 5,path[3] == "Lap",["DistanceMeters","TotalTimeSeconds","Calories"].contains(name) {
            if !lap.labels.insert(name).inserted { lap.repeated = true }
            guard let value = ImportField.number(v),value >= 0,value < 1e10 else { drafts.count("Skipped invalid lap values");return }
            if name == "TotalTimeSeconds" { lap.seconds = value }
            if name == "DistanceMeters" { lap.meters = value }
            if name == "Calories" { lap.energy = value }
        } else if path.count == 6,path[3] == "Lap",name == "Value",["AverageHeartRateBpm","MaximumHeartRateBpm"].contains(path[4]) {
            if !lap.labels.insert(path[4]).inserted { lap.repeated = true }
            guard let hr = ImportField.number(v),hr > 0,hr < 255 else { drafts.count("Skipped invalid pulse values");return }
            if path[4] == "AverageHeartRateBpm" { lap.average = hr }
            else { lap.peak = hr }
        } else if path.count == 8,name == "Value",path[3] == "Lap",path[4] == "Track",path[5] == "Trackpoint",
                  path[6] == "HeartRateBpm",let pulse = ImportField.number(v),pulse > 0,pulse < 255 {
            current.track.add(pulse)
        } else if path == Self.lapBase {
            current.laps.append(lap)
        } else if path == Self.base {
            do { try finishActivity() } catch { stop(parser,error) }
        }
    }

    private func finishActivity() throws {
        count += 1
        let laps = current.laps
        guard let date = current.id ?? current.starts.min(),!laps.isEmpty else {
            drafts.count("Skipped TCX activities with no laps or an unreadable date and time zone")
            return
        }
        guard !current.duplicate, !laps.contains(where:\.repeated) else {
            drafts.count("Skipped activities with repeated lap data")
            return
        }
        let source = current.brand.or("Watch") + " TCX · " + current.sport
        let first = drafts.items.count
        func add(_ title:String,_ unit:String,_ result:Double,_ detail:String = "") throws {
            let text = "TCX · \(current.sport) · \(laps.count) \(laps.count == 1 ? "lap":"laps")"
            try drafts.add(.init(title:title,date:date,value:result,unit:unit,source:source,notes:ImportField.joined([text,detail])))
        }
        func total(_ values:[Double?],_ label:String,_ unit:String,_ scale:Double) throws {
            let valid = values.compactMap { $0 }
            if valid.count == values.count { try add(label,unit,valid.reduce(0,+)/scale) }
            else if !valid.isEmpty { drafts.count("Skipped partial lap totals") }
        }
        try total(laps.map(\.seconds),"Workout duration","min",60)
        try total(laps.map(\.meters),"Workout distance","km",1000)
        try total(laps.map(\.energy),"Workout energy","kcal",1)
        if laps.count == 1,let pulse = laps.first?.average {
            try add("Workout average heart rate","bpm",pulse)
        } else if laps.allSatisfy({ $0.average != nil && ($0.seconds ?? 0) > 0 }) {
            let duration = laps.reduce(0) { $0 + ($1.seconds ?? 0) }
            let weighted = laps.reduce(0) { $0 + ($1.seconds ?? 0)*($1.average ?? 0) }
            try add("Workout average heart rate","bpm",weighted/duration,"Lap averages weighted by duration")
        } else if let mean = current.track.mean {
            try add("Workout sampled heart rate","bpm",mean,"Trackpoint mean · " + current.track.description)
        }
        let peaks = laps.compactMap(\.peak)
        if peaks.count == laps.count,let maxHR = peaks.max() { try add("Workout peak heart rate","bpm",maxHR) }
        if drafts.items.count == first { drafts.count("Skipped TCX activities without complete lap readings") }
    }
}
