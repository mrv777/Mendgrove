import XCTest
import Foundation
@testable import MendgroveCore

final class RecordsTests: XCTestCase {
    let owner = Person("Casey Rivera")
    let relative = Person("Robin Rivera", relationship:"Parent", color:1)
    var today:Date { Day.date("2024-02-29")! }
    func value(_ number: Double, days:Int = 0, name:String = "Heart rate", source:String = "Home", unit:String = "bpm", qualifier:String = "") -> Record {
        Record(.measurement,name,person:owner.id,date:Calendar.current.date(byAdding:.day,value:days,to:today)!,source:source,reading:Reading(number,unit,qualifier:qualifier))
    }

    func testCopyOnWritePreservesEveryFieldAndFlatSerialization() throws {
        var seed = Record(.medication,"Sample medication",person:owner.id,date:today,detail:"Copy from package",source:"Clinic",notes:"Fictional")
        seed.tags = ["A","B"]
        seed.sourceID = UUID()
        seed.sourcePage = 1
        seed.doseTimes = [480]
        seed.setDose(on:today,minute:480,state:.skipped)
        seed.nextID = UUID()
        seed.completed = today
        seed.deleted = today
        seed.recurrence = .daily
        let bytes = try JSONEncoder().encode(seed)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with:bytes) as? [String:Any])
        XCTAssertNil(object["storage"])
        XCTAssertEqual(object["title"] as? String,seed.title)
        let snapshot = try JSONDecoder().decode(Record.self,from:bytes)
        XCTAssertEqual(snapshot,seed)
        var copy = seed
        copy.title = "Replacement"
        XCTAssertNotEqual(copy,snapshot)
        copy.title = seed.title
        XCTAssertEqual(copy,seed)
        copy.setDose(on:today,minute:480,state:.taken)
        copy.doseTimes?.append(1020)
        copy.tags?[0] = "Updated"
        XCTAssertEqual(seed.doseTimes,[480])
        XCTAssertEqual(seed.doseLog?.first?.status,.skipped)
        XCTAssertEqual(seed.tags,["A","B"])
        XCTAssertEqual(seed,snapshot)
        var doc = Record(.document,"Test file",person:owner.id)
        doc.document = Document(filename:"record.txt",data:Data("Hello".utf8),pages:["Hello"])
        var clone = doc
        clone.document?.pages[0] = "Revised"
        XCTAssertEqual(doc.document?.pages,["Hello"])
        var point = value(12)
        let original = point
        point.reading?.low = 4
        XCTAssertNil(original.reading?.low)
        XCTAssertNotEqual(point,original)
    }

    func testDatesAreCivilDaysAndNeverRepaired() throws {
        for text in ["2025-02-29","2024-13-01","2024-01-32","0000-02-01","2026-02-1","", "2026-00-11", "99999999999999999-01-01"] {
            XCTAssertNil(Day.date(text),text)
        }
        for text in ["1999-12-31","2024-02-29","2025-03-09","2025-11-02"] {
            XCTAssertEqual(Day.key(try XCTUnwrap(Day.date(text))),text)
        }
        XCTAssertEqual(Day.key(today),"2024-02-29")
    }

    func testInvalidIdentityAndInvalidDataCannotReachIndex() throws {
        var person = owner
        person.archived = true
        XCTAssertThrowsError(try Library(people:[]).validate())
        XCTAssertThrowsError(try Library(people:[person]).validate())
        XCTAssertThrowsError(try Library(people:[owner,owner]).validate())
        person.archived = false
        person.birth = "2024-14-01"
        XCTAssertThrowsError(try Library(people:[person]).validate())
        let correct = value(42)
        let valid = Library(people:[owner],records:[correct])
        try valid.validate()
        XCTAssertThrowsError(try Library(people:[relative],records:[correct]).validate())
        XCTAssertThrowsError(try Library(people:[owner],records:[correct,correct]).validate())
        for invalid in [Double.nan,.infinity,-.infinity,1e300,1e-300] {
            XCTAssertThrowsError(try Library(people:[owner],records:[value(invalid)]).validate())
        }
        var missing = correct
        missing.reading = nil
        XCTAssertThrowsError(try Library(people:[owner],records:[missing]).validate())
        var reversed = correct
        reversed.reading?.low = 50
        reversed.reading?.high = 20
        XCTAssertThrowsError(try Library(people:[owner],records:[reversed]).validate())
        var invalid = correct
        invalid.sourcePage = 1
        XCTAssertThrowsError(try Library(people:[owner],records:[invalid]).validate())
        let archive = try LibraryCodec.encode(valid)
        XCTAssertEqual(try LibraryCodec.decode(archive).records,[correct])
        var damaged = archive
        damaged[12] ^= 1
        XCTAssertThrowsError(try LibraryCodec.decode(damaged))
    }

    func testDeletedSourceRestoreAndPurgeDoNotDeleteConfirmedReadings() throws {
        var document = Record(.document,"Checkup",person:owner.id)
        document.document = Document(filename:"check.pdf",data:Data("PDF".utf8),pageCount:2)
        var point = value(49)
        point.sourceID = document.id
        point.sourcePage = 2
        var related = Library(people:[owner,relative],records:[document,point])
        try related.validate()
        related.records[1].personID = relative.id
        XCTAssertThrowsError(try related.validate())
        related.records[1] = point
        related.records[1].sourcePage = 3
        XCTAssertThrowsError(try related.validate())
        related.records[1] = point
        related.purge([document.id,point.id])
        XCTAssertEqual(related.records.count,2)
        related.records[0].deleted = today
        var index = RecordsIndex(related,person:owner)
        XCTAssertTrue(index.documents.isEmpty)
        XCTAssertEqual(index.trash.map(\.id),[document.id])
        XCTAssertEqual(index.series.first?.latest.sourceID,document.id)
        related.records[0].deleted = nil
        index = RecordsIndex(related,person:owner,previous:index)
        XCTAssertEqual(index.documents.first?.id,document.id)
        related.records[0].deleted = today
        related.purge([document.id,point.id])
        XCTAssertEqual(related.records.count,1)
        XCTAssertNil(related.records.first?.sourceID)
        XCTAssertNil(related.records.first?.sourcePage)
        XCTAssertTrue(related.attachmentIDs.isEmpty)
        try related.validate()
    }

    func testDosesHaveOneLogPerSlotAndRetainHistoryAfterChange() throws {
        var medicine = Record(.medication,"Fictional",person:owner.id)
        medicine.doseTimes = [480,1020]
        medicine.setDose(on:today,minute:480,state:.skipped)
        medicine.setDose(on:today,minute:480,state:.taken)
        medicine.setDose(on:today,minute:1020,state:.skipped)
        XCTAssertEqual(medicine.doseLog?.count,2)
        XCTAssertEqual(medicine.dose(on:today,minute:480)?.status,.taken)
        medicine.setDose(on:today,minute:480,state:nil)
        XCTAssertNil(medicine.dose(on:today,minute:480))
        XCTAssertEqual(medicine.doseLog?.count,1)
        medicine.doseTimes = [1080]
        try Library(people:[owner],records:[medicine]).validate()
        let original = try XCTUnwrap(medicine.doseLog?.first)
        medicine.doseLog = [original,original]
        XCTAssertThrowsError(try Library(people:[owner],records:[medicine]).validate())
        medicine.doseLog = [DoseLog(day:"2025-02-30",minute:0,status:.skipped)]
        XCTAssertThrowsError(try Library(people:[owner],records:[medicine]).validate())
        medicine.doseLog = []
        for times in [[-1],[1440],[480,480]] {
            medicine.doseTimes = times
            XCTAssertThrowsError(try Library(people:[owner],records:[medicine]).validate())
        }
    }

    func testRecurringAppointmentDoesNotMultiplyOnRepeatedCompletion() throws {
        var visit = Record(.appointment,"Vision visit",person:relative.id,date:today,detail:"Office")
        visit.recurrence = .yearly
        let task = Record(.reminder,"Bring forms",person:owner.id,date:today.addingTimeInterval(-500))
        var people = Library(people:[owner,relative],records:[visit,task])
        try people.setCompleted(visit.id,done:true)
        let next = try XCTUnwrap(people.record(people.record(visit.id)?.nextID))
        XCTAssertEqual(Day.key(next.date),"2025-02-28")
        XCTAssertTrue(next.isOpen)
        XCTAssertEqual(next.personID,relative.id)
        XCTAssertNil(next.nextID)
        try people.setCompleted(visit.id,done:true)
        try people.setCompleted(visit.id,done:false)
        try people.setCompleted(visit.id,done:true)
        XCTAssertEqual(people.records.count,3)
        XCTAssertEqual(people.agenda().map(\.id),[task.id,next.id])
        XCTAssertEqual(people.agenda(person:relative.id).map(\.id),[next.id])
        people.people[1].archived = true
        XCTAssertEqual(people.agenda().map(\.id),[task.id])
        XCTAssertEqual(people.records.count,3)
        XCTAssertThrowsError(try people.setCompleted(UUID(),done:true))
    }

    func testDayOnlyPlansStayUpcomingAndExportTheLocalDate() {
        let timed = Record(.appointment,"Exam",person:owner.id,date:today)
        var allDay = timed
        allDay.dateOnly = true
        XCTAssertTrue(timed.isUpcoming(at:today))
        XCTAssertFalse(timed.isUpcoming(at:today.addingTimeInterval(10)))
        XCTAssertTrue(allDay.isUpcoming(at:today.addingTimeInterval(10)))
        XCTAssertFalse(allDay.isUpcoming(at:today.addingTimeInterval(86400)))
        let text = String(decoding:CalendarEvent.data(allDay,created:today),as:UTF8.self)
        XCTAssertTrue(text.contains("DTSTART;VALUE=DATE:20240229\r\n"))
        XCTAssertFalse(text.contains("DTSTART:"))
        XCTAssertTrue(String(decoding:CalendarEvent.data(timed),as:UTF8.self).contains("DTSTART:"))
    }

    func testCalendarEscapesLinesAndFoldsUnicodeWithoutLeakingNotes() throws {
        let title = String(repeating:"成人检查🩺",count:40) + "\r\nATTENDEE:Example"
        let event = Record(.appointment,title,person:owner.id,date:today,detail:"Oak, Sun; First\\Wing",notes:"private note")
        let text = String(decoding:CalendarEvent.data(event,created:today),as:UTF8.self)
        let lines = text.components(separatedBy:"\r\n")
        XCTAssertTrue(lines.allSatisfy { $0.utf8.count <= 75 })
        XCTAssertFalse(lines.contains { $0.hasPrefix("ATTENDEE:") })
        let unfolded = text.replacingOccurrences(of:"\r\n ",with:"")
        XCTAssertTrue(unfolded.contains("\\nATTENDEE:Example"))
        XCTAssertTrue(unfolded.contains("LOCATION:Oak\\, Sun\\; First\\\\Wing"))
        XCTAssertFalse(text.contains("private note"))
        XCTAssertFalse(text.contains("�"))
        XCTAssertEqual(lines.last,"")
    }

    func testSourceCaseUnitPrecisionAndProfileIsolation() throws {
        var a = value(72)
        a.tags = ["Cardio"]
        a.notes = "Café visit"
        let b = value(68,days:-2,name:" heart RATE ",source:"HOME",unit:"bpm ")
        let c = value(66,source:"Device")
        let d = value(18,unit:"BPM")
        var e = value(77); e.personID = relative.id
        var f = value(75); f.deleted = today
        var document = Record(.document,"Lab report",person:owner.id,date:today)
        document.document = Document(filename:"report.txt",data:Data([2]),pageCount:2,pages:["Notes","Álgebra – test Ω μετρήσεις"])
        var first = owner
        first.pins = [try XCTUnwrap(d.metric)]
        var data = Library(people:[first,relative],records:[a,b,c,d,e,f,document])
        try data.validate()
        let index = RecordsIndex(data,person:first)
        XCTAssertEqual(index.series.count,3)
        XCTAssertEqual(index.series.first?.id,d.metric)
        XCTAssertEqual(index.series.first(where:{$0.id == a.metric})?.rows.count,2)
        XCTAssertEqual(index.trash.count,1)
        XCTAssertNil(index.byID[e.id])
        XCTAssertEqual(index.search("cafe cardio").first?.id,a.id)
        let page = try XCTUnwrap(index.search("report algebra Ω").first)
        XCTAssertEqual(page.page,2)
        XCTAssertTrue(page.excerpt.contains("Álgebra"))
        XCTAssertTrue(index.search("algebra",kind:.measurement).isEmpty)
        XCTAssertEqual(index.search("",limit:2).count,2)
        XCTAssertTrue(index.search("77").isEmpty)
        data.records[0].notes = "Other note"
        data.records[0].reading?.unit = "BPM"
        let rebuilt = RecordsIndex(data,person:first,previous:index)
        XCTAssertTrue(rebuilt.search("cafe").isEmpty)
        XCTAssertEqual(rebuilt.search("other").first?.id,a.id)
        XCTAssertEqual(rebuilt.series.first?.rows.count,2)
        XCTAssertEqual(index.search("cafe").count,1)
        let other = RecordsIndex(data,person:relative,previous:rebuilt)
        XCTAssertEqual(other.records.map(\.id),[e.id])
        XCTAssertTrue(other.search("other").isEmpty)
    }

    func testBrowsePromotionsEndpointLimitsAndOpenOrder() {
        let appointments = (1...20).map { i in Record(.appointment,"Visit \(i)",person:owner.id,date:today.addingTimeInterval(Double(i*600))) }
        let values = (0..<20).map { value(Double($0),days:(-$0)) }
        let rows = appointments + values
        let index = RecordsIndex(Library(people:[owner],records:rows),person:owner)
        XCTAssertEqual(index.browse().count,rows.count)
        XCTAssertEqual(Set(index.browse().map(\.id)).count,rows.count)
        XCTAssertEqual(index.browse(kind:.appointment).map(\.id),appointments.map(\.id))
        XCTAssertEqual(index.browse(kind:.measurement).map(\.id),values.map(\.id))
        XCTAssertEqual(index.browse(promoting:[values[19].id],limit:1).first?.id,values[19].id)
        for n in -1...42 {
            let results = index.browse(promoting:[values[0].id,appointments[0].id],limit:n)
            XCTAssertEqual(results.count,min(max(0,n),rows.count))
            XCTAssertEqual(Set(results.map(\.id)).count,results.count)
        }
    }

    func testRecentCombinesRecordsWithoutRepeatingOverview() throws {
        let sample = Samples.family()
        let list = sample.index.recent
        XCTAssertEqual(list.count,5)
        XCTAssertTrue(list.contains { $0.kind == .document })
        XCTAssertTrue(list.contains { $0.kind == .note })
        XCTAssertTrue(list.contains { $0.kind == .symptom })
        XCTAssertTrue(Set(list.map(\.id)).isDisjoint(with:sample.index.series.prefix(3).map(\.latest.id)))
        try sample.library.validate()
        XCTAssertTrue(list.allSatisfy { !$0.kind.isPlanned })
        XCTAssertTrue(zip(list.dropFirst(),list).allSatisfy { $0.date <= $1.date })
    }
}
