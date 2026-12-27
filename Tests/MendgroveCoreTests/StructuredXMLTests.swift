import Foundation
import XCTest
import MendgroveCore

final class StructuredXMLTests: XCTestCase {
    private func record(_ type: String, value: String, unit: String, source: String = "Watch",
                        date: String = "2024-03-10 01:30:00 -0600") -> String {
        """
        <Record type="HKQuantityTypeIdentifier\(type)" sourceName="\(source)" unit="\(unit)"
        creationDate="\(date)" startDate="\(date)" endDate="\(date)" value="\(value)"/>
        """
    }

    private func health(_ records: [String]) throws -> StructuredResult {
        try parseSynthetic("""
        <?xml version="1.0" encoding="UTF-8"?>
        <!-- Synthetic export with an Apple-style inline DTD -->
        <!DOCTYPE HealthData [
        <!ELEMENT HealthData (ExportDate, Me, Record*)>
        <!ATTLIST HealthData locale CDATA #REQUIRED>
        <!ELEMENT Record EMPTY>
        ]>
        <HealthData locale="en_US"><ExportDate value="2025-06-01 09:00:00 -0500"/>
        <Me HKCharacteristicTypeIdentifierBiologicalSex="HKBiologicalSexNotSet"/>
        \(records.joined(separator: "\n"))
        </HealthData>
        """, as: "xml")
    }

    func testAppleWorkoutTotalsWinAndDoNotInflateSiblingDailyReadings() throws {
        let energy = record("ActiveEnergyBurned", value: "120", unit: "kcal")
        let workout = """
        <Workout workoutActivityType="HKWorkoutActivityTypeRunning" sourceName="Demo Watch"
            startDate="2025-03-09 01:53:00 -0600" endDate="2025-03-09 03:35:00 -0500"
            duration="1800" durationUnit="s" totalDistance="3.1" totalDistanceUnit="mi"
            totalEnergyBurned="225" totalEnergyBurnedUnit="kcal">
          <WorkoutStatistics type="HKQuantityTypeIdentifierDistanceWalkingRunning" sum="5.01" unit="km"/>
          <WorkoutStatistics type="HKQuantityTypeIdentifierActiveEnergyBurned" sum="900" unit="kJ"/>
          <WorkoutStatistics type="HKQuantityTypeIdentifierHeartRate" average="131" maximum="154" unit="count/min"/>
          <WorkoutStatistics type="HKQuantityTypeIdentifierRunningPower" average="170" unit="W"/>
          <WorkoutEvent type="HKWorkoutEventTypePause" date="2025-03-09 03:15:00 -0500"/>
          <WorkoutRoute><FileReference path="PRIVATE-ROUTE.gpx"/></WorkoutRoute>
          <WorkoutActivity><WorkoutStatistics type="HKQuantityTypeIdentifierHeartRate" average="13" unit="count/min"/></WorkoutActivity>
          \(energy)
        </Workout>
        """
        let result = try health([workout, energy])
        let rows = result.items.filter { $0.title.hasPrefix("Workout ") }
        XCTAssertEqual(rows.map(\.value), [30, 3.1, 225, 131, 154, 170])
        XCTAssertEqual(rows.map(\.unit), ["min", "mi", "kcal", "count/min", "count/min", "W"])
        XCTAssertTrue(rows.allSatisfy { $0.source == "Demo Watch · Running" })
        XCTAssertTrue(rows.allSatisfy { $0.date == ISO8601DateFormatter().date(from: "2025-03-09T07:53:00Z") })
        XCTAssertTrue(rows.allSatisfy { $0.notes.contains("Recorded time") && !$0.notes.contains("PRIVATE-ROUTE") })
        XCTAssertTrue(rows.first?.notes.contains("1800 s") == true)
        XCTAssertEqual(result.items.count, 7)
        XCTAssertEqual(result.items.last?.value, 120)
        XCTAssertEqual(result.items.last?.title, "Active energy · daily total")
    }

