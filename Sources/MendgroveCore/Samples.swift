import Foundation
import CoreGraphics
import CoreText

/// This entire household lives in memory. It is never seeded into a personal library.
public enum Samples {
    public static func family(now: Date = .now) -> LoadedLibrary {
        let cal = Calendar.current
        func day(_ offset: Int, _ hour: Int = 10, _ minute: Int = 0) -> Date {
            let shifted = cal.date(byAdding: .day, value: offset, to: now) ?? now
            return cal.date(bySettingHour: hour, minute: minute, second: 0, of: shifted) ?? shifted
        }
        var alex = Person("Alex Morgan", relationship: "Me", color: 0)
        alex.birth = "1988-05-17"; alex.bloodType = "O+"
        alex.doctor = "Dr. Jamie Park"; alex.doctorPhone = "(555) 010-2020"
        alex.emergencyName = "Jordan Morgan"; alex.emergencyPhone = "(555) 010-2244"
        var jordan = Person("Jordan Morgan", relationship: "Spouse", color: 2)
        jordan.birth = "1989-04-11"; jordan.emergencyName = alex.name
        var olive = Person("Olive Morgan", relationship: "Child", color: 4)
        olive.birth = "2017-08-28"; olive.doctor = "Dr. Riley Thomas"
        var robin = Person("Robin Ellis", relationship: "Parent", color: 3)
        robin.birth = "1962-06-07"
        let people = [alex, jordan, olive, robin]
        var rows: [Record] = []
        var files = [UUID: Data]()
        func add(_ person: Person, _ kind: Kind, _ title: String, _ when: Date, _ detail: String = "", _ source: String = "", _ notes: String = "") {
            rows.append(Record(kind, title, person: person.id, date: when, detail: detail, source: source, notes: notes))
        }
        func series(_ person: Person, _ title: String, _ unit: String, _ source: String, _ values: [Double], _ gap: Int, _ end: Int, _ hour: Int, _ lower: Double? = nil, _ upper: Double? = nil) {
            for (i, value) in values.enumerated() {
                let date = day(end - gap * (values.count - i - 1), hour)
                let reading = Reading(value, unit, low: lower, high: upper)
                rows.append(Record(.measurement, title, person: person.id, date: date, source: source, reading: reading))
            }
        }
        func report(_ person: Person, _ title: String, _ facility: String, _ offset: Int, _ category: String, _ lines: [String]) -> UUID {
            let date = day(offset)
            let data = SamplePDF.generate(person: person.name, title: title, date: date, source: facility, lines: lines)
            let thumbnail = ScanEffects.preview(data, maxPixels: 300).flatMap { ScanEffects.encode($0) }
            let doc = Document(filename: "\(title).pdf", data: data, pages: [([facility, title, person.name, "Report date: " + Day.key(date)] + lines).joined(separator: "\n")], thumbnail: thumbnail)
            var file = Record(.document, title, person: person.id, date: date, detail: category, source: facility)
            file.document = doc; files[doc.id] = data
            rows.append(file)
            return file.id
        }
        let lab = "Brookside Lab"
        let watch = "Garmin Connect"
        series(alex, "Resting heart rate", "bpm", watch, [69,67,68,64,63,66,69,67,65,64,66,63,62,63,66,65,64,64,66,64,62], 2, -1, 7)
        series(alex, "Weight", "lb", "Home scale", [162,162.7,163,162.4,161.2,161,162.2,161.7,160.4,160.9,161.4,160.8,159.5,159.2,160.1,159.6,158.4], 6, -2, 8)
        series(alex, "Sleep", "hr", watch, [6.1,6.5,7.2,6.8,7.4,8.2,7.4,6.6,7.2,7.1,7.6,7.9,6.5,6.2,6.7,7.3,7.8,7.1,7.6], 1, -1, 6)
        series(alex, "LDL cholesterol", "mg/dL", lab, [126,121,118,124,119,111,105,108,98,102], 90, -3, 9, nil, 100)
        series(alex, "HDL cholesterol", "mg/dL", lab, [51,56,53,62,58,57,62,64,66,65], 90, -3, 9, 40, nil)
        series(alex, "Triglycerides", "mg/dL", lab, [117,106,97,110,125,115,108,107,93,86], 90, -3, 9, 0, 150)
        series(alex, "Systolic blood pressure", "mmHg", "Home cuff", [121,120,118,114,119,115,112,117,116], 7, -9, 8)
        series(alex, "Diastolic blood pressure", "mmHg", "Home cuff", [81,78,80,72,79,77,76,79,74], 7, -9, 8)
        let reportID = report(alex, "Lipid panel", lab, -3, "Lab report", [
            "HDL cholesterol    65 mg/dL     Reference: ≥ 40",
            "LDL cholesterol    102 mg/dL   Reference: ≤ 100",
            "Triglycerides      86 mg/dL     Reference: 0–150"
        ])
        for i in rows.indices where rows[i].kind == .measurement && rows[i].source == lab {
            rows[i].lab = LabInfo("Lipid panel")
        }
        for i in rows.indices where rows[i].source == lab && rows[i].kind == .measurement && cal.isDate(rows[i].date, inSameDayAs: day(-3)) {
            rows[i].sourceID = reportID; rows[i].sourcePage = 1
        }
        for (offset,values) in [(-3,[91.0,9.4,139,4.3,104,0.87,15,4.3]),(-93,[87.0,9.6,141,4.5,105,0.81,16,4.5])] {
            let markers:[(String,String,Double,Double)] = [
                ("Glucose","mg/dL",70,99),("Calcium","mg/dL",8.5,10.2),("Sodium","mmol/L",135,145),
                ("Potassium","mmol/L",3.6,5.2),("Chloride","mmol/L",98,108),("Creatinine","mg/dL",0.6,1.1),
                ("BUN","mg/dL",7,20),("Albumin","g/dL",3.5,5)
            ]
            let results = zip(markers,values).map { marker,value in
                (marker.0,Reading(value,marker.1,low:marker.2,high:marker.3))
            }
            let lines = results.map { name,item in "\(name)    \(item.formatted)     Reference: \(item.rangeText ?? "")" }
            let docID = report(alex,"Metabolic panel",lab,offset,"Lab report",lines + ["Fasting status    Yes"])
            for (name,value) in results {
                var result = Record(.measurement,name,person:alex.id,date:day(offset,9),source:lab,reading:value)
                result.lab = LabInfo("Metabolic panel")
                result.sourceID = docID; result.sourcePage = 1
                rows.append(result)
            }
            var status = Record(.labText,"Fasting status",person:alex.id,date:day(offset,9),detail:"Yes",source:lab)
            status.lab = LabInfo("Collection")
            status.sourceID = docID; status.sourcePage = 1
            rows.append(status)
        }
        _ = report(alex, "Annual visit summary", "Willow Primary Care", -11, "Visit summary", ["Visit with Dr. Jamie Park", "Topics discussed: sleep log, running and family history.", "Bring the home blood pressure log to the next visit."])
        _ = report(alex, "Dental exam", "Juniper Dental", -92, "Dental", ["Routine exam and cleaning", "Previous images on file.", "Next review scheduled with Dr. Park."])
        _ = report(alex, "Vision prescription", "Grove Optometry", -180, "Prescription", ["Routine vision exam", "Glasses prescription on file.", "Annual follow-up."])
        add(alex, .appointment, "Annual physical", day(2,9,30), "Willow Primary Care", "Dr. Jamie Park", "Bring the home readings and lipid panel. Ask which results to repeat and when.")
        add(alex, .reminder, "Refill prescription", day(5,12), "Northside Pharmacy")
        add(alex, .appointment, "Dental cleaning", day(12,14), "Juniper Dental")
        add(alex, .visit, "Primary care visit", day(-11,9), "Willow Primary Care", "Dr. Jamie Park")
        add(alex, .symptom, "Mild headache", day(-6,17), "2 of 10", "", "After a long afternoon at the computer. Lasted about an hour.")
        add(alex, .note, "Questions for my physical", day(-1,16), "", "", "How often should I check my blood pressure at home?\nWhich previous records would be useful?")
        add(alex, .allergy, "Penicillin", day(-2200), "Hives", "Reported at intake")
        add(alex, .condition, "Seasonal allergies", day(-900), "Spring pollen")
        add(alex, .medication, "Cetirizine", day(-130), "10 mg tablet", "Dr. Jamie Park", "Fictional prescription for demonstration only.")
        rows[rows.count-1].doseTimes = [8 * 60]
        add(alex, .medication, "Vitamin D", day(-100), "Supplement", "", "Sample entry")
        rows[rows.count-1].doseTimes = [18 * 60]
        for i in rows.indices where rows[i].kind == .medication {
            for offset in -7 ... -1 {
                let minute = rows[i].doseTimes?[0] ?? 480
                let ts = day(offset,minute / 60,3)
                if rows[i].doseLog == nil { rows[i].doseLog = [] }
                rows[i].doseLog?.append(DoseLog(day: Day.key(ts), minute: minute, status: .taken, timestamp: ts))
            }
        }
        add(alex, .immunization, "Influenza", day(-54), "Seasonal vaccine", "Northside Pharmacy")
        add(alex, .insurance, "Family medical plan", day(-240), "Member · SAMPLE-001", "Evergreen")
        add(alex, .provider, "Dr. Jamie Park", day(-360), "Primary care · (555) 010-2020", "Willow Primary Care")
        add(alex, .familyHistory, "Migraine", day(-1000), "Parent")
        add(jordan, .appointment, "Vision check", day(1,14,30), "Grove Optometry")
        add(jordan, .immunization, "Influenza", day(-55), "Seasonal vaccine")
        add(jordan, .note, "Running journal", day(-2), "", "", "First 5 km run this season.")
        series(jordan, "Steps", "steps", "Apple Watch", [7063,8950,5623,6703,8906,11003,7532,8640,9650,10505], 1, -1, 21)
        series(jordan, "Resting heart rate", "bpm", "Apple Watch", [61,62,58,57,59,62,61,58,59,61,60], 1, -1, 6)
        _ = report(jordan, "Vision check", "Grove Optometry", -350, "Visit summary", ["Annual exam", "Next visit in one year."])
        add(olive, .reminder, "Send school health form", day(3,8), "Elementary school")
        add(olive, .appointment, "Pediatrics visit", day(9,16,15), "Oak Pediatrics", "Dr. Riley Thomas")
        add(olive, .immunization, "Influenza", day(-41), "School health clinic")
        add(olive, .allergy, "Pollen", day(-710), "Itchy eyes")
        series(olive, "Height", "in", "Oak Pediatrics", [40.2,41,42,43.2,44.6,45.2,46,47.8,49,50.5,51.7], 120, -5, 12)
        series(olive, "Weight", "lb", "Oak Pediatrics", [41,43,45,47,49.4,50,52,54,56.3,60,62.5], 120, -5, 12)
        _ = report(olive, "School health form", "Oak Pediatrics", -5, "School", ["Annual visit completed", "Immunization record on file."])
        add(robin, .appointment, "Physical therapy", day(6,11), "Lakeside Therapy")
        add(robin, .visit, "Physical therapy", day(-2), "Lakeside Therapy")
        series(robin, "Walking distance", "mi", "Phone", [1.2,1.1,1.3,1.4,1.5,1.2,1.4,1.6,1.8], 1, -1, 18)
        series(alex,"Steps","steps",watch,[6952,9405,6129,7150,4218,7114,9361,7004,6353,5011,6093,7210,9047,10322,
            6124,8053,10978,5943,9503,12520,7534,5187,8645,11260,7610,9230,11236,8542],1,-1,18)
        let sleep: [(Double,Double,Double)] = [
            (55,224,117),(91,233,108),(78,241,107),(83,274,99),(87,278,109),
            (68,229,93),(54,213,105),(70,239,93),(83,244,111),(98,273,97),(52,257,117),(96,270,90)
        ]
        for (title,values) in [("Deep sleep",sleep.map { $0.0 }),("Light sleep",sleep.map { $0.1 }),("REM sleep",sleep.map { $0.2 })] {
            series(alex,title,"min",watch,values,1,-1,6)
        }
        for i in rows.indices where (rows[i].source == watch || rows[i].source == "Apple Watch") && rows[i].reading != nil {
            rows[i].tags = ["Imported",rows[i].source == watch ? "Garmin Connect":"Apple Health"]
        }
        for (offset,sport,dist,duration,hr) in [(-1,"Running",5.18,30.4,142),(-3,"Cycling",18.6,51.6,127),
                                                (-5,"Walking",2.73,32.0,103),(-7,"Running",4.5,29.2,137),
                                                (-10,"Cycling",12.8,43.2,132),(-16,"Walking",3.4,40.2,98)] {
            for (title,unit,value) in [("Workout distance","km",dist),("Workout duration","min",duration),
                                      ("Workout average heart rate","bpm",Double(hr))] {
                var row = Record(.measurement,title,person:alex.id,date:day(offset,7,15),
                    source:"Garmin FIT · \(sport)",notes:"Sample workout · \(sport)",reading:Reading(value,unit))
                row.tags = ["Imported","FIT"]
                rows.append(row)
            }
        }
        var family = people
        family[0].pins = [MetricKey("Resting heart rate","bpm",watch), MetricKey("Weight","lb","Home scale"), MetricKey("Sleep","hr",watch)]
        return LoadedLibrary(library: Library(people: family, records: rows), demoData: files)
    }
}

