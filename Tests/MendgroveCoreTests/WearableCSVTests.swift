import Foundation
import XCTest
@testable import MendgroveCore

final class WearableCSVTests: XCTestCase {
    private func item(_ title: String, in parsed: StructuredResult) throws -> StructuredItem {
        try XCTUnwrap(parsed.items.first { $0.title == title }, "\(title), \(parsed.warnings)")
    }

    func testActivitiesDoNotInferDistanceOrClimbOrRepeatTime() throws {
        let result = try StructuredImport.parseCSV("""
        Activity Type,Date,Favorite,Title,Distance,Calories,Time,Avg HR,Max HR,Avg Power,Total Ascent,Moving Time,Elapsed Time
        Cycling,2025-05-06 15:14:13,true,"Synthetic, route",99.1,"1,230",01:02:30.6,131,169,209,1234,01:01:12,01:12:45
        Running,2025-02-29,false,Test,2 km,250,01:01:01,99,108,--,5 ft,01:01:01,01:01:01
        """)
        XCTAssertEqual(result.sourceFormat, "Garmin Connect CSV")
        XCTAssertEqual(result.items.count, 5)
        XCTAssertEqual(try XCTUnwrap(item("Workout duration", in: result).value), 62.51, accuracy: 0.0001)
        XCTAssertEqual(try item("Workout energy", in: result).value, 1230)
        XCTAssertEqual(try item("Workout average heart rate", in: result).unit, "bpm")
        XCTAssertEqual(try item("Workout peak heart rate", in: result).value, 169)
        XCTAssertEqual(try item("Workout average power", in: result).unit, "W")
        XCTAssertTrue(result.items.allSatisfy { $0.date == ImportField.date("2025-05-06 15:14:13") })
        XCTAssertTrue(result.items.allSatisfy { $0.source == "Garmin Connect · Cycling" })
        XCTAssertTrue(result.warnings.contains { $0.contains("unit") })
        XCTAssertTrue(result.warnings.contains { $0.contains("dates") })
    }

    func testActivityUnitLabelsConversionsAndConflicts() throws {
        let result = try StructuredImport.parseCSV("""
        Date;Activity Type;Time;Avg HR;Distance (mi);Total Ascent
        2025-07-08T09:04:03-04:00;Trail Running;00:42:15;140;3.25;125 ft
        2025-07-08T11:00:00-04:00;Walking;00:99:02;--;8 km;12 m
        """)
        XCTAssertEqual(try XCTUnwrap(item("Workout distance", in: result).value), 3.25 * 1.609344, accuracy: 1e-10)
        XCTAssertEqual(try XCTUnwrap(item("Workout ascent", in: result).value), 38.1, accuracy: 1e-10)
        XCTAssertEqual(result.items.count, 5)
        XCTAssertEqual(result.items.last?.value, 12)
        XCTAssertEqual(result.items.first?.date, ImportField.date("2025-07-08T13:04:03Z"))
    }

    func testWeightHeadingsMultipleTimesAndAverages() throws {
        let result = try StructuredImport.parseCSV("""
        Time,Weight,Change,BMI,Body Fat,Skeletal Muscle Mass,Bone Mass,Body Water
        "Dec 12, 2025",77 kg,,22.8,15%,34 kg,2 kg,54%
        6:18 AM,150 lbs,-0.3 lbs,22,18%,70 lbs,4 lbs,55.5%
        12:07 PM,67 kg,0.1 kg,22,18.2%,–,–,–
        "Dec 13, 2025"
        14:15,70 kg,--,--,--,--,--,--
        "Feb 29, 2025",,,,,,,
        06:01,99 kg,0 kg,28,--,--,--,--
        """)
        XCTAssertEqual(result.items.count, 10)
        let weights = result.items.filter { $0.title == "Weight" }
        XCTAssertEqual(weights.count, 3)
        XCTAssertEqual(try XCTUnwrap(weights.first?.value), 150 * 0.45359237, accuracy: 1e-10)
        XCTAssertEqual(weights.map(\.date), ["2025-12-12 06:18", "2025-12-12 12:07", "2025-12-13 14:15"].map { ImportField.date($0) })
        XCTAssertTrue(result.items.allSatisfy { !$0.notes.hasPrefix("Watch summary") })
        XCTAssertTrue(result.warnings.contains { $0.contains("headings") })
    }