    func testAppleWorkoutStatisticsKeepSourcesAndActivityTypesSeparateAtOneInstant() throws {
        func activity(_ device: String, _ sport: String, duration: String = "1") -> String {
            """
            <Workout workoutActivityType="HKWorkoutActivityType\(sport)" sourceName="\(device)"
              startDate="2025-04-01T13:30:00Z" duration="\(duration)" durationUnit="h">
              <WorkoutStatistics type="HKQuantityTypeIdentifierDistanceCycling" sum="30" unit="km"/>
              <WorkoutStatistics type="HKQuantityTypeIdentifierDistanceCycling" sum="30" unit="km"/>
              <WorkoutStatistics type="HKQuantityTypeIdentifierActiveEnergyBurned" sum="1701" unit="kJ"/>
              <WorkoutStatistics type="HKQuantityTypeIdentifierBasalEnergyBurned" sum="201" unit="kJ"/>
            </Workout>
            """
        }
        let result = try health([activity("One", "Cycling"), activity("Two", "Cycling"),
                                 activity("One", "HandCycling"), activity("One", "Cycling", duration: "2")])
        XCTAssertEqual(Set(result.items.map(\.source)), ["One · Cycling", "Two · Cycling", "One · Hand Cycling"])
        XCTAssertEqual(result.items.count, 9)
        XCTAssertEqual(result.items.filter { $0.title == "Workout duration" }.map(\.value), [60, 60, 60])
        XCTAssertEqual(result.items.filter { $0.title == "Workout energy" }.map(\.unit), ["kJ", "kJ", "kJ"])
        XCTAssertTrue(result.warnings.contains { $0.contains("same source, sport and start time") })
    }

    func testAppleWorkoutRequiresExplicitValuesUnitsAndInstant() throws {
        let result = try health([
            #"<Workout startDate="2025-06-01" duration="1" durationUnit="h"/>"#,
            #"<Workout startDate="2025-06-01T09:30:00" duration="1" durationUnit="h"/>"#,
            #"<Workout startDate="2025-06-01T09:30:00Z" endDate="2025-06-01T08:30:00Z" duration="1" durationUnit="h"/>"#,
            """
            <Workout workoutActivityType="HKWorkoutActivityTypeRunning" sourceName="Demo Watch"
               startDate="2025-06-01T08:30:00Z" endDate="2025-06-01T09:00:00Z"
               totalDistance="15" duration="5" durationUnit="unknown">
              <WorkoutStatistics type="HKQuantityTypeIdentifierDistanceWalkingRunning" sum="1.2" unit="mi"/>
              <WorkoutStatistics type="HKQuantityTypeIdentifierDistanceCycling" sum="2.4" unit="mi"/>
              <WorkoutStatistics type="HKQuantityTypeIdentifierActiveEnergyBurned" sum="1e600" unit="kcal"/>
              <WorkoutStatistics type="HKQuantityTypeIdentifierHeartRate" average="140" maximum="101" unit="count/min"/>
              <WorkoutStatistics type="HKQuantityTypeIdentifierRunningPower" average="130" unit="W"/>
            </Workout>
            """
        ])
        XCTAssertEqual(result.items.map(\.title), ["Workout average power"])
        XCTAssertEqual(result.items.first?.value, 130)
        XCTAssertTrue(result.warnings.contains { $0.contains("conflicting Apple workout") })
    }

    func testHealthKeepsSourcesUnitsAndCivilDaysSeparate() throws {
        let result = try health([
            record("StepCount", value: "100", unit: "count"),
            record("StepCount", value: "23", unit: "count", date: "2024-03-10 23:57:00 -0500"),
            record("StepCount", value: "55", unit: "count", source: "Phone"),
            record("StepCount", value: "7", unit: "count", date: "2024-03-11 01:00:00 +0800"),
            record("DistanceWalkingRunning", value: "1.2", unit: "mi"),
            record("DistanceWalkingRunning", value: "1.6", unit: "km"),
            record("HeartRate", value: "80", unit: "count/min"),
            record("HeartRate", value: "60", unit: "count/min")
        ])
        let steps = result.items.filter { $0.title.contains("Steps") }
        XCTAssertEqual(steps.map(\.value), [123, 55, 7])
        XCTAssertEqual(steps.map(\.source), ["Watch", "Phone", "Watch"])
        XCTAssertEqual(steps.first?.date, steps.dropFirst().first?.date)
        XCTAssertNotEqual(steps.first?.date, steps.last?.date)
        XCTAssertEqual(result.items.filter { $0.title.contains("distance") }.map(\.unit), ["mi", "km"])
        let heart = try XCTUnwrap(result.items.first { $0.title.contains("Heart rate") })
        XCTAssertTrue(heart.title.contains("mean"))
        XCTAssertTrue(heart.notes.contains("60"))
        XCTAssertTrue(heart.notes.contains("80"))
        XCTAssertEqual(heart.value, 70)
        XCTAssertTrue(result.warnings.contains { $0.contains("overlap") })
    }

