#if DEBUG
import Foundation
import MendgroveCore

/// Synthetic QA fixtures built offline. The phantom has geometric calibration
/// features only. This code is completely excluded from distribution builds.
enum ReviewExamples {
    static func oneDay() throws -> LoadedLibrary {
        let name = "Example Clinic",day = Day.date("2026-06-16")!
        var p = Person("Reese Morgan",relationship:"Spouse")
        var file = Record(.document,"Care summary",person:p.id,date:day,detail:"Visit notes",source:name)
        let sample = "Please bring the activity log to the next visit. No appointment has been scheduled."
        let data = Data(sample.utf8)
        let doc = Document(filename:"Sample.txt",data:data,pages:[sample])
        file.document = doc
        var visit = Record(.visit,"Wellness visit",person:p.id,date:day,source:name,notes:sample)
        visit.sourceID = file.id; visit.sourcePage = 1
        var rows = [visit,file,Record(.reminder,"Bring the activity log",person:p.id,date:Date.now.addingTimeInterval(85_000))]
        let measures = [("Systolic blood pressure",116,"mmHg"),("Diastolic blood pressure",75,"mmHg"),
                        ("Heart rate",72,"bpm"),("Oxygen saturation",98,"%"),("Respiratory rate",15,"breaths/min"),
                        ("Temperature",98,"°F"),("Body weight",153,"lb")]
        for (i,m) in measures.enumerated() {
            for (t,change) in [(612,0),(678,1)] where !(i == 4 && change == 1) {
                var row = Record(.measurement,m.0,person:p.id,date:Day.time(t,on:day),source:name,reading:Reading(Double(m.1+change),m.2))
                row.sourceID = file.id;row.sourcePage = 1
                rows.append(row)
            }
        }
        for i in 0..<12 {
            var row = Record(.measurement,"Example \(i+1)",person:p.id,date:day,source:name,
                             reading:Reading(Double(i+1),"U/L",high:i == 0 ? nil:11))
            row.lab = LabInfo("Example panel")
            rows.append(row)
        }
        p.pins = Array(measures.prefix(3)).map { MetricKey($0.0,$0.2,name) }
        let library = Library(people:[p],records:rows)
        try library.validate()
        return LoadedLibrary(library:library,demoData:[doc.id:data])
    }

    static func imagingAndLabs(root:URL) throws -> LoadedLibrary {
        let sample = Samples.family()
        var person = sample.selected
        person.pins = []
        person.name = "Taylor Ellis"
        let study = try phantom(root:root)
        let document = try study.document(thumbnail:study.thumbnail())
        var ct = Record(.document,"CT · Calibration study",person:person.id,date:study.date ?? .now,detail:"Imaging",
                        source:"Northwood Imaging",notes:"Synthetic quality control images. No patient data.")
        ct.document = document
        var records = [ct]
        var bytes = [document.id:study.data]
        func date(_ key:String)->Date { Day.date(key)! }
        func addFile(_ title:String,category:String,date:Date,source:String,owner:UUID? = nil) -> UUID {
            var file = Record(.document,title,person:person.id,date:date,detail:category,source:source)
            let report = """
            # Health summary
            **Taylor Ellis** · \(date.fullDay) · Fictional sample

            > A personal index to the two original reports. Confirm values against the source before using them.

            ## Records on file
            | Report | Date | Results |
            | --- | --- | ---: |
            | Foxwood Laboratory Partners | March 23 | 90 |
            | Lakeside Regional Clinic | March 2 | 42 |

            ## Questions for my appointment
            - Which values can I compare directly?
            - Should I bring copies of the original reports?
            - Do both reports use the same units?

            ## Source notes
            Each result links to its original report. The same test can have different names and reference limits at different labs.
            """
            let contents = title == "Health summary" ? report : "Fictional input. \(title) \(date.fullDay)"
            let data = Data(contents.utf8)
            let doc = Document(filename:title+(title == "Health summary" ? ".md" : ".txt"),data:data,pages:[contents])
            bytes[doc.id] = data
            file.document = doc
            file.sourceID = owner
            records.append(file)
            return file.id
        }
        for title in ["Image guide","Scan notes","Calibration table","Reference details"] {
            _ = addFile(title,category:"Imaging",date:ct.date,source:"Northwood Imaging",owner:ct.id)
        }
        for (n,name,start) in [(90,"Foxwood Laboratory Partners","2025-03-23"),(42,"Lakeside Regional Clinic","2025-03-02")] {
            let when = Day.time(565,on:date(start))
            let id = addFile("Lab report",category:"Lab report",date:when,source:name)
            let panels = ["Blood count","Chemistry","Collection","Hormones","Lipid profile","Microscopy","Thyroid"]
            let names = ["Albumin","Alkaline phosphatase","Bicarbonate","Chloride","Creatinine","Glucose","Potassium","Sodium"]
            for i in 0..<n {
                let label = i < names.count ? names[i] : "Example test \(i+1)"
                let textual = i > n - 5
                let result = Reading(i % 50 == 3 ? 32 : Double(13 + (i*3 + n) % 14),i == 1 ? "U/L":"mg/dL",low:12,high:30,qualifier:i == 2 ? "<":"")
                var row = Record(textual ? .labText : .measurement,label,person:person.id,date:when,detail:textual ? "None detected" : nil,source:name,reading:textual ? nil:result)
                row.lab = LabInfo(panels[(i/11) % panels.count])
                row.sourceID = id; row.sourcePage = 1
                records.append(row)
            }
        }
        for (key,name) in [("2025-05-01","Health summary"),("2025-07-29","Source review"),("2026-04-04","Personal history")] {
            _ = addFile(name,category:"Summary",date:date(key),source:"Taylor Ellis")
        }
        let library = Library(people:[person],records:records)
        try library.validate()
        return LoadedLibrary(library:library,demoData:bytes)
    }