    func testBloodPressurePairAtomicityAndLabels() throws {
        let paired = try StructuredImport.parseCSV("""
        Time,Blood Pressure,Heart Rate,Notes
        "Jun 4, 2025",123/72 mmHg,67 bpm,Average
        09:24,118/69 mmHg,62 bpm,
        09:28,117/ mmHg,62 bpm,
        09:30,120/70,65 bpm,
        09:35,18/8 kPa,68 bpm,
        """)
        XCTAssertEqual(paired.items.map(\.value), [118, 69, 62])
        XCTAssertEqual(paired.items.map(\.unit), ["mmHg", "mmHg", "bpm"])
        XCTAssertTrue(paired.items.allSatisfy { $0.date == ImportField.date("2025-06-04 09:24") })
        let separate = try StructuredImport.parseCSV("""
        Date,Time,Systolic (mmHg),Diastolic (mmHg),Pulse (bpm)
        2025-05-11,,112,71,61
        2025-05-11,12:01 AM,110,72,60
        2025-05-11,12:03 AM,110,,70
        """)
        XCTAssertEqual(separate.items.map(\.value), [110, 72, 60])
        XCTAssertEqual(separate.items.first?.date, ImportField.date("2025-05-11 00:01"))
    }

    func testFitbitSectionsAndDailyOverlap() throws {
        let header = "Activities\nDate,Calories Burned,Steps,Distance,Floors,Minutes Sedentary,Minutes Lightly Active,Minutes Fairly Active,Minutes Very Active,Activity Calories\n"
        let first = header + "2025-06-08,\"2,130\",\"10,123\",4.8,13,680,51,39,27,534"
        let result = try StructuredImport.parseCSV(first)
        XCTAssertEqual(result.items.count, 8)
        XCTAssertEqual(try item("Steps", in: result).value, 10_123)
        XCTAssertEqual(try item("Active energy", in: result).value, 534)
        XCTAssertTrue(result.items.allSatisfy { $0.source == "Fitbit" && $0.notes == WearableImport.notes($0.title, day: "2025-06-08") })
        let owner = Person("Sample")
        let empty = Library(people: [owner])
        let original = try StructuredReviewPlan(.csv(first), destination: owner, library: empty)
        let batch = try original.batch(for: 0)
        let saved = try original.prepare(batch, selected: Set(result.items.indices), identityConfirmed: true,
                                         markActive: false, linkOriginal: false, in: empty).library
        let replacement = first.replacingOccurrences(of: "10,123", with: "10,125")
        let plan = try StructuredReviewPlan(.csv(replacement), destination: owner, library: saved)
        let updated = try plan.batch(for: 0)
        XCTAssertEqual(updated.duplicates.count, 7)
        XCTAssertEqual(updated.overlaps.count, 1)
        XCTAssertTrue(StructuredReviewPlan.Selection(updated).included.isEmpty)
        XCTAssertThrowsError(try StructuredImport.parseCSV(first + "\nBody\nDate,Weight,BMI,Fat"))
        let body = try StructuredImport.parseCSV("Body\nDate,Weight,BMI,Fat\n2025-06-08,140,21,18")
        XCTAssertEqual(body.items.map(\.title), ["BMI", "Body fat"])
    }

    func testOuraAndWhoopDaysUseSpecifiedDurations() throws {
        let oura = try StructuredImport.parseCSV("""
        Date,Readiness Score,Sleep Score,Activity Score,Total Sleep Duration,Steps,Average HRV,Lowest Resting Heart Rate
        2024-02-29,81,90,77,25200,5700,43,61
        """)
        XCTAssertEqual(try item("Sleep", in: oura).value, 7)
        XCTAssertEqual(try item("Sleep", in: oura).unit, "hr")
        XCTAssertEqual(try item("Overnight HRV", in: oura).unit, "ms")
        XCTAssertEqual(oura.sourceFormat, "Oura CSV")
        let whoop = try StructuredImport.parseCSV("""
        Cycle start time,Cycle timezone,Recovery score %,Resting heart rate (bpm),Heart rate variability (ms),Asleep duration (min),Sleep performance %,Blood oxygen %
        2025-12-28 23:22:11,UTC-05:00,89,58,80,390,91,99
        """)
        XCTAssertEqual(try item("Sleep", in: whoop).value, 6.5)
        XCTAssertEqual(try item("Sleep performance", in: whoop).value, 91)
        XCTAssertTrue(whoop.items.allSatisfy { $0.notes.contains("Recorded day 2025-12-28") && $0.source == "WHOOP" })
    }