    func testSparseDataExactTimesPercentConversionAndNestedDuplicates() throws {
        let top = record("BloodPressureSystolic", value: "110", unit: "mmHg")
        let result = try health([
            top, "<Correlation>\(top)</Correlation>",
            record("BodyMass", value: "65.25", unit: "kg"),
            record("BodyMass", value: "65.1", unit: "kg", date: "2024-03-10 21:45:00 +0400"),
            record("BodyFatPercentage", value: "0.182", unit: "%"),
            record("OxygenSaturation", value: "0.97", unit: "%"),
            record("OxygenSaturation", value: "97", unit: "%"),
            record("HeartRate", value: "NaN", unit: "count/min"),
            "<ActivitySummary dateComponents=\"2024-03-10\"/>"
        ])
        XCTAssertEqual(result.items.filter { $0.title.contains("Systolic") }.count, 1)
        let weights = result.items.filter { $0.title == "Weight" }
        XCTAssertEqual(weights.map(\.value), [65.25, 65.1])
        XCTAssertEqual(weights.last?.date, ISO8601DateFormatter().date(from: "2024-03-10T17:45:00Z"))
        let fat = try XCTUnwrap(result.items.first { $0.title == "Body fat" })
        XCTAssertEqual(try XCTUnwrap(fat.value), 18.2, accuracy: 0.000001)
        XCTAssertTrue(fat.notes.contains("0.182"))
        XCTAssertEqual(result.items.first { $0.title.contains("Oxygen") }?.value, 97)
        XCTAssertTrue(result.warnings.contains { $0.contains("0–1") })
        XCTAssertTrue(result.warnings.contains { $0.contains("nested") })
    }

    func testGlucoseSparseVsDenseNeverMergedAcrossSources() throws {
        let dense = (0..<25).map { record("BloodGlucose", value: String(80 + $0), unit: "mg/dL", source: "Sensor") }
        let result = try health(dense + [
            record("BloodGlucose", value: "90", unit: "mg/dL", source: "Meter"),
            record("BloodGlucose", value: "94", unit: "mg/dL", source: "Meter")
        ])
        XCTAssertEqual(result.items.map(\.value), [92, 90, 94])
        XCTAssertTrue(result.items.first?.title.contains("mean") == true)
        XCTAssertEqual(result.items.last?.title, "Blood glucose")
    }

    func testSleepMergesOverlapsSplitsMidnightAndIgnoresAwake() throws {
        func sleep(_ status: String, _ start: String, _ end: String) -> String {
            """
            <Record type="HKCategoryTypeIdentifierSleepAnalysis" sourceName="Watch"
             startDate="2025-03-\(start):00 +0100" endDate="2025-03-\(end):00 +0100"
             value="HKCategoryValueSleepAnalysis\(status)"/>
            """
        }
        let result = try health([
            sleep("AsleepCore", "01 23:00", "02 01:30"),
            sleep("Asleep", "02 01:00", "02 02:00"),
            sleep("AsleepREM", "02 03:30", "02 04:00"),
            sleep("InBed", "01 22:00", "02 07:00"),
            sleep("Awake", "02 02:00", "02 03:30")
        ])
        XCTAssertEqual(result.items.filter { $0.unit == "h" }.map(\.value), [1, 2.5])
        XCTAssertEqual(result.items.filter { $0.title == "Core sleep" }.map(\.value), [60,90])
        XCTAssertEqual(result.items.filter { $0.title == "REM sleep" }.map(\.value), [30])
        XCTAssertEqual(result.items.filter { $0.unit == "min" }.count,3)
    }

