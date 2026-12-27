import XCTest
@testable import MendgroveCore

final class ReadingSetTests:XCTestCase {
    let person = Person("Lee")
    let date = Date(timeIntervalSince1970:1_750_101_000)
    private var index:RecordsIndex { RecordsIndex(Library(people:[person]),person:person) }

    func testPressureRequiresBothNumbersAndSkipsBlankPulse() throws {
        var set = ReadingSet(.pressure,date:date,source:"  Home cuff ")
        set.lines[0].form.value = "122"
        XCTAssertThrowsError(try set.records(for:person.id,index:index))
        set.lines[1].form.value = "69"
        let pair = try set.records(for:person.id,index:index)
        XCTAssertEqual(pair.count,2)
        XCTAssertEqual(pair.map(\.date),[date,date])
        XCTAssertEqual(pair.compactMap(\.source),["Home cuff","Home cuff"])
        XCTAssertEqual(pair.first?.metric?.pressureCompanion,pair.last?.metric)
        XCTAssertEqual(pair.last?.metric?.pressureCompanion,pair.first?.metric)
        XCTAssertNotEqual(pair.last?.metric?.pressureCompanion,MetricKey("Systolic blood pressure","mmHg","Second device"))
        XCTAssertNotEqual(pair.last?.metric?.pressureCompanion,MetricKey("Systolic blood pressure","mmhg","Home cuff"))
        XCTAssertNil(MetricKey("Unrelated","mmHg","Home cuff").pressureCompanion)
        set.lines[2].form.value = "72"
        XCTAssertEqual(try set.records(for:person.id,index:index).last?.reading,Reading(72,"bpm"))
        set.lines[2].form.value = "unknown"
        XCTAssertThrowsError(try set.records(for:person.id,index:index))
    }

    func testDuplicateAndMalformedRowsCannotSavePartialGroup() throws {
        var set = ReadingSet(.custom)
        XCTAssertThrowsError(try set.records(for:person.id,index:index))
        set.lines[0] = ReadingLine("LáB X","mg")
        set.lines[0].form.value = "0"
        set.lines[1].form.high = "1"
        XCTAssertThrowsError(try set.records(for:person.id,index:index))
        set.lines[1] = ReadingLine(" lab x ","mg ")
        set.lines[1].form.value = "1"
        XCTAssertThrowsError(try set.records(for:person.id,index:index))
        set.lines[1].form.unit = "µg"
        let results = try set.records(for:person.id,index:index)
        XCTAssertEqual(results.count,2)
        XCTAssertEqual(results[0].reading?.value,0)
        set.lines[0].form.low = "12"; set.lines[0].form.high = "10"
        XCTAssertThrowsError(try set.records(for:person.id,index:index))
    }

    func testQualifiedAndLocalizedNumbersKeepSharedSourcePage() throws {
        var original = Record(.document,"My lab",person:person.id)
        original.document = Document(filename:"File.pdf",data:Data("A".utf8),pageCount:3,pages:["","",""])
        let library = Library(people:[person],records:[original])
        let active = RecordsIndex(library,person:person)
        var set = ReadingSet(.lipid,date:date,source:"Lab",linked:original.id)
        set.page = 2
        set.notes = "  Original report "
        set.lines[2].form.value = " 60,25 "
        set.lines[2].form.low = "30,1"
        set.lines[2].form.qualifier = "≥"
        let locale = Locale(identifier:"fr_FR")
        let rows = try set.records(for:person.id,index:active,locale:locale)
        XCTAssertEqual(rows.count,1)
        XCTAssertEqual(rows.first?.reading,Reading(60.25,"mg/dL",low:30.1,qualifier:"≥"))
        XCTAssertEqual(rows.first?.notes,"Original report")
        XCTAssertEqual(rows.first?.sourceID,original.id)
        XCTAssertEqual(rows.first?.sourcePage,2)
        try Library(people:[person],records:[original]+rows).validate()
        XCTAssertThrowsError(try set.records(for:UUID(),index:active,locale:locale))
        set.page = 4
        XCTAssertThrowsError(try set.records(for:person.id,index:active,locale:locale))
        set.page = 1
        set.use(.vitals)
        XCTAssertEqual(set.source,"Lab")
        XCTAssertEqual(set.linked,original.id)
        XCTAssertEqual(set.date,date)
        XCTAssertFalse(set.lines.contains(where:\.hasInput))
    }

    func testSeriesQueryMatchesTermsInAnyOrderKeepsUnitCaseForOverlay() throws {
        let rows = [("Pulse","bpm","Home cuff"),("Pulse","BPM","Wátch"),("Pulse","bpm","Watch"),("Steps","steps","")]
            .map { Record(.measurement,$0.0,person:person.id,source:$0.2,reading:Reading(77,$0.1)) }
        let list = RecordsIndex(Library(people:[person],records:rows),person:person).series
        XCTAssertEqual(Series.matching(list,query:"watch pulse").count,2)
        XCTAssertEqual(Series.matching(list,query:"pulse Watch",unit:"bpm").count,1)
        XCTAssertEqual(Series.matching(list,query:"  BPM  ",excluding:rows[0].metric,unit:"bpm").first?.id,rows[2].metric)
        XCTAssertEqual(Series.matching(list,query:"manual").first?.id,rows[3].metric)
        XCTAssertEqual(Series.matching(list,query:"").count,4)
    }
}
