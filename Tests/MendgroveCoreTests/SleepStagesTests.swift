import XCTest
@testable import MendgroveCore

final class SleepStagesTests:XCTestCase {
    let owner = Person("Sleep example")
    func row(_ label:String,_ value:Double,_ source:String = "Garmin Connect", _ day:String = "2025-03-04", _ unit:String = "min") -> Record {
        var entry = Record(.measurement,label,person:owner.id,date:Day.date(day)!,source:source,reading:Reading(value,unit))
        entry.tags = ["Imported",source == "Apple Watch" ? "Apple Health" : "Garmin Connect"]
        return entry
    }
    private func chart(_ rows:[Record]) throws -> [SleepStages] {
        let index = RecordsIndex(Library(people:[owner],records:rows),person:owner)
        return try SleepStages.groups(WatchReport(index:index))
    }
    func testSleepBandsKeepWatchSourceAndDateBoundaries() throws {
        let rows = [row("Core sleep",162,"Apple Watch"),row("Deep sleep",74,"Apple Watch"),
                    row("Light sleep",89),row("REM sleep",52),row("Deep sleep",75),
                    row("Light sleep",80,"Garmin Connect","2025-03-03"),row("Sleep",6,"Garmin Connect","2025-03-04","hr"),
                    row("Awake during sleep",12),row("Other sleep",20),row("Deep sleep",30,"Other watch")]
        let groups = try chart(rows)
        XCTAssertEqual(groups.map(\.source),["Apple Watch","Garmin Connect"])
        let apple = try XCTUnwrap(groups.first)
        XCTAssertEqual(apple.stages,[.deep,.core])
        XCTAssertEqual(apple.coverage,1)
        XCTAssertEqual(apple.segments.map(\.lowerMinutes),[0,74])
        let garmin = try XCTUnwrap(groups.last)
        XCTAssertEqual(garmin.stages,[.deep,.light,.rem])
        XCTAssertEqual(garmin.segments.map(\.upperMinutes),[80,75,164,216])
        XCTAssertEqual(garmin.segments.map(\.point.slot),[12,13,13,13])
        XCTAssertEqual(garmin.coverage,2)
    }
    func testConflictAndNoInventedValues() throws {
        var rows = [row("Light sleep",90),row("Core sleep",90),row("Deep sleep",45)]
        XCTAssertTrue(try chart(rows).isEmpty)
        rows = [row("Deep sleep",75),row("REM sleep",74),row("Sleep",2,"Garmin Connect","2025-03-04","hr")]
        XCTAssertTrue(try chart(rows).isEmpty)
        rows.append(row("REM sleep",49,"Garmin Connect","2025-03-02"))
        let group = try XCTUnwrap(chart(rows).first)
        XCTAssertEqual(group.omitted,1)
        XCTAssertEqual(group.coverage,1)
        XCTAssertEqual(group.segments.map(\.upperMinutes),[49])
        XCTAssertTrue(try chart([row("REM sleep",4),row("Light sleep",41,"Garmin Connect","2025-03-04","s")]).isEmpty)
    }
    func testAppleHealthTotalConstrainsStagesFromSameWatchOnly() throws {
        let stages = [row("Deep sleep",180,"Apple Watch"),row("Core sleep",180,"Apple Watch")]
        let shorter = row("Sleep · daily total",5,"Apple Watch","2025-03-04","h")
        XCTAssertTrue(try chart(stages + [shorter]).isEmpty)
        let matching = row("Sleep · daily total",6,"Apple Watch","2025-03-04","h")
        let other = row("Sleep",3,"Garmin Connect","2025-03-04","hr")
        let group = try XCTUnwrap(chart(stages + [matching,other]).first)
        XCTAssertEqual(group.segments.last?.upperMinutes,360)
        XCTAssertEqual(group.omitted,0)
    }

    func testConflictingTotalsExcludeOnlyAffectedDateEvenWhenBothWouldFit() throws {
        let source = "Apple Watch", day = "2025-03-04", prior = "2025-03-03"
        let rows = [row("Deep sleep",50,source),row("Core sleep",65,source),
                    row("Deep sleep",42,source,prior),row("Core sleep",72,source,prior),
                    row("Sleep",6,source,day,"hr"),row("Sleep · daily total",7,source,day,"h"),
                    row("Sleep",6,source,prior,"hr"),row("Sleep · daily total",6,source,prior,"h"),
                    row("Sleep",360,source,prior,"min")]
        for input in [rows,Array(rows.reversed())] {
            let group = try XCTUnwrap(chart(input).first)
            XCTAssertEqual(group.omitted,1)
            XCTAssertEqual(group.coverage,1)
            XCTAssertEqual(group.segments.map(\.upperMinutes),[42,114])
        }
    }

    func testSleepTotalUnitsAndRoundingBoundaries() throws {
        let stages = [row("Light sleep",51),row("Deep sleep",10)]
        func total(_ amount:Double, _ unit:String) -> Record {
            row("Sleep",amount,"Garmin Connect","2025-03-04",unit)
        }
        XCTAssertTrue(try chart(stages + [total(59,"min")]).isEmpty)
        XCTAssertEqual(try chart(stages + [total(1,"hr")]).first?.coverage,1)
        XCTAssertTrue(try chart(stages + [total(100,"unknown")]).isEmpty)
        XCTAssertTrue(try chart([row("Light sleep",1),row("Deep sleep",0),total(0,"hr")]).isEmpty)
    }
    func testSameSeriesConflictNeverLeavesAnApparentlyValidStack() throws {
        let source = "Apple Watch", day = "2025-03-04", prior = "2025-03-03"
        let stages = [row("Core sleep",80,source),row("Deep sleep",60,source),row("REM sleep",45,source)]
        let a = row("Sleep · daily total",6,source,day,"h")
        let b = row("Sleep · daily total",7,source,day,"h")
        XCTAssertTrue(try chart(stages + [a,b]).isEmpty)
        XCTAssertTrue(try chart(stages + [a,row("Deep sleep",70,source)]).isEmpty)
        let valid = row("REM sleep",52,source,prior)
        let group = try XCTUnwrap(chart(stages + [a,b,valid]).first)
        XCTAssertEqual(group.omitted,1)
        XCTAssertEqual(group.segments.map(\.point.id),[12])
        XCTAssertEqual(group.segments.first?.point.record.id,valid.id)
    }
    func testSampleStagesAndGaps() throws {
        let result = try WatchReport(index:Samples.family().index)
        let chart = try XCTUnwrap(SleepStages.groups(result).first)
        XCTAssertEqual(chart.coverage,12)
        XCTAssertEqual(chart.omitted,0)
        XCTAssertEqual(chart.days,14)
        XCTAssertEqual(chart.segments.count,36)
        XCTAssertEqual(result.metrics.first(where:{ $0.title == "Sleep" })?.points.count,14)
    }
}
