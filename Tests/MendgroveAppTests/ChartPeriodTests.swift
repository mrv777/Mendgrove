import Foundation
import XCTest
@testable import Mendgrove
@testable import MendgroveCore

final class ChartPeriodTests: XCTestCase {
    func testReadoutAvoidsPointerAndStaysInPlotAtBothEdges() {
        for width:CGFloat in [0,80,255,344,423,512,988] {
            let frame = CGRect(x:14,y:12,width:width,height:118)
            for paired in [true,false] {
                let left = InspectionLayout(plot:frame,leading:true,paired:paired)
                let right = InspectionLayout(plot:frame,leading:false,paired:paired)
                XCTAssertGreaterThanOrEqual(left.left,frame.minX)
                XCTAssertLessThanOrEqual(left.left+left.width,frame.midX)
                XCTAssertGreaterThanOrEqual(right.left,frame.midX)
                XCTAssertLessThanOrEqual(right.left+right.width,frame.maxX)
                XCTAssertEqual(left.width,right.width)
                XCTAssertGreaterThanOrEqual(left.width,0)
                if width >= 344 { XCTAssertGreaterThanOrEqual(left.width,150) }
            }
        }
    }
    func testWatchHoverUsesSlotIncludingGapsAndSkipsChartAxes() {
        let frame = CGRect(x:14,y:12,width:420,height:115)
        func slot(_ x:CGFloat,_ y:CGFloat) -> Int? { InspectionLayout.slot(at:CGPoint(x:x,y:y),in:frame,days:7) }
        XCTAssertEqual(slot(14,13),0)
        XCTAssertEqual(slot(74,68),1)
        XCTAssertEqual(slot(224,68),3)
        XCTAssertEqual(slot(433,126),6)
        XCTAssertNil(slot(13,50))
        XCTAssertNil(slot(320,128))
        XCTAssertNil(slot(434,34))
        XCTAssertNil(InspectionLayout.slot(at:.zero,in:.zero,days:0))
    }
    func testHoverLabelsRespectDatesWithoutATime() {
        var point = Record(.measurement,"Resting heart rate",person:UUID(),date:.now,reading:Reading(61,"bpm"))
        XCTAssertTrue(point.inspectionTime.contains(point.date.shortTime))
        point.dateOnly = true
        XCTAssertEqual(point.inspectionTime,point.date.fullDay)
    }

    func testBothDaysIncludedAcrossShortAndLongClockChanges() throws {
        var zone = Calendar(identifier:.gregorian)
        zone.timeZone = try XCTUnwrap(TimeZone(identifier:"America/Chicago"))
        let person = Person("Example")
        for (month,date) in [(3,8), (11,1)] {
            let noon = try XCTUnwrap(zone.date(from:.init(year:2026,month:month,day:date,hour:12)))
            let day = zone.startOfDay(for:noon)
            let next = try XCTUnwrap(zone.date(byAdding:.day,value:1,to:day))
            XCTAssertNotEqual(next.timeIntervalSince(day),86_400)
            let dates = [day.addingTimeInterval(-0.001),day,noon,next.addingTimeInterval(-0.001),next]
            let records = dates.map { Record(.measurement,"Example",person:person.id,date:$0,reading:Reading(1,"L")) }
            let range = noon...noon
            let chosen = TimeWindow.custom.filter(records,now:.now,custom:range,calendar:zone)
            XCTAssertEqual(chosen.map(\.date),Array(dates[1...3]))
            XCTAssertEqual(TimeWindow.all.filter(records,now:noon,custom:range,calendar:zone),records)
            let recent = TimeWindow.month.filter(records,now:noon,custom:range,calendar:zone)
            XCTAssertEqual(recent.map(\.date),Array(dates.prefix(4)))
        }
    }
}
