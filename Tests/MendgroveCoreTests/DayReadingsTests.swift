import XCTest
@testable import MendgroveCore

final class DayReadingsTests:XCTestCase {
    let p = Person("Jordan Example")
    let date = Day.date("2026-06-02")!
    func point(_ title:String,_ t:Int,_ source:String = "Example") -> Record {
        Record(.measurement,title,person:p.id,date:Day.time(t,on:date),source:source,reading:Reading(5,"U"))
    }
    func digest(_ rows:[Record],pinned:Bool = false) -> OverviewDigest {
        var profile = p
        if pinned,let value = rows.first?.metric { profile.pins = [value] }
        let index = RecordsIndex(Library(people:[profile],records:rows),person:profile)
        return OverviewDigest(index:index,pins:index.pins)
    }
    func testOnlyExactSlotsWithMissingValuesKeptEmpty() throws {
        let a = point("A",350),b = point("B",430),c = point("A",430)
        let v = Record(.visit,"Visit",person:p.id,date:date)
        var lab = point("C",621)
        lab.lab = LabInfo("Panel")
        let sample = digest([v,a,b,c,lab])
        let day = try XCTUnwrap(sample.day)
        XCTAssertEqual(day.visit?.id,v.id)
        XCTAssertEqual(day.times,[a.date,b.date])
        XCTAssertEqual(day.lines.map(\.name),["A","B"])
        XCTAssertEqual(day.lines[0].entries[b.date]?.id,c.id)
        XCTAssertNil(day.lines[1].entries[a.date])
        XCTAssertEqual(day.lines[1].entries[c.date]?.id,b.id)
        XCTAssertNil(digest([v,Record(.visit,"Second visit",person:p.id,date:date),a,b,c]).day?.visit)
        XCTAssertEqual(sample.recentLabs.first?.records.first?.id,lab.id)
    }
    func testUnnamedSourceDocumentsDoNotFormBloodPressurePairsOrSameDayColumns() throws {
        var systolic = point("Systolic blood pressure",350,"")
        var diastolic = point("Diastolic blood pressure",430,"")
        systolic.sourceID = UUID()
        diastolic.sourceID = UUID()
        let companion = try XCTUnwrap(systolic.metric?.pressureCompanion)
        XCTAssertNotEqual(companion,diastolic.metric)
        XCTAssertNil(digest([systolic,diastolic]).day)
        diastolic.sourceID = systolic.sourceID
        XCTAssertEqual(companion,diastolic.metric)
        XCTAssertNotNil(digest([systolic,diastolic]).day)
    }
    func testNoInventedPairingOrCollapsedDaysAndPinsStillWin() {
        let a = point("A",100), b = point("B",240)
        XCTAssertEqual(digest([b,a],pinned:true).day?.lines.first?.name,"B")
        var lab = point("Test",105)
        lab.lab = LabInfo("Panel")
        XCTAssertNil(digest([lab,a,b],pinned:true).day)
        XCTAssertNil(digest([a,b,point("B",240)]).day)
        XCTAssertNil(digest([a,b,point("D",121),point("C",240),point("C",127)]).day)
        XCTAssertNil(digest([a,b,point("C",100,"Another")]).day)
        var older = point("A",240)
        older.date = date.addingTimeInterval(-86_400)
        XCTAssertNil(digest([a,b,older]).day)
        var different = point("C",100)
        different.date = different.date.addingTimeInterval(5)
        XCTAssertNil(digest([a,b,different]).day)
        var watch = point("C",100)
        watch.notes = "Watch summary · Example"
        XCTAssertNil(digest([a,b,watch]).day)
        var unknown = point("D",230)
        unknown.dateOnly = true
        XCTAssertNil(digest([a,b,unknown]).day)
    }
}
