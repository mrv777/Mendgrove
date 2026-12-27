import XCTest
import Foundation
@testable import MendgroveCore

final class TrendTests: XCTestCase {
    let owner = Person("Test User")
    let origin = Date(timeIntervalSinceReferenceDate:123_456)
    func point(_ value:Double, _ offset:TimeInterval, _ low:Double? = nil,_ high:Double? = nil, _ relation:String = "") -> Record {
        Record(.measurement,"Value",person:owner.id,date:origin.addingTimeInterval(offset),reading:Reading(value,"U",low:low,high:high,qualifier:relation))
    }

    func testOneSidedBoundsVisibleEvenIfAllReadingsOutside() throws {
        let lower = Trend(rows:[point(3,0,10),point(7,1,10)])
        let upper = Trend(rows:[point(43,0,nil,20),point(52,1,nil,20)])
        XCTAssertTrue(lower.domain.contains(10))
        XCTAssertTrue(lower.domain.contains(3))
        XCTAssertTrue(upper.domain.contains(20))
        XCTAssertTrue(upper.domain.contains(52))
        XCTAssertEqual(upper.outside,2)
        XCTAssertEqual(lower.withLimits,2)
        XCTAssertEqual(lower.lower,10)
        XCTAssertNil(lower.upper)
        XCTAssertNil(upper.lower)
        XCTAssertEqual(upper.upper,20)
        XCTAssertEqual(Reading(10,"mg",low:10).status,.inside)
        XCTAssertEqual(Reading(10,"mg",high:10).status,.inside)
        XCTAssertEqual(Reading(9,"mg",low:10).status,.below)
        XCTAssertEqual(Reading(11,"mg",high:10).status,.above)
        XCTAssertEqual(Reading(11,"mg").status,.unknown)
    }

    func testMixedRangesAndInequalitiesDontCreateFalseBandsOrStats() throws {
        let precise = point(3,0,4,8)
        let second = point(5,1,3,7)
        let approximate = point(7,2,3,7,"~")
        let capped = point(100,3,3,7,"<")
        let series = Trend(rows:[capped,precise,approximate,second])
        XCTAssertNil(series.upper)
        XCTAssertNil(series.lower)
        XCTAssertEqual(series.points,[precise,second])
        XCTAssertEqual(series.excluded,2)
        XCTAssertEqual(series.outside,1)
        XCTAssertEqual(series.withLimits,2)
        XCTAssertEqual(series.change,2)
        XCTAssertEqual(series.min,3)
        XCTAssertEqual(series.max,5)
        XCTAssertEqual(series.mean,4)
        XCTAssertEqual(capped.reading?.status,.qualified)
        XCTAssertEqual(capped.reading?.formatted,"<100 U")
        let empty = Trend(rows:[capped,approximate])
        XCTAssertNil(empty.mean)
        XCTAssertNil(empty.min)
        XCTAssertNil(empty.max)
        XCTAssertNil(empty.change)
        XCTAssertNil(empty.nearest(origin))
        XCTAssertTrue(empty.sampled(maxCount:8).isEmpty)
    }

    func testNearestIsStableAtEdgesAndDownsamplingKeepsActualExtremes() throws {
        var rows = (0..<10003).map { point(Double($0%200),Double($0)) }
        rows[4602].reading?.value = 9000
        rows[4603].reading?.value = -1050
        let trend = Trend(rows:rows.reversed())
        XCTAssertEqual(trend.nearest(.distantPast),rows.first)
        XCTAssertEqual(trend.nearest(.distantFuture),rows.last)
        XCTAssertEqual(trend.nearest(origin.addingTimeInterval(4602.48))?.id,rows[4602].id)
        XCTAssertEqual(trend.nearest(origin.addingTimeInterval(4602.92))?.id,rows[4603].id)
        XCTAssertEqual(trend.nearest(origin.addingTimeInterval(4000))?.id,rows[4000].id)
        for count in [4,5,10,127,520,9999] {
            let points = trend.sampled(maxCount:count)
            XCTAssertLessThanOrEqual(points.count,count)
            XCTAssertEqual(points.first,rows.first)
            XCTAssertEqual(points.last,rows.last)
            XCTAssertTrue(points.contains(rows[4602]))
            XCTAssertTrue(points.contains(rows[4603]))
            XCTAssertTrue(zip(points,points.dropFirst()).allSatisfy { $0.date < $1.date })
        }
        XCTAssertEqual(trend.points.count,rows.count)
        XCTAssertEqual(trend.max,9000)
        XCTAssertEqual(trend.min,-1050)
        XCTAssertEqual(try XCTUnwrap(trend.mean),rows.reduce(0){ $0 + $1.reading!.value } / Double(rows.count),accuracy:0.00001)
    }

