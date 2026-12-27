import Foundation
import XCTest
@testable import MendgroveCore

final class WearableFitbitTests: XCTestCase {
    private func parse(_ text: String, _ name: String = "heart_rate-2026-03-01.json") throws -> StructuredResult {
        try XCTUnwrap(FitbitImport.readIfRecognized(Data(text.utf8), filename: name))
    }

    func testPulseGroupsWrittenDaysFiltersConfidenceAndCountsEachTimeOnce() throws {
        let result = try parse(#"""
        [
          {"dateTime":"03/01/26 00:00:10","value":{"confidence":2,"bpm":81}},
          {"dateTime":"02/28/26 23:59:56","value":{"confidence":3,"bpm":60}},
          {"dateTime":"03/01/26 00:00:10","value":{"confidence":3,"bpm":81}},
          {"dateTime":"03/01/2026 00:00:20","value":{"confidence":"3","bpm":"72"}},
          {"dateTime":"03/01/26 00:00:30","value":{"confidence":1,"bpm":133}},
          {"dateTime":"03/01/26 00:00:40","value":{"confidence":0,"bpm":125}},
          {"dateTime":"03/01/26 00:00:50","value":{"bpm":90}},
          {"dateTime":"03/01/26 00:01:00","value":{"confidence":true,"bpm":90}},
          {"dateTime":"03/01/26 00:01:10","value":{"confidence":3,"bpm":false}},
          {"dateTime":"03/01/26 00:01:20","value":{"confidence":3,"bpm":0}},
          {"dateTime":"03/01/26 00:01:30","value":{"confidence":3,"bpm":-15}},
          {"dateTime":"02/29/26 08:00:00","value":{"confidence":3,"bpm":88}}
        ]
        """#)
        XCTAssertEqual(result.sourceFormat, "Fitbit")
        XCTAssertEqual(result.items.map(\.value), [60, 76.5])
        XCTAssertEqual(result.items.map(\.date), [Day.date("2026-02-28"), Day.date("2026-03-01")])
        XCTAssertTrue(result.items.allSatisfy {
            $0.title == "Heart rate · daily mean" && $0.unit == "bpm" &&
                $0.source == "Fitbit" && $0.patient.isEmpty && $0.anonymousGroup == 0
        })
        let last = try XCTUnwrap(result.items.last)
        XCTAssertTrue(last.notes.hasPrefix("Watch summary · Heart rate · daily mean\nRecorded day 2026-03-01\n"))
        XCTAssertTrue(last.notes.contains("2 samples"))
        XCTAssertTrue(last.notes.contains("Low 72"))
        XCTAssertTrue(last.notes.contains("High 81"))
        XCTAssertFalse(last.notes.contains(".json"))
        XCTAssertTrue(result.warnings.contains { $0.contains("confidence (4)") })
        XCTAssertTrue(result.warnings.contains { $0.contains("identical Fitbit timestamps (1)") })
        XCTAssertTrue(result.warnings.contains { $0.contains("invalid Fitbit dates") })
    }

    func testNoPulseInventedForBadValuesOrConflictingDay() throws {
        let result = try parse(#"""
        [
          {"dateTime":"03/01/26 11:00:00","value":{"bpm":68,"confidence":3}},
          {"dateTime":"03/01/26 11:00:00","value":{"bpm":70,"confidence":3}},
          {"dateTime":"03/02/26 05:00:00","value":{"bpm":72,"confidence":2.5}},
          {"dateTime":"03/02/26 05:00:10","value":{"bpm":75,"confidence":4}},
          {"dateTime":"03/02/26 05:00:20","value":{"bpm":null,"confidence":3}},
          {"dateTime":"03/02/26 05:00:30","value":{"bpm":"1e76","confidence":3}},
          {"dateTime":"03/02/26 05:00:40","value":{"bpm":-1,"confidence":1}},
          {"dateTime":"03/02/26 25:15:00","value":{"bpm":88,"confidence":3}}
        ]
        """#)
        XCTAssertTrue(result.items.isEmpty)
        XCTAssertTrue(result.warnings.contains { $0.contains("conflicting values") })
    }

    func testStepsAreDistinctMinuteIncrementsWithRealZerosAndStrictFilename() throws {
        let json = #"""
        [
          {"dateTime":"03/01/26 10:01:00","value":"12"},
          {"dateTime":"03/01/26 10:02:00","value":25},
          {"dateTime":"03/01/26 10:02:00","value":"25"},
          {"dateTime":"03/01/26 10:03:00","value":false},
          {"dateTime":"03/01/26 10:04:00","value":"7.2"},
          {"dateTime":"03/01/26 10:05:00","value":-1},
          {"dateTime":"03/01/26 10:06:09","value":31},
          {"dateTime":"03/02/26 01:02:00","value":"0"}
        ]
        """#
        let result = try parse("\u{feff}\n" + json, "steps-2026-03-01.JSON")
        XCTAssertEqual(result.items.map(\.value), [37, 0])
        XCTAssertEqual(result.items.map(\.title), ["Steps", "Steps"])
        XCTAssertEqual(result.items.map(\.unit), ["steps", "steps"])
        XCTAssertTrue(result.items[0].notes.contains("2 recorded minute intervals"))
        XCTAssertTrue(result.warnings.contains { $0.contains("partial days") })
        for name in ["anything.json", "steps.json", "steps-2026-02-29.json", "step-2026-03-01.json",
                     "calories-2026-03-01.json", "steps-2026-03-01 (1).json", "heart_rate-2026-03-01.json"] {
            XCTAssertNil(try FitbitImport.readIfRecognized(Data(json.utf8), filename: name), name)
        }
    }

    func testSleepUsesMinutesAsleepAndCompleteStagesOnlyOnce() throws {
        let result = try parse(#"""
        [
          {"logId":10002003004,"dateOfSleep":"2026-03-01","startTime":"2026-02-28T23:00:00.000",
           "endTime":"2026-03-01T07:00:00.000","duration":28800000,"minutesAsleep":450,
           "minutesAwake":30,"timeInBed":480,"type":"stages",
           "levels":{"summary":{"deep":{"minutes":80},"light":{"minutes":270},"rem":{"minutes":100}}}},
          {"logId":"10002003004","dateOfSleep":"2026-03-01","startTime":"2026-02-28T23:00:00.000",
           "endTime":"2026-03-01T07:00:00.000","minutesAsleep":450,"minutesAwake":30,
           "levels":{"summary":{"deep":{"minutes":80},"light":{"minutes":270},"rem":{"minutes":100}}}},
          {"dateOfSleep":"2026-03-02","minutesAsleep":420,"minutesAwake":0,"timeInBed":420,
           "levels":{"summary":{"deep":{"minutes":65},"light":{"minutes":230}}}}
        ]
        """#, "sleep-2026-03-01.json")
        XCTAssertEqual(result.items.map(\.title), ["Sleep", "Deep sleep", "Light sleep", "REM sleep",
                                                   "Awake during sleep", "Sleep", "Awake during sleep"])
        XCTAssertEqual(result.items.map(\.value), [7.5, 80, 270, 100, 30, 7, 0])
        XCTAssertEqual(result.items.map(\.unit), ["hr", "min", "min", "min", "min", "hr", "min"])
        XCTAssertTrue(result.items.allSatisfy { !$0.notes.contains("10002003004") && !$0.notes.contains("sleep-") })
        XCTAssertTrue(result.warnings.contains { $0.contains("repeated Fitbit sleep logs") })
        XCTAssertTrue(result.warnings.contains { $0.contains("sleep stages") })
    }

    func testSeparateNapsAddButAmbiguousOverlapsAndDurationsAreSkipped() throws {
        let result = try parse(#"""
        [
          {"dateOfSleep":"2026-02-01","minutesAsleep":30,"startTime":"2026-02-01T13:00:00","endTime":"2026-02-01T13:30:00"},
          {"dateOfSleep":"2026-02-01","minutesAsleep":360,"startTime":"2026-02-01T01:00:00","endTime":"2026-02-01T07:00:00"},
          {"dateOfSleep":"2026-02-02","minutesAsleep":45,"startTime":"2026-02-02T01:00:00","endTime":"2026-02-02T02:00:00"},
          {"dateOfSleep":"2026-02-02","minutesAsleep":90,"startTime":"2026-02-02T01:30:00","endTime":"2026-02-02T03:00:00"},
          {"dateOfSleep":"2026-02-03","minutesAsleep":410,"timeInBed":200},
          {"dateOfSleep":"2026-02-04","minutesAsleep":420},
          {"dateOfSleep":"2026-02-04","minutesAsleep":30},
          {"dateOfSleep":"2026-02-05","minutesAsleep":false},
          {"dateOfSleep":"2026-02-06","duration":28800000},
          {"dateOfSleep":"2026-02-07","minutesAsleep":420,"logId":559},
          {"dateOfSleep":"2026-02-07","minutesAsleep":450,"logId":559},
          {"dateOfSleep":"2026-02-29","minutesAsleep":410}
        ]
        """#, "sleep-2026-02-01.json")
        XCTAssertEqual(result.items.map(\.value), [6.5])
        XCTAssertEqual(result.items.first?.date, Day.date("2026-02-01"))
        XCTAssertTrue(result.warnings.contains { $0.contains("overlapping") })
        XCTAssertTrue(result.excludeOriginal)
    }

    func testUnrelatedInputsFallThroughAndTruncatedFitbitArraysCannotPartiallyImport() throws {
        let file = "steps-2026-06-04.json"
        for json in [#"{"resourceType":"Bundle","entry":[]}"#, #"[{"resourceType":"Observation"}]"#,
                     #"[{"calendarDate":"2026-06-04","totalSteps":800}]"#, "[]", "[true]", "[12]", #"[{"date":"2026-06-04","steps":3}]"#,
                     #"[{"dateTime":"2026-06-04T10:00:00Z","value":55}]"#,
                     #"[{"dateTime":"06/04/26 10:50:00","value":40,"unit":"kcal"}]"#] {
            XCTAssertNil(try FitbitImport.readIfRecognized(Data(json.utf8), filename: file))
        }
        XCTAssertNil(try FitbitImport.readIfRecognized(Data("[invalid".utf8), filename: "bundle.json"))
        let partial = #"[{"dateTime":"06/04/26 00:00:00","value":"80"},"#
        XCTAssertThrowsError(try FitbitImport.readIfRecognized(Data(partial.utf8), filename: file))
    }

    func testReviewRequiresIdentityAndProtectsAgainstDuplicateAndPartialDays() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Synthetic-Fitbit-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("steps-2026-03-01.json")
        let json = #"[{"dateTime":"03/01/26 10:01:00","value":"32"}]"#
        try Data(json.utf8).write(to: url)
        let person = Person("Synthetic wearer")
        let library = Library(people: [person])
        let plan = try StructuredReviewPlan(.file(url), destination: person, library: library)
        XCTAssertEqual(plan.format, "Fitbit")
        XCTAssertEqual(plan.groups.count, 1)
        let first = try plan.batch(for: 0)
        XCTAssertTrue(first.needsIdentityCheck)
        XCTAssertThrowsError(try plan.prepare(first, selected: [0], identityConfirmed: false,
                                              markActive: false, linkOriginal: false, in: library))
        let imported = try plan.prepare(first, selected: [0], identityConfirmed: true,
                                        markActive: false, linkOriginal: false, in: library)
        XCTAssertTrue(imported.originals.isEmpty)
        let saved = try XCTUnwrap(imported.library.records.first)
        XCTAssertEqual(saved.reading?.value, 32)
        XCTAssertFalse(saved.notes?.contains(url.lastPathComponent) ?? true)
        let same = try StructuredReviewPlan(.file(url), destination: person, library: imported.library)
        XCTAssertEqual(try same.batch(for: 0).duplicates[0], .saved)
        let changed = json.replacingOccurrences(of: "32", with: "94")
        try Data(changed.utf8).write(to: url)
        let review = try StructuredReviewPlan(.file(url), destination: person, library: imported.library)
        let changedDay = try review.batch(for: 0)
        XCTAssertNotNil(changedDay.overlaps[0])
        XCTAssertThrowsError(try review.prepare(changedDay, selected: [0], identityConfirmed: true,
                                                markActive: false, linkOriginal: false, in: imported.library))
        let garmin = #"[{"calendarDate":"2026-03-01","totalSteps":280}]"#
        try Data(garmin.utf8).write(to: url)
        XCTAssertEqual(try StructuredImport.parse(url: url).sourceFormat, "Garmin Connect")
    }

    func testReaderCanCancelBeforeBuildingDailySummaries() async {
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            let bytes = Data(#"[{"dateTime":"03/01/26 10:01:00","value":"20"}]"#.utf8)
            return try FitbitImport.readIfRecognized(bytes, filename: "steps-2026-03-01.json")
        }
        do {
            _ = try await task.value
            XCTFail("Cancelled file returned a result")
        } catch is CancellationError {} catch { XCTFail("Unexpected \(error)") }
    }

    func testSleepComparesOnlyCompatibleClocksAndKeepsTheReportedDay() throws {
        let result = try parse(#"""
        [
          {"dateOfSleep":"2026-03-08","minutesAsleep":60,"startTime":"2026-03-08T01:30:00-06:00","endTime":"2026-03-08T03:30:00-05:00"},
          {"dateOfSleep":"2026-03-09","minutesAsleep":30,"startTime":"2026-03-09T01:00:00-06:00","endTime":"2026-03-09T08:00:00"},
          {"dateOfSleep":"2026-03-10","minutesAsleep":10,"startTime":"2026-03-10T01:00:00Z","endTime":"2026-03-10T01:10:00Z"},
          {"dateOfSleep":"2026-03-10","minutesAsleep":30,"startTime":"2026-03-10T05:00:00","endTime":"2026-03-10T05:30:00"},
          {"dateOfSleep":"2026-03-11","minutesAsleep":30,"startTime":"2026-03-11T23:45:00","endTime":"2026-03-12T00:15:00"},
          {"dateOfSleep":"2026-03-12","minutesAsleep":30,"startTime":"2026-03-11T23:45:00","endTime":"2026-03-12T00:15:00"}
        ]
        """#, "sleep-2026-03-01.json")
        XCTAssertEqual(result.items.map(\.value), [1])
        XCTAssertEqual(result.items.map(\.date), [Day.date("2026-03-08")])
        XCTAssertTrue(result.warnings.contains { $0.contains("invalid Fitbit sleep intervals") })
        XCTAssertTrue(result.warnings.contains { $0.contains("sleep intervals (3)") })
    }

    func testCancelledArchiveCannotReturnTheEarlierDailySummaries() async {
        let task = Task {
            let reader = FitbitImport.Reader(archive: true)
            let bytes = Data(#"[{"dateTime":"03/01/26 10:01:00","value":"20"}]"#.utf8)
            try reader.add(bytes, series: .steps)
            withUnsafeCurrentTask { $0?.cancel() }
            return try reader.finish()
        }
        do {
            _ = try await task.value
            XCTFail("Cancelled archive returned a partial result")
        } catch is CancellationError {} catch { XCTFail("Unexpected \(error)") }
    }

    func testGoogleCSVsUseUTCAndRequireExplicitDatedColumns() throws {
        let steps = "\u{feff}\"timestamp\",\"steps\"\r\n2026-03-01T23:59:00Z,\"12\"\r\n2026-03-02T00:00:00Z,0\r\n"
        let result = try XCTUnwrap(FitbitImport.readCSVIfRecognized(steps, filename: "steps_2026-03-01.csv"))
        XCTAssertEqual(result.sourceFormat, "Fitbit")
        XCTAssertEqual(result.items.map(\.value), [12, 0])
        XCTAssertEqual(result.items.map(\.date), ["2026-03-01", "2026-03-02"].map(Day.date))
        XCTAssertTrue(result.items.allSatisfy { $0.notes.contains("UTC day") })
        XCTAssertTrue(result.warnings.contains { $0.contains("UTC days") })
        XCTAssertFalse(result.excludeOriginal)
        for name in ["steps_2026-3-1.csv", "steps_2026-02-29.csv", "steps.csv", "steps-2026-03-01.csv",
                     "heart_rate_2026-03-01.csv", "UserSleeps_2026-03-01.csv", "steps_2026-03-01 (1).csv"] {
            XCTAssertNil(try FitbitImport.readCSVIfRecognized(steps, filename: name), name)
        }
        let name = "steps_2026-03-01.csv"
        for header in ["date,title,value,unit", "timestamp,calories", "timestamp,steps,distance", "timestamp,value"] {
            XCTAssertNil(try FitbitImport.readCSVIfRecognized(header + "\n", filename: name))
        }
        for header in ["timestamp,steps,patient", "timestamp,steps,user_id", "timestamp,steps,steps",
                       "timestamp,steps,account-name", "timestamp,steps,personID"] {
            XCTAssertThrowsError(try FitbitImport.readCSVIfRecognized(header + "\n", filename: name))
        }
        let malformed = steps + "2026-03-02T00:01:00Z,1,2\n"
        XCTAssertThrowsError(try FitbitImport.readCSVIfRecognized(malformed, filename: name))
    }

    func testGoogleHeartRateConfidenceWhenPresentAndUnsupportedTimes() throws {
        let text = """
        timestamp,beats per minute,confidence
        2026-03-01T23:59:59Z,80,3
        2026-03-01T23:59:59.000Z,80.0,2
        2026-03-01T23:59:56+00:00,70,3
        2026-03-01T23:59:50Z,130,1
        2026-03-01T23:59:40Z,119,
        2026-03-01T23:59:30Z,0,3
        2026-03-01T23:59:20.100Z,95,3
        2026-03-01T23:59:15-07:00,95,3
        2026-03-01T23:59:10,95,3
        2026-02-29T01:01:02Z,75,3
        """
        let result = try XCTUnwrap(FitbitImport.readCSVIfRecognized(text, filename: "heart_rate_2026-03-01.csv"))
        XCTAssertEqual(result.items.map(\.value), [75])
        XCTAssertTrue(result.excludeOriginal)
        let summary = try XCTUnwrap(result.items.first)
        XCTAssertTrue(summary.notes.contains("2 samples"))
        XCTAssertTrue(summary.notes.contains("Confidence 2–3"))
        XCTAssertTrue(result.warnings.contains { $0.contains("UTC timestamp (3)") })
        XCTAssertTrue(result.warnings.contains { $0.contains("confidence (2)") })
        XCTAssertTrue(result.warnings.contains { $0.contains("invalid Fitbit dates (1)") })
    }

    func testGoogleSleepUsesEndOffsetIncludingFractionalHoursAndRejectsAmbiguity() throws {
        let text = """
        sleep_id,sleep_start,sleep_end,minutes_asleep,minutes_awake,end_utc_offset
        sleep-101,2026-04-02 00:00:00+0000,2026-04-02 05:25:00+0000,300,25,-05:30
        sleep-102,2026-04-02T17:30:00Z,2026-04-02T18:21:00Z,40,11,+0545
        sleep-103,2026-04-04T00:00:00Z,2026-04-04T07:00:00Z,420,0,+14:01
        sleep-104,2026-04-04T00:00:00Z,2026-04-04T07:00:00Z,420,0,
        sleep-105,2026-04-04T00:00:00Z,2026-04-04T07:00:00,420,0,+00:00
        """
        let result = try XCTUnwrap(FitbitImport.readCSVIfRecognized(text, filename: "UserSleeps_2026-04-01.csv"))
        XCTAssertEqual(result.items.map(\.value), [5, 25, Double(40) / 60, 11])
        XCTAssertEqual(result.items.map(\.date), ["2026-04-01", "2026-04-01", "2026-04-03", "2026-04-03"].map(Day.date))
        XCTAssertTrue(result.items.allSatisfy { !$0.notes.contains("sleep-10") && $0.notes.contains("Wake date") })
        XCTAssertTrue(result.warnings.contains { $0.contains("wake offset (3)") })
    }

    func testSyntheticPulseDayUsesOneSummary() throws {
        let full = ProcessInfo.processInfo.environment["MENDGROVE_BENCHMARK_LIBRARY"] == "1"
        let count = full ? 17_280 : 360
        var json = "["
        for i in 0..<count {
            let t = i * 5
            let clock = String(format: "%02d:%02d:%02d", t/3600, (t/60)%60, t%60)
            let bpm = 60 + (i%4)*4
            if i > 0 { json.append(",") }
            json.append(#"{"dateTime":"03/01/26 \#(clock)","value":{"bpm":\#(bpm),"confidence":3}}"#)
        }
        json.append("]")
        let bytes = Data(json.utf8)
        let start = ContinuousClock.now
        let result = try XCTUnwrap(FitbitImport.readIfRecognized(bytes, filename: "heart_rate-2026-03-01.json"))
        let elapsed = start.duration(to: .now)
        XCTAssertEqual(result.items.map(\.value), [66])
        XCTAssertTrue(result.items.first?.notes.contains("\(count) samples") == true)
        if full { print("Fitbit pulse samples=\(count) bytes=\(bytes.count) elapsed=\(elapsed)") }
    }
}
