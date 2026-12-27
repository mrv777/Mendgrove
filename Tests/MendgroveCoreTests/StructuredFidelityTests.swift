import Foundation
import MendgroveCore
import XCTest

/// Synthetic end-to-end cases for date boundaries, identity and repeated imports.
final class StructuredFidelityTests: XCTestCase {
    private typealias Plan = StructuredReviewPlan
    private let person = Person("Case Example")
    private var library: Library { Library(people: [person]) }

    private func file(_ contents: String, ext: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Private_\(UUID().uuidString).\(ext)")
        try Data(contents.utf8).write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func plan(_ input: String, ext: String, history: Library? = nil) throws -> Plan {
        try Plan(.file(file(input, ext: ext)), destination: person, library: history ?? library)
    }

    private func sample(_ type: String, _ value: String, _ stamp: String = "2025-01-01 23:30:00 +1400",
                        _ unit: String = "count", _ source: String = "Device") -> String {
        """
        <Record type="HKQuantityTypeIdentifier\(type)" value="\(value)" startDate="\(stamp)"
                unit="\(unit)" sourceName="\(source)"/>
        """
    }

    private func health(_ samples: String, history: Library? = nil) throws -> Plan {
        try plan("<HealthData><Me/>\(samples)</HealthData>", ext: "xml", history: history)
    }

    private func commit(_ plan: Plan, in library: Library, allowOverlaps: Bool = false) throws -> Library {
        let batch = try plan.batch(for: 0)
        return try plan.prepare(batch, selected: batch.eligible, identityConfirmed: true, markActive: false,
                                linkOriginal: false, allowOverlaps: allowOverlaps, in: library).library
    }

    func testHealthDayBoundariesInvalidTimesAndRecordedInstant() throws {
        let plan = try health(sample("StepCount", "3") +
                              sample("StepCount", "7", "2025-01-02 00:01:00 +1400") +
                              sample("StepCount", "100", "2025-01-01 24:01:00 +1400") +
                              sample("StepCount", "100", "2025-01-01 23:60:00 +1400") +
                              sample("StepCount", "100", "2025-01-01 22:02:00 +1430") +
                              sample("StepCount", "100", "2025-01-01bad") +
                              sample("BodyMass", "64", "2025-01-01 00:12:33 +1400", "kg"))
        let totals = plan.items.filter { $0.title.contains("daily") }
        XCTAssertEqual(totals.map(\.value), [3, 7])
        XCTAssertEqual(totals.compactMap(\.date).map(Day.key), ["2025-01-01", "2025-01-02"])
        XCTAssertTrue(totals.first?.notes.contains("Recorded day 2025-01-01") == true)
        let weight = try XCTUnwrap(plan.items.first { $0.title == "Weight" })
        XCTAssertEqual(weight.date, ISO8601DateFormatter().date(from: "2024-12-31T10:12:33Z"))
        XCTAssertTrue(weight.notes.contains("00:12:33 +1400"))
        XCTAssertTrue(plan.warnings.contains { $0.contains("unreadable dates") })
    }

    func testSleepSplitAcrossSpringForwardAndFallbackKeepsElapsedTime() throws {
        func sleep(_ start: String, _ end: String) -> String {
            """
            <Record type="HKCategoryTypeIdentifierSleepAnalysis" value="HKCategoryValueSleepAnalysisAsleepCore"
                    startDate="\(start)" endDate="\(end)" sourceName="Watch"/>
            """
        }
        let plan = try health(sleep("2025-03-08 23:00:00 -0600", "2025-03-09 03:00:00 -0500") +
                              sleep("2025-11-01T23:00:00-05:00", "2025-11-02T03:00:00-06:00") +
                              sleep("2025-11-02 01:00:00 -0600", "2025-11-02 02:30:00 -0600") +
                              sleep("2025-11-02 23:00:00 -1200", "2025-11-04 02:00:00 +1400"))
        XCTAssertEqual(plan.items.filter { $0.title == "Sleep · daily total" }.map(\.value), [1, 2, 1, 4])
        XCTAssertEqual(plan.items.filter { $0.title == "Core sleep" }.map(\.value), [60, 120, 60, 240])
        XCTAssertTrue(plan.warnings.contains { $0.contains("ambiguous day boundaries") })
    }

    func testAppleAndGarminStagesStaySeparateFromEachOtherAndFromSleepTotals() throws {
        func stage(_ state:String,_ start:String,_ end:String,source:String = "Watch") -> String {
            """
            <Record type="HKCategoryTypeIdentifierSleepAnalysis" value="HKCategoryValueSleepAnalysisAsleep\(state)"
                    startDate="2025-03-09 \(start):00 +0400" endDate="2025-03-09 \(end):00 +0400" sourceName="\(source)"/>
            """
        }
        let broad = stage("Unspecified","00:00","04:00")
        let deep = stage("Deep","00:30","01:30")
        let core = stage("Core","01:30","02:40") + stage("Core","02:00","03:00")
        let rem = stage("REM","03:00","03:40")
        let first = try health(rem + broad + core + deep + deep)
        XCTAssertEqual(first.items.map(\.title), ["Sleep · daily total","Core sleep","Deep sleep","REM sleep"])
        XCTAssertEqual(first.items.map(\.value), [4,90,60,40])
        XCTAssertEqual(first.items.map(\.unit), ["h","min","min","min"])
        XCTAssertTrue(try first.batch(for:0).overlaps.isEmpty)
        let saved = try commit(first,in:library)
        let other = try health(broad + deep + deep + core + stage("REM","03:00","03:30"),history:saved)
        let check = try other.batch(for:0)
        XCTAssertEqual(Set(check.overlaps.keys), [3])
        XCTAssertTrue(Plan.Selection(check).included.isEmpty)
        // An identical total with a different sample count still merits review.
        let fewerIntervals = try health(broad + deep + core + rem,history:saved)
        XCTAssertEqual(Set(try fewerIntervals.batch(for:0).overlaps.keys), [0])
        let garmin = try plan(#"[{"calendarDate":"2025-03-09","lightSleepSeconds":9000,"deepSleepSeconds":3600,"remSleepSeconds":1800}]"#,
                              ext:"json",history:saved)
        let all = try commit(garmin,in:saved)
        let summary = try WatchReport(index:RecordsIndex(all,person:person),days:7)
        XCTAssertEqual(summary.metrics.filter { $0.sortedPriority == 2 }.map(\.mean).sorted(),[4,4])
        XCTAssertEqual(summary.metrics.filter { $0.title == "Deep sleep" }.count,2)
        XCTAssertEqual(summary.metrics.filter { $0.title == "REM sleep" }.map(\.mean).sorted(),[30,40])
        let conflict = try health(core + deep + stage("REM","02:50","03:50") + stage("REM","01:00","01:30",source:"Another watch"))
        XCTAssertEqual(conflict.items.filter { $0.source == "Watch" }.map(\.title), ["Sleep · daily total"])
        XCTAssertEqual(conflict.items.filter { $0.source == "Another watch" }.map(\.value), [0.5,30])
        XCTAssertTrue(conflict.warnings.contains { $0.contains("conflicting stages") })
    }

    func testStandOrRollCountsMarkedHoursBySourceAndRepeatedClockHourOnly() throws {
        func hour(_ stamp:String,_ state:String = "Stood",_ source:String = "Watch") -> String {
            """
            <Record type="HKCategoryTypeIdentifierAppleStandHour" value="HKCategoryValueAppleStandHour\(state)"
                    startDate="\(stamp)" sourceName="\(source)"/>
            """
        }
        let plan = try health(hour("2025-11-02 01:00:00 -0500") + hour("2025-11-02T01:25:00-05:00") +
            hour("2025-11-02 01:00:00 -0600") + hour("2025-11-02 02:00:00 -0600","Idle") +
            hour("2025-11-02 02:00:00 -0600","Stood","Another device") +
            hour("2025-11-02") + hour("2025-11-02 24:10:00 -0600") +
            sample("AppleStandTime","31","2025-11-02 01:00:00 -0500","min","Watch"))
        XCTAssertEqual(plan.items.map(\.value),[2,1,31])
        XCTAssertEqual(plan.items.map(\.unit),["count","count","min"])
        XCTAssertEqual(plan.items.first?.title,"Stand or roll hours · daily total")
        XCTAssertTrue(plan.warnings.contains { $0.contains("without a usable time") })
    }

    func testNestedBloodPressurePairRecoveredOnceInEitherOrder() throws {
        let s = sample("BloodPressureSystolic", "115", "2024-08-11 13:03:10 -0500", "mmHg")
        let d = sample("BloodPressureDiastolic", "72", "2024-08-11 13:03:10 -0500", "mmHg")
        let pair = "<Correlation type=\"HKCorrelationTypeIdentifierBloodPressure\" sourceName=\"Device\">" + s + d + "</Correlation>"
        for samples in [pair, s + d + pair, pair + s + d, pair + pair, s + pair] {
            let plan = try health(samples)
            XCTAssertEqual(plan.items.map(\.value), [115,72])
            XCTAssertTrue(plan.items.allSatisfy { $0.notes.contains("Paired with") })
            XCTAssertEqual(Set(plan.items.compactMap(\.date)).count, 1)
            XCTAssertEqual(try plan.batch(for: 0).eligible.count, 2)
        }
        let conflicting = pair.replacingOccurrences(of: d, with: d.replacingOccurrences(of: "13:03:10", with: "13:05:09"))
        XCTAssertTrue(try health(conflicting).items.isEmpty)
    }

    func testLaterDailyExportConflictsAreExcludedFromBulkSelection() throws {
        let partial = sample("StepCount", "4") + sample("HeartRate", "72")
        let first = try health(partial)
        var saved = try commit(first, in: library)
        // A nominal day must survive display in a different local timezone.
        for i in saved.records.indices { saved.records[i].date.addTimeInterval(18 * 3600) }
        let repeated = try health(partial, history: saved)
        XCTAssertTrue(try repeated.batch(for: 0).eligible.isEmpty)
        let more = partial + sample("StepCount", "7") + sample("HeartRate", "68") + sample("HeartRate", "76") +
            sample("StepCount", "2", "2025-01-02 01:15:00 +1400")
        let later = try health(more, history: saved)
        let batch = try later.batch(for: 0)
        XCTAssertEqual(batch.overlaps.count, 2, "Includes equal mean from different samples")
        XCTAssertEqual(try later.matching(batch, query: "", filter: .overlaps), [0,1])
        XCTAssertEqual(try later.matching(batch, query: "", filter: .new), [2])
        var selected = Plan.Selection(batch)
        XCTAssertEqual(selected.included, [2])
        selected.setAll(true, offsets: batch.group.offsets, in: batch)
        XCTAssertEqual(selected.included, [2])
        selected.set(true, at: 0, in: batch)
        XCTAssertEqual(selected.overlaps, 1)
        XCTAssertThrowsError(try commit(later, in: saved))
        let both = try commit(later, in: saved, allowOverlaps: true)
        XCTAssertEqual(both.records.count, 5)
        XCTAssertEqual(both.records.first?.reading?.value, 4)
        XCTAssertTrue(try health(more, history: both).batch(for: 0).eligible.isEmpty)
    }

    func testSparseAndDenseBloodGlucoseOverlapsDoNotHideDistinctDevices() throws {
        func sampleSet(_ count: Int, _ source: String) -> String {
            (0..<count).map { sample("BloodGlucose", String(90 + $0),
                                      String(format:"2025-03-11 07:%02d:00 -0500", $0), "mg/dL", source) }.joined()
        }
        let sparse = try health(sampleSet(4, "Sensor"))
        let dense = try health(sampleSet(25, "Sensor"))
        let earlier = try commit(sparse, in: library)
        let summary = try health(sampleSet(25, "Sensor") + sampleSet(2, "Meter"), history: earlier)
        let a = try summary.batch(for: 0)
        XCTAssertEqual(a.overlaps.count, 1)
        XCTAssertEqual(Plan.Selection(a).included, [1,2])
        let subset = try health(sampleSet(4, "Sensor"), history: commit(dense, in: library))
        XCTAssertEqual(try subset.batch(for: 0).overlaps.count, 4)
        XCTAssertTrue(try Plan.Selection(subset.batch(for: 0)).included.isEmpty)
    }

    func testCSVSameDayReadingsWithDifferentNotesAndPrivateProvenance() throws {
        let data = "title,date,unit,value,notes\nMarker,2025-07-01,g,3,Morning\nMarker,2025-07-01,g,3,Evening\nMarker,2025-07-01,g,3,Morning"
        let first = try plan(data, ext: "csv")
        XCTAssertEqual(try first.batch(for: 0).duplicates, [2: .repeated])
        let history = try commit(first, in: library)
        XCTAssertTrue(history.records.allSatisfy { $0.notes?.contains("Imported from CSV") == true })
        XCTAssertFalse(history.records.contains { $0.notes?.contains("Private_") == true || $0.detail?.contains("Private_") == true })
        XCTAssertTrue(try plan(data, ext: "csv", history: history).batch(for: 0).eligible.isEmpty)
        for note in ["", "\"Morning\nImported from CSV\""] {
            let roundTrip = "title,date,unit,value,notes\nMarker,2025-07-01,g,3,\(note)"
            XCTAssertTrue(try plan(roundTrip, ext: "csv", history: history).batch(for: 0).eligible.isEmpty)
        }
    }

    func testFHIRSkippedSubjectsAndAmbiguousIdentitiesCannotLeak() throws {
        let json = """
        {"resourceType":"Bundle","entry":[
         {"resource":{"resourceType":"Observation","code":{"text":"A"},"subject":{"reference":"Patient/1"},"valueInteger":2}},
         {"resource":{"resourceType":"Observation","code":{"text":"B"},"subject":{"reference":"Patient/2"},"valueInteger":3,"status":"entered-in-error"}},
         {"fullUrl":"urn:uuid:device","resource":{"resourceType":"Device"}},
         {"resource":{"resourceType":"Observation","code":{"text":"C"},"subject":{"reference":"urn:uuid:device"},"valueInteger":4}},
         {"resource":{"resourceType":"Observation","code":{"text":"D"},"subject":{"reference":"https://example.invalid/Patient/x/Device/2"},"valueInteger":5}}
        ]}
        """
        let first = try plan(json, ext: "json")
        XCTAssertEqual(first.items.map(\.title), ["A"])
        XCTAssertTrue(first.isMixed)
        XCTAssertFalse(first.original.canInclude)
        let mixed = try plan("""
        {"resourceType":"Bundle","entry":[
          {"resource":{"resourceType":"Patient","id":"a"}},
          {"resource":{"resourceType":"Patient","id":"b"}},
          {"resource":{"resourceType":"Observation","component":[{"code":{"text":"X"},"valueInteger":3},{"code":{"text":"Y"},"valueInteger":4}]}},
          {"resource":{"resourceType":"Observation","code":{"text":"Z"},"valueInteger":5}}
        ]}
        """, ext: "json")
        XCTAssertEqual(mixed.groups.map(\.offsets), [[0,1],[2]])
        XCTAssertNotEqual(mixed.groups.first?.label, mixed.groups.last?.label)
        let csv = try plan("title,value,patient,patient id\nA,1,Sam,47\nA,2,Sam [47],", ext: "csv")
        XCTAssertEqual(csv.groups.count, 2)
        XCTAssertNotEqual(csv.groups.first?.label, csv.groups.last?.label)
        XCTAssertFalse(csv.original.canInclude)
    }

    func testMalformedAndContradictoryClinicalValuesAreNotTreatedAsMeasurements() throws {
        let json = """
        {"resourceType":"Bundle","entry":[
         {"resource":{"resourceType":"Observation","code":{"text":"Valid"},"valueQuantity":{"value":5,"unit":"mmHg","code":"mm[Hg]"},"referenceRange":[{"low":{"value":1,"code":"mm[Hg]"}}]}},
         {"resource":{"resourceType":"Observation","code":{"text":"Wrong bounds"},"valueQuantity":{"value":10,"unit":"U","code":"mL"},"referenceRange":[{"low":{"value":1,"unit":"U","code":"L"}}]}},
         {"resource":{"resourceType":"Observation","code":{"text":"Contradiction"},"valueInteger":2,"dataAbsentReason":{"text":"unknown"}}},
         {"resource":{"resourceType":"Observation","code":{"text":"Two values"},"valueInteger":2,"valueString":"nine"}},
         {"resource":{"resourceType":"Observation","code":{"text":"Fraction"},"valueInteger":3.2}},
         {"resource":{"resourceType":"Observation","code":{"text":"Wrong type"},"valueBoolean":1}},
         {"resource":{"resourceType":"Condition","code":{"text":"Refuted"},"verificationStatus":{"text":"Refuted"}}},
         {"resource":{"resourceType":"Condition","code":{"text":"History"},"clinicalStatus":{"coding":[{"code":"abc"},{"code":"resolved"}]}}}
        ]}
        """
        let values = try parseSynthetic(json, as: "json")
        XCTAssertEqual(values.items.map(\.title), ["Valid", "Wrong bounds", "History"])
        XCTAssertEqual(values.items.first?.low, 1)
        XCTAssertTrue(values.items.first?.notes.contains("mm[Hg]") == true)
        XCTAssertNil(try XCTUnwrap(values.items.first { $0.title == "Wrong bounds" }).low)
        XCTAssertEqual(values.items.last?.kind, "note")
    }

    func testExtremeNumbersNeverBecomeZerosOrInvalidateValidNeighbors() throws {
        let numbers = ["1e-999", "1e999", "-1e101", "1e-101", "1e-100", "0", "1e100"]
        let csv = "title,value\n" + numbers.map { "Level," + $0 }.joined(separator: "\n")
        let observations = numbers.map {
            #"{"resource":{"resourceType":"Observation","code":{"text":"Level"},"valueQuantity":{"value":\#($0)}}}"#
        }
        let json = #"{"resourceType":"Bundle","entry":["# + observations.joined(separator: ",") + "]}"
        let xml = "<HealthData>" + numbers.map { sample("BodyMass", $0) }.joined() +
            sample("StepCount", "1e100") + sample("StepCount", "1e100") + "</HealthData>"
        for (file, ext) in [(csv,"csv"),(json,"json"),(xml,"xml")] {
            let result = try parseSynthetic(file, as: ext)
            XCTAssertEqual(result.items.map(\.value), [1e-100, 0, 1e100], ext)
        }
        XCTAssertThrowsError(try parseSynthetic(json.replacingOccurrences(of: "1e999", with: "1e-+4"), as: "json"))
    }

    func testCDAMultiplePatientsAndModifiedOrganizers() throws {
        let role = "<patientRole><patient><name>A</name></patient></patientRole>"
        XCTAssertThrowsError(try parseSynthetic("<ClinicalDocument><recordTarget>\(role)\(role)</recordTarget></ClinicalDocument>", as: "xml"))
        let observation = """
        <observation><code displayName="Example"/><value value="12" unit="U"/>
          <referenceRange><observationRange><value><low value="1"/><low value="2"/><high value="100"/></value></observationRange></referenceRange>
        </observation>
        """
        let cda = """
        <ClinicalDocument><recordTarget>\(role)</recordTarget><section><code code="30954-2"/>
        <entry><organizer moodCode="INT"><component>\(observation)</component></organizer></entry>
        <entry><organizer moodCode="EVN"><component>\(observation)</component></organizer></entry>
        </section></ClinicalDocument>
        """
        let result = try parseSynthetic(cda, as: "xml")
        XCTAssertEqual(result.items.count, 1)
        XCTAssertNil(result.items.first?.low)
        XCTAssertNil(result.items.first?.high)
    }
}