    func testNoExternalEntitiesMalformedNestingOrMultipleProfiles() {
        let dtd = "<!DOCTYPE HealthData [<!ENTITY demo SYSTEM \"https://invalid.example/hidden\">]>"
        let nested = String(repeating: "<A>", count: 65) + String(repeating: "</A>", count: 65)
        for input in [
            dtd + "<HealthData>&demo;</HealthData>",
            "<!DOCTYPE HealthData [<!ENTITY demo 'oops'>]><HealthData>&demo;</HealthData>",
            "<!DOCTYPE ClinicalDocument SYSTEM \"https://invalid.example/external\"><ClinicalDocument/>",
            "<HealthData><Record></HealthData>",
            "<HealthData><Me/><Me/></HealthData>",
            "<HealthData>\(nested)</HealthData>",
            "<ClinicalDocument><recordTarget/><recordTarget/></ClinicalDocument>",
            "<Root/>", "<HealthData><Record/>",
            "<?xml version=\"1.0\"?>" + String(repeating: " ", count: 131_072) + "<HealthData/>"
        ] {
            XCTAssertThrowsError(try parseSynthetic(input, as: "xml"))
        }
    }

    func testCDAExtractsNumericResultsOnly() throws {
        let input = """
        <?xml version="1.0" encoding="UTF-8"?>
        <ClinicalDocument xmlns="urn:hl7-org:v3" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">
         <recordTarget><patientRole><patient><name><given>Sam</given><family>Lane</family></name></patient>
          <providerOrganization><name>Example Center</name></providerOrganization></patientRole></recordTarget>
         <component><structuredBody><component><section><code code="30954-2"/>
          <entry><organizer><component>
           <observation classCode="OBS" moodCode="EVN">
            <code displayName="Sample level" code="X"/><statusCode code="completed"/>
            <effectiveTime value="20240615083000-0400"/>
            <value xsi:type="PQ" value="4.25" unit="g/L"/>
            <referenceRange><observationRange><value xsi:type="IVL_PQ">
             <low value="2.5" unit="g/L"/><high value="5" unit="g/L"/>
            </value></observationRange></referenceRange>
           </observation>
          </component></organizer></entry>
          <entry><observation negationInd="true"><code displayName="Negated"/><value value="4"/></observation></entry>
          <entry><observation><code displayName="Missing"/><value nullFlavor="UNK"/></observation></entry>
          <entry><observation><code displayName="Other"/><subject/><value value="4"/></observation></entry>
          <entry><observation><code displayName="Coded"/><value xsi:type="CD" value="5"/></observation></entry>
         </section></component></structuredBody></component>
        </ClinicalDocument>
        """
        let result = try parseSynthetic(input, as: "ccda")
        XCTAssertEqual(result.items.count, 1)
        let item = try XCTUnwrap(result.items.first)
        XCTAssertEqual(item.patient, "Sam Lane")
        XCTAssertEqual(item.title, "Sample level")
        XCTAssertEqual(item.source, "Example Center")
        XCTAssertEqual(item.unit, "g/L")
        XCTAssertEqual(item.value, 4.25)
        XCTAssertEqual(item.low, 2.5)
        XCTAssertEqual(item.high, 5)
        XCTAssertEqual(item.date, ISO8601DateFormatter().date(from: "2024-06-15T12:30:00Z"))
    }

    func testLargeExportCrossesStreamBoundary() throws {
        let repeated = String(repeating: record("StepCount", value: "1", unit: "count"), count: 10_000)
        let r = try health([repeated])
        XCTAssertEqual(r.items.count, 1)
        XCTAssertEqual(r.items.first?.value, 10_000)
    }

    func testHighFrequencyAudioDoesNotUseAnArithmeticMean() throws {
        let result = try health([
            record("HeadphoneAudioExposure", value: "65", unit: "dBASPL"),
            record("HeadphoneAudioExposure", value: "71", unit: "dBASPL"),
            record("TimeInDaylight", value: "10", unit: "min"),
            record("TimeInDaylight", value: "11", unit: "min")
        ])
        XCTAssertEqual(result.items.map(\.value), [71, 21])
        XCTAssertTrue(result.items.first?.title.contains("maximum") == true)
    }
}