    private static func phantom(root:URL) throws -> StudyImport {
        let folder = root.appendingPathComponent("Phantom-\(UUID().uuidString)",isDirectory:true)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:folder) }
        let side = 204, depth = 65
        let sop = "1.2.840.10008.5.1.4.1.1.2"
        func le(_ n:Int) -> Data { Data([UInt8(truncatingIfNeeded:n),UInt8(truncatingIfNeeded:n>>8)]) }
        func word(_ n:Int)->Data { le(n) + le(n>>16) }
        func element(_ tag:Int,_ type:String,_ input:Data)->Data {
            var value = input
            if !value.count.isMultiple(of:2) { value.append(type=="UI" ? 0:32) }
            let prefix = le(tag>>16) + le(tag) + Data(type.utf8)
            let n = type == "OW" || type == "OB" ? le(0)+word(value.count) : le(value.count)
            return prefix+n+value
        }
        let centers = (0..<10).map { i -> (Int,Int) in
            let a = Double(i)/5 * Double.pi
            return (Int(cos(a)*64),Int(sin(a)*64))
        }
        for z in 1...depth {
            let uid = "2.25.410.\(z)"
            var file = Data(count:128) + Data("DICM".utf8)
            var meta = element(0x00020001,"OB",Data([0,1]))
            for (tag,value) in [(0x00020002,sop),(0x00020003,uid),(0x00020010,"1.2.840.10008.1.2.1"),(0x00020012,"2.25.2121")] {
                meta += element(tag,"UI",Data(value.utf8))
            }
            file += element(0x00020000,"UL",word(meta.count))
            file += meta
            let fields:[(Int,String,String)] = [
                (0x00080016,"UI",sop),(0x00080018,"UI",uid),(0x00080020,"DA","20261101"),
                (0x00080060,"CS","CT"),(0x0008103e,"LO","Sample phantom"),
                (0x00100010,"PN","ELLIS^TAYLOR"),(0x00100020,"LO","SAMPLE"),(0x00180050,"DS","2.5"),
                (0x0020000d,"UI","2.25.1"),(0x0020000e,"UI","2.25.11"),(0x00200013,"IS","\(z)"),
                (0x00200032,"DS","0\\0\\\(Double(z)*2.5)"),(0x00200037,"DS","1\\0\\0\\0\\1\\0"),(0x00200052,"UI","2.25.222"),
                (0x00201002,"IS","\(depth)"),(0x00280002,"US","1"),(0x00280004,"CS","MONOCHROME2"),
                (0x00280010,"US","\(side)"),(0x00280011,"US","\(side)"),(0x00280030,"DS","1\\1"),
                (0x00280100,"US","16"),(0x00280101,"US","16"),(0x00280102,"US","15"),(0x00280103,"US","0"),
                (0x00281050,"DS","1250"),(0x00281051,"DS","2500"),(0x00281052,"DS","0"),(0x00281053,"DS","1")]
            for (tag,type,s) in fields { file += element(tag,type,type == "US" ? le(Int(s)!) : Data(s.utf8)) }
            var pixels = [UInt16](repeating:0,count:side*side)
            let height = (z-33)*2
            for offset in pixels.indices {
                let x = offset%side-side/2, y = offset/side-side/2
                let radius = x*x+y*y
                let d = radius + height*height/4
                guard d < 9100 else { continue }
                var value = d > 8700 ? 2010 : 905
                if d < 1840 { value = (abs(x)%10 < 3 || abs(y)%10 < 3 || abs(height)%10 < 3) ? 1880:465 }
                if radius > 2300 && radius < 6900 {
                    for (j,c) in centers.enumerated() {
                        let dx = x-c.0,dy = y-c.1
                        if dx*dx + dy*dy < 160 { value = 245 + j*233; break }
                    }
                }
                pixels[offset] = UInt16(value+(7*x+9*y+29*z+5000)%65)
            }
            file += pixels.withUnsafeBytes { element(0x7fe00010,"OW",Data($0)) }
            try file.write(to:folder.appendingPathComponent("Sample\(z).dcm"))
        }
        return try StudyImport.prepare(files:[folder])
    }
}
#endif