    func testPreservesGenericAndRejectsAmbiguousWatchColumns() throws {
        let generic = try StructuredImport.parseCSV("Title,Value,Date,Activity Type,Time,Avg HR\nSample,12,2025-01-01,Run,12:41,94")
        XCTAssertNil(generic.sourceFormat)
        XCTAssertEqual(generic.items.map(\.title), ["Sample"])
        XCTAssertThrowsError(try StructuredImport.parseCSV("Activity Type,Date,Time,Avg HR,Distance (km),Distance (mi)\n"))
        XCTAssertThrowsError(try StructuredImport.parseCSV("Time,Blood Pressure,Systolic,Diastolic,Pulse\n"))
    }

    func testAmbiguousAndMalformedHeadingsCannotReuseAPreviousDate() throws {
        let result = try StructuredImport.parseCSV("""
        Time,Weight (kg),Change,BMI,Body Fat
        2025-01-03,,,,
        08:01,67,,,
        03/04/2025,,,,
        08:02,68,,,
        2025/02/29,,,,
        08:03,69,,,
        15 Mar 2025,,,,
        8:04 PM,70,,,
        Average,70,,,
        8:08 PM,71,,,
        2025-04-01T06:04:00Z,66,,,
        """)
        XCTAssertEqual(result.items.map(\.value), [67,70,71,66])
        XCTAssertEqual(result.items.map(\.date), ["2025-01-03 08:01", "2025-03-15 20:04", "2025-03-15 20:08",
                                                    "2025-04-01T06:04:00Z"].map { ImportField.date($0) })
        XCTAssertTrue(result.warnings.contains { $0.contains("YYYY-MM-DD") })
    }

    func testMixedProfileEvenOnSkippedRowAndNoInferredMeasureUnits() throws {
        let text = """
        Date,Time,Systolic (mmHg),Diastolic (mmHg),Patient,Patient ID
        2025-06-01,12:03,110,68,Sample,A
        invalid,12:04,110,70,Sample,B
        """
        let result = try StructuredImport.parseCSV(text)
        XCTAssertTrue(result.patientConflict)
        XCTAssertEqual(result.items.count, 2)
        XCTAssertTrue(result.items.allSatisfy { $0.patient == "Sample [A]" })
        let data = try StructuredImport.parseCSV("""
        Activity Type,Date,Time,Avg HR,Distance,Total Ascent
        Average,2025-06-01,01:14:10,101,15 km,26 m
        Ride,2025-06-01 3:04 PM,14:10,120,5,45
        Ride,2025-06-01 99:00:00,01:14:10,100,1 mi,99 ft
        """)
        XCTAssertEqual(data.items.map(\.title), ["Workout average heart rate"])
        XCTAssertEqual(data.items.first?.date, ImportField.date("2025-06-01 15:04"))
        XCTAssertTrue(data.warnings.contains { $0.contains("Label Distance") })
        XCTAssertTrue(data.warnings.contains { $0.contains("Label Total Ascent") })
    }

    func testOriginalFileRouteAndStrictUnsupportedFields() throws {
        let file = try parseSynthetic("\u{feff}Date\tReadiness Score\tSleep Score\tActivity Score\tSteps\tTotal Sleep Duration\r\n2025-05-17\t101\t-1\t82\t99.2\t7 hr\r\n", as: "tsv")
        XCTAssertEqual(file.sourceFormat, "Oura CSV")
        XCTAssertEqual(file.items.map(\.title), ["Activity score", "Sleep"])
        XCTAssertEqual(file.items.map(\.value), [82,7])
        let bare = try StructuredImport.parseCSV("Time,Systolic,Diastolic,Pulse\n2025-04-15,,,\n12:30,115,70,59")
        XCTAssertTrue(bare.items.isEmpty)
        XCTAssertTrue(bare.warnings.contains { $0.contains("mmHg") })
    }
}
