import XCTest
@testable import MendgroveCore

final class WearableSummaryTests:XCTestCase {
    private func json(_ text:String) throws -> StructuredResult {
        try XCTUnwrap(WearableImport.readJSONIfRecognized(Data(text.utf8)))
    }
    private func tcx(_ body:String,date:String = "2026-02-01T14:00:00+02:00") throws -> StructuredResult {
        let xml = """
        <?xml version="1.0"?>
        <TrainingCenterDatabase xmlns="http://www.garmin.com/xmlschemas/TrainingCenterDatabase/v2">
        <Activities><Activity Sport="Biking"><Id>\(date)</Id>\(body)<Creator><Name>Polar Test</Name></Creator></Activity></Activities>
        <Courses><Course><Lap><TotalTimeSeconds>900</TotalTimeSeconds></Lap></Course></Courses>
        </TrainingCenterDatabase>
        """
        let drafts = ImportDrafts()
        let importer = WearableImport(drafts)
        try importer.readTCX(Data(xml.utf8))
        try importer.finish()
        return try drafts.result()
    }
    func testDailyGarminJSONDoesNotConvertMissingOrFalseToZero() throws {
        let result = try json(#"""
        [
         {"calendarDate":"2026-05-01","totalSteps":0,"minHeartRate":44,"maxHeartRate":143,
          "totalDistanceMeters":4500.5,"activeKilocalories":315.3,"averageSpo2Value":95.5,
          "restingHeartRate":false,"totalKilocalories":null,"allDayStress":{"averageStressLevel":32}},
         {"calendarDate":"2026-05-02","totalSteps":-1,"averageSpo2Value":-2,"minHeartRate":0,"maxHeartRate":false},
         {"calendarDate":"2026-02-29","totalSteps":5555}
        ]
        """#)
        XCTAssertEqual(result.sourceFormat,"Garmin Connect")
        XCTAssertEqual(result.items.count,7)
        XCTAssertEqual(result.items.map(\.value),[0,4.5005,315.3,44,143,95.5,32])
        XCTAssertTrue(result.items.allSatisfy { $0.notes.contains("Recorded day 2026-05-01") })
    }

    func testSleepTotalsExcludeAwakeAndIncompleteNights() throws {
        let result = try json(#"""
        [
          {"calendarDate":"2026-06-03","lightSleepSeconds":16200,"deepSleepSeconds":4500,"remSleepSeconds":5400,
           "awakeSleepSeconds":3600,"sleepScores":{"overallScore":77}},
          {"calendarDate":"2026-06-04","lightSleepSeconds":12240,"deepSleepSeconds":2400},
          {"calendarDate":"2026-06-05","sleepTimeSeconds":28800,"lightSleepSeconds":10800,"deepSleepSeconds":3600,"remSleepSeconds":7200}
        ]
        """#)
        XCTAssertEqual(result.items.filter { $0.title == "Sleep" }.map(\.value),[7.25,8])
        XCTAssertEqual(result.items.first { $0.title == "Awake during sleep" }?.value,60)
        XCTAssertEqual(result.items.first { $0.title == "Sleep score" }?.value,77)
        XCTAssertTrue(result.warnings.contains { $0.contains("complete sleep duration") })
    }

    func testDailyStressUsesOnlyAnUnambiguousTotal() throws {
        let result = try json(#"""
        [
          {"calendarDate":"2026-06-01","allDayStress":{"aggregatorList":[
            {"type":"AWAKE","averageStressLevel":38},{"type":"ASLEEP","averageStressLevel":10},
            {"type":"TOTAL","averageStressLevel":31},{"type":"TOTAL","averageStressLevel":31}]}},
          {"calendarDate":"2026-06-02","allDayStress":{"aggregatorList":[{"type":"AWAKE","averageStressLevel":38}]}},
          {"calendarDate":"2026-06-03","allDayStress":{"averageStressLevel":40,
             "aggregatorList":[{"type":"TOTAL","averageStressLevel":41}]}},
          {"calendarDate":"2026-06-04","allDayStress":{"aggregatorList":[{"type":"TOTAL","averageStressLevel":-1}]}}
        ]
        """#)
        XCTAssertEqual(result.items.map(\.value),[31])
        XCTAssertTrue(result.warnings.contains { $0.contains("conflicting full-day") })
    }

    func testGarminSleepMetricsAndEmptyOrUnconfirmedNights() throws {
        let result = try json(#"""
        [
          {"calendarDate":"2026-06-01","sleepTimeSeconds":24930,"sleepWindowConfirmationType":"ENHANCED_FINAL",
           "avgSleepStress":24.5,"averageRespiration":14.6,
           "spo2SleepSummary":{"averageSPO2":96.4,"lowestSPO2":90,"averageHR":61.5}},
          {"calendarDate":"2026-06-02","deepSleepSeconds":0,"lightSleepSeconds":0,"remSleepSeconds":0,"awakeSleepSeconds":0,
           "avgSleepStress":-1,"averageRespiration":0,"spo2SleepSummary":{"averageSPO2":-1,"lowestSPO2":0,"averageHR":0}},
          {"calendarDate":"2026-06-03","sleepWindowConfirmationType":"OFF_WRIST","sleepTimeSeconds":27000},
          {"calendarDate":"2026-06-04","sleepWindowConfirmationType":"UNCONFIRMED","sleepTimeSeconds":35000}
        ]
        """#)
        XCTAssertEqual(result.items.map(\.value),[6.925,24.5,14.6,96.4,90,61.5])
        XCTAssertEqual(result.items.map(\.unit),["hr","points","breaths/min","%","%","bpm"])
        XCTAssertTrue(result.items.allSatisfy { $0.date == Day.date("2026-06-01") })
        XCTAssertTrue(result.warnings.contains { $0.contains("off-wrist") })
    }

    func testGarminChecksProfilesIncludingInvalidAndNestedRecords() throws {
        let result = try json(#"""
        [
          {"calendarDate":"2026-06-01","totalSteps":3201,"userProfileId":null,"userId":501311},
          {"calendarDate":"2026-06-02","sleepTimeSeconds":28800,"spo2SleepSummary":{"userProfilePk":501311}},
          {"calendarDate":"2026-06-03","sleepTimeSeconds":36000,"userProfileId":203443,
           "spo2SleepSummary":{"userProfilePk":501311,"averageSPO2":97}},
          {"calendarDate":"2026-06-99","totalSteps":500,"userProfilePk":211235}
        ]
        """#)
        XCTAssertEqual(result.items.map(\.patient),["Garmin account 1","Garmin account 1"])
        XCTAssertTrue(result.patientConflict)
        XCTAssertTrue(result.warnings.contains { $0.contains("conflicting profile") })
        XCTAssertFalse(result.warnings.joined().contains("501311"))
    }

    func testRecognizesOnlyBoundedArraysAndKeepsStringsWhole() throws {
        XCTAssertNil(try WearableImport.readJSONIfRecognized(Data(#"{"resourceType":"Bundle"}"#.utf8)))
        XCTAssertNil(try WearableImport.readJSONIfRecognized(Data(#"[{"date":"2026-05-01","steps":10}]"#.utf8)))
        let row = #"{"calendarDate":"2026-05-01","totalSteps":10,"label":"é, 👣 \" { ] [ }"}"#
        let result = try json("\u{feff}  [ \(row) \r\n ] ")
        XCTAssertEqual(result.items.first?.value,10)
        for invalid in ["[\(row),]","[\(row)] []","[\(row) ","[\(row)\(row)]","[true]","[\"hello\"]"] {
            XCTAssertThrowsError(try WearableImport.readJSONIfRecognized(Data(invalid.utf8)))
        }
        let nested = String(repeating:"[",count:50) + "1" + String(repeating:"]",count:50)
        XCTAssertThrowsError(try WatchJSON.rows(Data("[{\"key\":\(nested)}]".utf8)) { _ in })
    }

    func testTCXUsesOnlyCompleteFieldsAndWeightsDuration() throws {
        let result = try tcx("""
        <Lap StartTime="2026-02-01T12:00:00Z"><TotalTimeSeconds>60</TotalTimeSeconds><DistanceMeters>300</DistanceMeters>
        <Calories>5</Calories><AverageHeartRateBpm><Value>110</Value></AverageHeartRateBpm>
        <MaximumHeartRateBpm><Value>140</Value></MaximumHeartRateBpm>
        <Track><Trackpoint><DistanceMeters>200</DistanceMeters><HeartRateBpm><Value>179</Value></HeartRateBpm>
        <Position><LatitudeDegrees>12345</LatitudeDegrees></Position></Trackpoint></Track></Lap>
        <Lap StartTime="2026-02-01T12:01:00Z"><TotalTimeSeconds>180</TotalTimeSeconds><DistanceMeters>700</DistanceMeters>
        <AverageHeartRateBpm><Value>130</Value></AverageHeartRateBpm>
        <MaximumHeartRateBpm><Value>151</Value></MaximumHeartRateBpm></Lap>
        """)
        XCTAssertEqual(result.items.map(\.value),[4,1,125,151])
        XCTAssertEqual(result.items.first?.date,ImportField.date("2026-02-01T12:00:00Z"))
        XCTAssertTrue(result.items.allSatisfy { $0.source == "Polar TCX · Cycling" && !$0.notes.contains("12345") })
        XCTAssertTrue(result.warnings.contains { $0.contains("partial lap totals") })
    }

    func testTCXSampleMeanIsDistinctFromLapAverage() throws {
        let result = try tcx("""
        <Lap><Extensions><DistanceMeters>900</DistanceMeters></Extensions><Track>
        <Trackpoint><HeartRateBpm><Value>121</Value></HeartRateBpm></Trackpoint>
        <Trackpoint><HeartRateBpm><Value>119</Value></HeartRateBpm></Trackpoint>
        </Track></Lap>
        """)
        XCTAssertEqual(result.items.map(\.title),["Workout sampled heart rate"])
        XCTAssertEqual(result.items.first?.value,120)
        XCTAssertTrue(try tcx("<Lap><Calories>100</Calories></Lap>",date:"2026-01-01").items.isEmpty)
        XCTAssertTrue(try tcx("<Lap><Calories>100</Calories><Calories>150</Calories></Lap>").items.isEmpty)
    }

    func testMalformedOrExternalTCXFails() throws {
        let bad = ["<!DOCTYPE TrainingCenterDatabase><TrainingCenterDatabase/>",
                   "<?xml version=\"1.0\"?><broken/>","<TrainingCenterDatabase><Activities>",""]
        for body in bad {
            XCTAssertThrowsError(try WearableImport(ImportDrafts()).readTCX(Data(body.utf8)))
        }
    }
}