private enum SamplePDF {
    static func generate(person: String, title: String, date: Date, source: String, lines: [String]) -> Data {
        let data = NSMutableData()
        var rect = CGRect(x: 0, y: 0, width: 595, height: 790)
        guard let target = CGDataConsumer(data: data), let c = CGContext(consumer: target, mediaBox: &rect, nil) else { return Data() }
        let ink = CGColor(red: 0.07, green: 0.19, blue: 0.22, alpha: 1)
        let brand = CGColor(red: 0.02, green: 0.47, blue: 0.44, alpha: 1)
        func text(_ value: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat, _ color: CGColor, _ bold: Bool = false) {
            let font = CTFontCreateWithName((bold ? "HelveticaNeue-Bold" : "HelveticaNeue") as CFString, size, nil)
            let attr: [NSAttributedString.Key: Any] = [.init(kCTFontAttributeName as String): font, .init(kCTForegroundColorAttributeName as String): color]
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: value, attributes: attr))
            c.textPosition = CGPoint(x: x, y: 790 - y); CTLineDraw(line, c)
        }
        c.beginPDFPage(nil)
        c.setFillColor(CGColor(gray: 1, alpha: 1)); c.fill(rect)
        c.setFillColor(brand); c.fill(CGRect(x: 0, y: 770, width: 595, height: 20))
        text(source, 45, 82, 22, brand, true)
        text("SAMPLE", 480, 80, 13, brand, true)
        text(title, 45, 162, 33, ink, true)
        text(person, 46, 194, 16, ink)
        text("Report date: " + Day.key(date), 46, 219, 15, ink)
        for (i, line) in lines.enumerated() {
            let y = 274 + CGFloat(i) * 54
            c.setFillColor(brand.copy(alpha: 0.08)!); c.fill(CGRect(x: 41, y: 790-y-14, width: 510, height: 40))
            text(line, 56, y, 13.5, ink)
        }
        text("Illustrative fictional record. Not for clinical use.", 45, 745, 12, brand)
        c.endPDFPage(); c.closePDF()
        return data as Data
    }
}
