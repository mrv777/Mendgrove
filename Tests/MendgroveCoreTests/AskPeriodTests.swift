import XCTest
@testable import MendgroveCore

final class AskPeriodTests:XCTestCase {
    private var calendar:Calendar {
        var c = Calendar(identifier:.gregorian)
        c.timeZone = TimeZone(identifier:"America/Chicago")!
        c.firstWeekday = 1
        return c
    }
    private func date(_ y:Int,_ m:Int,_ d:Int,_ hour:Int = 0) -> Date {
        calendar.date(from:DateComponents(year:y,month:m,day:d,hour:hour))!
    }
    private var now:Date { date(2026,3,12,15) }
    private func parse(_ question:String) throws -> AskPeriod {
        try XCTUnwrap(AskPeriod.parse(question,now:now,calendar:calendar).period,question)
    }
    func testRollingCalendarDaysIncludeTodayThroughDaylightSaving() throws {
        for q in ["past week", "last seven days", "in the past 7 days?", "the last 7-days"] {
            let found = try parse(q)
            XCTAssertEqual(found.start,date(2026,3,6),q)
            XCTAssertEqual(found.end,date(2026,3,13),q)
            XCTAssertEqual(found.days(through:now,calendar:calendar),7)
            XCTAssertFalse(found.contains(date(2026,3,6).addingTimeInterval(-1)))
            XCTAssertTrue(found.contains(date(2026,3,12,23)))
            XCTAssertFalse(found.contains(date(2026,3,13)))
        }
        XCTAssertEqual(try parse("Last week").start,date(2026,3,1))
        XCTAssertEqual(try parse("Next month").start,date(2026,4,1))
        XCTAssertEqual(try parse("since yesterday").days(through:now,calendar:calendar),2)
        XCTAssertEqual(try parse("before today").end,date(2026,3,12))
        XCTAssertEqual(try parse("after yesterday").start,date(2026,3,12))
    }
    func testAbsoluteDatesYearsAndPunctuation() throws {
        XCTAssertEqual(try parse("in March 2025.").start,date(2025,3,1))
        XCTAssertEqual(try parse("during Feb. 2024").end,date(2024,3,1))
        for q in ["on January 2nd, 2025.", "on 1/2/2025.", "on 2025-01-02?"] {
            XCTAssertEqual(try parse(q).start,date(2025,1,2),q)
            XCTAssertEqual(try parse(q).end,date(2025,1,3),q)
        }
        XCTAssertEqual(try parse("2025.").end,date(2026,1,1))
        XCTAssertEqual(try parse("May 2024").days(through:now,calendar:calendar),31)
        XCTAssertEqual(try parse("from Dec 2025 through March 2026").end,date(2026,4,1))
        XCTAssertEqual(try parse("between today and tomorrow").days(through:now,calendar:calendar),2)
        XCTAssertEqual(try parse("this year").start,date(2026,1,1))
        XCTAssertEqual(try parse("last year").start,date(2025,1,1))
        XCTAssertEqual(try parse("last December").start,date(2025,12,1))
        XCTAssertEqual(try parse("this December").start,date(2026,12,1))
        XCTAssertEqual(try parse("this May").start,date(2026,5,1))
        XCTAssertEqual(try parse("this January").start,date(2026,1,1))
    }
    func testOpenCalendarSearchAndRetrospectiveReadingWindowHaveDistinctBoundaries() throws {
        let since = try parse("since March 7")
        let readings = since.forReadings(through:now,calendar:calendar)
        XCTAssertTrue(readings.contains(date(2026,3,7)))
        XCTAssertTrue(readings.contains(date(2026,3,12,23)))
        XCTAssertFalse(readings.contains(date(2026,3,13)))
        XCTAssertEqual(readings.days(through:now,calendar:calendar),6)
        XCTAssertEqual(since.days(through:now,calendar:calendar),6)
        let open = try parse("appointments after March 7")
        XCTAssertTrue(open.contains(date(2026,3,20)))
        XCTAssertFalse(open.forReadings(through:now,calendar:calendar).contains(date(2026,3,20)))
        let specific = try parse("from March 11 to March 20")
        XCTAssertEqual(specific.forReadings(through:now,calendar:calendar),specific)
        XCTAssertEqual(specific.days(through:now,calendar:calendar),10)
    }
    func testInvalidOrConflictingDatesDoNotLoseTheirFilter() throws {
        for bad in ["on February 29, 2025", "2026-13-27", "1/2/24", "2024 and 2025", "past 0 months", "today yesterday", "from 2025 to 2024"] {
            XCTAssertThrowsError(try AskPeriod.parse(bad,now:now,calendar:calendar),bad)
        }
        for q in ["Could it be 2000 mg?", "May I ask about this?", "What may change?", "I did 1999 steps"] {
            XCTAssertNil(try AskPeriod.parse(q,now:now,calendar:calendar).period,q)
        }
    }
}