    func testDuplicateTimeFlatOrSinglePointDoesNotCollapseDomain() {
        var a = point(0,0)
        var b = point(0,0)
        a.updated = origin
        b.updated = origin.addingTimeInterval(1)
        let data = Trend(rows:[b,a])
        XCTAssertEqual(data.points,[a,b])
        XCTAssertEqual(data.change,0)
        XCTAssertEqual(data.domain,-1...1)
        let small = Trend(rows:[point(0.00000031,2)])
        XCTAssertTrue(small.domain.contains(0.00000031))
        XCTAssertLessThan(small.domain.upperBound,0.000001)
        XCTAssertNil(small.change)
    }

    func testEveryReadingAtEachEndpointMustAgree() {
        func series(_ values:[Double],_ dates:[Double]) -> Trend {
            var rows = [Record]()
            for i in values.indices {
                var row = point(values[i],dates[i])
                row.updated = origin.addingTimeInterval(Double(i))
                rows.append(row)
            }
            return Trend(rows:rows.reversed())
        }
        XCTAssertNil(series([10,10,12,20],[0,0,0,5]).change)
        XCTAssertNil(series([10,18,20,20],[0,5,5,5]).change)
        XCTAssertNil(series([10,10,12,10,10],[0,0,0,0,0]).change)
        XCTAssertEqual(series([10,10,10,20,20,20],[0,0,0,5,5,5]).change,10)
        XCTAssertEqual(series([10,8,12,20],[0,2,2,5]).change,10)
    }

