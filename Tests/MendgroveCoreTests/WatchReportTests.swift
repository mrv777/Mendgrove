import XCTest
@testable import MendgroveCore

final class WatchReportTests:XCTestCase {
    private let owner = Person("A")
    private let other = Person("B")
    private func point(_ title:String,_ n:Double,source:String = "Garmin Connect",day:String = "2025-03-09",time:Int = 720,
                       unit:String = "steps",kind:String = "Garmin Connect") throws -> Record {
        let date = Day.time(time,on:try XCTUnwrap(Day.date(day)))
        var row = Record(.measurement,title,person:owner.id,date:date,source:source,reading:Reading(n,unit))
        row.tags = ["Imported",kind]
        return row
    }
    private func build(_ rows:[Record],end:Date? = nil,source:String? = nil) throws -> WatchReport {
        let index = RecordsIndex(Library(people:[owner,other],records:rows),person:owner)
        return try WatchReport(index:index,source:source,through:end,days:7)
    }
    func testDailyWindowAcrossClockChangeExcludesMissingAndChoosesLatestPerDay() throws {
        let rows = try [
            point("Steps",250,day:"2025-03-10",time:350),
            point("Steps",700,day:"2025-03-10",time:1000),
            point("Steps",100,day:"2025-03-08"),
            point("Steps",400,day:"2025-03-04"),
            point("Steps",600,day:"2025-03-03"),
            point("Steps",0,day:"2025-02-25"),
            point("Steps",800,day:"2025-02-24")
        ]
        let summary = try build(rows)
        XCTAssertEqual(Day.key(summary.start),"2025-03-04")
        XCTAssertEqual(Day.key(summary.end),"2025-03-10")
        XCTAssertEqual(summary.coverage,3)
        let metric = try XCTUnwrap(summary.metrics.first)
        XCTAssertEqual(metric.points.map(\.slot),[0,4,6])
        XCTAssertEqual(metric.points.map(\.value),[400,100,700])
        XCTAssertEqual(metric.mean,400)
        XCTAssertEqual(metric.previousDays,2)
        XCTAssertEqual(metric.previousMean,300)
    }
    func testDaysAndUnitsNeverMergeAcrossPeopleAndSources() throws {
        var rows = try [
            point("Weight",150,unit:"lb"),
            point("Weight",70,unit:"kg"),
            point("Weight",69,source:"Fitbit",day:"2025-03-01",unit:"kg",kind:"Fitbit"),
            point("Weight",68,unit:"kg",kind:"CSV"),
            point("Weight",67,unit:"kg"),
            point("Weight",66,unit:"kg"),
            point("Weight",65,unit:"kg")
        ]
        rows[4].personID = other.id
        rows[5].deleted = .now
        rows[6].reading?.qualifier = "<"
        let report = try build(rows)
        XCTAssertEqual(report.availableSources,["Fitbit","Garmin Connect"])
        XCTAssertEqual(report.metrics.map(\.mean).sorted(),[70,150])
        let fitbit = try build(rows,source:"Fitbit")
        XCTAssertEqual(fitbit.metrics.first?.mean,69)
        XCTAssertEqual(Day.key(fitbit.end),"2025-03-01")
        let historical = try build(rows,end:Day.date("2023-03-01"))
        XCTAssertTrue(historical.metrics.isEmpty)
        XCTAssertEqual(historical.coverage,0)
    }

    func testConflictingLatestTimestampsDoNotDependOnEditingOrderOrFallBackToStaleValues() throws {
        var rows = try [
            point("Steps",1200,day:"2025-03-09",time:600),
            point("Steps",1800),point("Steps",2000),point("Steps",2000),
            point("Steps",500,day:"2025-03-08"),point("Steps",500,day:"2025-03-08"),
            point("Steps",300,day:"2025-03-02"),point("Steps",290,day:"2025-03-02"),
            point("Steps",200,day:"2025-03-01")
        ]
        for pass in [1,-1] {
            for i in rows.indices { rows[i].updated = Date(timeIntervalSinceReferenceDate:Double(pass*i)) }
            let report = try build(rows)
            XCTAssertEqual(report.conflictedDays,1)
            XCTAssertEqual(report.coverage,1)
            let series = try XCTUnwrap(report.metrics.first)
            XCTAssertEqual(series.points.map(\.value),[500])
            XCTAssertEqual(series.mean,500)
            XCTAssertEqual(series.previousDays,1)
            XCTAssertEqual(series.previousMean,200)
        }
    }

    func testDailySummariesDisagreeEvenAtDifferentImportTimesWithoutAffectingOtherDevices() throws {
        var morning = try point("Steps",100,time:350)
        var evening = try point("Steps",200,time:1000)
        morning.notes = "Watch summary · Steps\nRecorded day 2025-03-09"
        evening.notes = morning.notes
        let clean = try point("Steps",250,source:"Fitbit",kind:"Fitbit")
        let report = try build([morning,evening,clean])
        XCTAssertEqual(report.conflictedDays,1)
        XCTAssertEqual(report.metrics.map(\.source),["Fitbit"])
        XCTAssertEqual(report.metrics.first?.mean,250)
        XCTAssertEqual(try build([morning,evening,clean],source:"Fitbit").conflictedDays,0)
        evening.notes = nil
        morning.notes = nil
        XCTAssertEqual(try build([morning,evening]).metrics.first?.mean,200)
    }

    func testActivityGroupsRequireExactTimeSportSourceAndSameOriginal() throws {
        let source = "Garmin FIT · model 777 · Running"
        var items = try [
            point("Workout distance",7,source:source,unit:"km",kind:"FIT"),
            point("Workout duration",41,source:source,unit:"min",kind:"FIT"),
            point("Workout duration",24,source:source,time:725,unit:"min",kind:"FIT"),
            point("Workout duration",28,source:source.replacingOccurrences(of:"Running",with:"Cycling"),unit:"min",kind:"FIT"),
            point("Workout distance",5,source:source,unit:"km",kind:"FIT")
        ]
        items[4].sourceID = UUID()
        let report = try build(items)
        XCTAssertEqual(report.workouts.count,4)
        XCTAssertEqual(report.availableSources,["Garmin FIT · model 777"])
        XCTAssertTrue(report.metrics.isEmpty)
        let session = try XCTUnwrap(report.workouts.first { $0.rows.count == 2 })
        XCTAssertEqual(session.sport,"Running")
        XCTAssertEqual(session.matches("Workout distance").first?.reading?.value,7)
        XCTAssertEqual(session.matches("Workout duration").first?.reading?.value,41)
        XCTAssertEqual(session.matches("Workout average heart rate").count,0)
    }

    func testSampleAndNonWatchRecord() throws {
        let sample = Samples.family()
        let report = try WatchReport(index:sample.index)
        XCTAssertEqual(report.metrics.prefix(3).map(\.title),["Steps","Sleep","Resting heart rate"])
        XCTAssertEqual(report.workouts.count,5)
        XCTAssertTrue(try build([point("Pulse",65,unit:"bpm",kind:"CSV")]).availableSources.isEmpty)
        XCTAssertNil(try build([]).newest)
    }
}
