import XCTest
@testable import MendgroveCore

final class ReadingDurationTests:XCTestCase {
    func testAppleHealthHourUnitKeepsPrecisionAndQualifierGuards() {
        let total = Reading(7.5,"h")
        XCTAssertEqual(total.duration(for:"Sleep · daily total"),"7 hr 30 min")
        XCTAssertEqual(total.label(for:"Sleep · daily total",compact:true),"7h 30m")
        XCTAssertEqual(total.unit,"h")
        XCTAssertNil(Reading(7.33333,"h").duration(for:"Sleep"))
        XCTAssertNil(Reading(7.5,"h",qualifier:"<").duration(for:"Sleep"))
        XCTAssertNil(Reading(7.5,"h",low:6).duration(for:"Sleep"))
        XCTAssertNil(total.duration(for:"Unrelated result"))
    }

    func testExactTimeConversionsDoNotAlterTheStoredReading() throws {
        let sleep = Reading(440.0/60,"hr")
        XCTAssertEqual(sleep.duration(for:"Sleep"),"7 hr 20 min")
        XCTAssertEqual(sleep.duration(for:"Sleep · daily total",compact:true),"7h 20m")
        XCTAssertEqual(sleep.value,440.0/60)
        XCTAssertEqual(Reading(90.1,"min").duration(for:"Workout duration"),"1 hr 30 min 6 sec")
        XCTAssertEqual(Reading(0,"min").duration(for:"Deep sleep"),"0 min")
        XCTAssertNil(Reading(7.33333,"hr").duration(for:"Sleep"))
        XCTAssertNil(Reading(7.5,"hr",qualifier:"<").duration(for:"Sleep"))
        XCTAssertNil(Reading(.infinity,"hr").duration(for:"Sleep"))
        XCTAssertNil(Reading(7.5,"hr").duration(for:"Unrelated result"))
        XCTAssertNil(Reading(100,"min",high:110).duration(for:"Sleep"))
        XCTAssertEqual(Reading(8,"points").label(for:"Sleep score"),"8 points")
    }
}