    func testUnnamedLinkedResultsKeepOriginalsApartAndResolveOldPinsWithinProfile() throws {
        var person = owner
        let other = Person("Other")
        func document(_ day:Double) -> Record {
            var doc = Record(.document,"Example",person:owner.id,date:origin.addingTimeInterval(day))
            doc.document = Document(filename:"sensitive-name.pdf",data:Data([1]),pageCount:1)
            return doc
        }
        let a = document(0), b = document(1)
        func result(_ value:Double,_ day:Double,_ doc:Record) -> Record {
            var row = point(value,day)
            row.title = "LDL"
            row.sourceID = doc.id
            row.lab = LabInfo("Lipids",method:"Direct")
            return row
        }
        let first = result(80,0,a), second = result(82,1,a)
        var last = result(110,2,b)
        last.source = "  "
        let old = MetricKey("LDL","U","",panel:"Lipids",method:"Direct")
        let oldest = try JSONDecoder().decode(MetricKey.self,from:Data(#"{"title":"ldl","unit":"U","source":""}"#.utf8))
        let selected = try XCTUnwrap(first.metric)
        let newest = try XCTUnwrap(last.metric)
        person.pins = [old,oldest,selected]
        var foreign = point(300,100)
        foreign.title = "LDL"
        foreign.personID = other.id
        foreign.lab = first.lab
        let library = Library(people:[person,other],records:[a,b,first,second,last,foreign])
        try library.validate()
        let index = RecordsIndex(library,person:person)
        XCTAssertEqual(index.pins,[newest,selected])
        XCTAssertEqual(index.series.map(\.id),[newest,selected])
        XCTAssertEqual(index.series.map(\.rows.count),[1,2])
        XCTAssertEqual(Trend(rows:index.series[1].rows).change,2)
        XCTAssertEqual(Set(index.series.map(\.displaySource)).count,2)
        XCTAssertEqual(RecordsIndex(library,person:other).series.count,1)
        for item in index.series {
            XCTAssertEqual(item.id,item.latest.metric)
            XCTAssertTrue(item.displaySource.contains("Linked document"))
            XCTAssertFalse(item.displaySource.contains("sensitive-name"))
            XCTAssertFalse(item.displaySource.contains(try XCTUnwrap(item.id.documentID).uuidString))
        }
        let roundTrip = try JSONDecoder().decode(MetricKey.self,from:JSONEncoder().encode(selected))
        XCTAssertEqual(roundTrip,selected)
        var explicit = [first,last]
        explicit[0].source = "Named lab"
        explicit[1].source = " NAMED LAB "
        let explicitIndex = RecordsIndex(Library(people:[owner],records:explicit+[a,b]),person:owner,previous:index)
        XCTAssertEqual(explicitIndex.series.count,1)
        XCTAssertNil(explicitIndex.series.first?.id.documentID)
        XCTAssertEqual(explicitIndex.series.first?.id,explicit[0].metric)
    }

    func testPurgeRemapsSurvivingPinAndRemovesOnlyFinalMatchingSeries() throws {
        var profile = owner
        var doc = Record(.document,"Example",person:owner.id,date:origin)
        doc.document = Document(filename:"sample.pdf",data:Data([1]),pageCount:1)
        doc.deleted = origin
        var first = point(10,0), last = point(12,1)
        first.sourceID = doc.id
        last.sourceID = doc.id
        first.lab = LabInfo("Panel")
        last.lab = first.lab
        let linked = try XCTUnwrap(first.metric)
        profile.pins = [linked,linked.beforeDocumentScope]
        var library = Library(people:[profile],records:[doc,first,last])
        library.purge([doc.id])
        XCTAssertEqual(library.people[0].pins,[linked.beforeDocumentScope])
        XCTAssertEqual(library.records.first?.metric,linked.beforeDocumentScope)
        library.records[0].deleted = origin
        library.purge([first.id])
        XCTAssertEqual(library.people[0].pins,[linked.beforeDocumentScope])
        library.records[0].deleted = origin
        library.purge([last.id])
        XCTAssertTrue(library.people[0].pins.isEmpty)
    }

    func testManualDecimalEntryPreservesPrecisionAndDisallowsSilentConversion() throws {
        let en = Locale(identifier:"en_US"), fr = Locale(identifier:"fr_FR")
        var draft = ReadingDraft()
        draft.value = "1,25"
        draft.unit = "  cm "
        XCTAssertEqual(try draft.result(locale:fr),Reading(1.25,"cm"))
        XCTAssertThrowsError(try draft.result(locale:en))
        draft.value = "−2.6"
        XCTAssertEqual(try draft.result(locale:en).value,-2.6)
        for value in ["", "1,000.0","2.3.4","0x11","NaN","inf",".","-","1e399","1e-400","0e0x"] {
            draft.value = value
            XCTAssertThrowsError(try draft.result(locale:en),value)
        }
        draft.value = "5"
        draft.low = "8"
        draft.high = "4"
        XCTAssertThrowsError(try draft.result())
        let precise = Reading(0.12345678901234,"nmol/L",low:0.000001,qualifier:"≤")
        XCTAssertEqual(try ReadingDraft(precise).result(locale:en),precise)
        XCTAssertEqual(ReadingDraft(Reading(.nan,"kg")).value,"")
    }
}

extension TrendTests {
    func testEqualNamesAndDatesKeepDistinctUnitsInStableOrderAfterPins() throws {
        var person = owner
        let units = ["U", "IU", "mL", "g", "mg", "L", "BPM", "bpm"]
        let rows = units.map { unit in
            Record(.measurement, "Example", person: owner.id, date: origin, reading: Reading(1, unit))
        }
        let pin = try XCTUnwrap(rows[2].metric)
        person.pins = [pin, pin]
        let sorted = ["mL"] + units.filter { $0 != "mL" }.sorted()
        for pass in [rows, rows.reversed().map { $0 }] {
            let index = RecordsIndex(Library(people: [person], records: pass), person: person)
            XCTAssertEqual(index.series.map(\.id.unit), sorted)
            XCTAssertEqual(index.pins, [pin])
        }
    }
}
