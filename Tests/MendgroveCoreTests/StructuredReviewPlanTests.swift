import XCTest
import Foundation
import MendgroveCore

final class StructuredReviewPlanTests: XCTestCase {
    private typealias Plan = StructuredReviewPlan

    private func fixture(_ contents: String, ext: String = "csv") throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
        try Data(contents.utf8).write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testDeviceSpreadsheetsKeepProvenanceAcrossPasteAndFileReview() throws {
        let person = Person("Sam"), empty = Library(people: [person])
        let reports = [
            ("Garmin Connect CSV", "Activity Type,Date,Time,Avg HR\nRunning,2025-05-01 13:40:15,00:27:23,125"),
            ("Fitbit CSV", "Date,Calories Burned,Steps,Activity Calories\n2025-05-02,1923,5201,425"),
            ("Oura CSV", "Date,Readiness Score,Sleep Score,Activity Score\n2025-05-03,80,87,75"),
            ("WHOOP CSV", "Cycle start time,Cycle timezone,Recovery score %,Resting heart rate (bpm),Heart rate variability (ms)\n2025-05-04 07:30:00,UTC-05:00,89,58,80"),
            ("Blood pressure CSV", "Date,Time,Systolic (mmHg),Diastolic (mmHg)\n2025-05-05,10:01,120,70")
        ]
        for (format, contents) in reports {
            let paste = try Plan(.csv(contents), destination: person, library: empty)
            XCTAssertEqual(paste.format, format)
            XCTAssertEqual(Plan.watchFormats.contains(format), format != "Blood pressure CSV")
            let group = try paste.batch(for: 0)
            XCTAssertFalse(group.eligible.isEmpty)
            let saved = try paste.prepare(group, selected: group.eligible, identityConfirmed: true, markActive: false,
                                          linkOriginal: false, in: empty).library
            XCTAssertTrue(saved.records.allSatisfy { $0.tags?.contains(format) == true })
            let file = try fixture(contents.replacingOccurrences(of: ",", with: "\t"), ext: "tsv")
            let filePlan = try Plan(.file(file), destination: person, library: saved)
            XCTAssertEqual(filePlan.format, format)
            XCTAssertTrue(try filePlan.batch(for: 0).eligible.isEmpty)
            let malformed = try fixture(contents + "\nwrong-date,0,0,0")
            let skipped = try Plan(.file(malformed), destination: person, library: empty)
            XCTAssertFalse(skipped.original.canInclude)
        }
    }

    func testCompetingWorkoutMeasurementsPreserveOtherSportsAndSessions() throws {
        let person = Person("Sam")
        let plan = try Plan(.csv("""
        Activity Type,Date,Time,Avg HR
        Running,2025-05-01 13:40:15,00:27:23,125
        Running,2025-05-01 13:40:15,00:29:52,125
        Cycling,2025-05-01 13:40:15,00:29:52,125
        Running,2025-05-01 14:40:15,00:29:52,125
        """), destination: person, library: Library(people: [person]))
        let group = try plan.batch(for: 0)
        XCTAssertEqual(group.duplicates.count, 1)
        XCTAssertEqual(group.overlaps.count, 2)
        XCTAssertTrue(group.overlaps.keys.allSatisfy { plan.items[$0].title == "Workout duration" })
        XCTAssertEqual(Plan.Selection(group).included.count, 5)
    }

    func testPatientBoundariesAndIdentityGate() throws {
        let person = Person("Sam"), other = Person("Pat")
        let library = Library(people: [person, other])
        let url = try fixture("title,value,date,patient\nA,1,2020-01-02,Sam\nB,2,2020-01-02,Pat")
        let plan = try Plan(.file(url), destination: person, library: library)
        XCTAssertTrue(plan.isMixed)
        XCTAssertFalse(plan.original.canInclude)
        let group = try plan.batch(for: 0), otherGroup = try plan.batch(for: 1)
        XCTAssertEqual(group.group.patient, "Sam")
        XCTAssertTrue(group.needsIdentityCheck)
        XCTAssertTrue(group.eligible.isDisjoint(with: otherGroup.eligible))
        func save(_ ids: Set<Int>, confirm: Bool = true, link: Bool = false) throws -> Plan.Prepared {
            try plan.prepare(group, selected: ids, identityConfirmed: confirm, markActive: false, linkOriginal: link, in: library)
        }
        XCTAssertThrowsError(try save(group.eligible, confirm: false))
        XCTAssertThrowsError(try save(otherGroup.eligible))
        XCTAssertThrowsError(try save(group.eligible, link: true))
        let prepared = try save(group.eligible)
        XCTAssertEqual(prepared.library.records.map(\.personID), [person.id])
        XCTAssertEqual(prepared.library.records.map(\.title), ["A"])
        XCTAssertTrue(prepared.originals.isEmpty)
        XCTAssertTrue(library.records.isEmpty)
    }

    func testDuplicatesRespectOtherProfilesUnitsRangesAndTrash() throws {
        let person = Person("Sam"), other = Person("Pat")
        let date = try XCTUnwrap(Day.date("2020-01-02"))
        var trash = Record(.measurement, "B", person: person.id, date: date, reading: Reading(1, "mg/L"))
        trash.deleted = .now
        let library = Library(people: [person, other], records: [
            Record(.measurement, "A", person: person.id, date: date, reading: Reading(1, "mg/L")),
            Record(.measurement, "C", person: other.id, date: date, reading: Reading(1, "mg/L")), trash
        ])
        let plan = try Plan(.csv("""
        patient,title,value,unit,date,low
        Sam,A,1,mg/L,2020-01-02,
        Sam,B,1,mg/L,2020-01-02,
        Sam,C,1,mg/L,2020-01-02,
        Sam,C,1,mg/L,2020-01-02,
        Sam,A,1,MG/L,2020-01-02,
        Sam,A,1,mg/L,2020-01-02,0
        Sam,A,<1,mg/L,2020-01-02,
        """), destination: person, library: library)
        let group = try plan.batch(for: 0)
        XCTAssertEqual(group.duplicates, [0: .saved, 1: .trash, 3: .repeated])
        XCTAssertEqual(group.eligible, [2, 4, 5, 6])
        XCTAssertFalse(group.needsIdentityCheck)
        var selection = Plan.Selection(group)
        selection.setAll(false, offsets: group.group.offsets, in: group)
        XCTAssertTrue(selection.included.isEmpty)
        let matches = try plan.matching(group, query: "c", filter: .category(.measurement))
        XCTAssertEqual(matches, [2, 3])
        selection.setAll(true, offsets: matches, in: group)
        selection.set(true, at: 0, in: group)
        XCTAssertEqual(selection.included, [2])
        XCTAssertThrowsError(try plan.prepare(group, selected: [0], identityConfirmed: true, markActive: false,
                                              linkOriginal: false, in: library))
    }

    func testLabDetailsDisambiguateEqualResultsInOneFileAndOnReimport() throws {
        let person = Person("Sam")
        let empty = Library(people: [person])
        let csv = """
        date,title,value,unit,panel,lab_method,calculated,printed_name,reference_text
        2026-05-01,LDL,93,mg/dL,Lipids,Direct,false,LDL-C,Adult
        2026-05-01,LDL,93,mg/dL,Lipids,Formula,true,LDL-C,Adult
        2026-05-01,LDL,93,mg/dL,Lipids,Enzymatic,false,LDL-C,Adult
        2026-05-01,LDL,93,mg/dL,Lipids,Direct,true,LDL-C,Adult
        2026-05-01,LDL,93,mg/dL,Extended,Direct,false,LDL-C,Adult
        2026-05-01,LDL,93,mg/dL,Lipids,Direct,false,Alternate,Adult
        2026-05-01,LDL,93,mg/dL,Lipids,Direct,false,LDL-C,Fasting
        2026-05-01,LDL,93,mg/dL,lipids,DIRECT,false,LDL-C,Adult
        2026-05-01,LDL,93,mg/dL,,,,,
        """
        let plan = try Plan(.csv(csv), destination: person, library: empty)
        let group = try plan.batch(for: 0)
        XCTAssertEqual(plan.items[0].labLabel, "Direct · Lipids")
        XCTAssertEqual(plan.items[1].labLabel, "Calculated · Formula · Lipids")
        XCTAssertNil(plan.items.last?.labLabel)
        XCTAssertEqual(group.duplicates, [7: .repeated])
        XCTAssertEqual(group.eligible, [0, 1, 2, 3, 4, 5, 6, 8])
        XCTAssertEqual(try plan.matching(group, query: "lipids calculated", filter: .all), [1, 3])
        XCTAssertEqual(try plan.matching(group, query: "LDL-C enzymatic", filter: .new), [2])
        XCTAssertEqual(try plan.matching(group, query: "fasting direct", filter: .all), [6])
        XCTAssertEqual(try plan.matching(group, query: "alternate", filter: .all), [5])
        let first = try plan.prepare(group, selected: [0, 1], identityConfirmed: true, markActive: false,
                                     linkOriginal: false, in: empty)
        XCTAssertEqual(first.library.records.map { $0.lab?.method }, ["Direct", "Formula"])
        var saved = first.library
        saved.records[1].deleted = .now
        let second = try Plan(.csv(csv), destination: person, library: saved)
        let again = try second.batch(for: 0)
        XCTAssertEqual(again.duplicates, [0: .saved, 1: .trash, 7: .saved])
        XCTAssertEqual(again.eligible, [2, 3, 4, 5, 6, 8])
    }

    func testDateCorrectionRechecksDuplicatesAndPreservesSelection() throws {
        let person = Person("Sam")
        let date = try XCTUnwrap(Day.date("2022-02-02"))
        let library = Library(people: [person], records: [
            Record(.measurement, "A", person: person.id, date: date, reading: Reading(1, "u"))
        ])
        let plan = try Plan(.csv("title,value,unit\nA,1,u\nB,2,u\nC,3,u"), destination: person, library: library)
        let batch = try plan.batch(for: 0)
        var selected = Plan.Selection(batch)
        XCTAssertEqual(selected.undated, 3)
        selected.set(false, at: 1, in: batch)
        XCTAssertEqual(selected.undated, 2)
        XCTAssertTrue(batch.needsIdentityCheck)
        XCTAssertThrowsError(try plan.prepare(batch, selected: selected.included, identityConfirmed: true,
                                              markActive: false, linkOriginal: false, in: library))
        let fixed = try plan.batch(for: 0, correctedDate: date)
        selected = Plan.Selection(fixed, keeping: selected.included)
        XCTAssertEqual(fixed.duplicates[0], .saved)
        XCTAssertEqual(selected.included, [2])
        let prepared = try plan.prepare(fixed, selected: selected.included, identityConfirmed: true,
                                        markActive: false, linkOriginal: false, in: library)
        XCTAssertEqual(prepared.library.records.last?.date, date)
        XCTAssertTrue(prepared.library.records.last?.notes?.contains("Date added during review") == true)
        XCTAssertNoThrow(try prepared.library.validate())
    }

    func testOriginalFileLinkReuseAndContentChangeProtection() throws {
        let person = Person("Sam")
        let library = Library(people: [person])
        let text = "title,value,date,patient,unit\nA,1,2021-12-15,Sam,kg\nB,2,2021-12-15,Sam,kg"
        let file = try fixture(text)
        let plan = try Plan(.file(file), destination: person, library: library)
        let batch = try plan.batch(for: 0)
        let first = try plan.prepare(batch, selected: [0], identityConfirmed: true, markActive: false, linkOriginal: true, in: library)
        let source = try XCTUnwrap(first.library.records.first { $0.document != nil })
        let doc = try XCTUnwrap(source.document)
        XCTAssertEqual(doc.pages, [text])
        XCTAssertEqual(first.originals[doc.id], Data(text.utf8))
        XCTAssertEqual(first.library.records.last?.sourceID, source.id)
        XCTAssertNoThrow(try first.library.validate())

        let again = try Plan(.file(file), destination: person, library: first.library)
        let secondGroup = try again.batch(for: 0)
        XCTAssertEqual(secondGroup.eligible, [1])
        let second = try again.prepare(secondGroup, selected: [1], identityConfirmed: true, markActive: false,
                                       linkOriginal: true, in: first.library)
        XCTAssertTrue(second.originals.isEmpty)
        XCTAssertEqual(second.library.records.last?.sourceID, source.id)
        XCTAssertNoThrow(try second.library.validate())

        try Data(text.replacingOccurrences(of: "A,1", with: "A,5").utf8).write(to: file)
        XCTAssertThrowsError(try plan.prepare(batch, selected: [0], identityConfirmed: true,
                                              markActive: false, linkOriginal: true, in: library))
    }

    func testClinicalEntriesRequireActivationAndHistoricalNotesRemainNotes() throws {
        let person = Person("Sam")
        let library = Library(people: [person])
        let file = try fixture("""
        {"resourceType":"Bundle","entry":[
         {"resource":{"resourceType":"MedicationRequest","status":"active","authoredOn":"2021-01-02","medicationCodeableConcept":{"text":"Example med"}}},
         {"resource":{"resourceType":"Condition","recordedDate":"2021-01-02","code":{"text":"Sample condition"}}},
         {"resource":{"resourceType":"MedicationStatement","status":"stopped","dateAsserted":"2021-01-02","medicationCodeableConcept":{"text":"Stopped"}}}
        ]}
        """, ext: "json")
        let plan = try Plan(.file(file), destination: person, library: library)
        let group = try plan.batch(for: 0)
        XCTAssertEqual(Plan.Selection(group).ongoing, 2)
        let notes = try plan.prepare(group, selected: group.eligible, identityConfirmed: true,
                                     markActive: false, linkOriginal: false, in: library)
        XCTAssertEqual(notes.library.records.map(\.kind), [.note, .note, .note])
        let repeated = try Plan(.file(file), destination: person, library: notes.library)
        XCTAssertTrue(try repeated.batch(for: 0).eligible.isEmpty)
        let active = try plan.prepare(group, selected: group.eligible, identityConfirmed: true,
                                      markActive: true, linkOriginal: false, in: library)
        XCTAssertEqual(active.library.records.map(\.kind), [.medication, .condition, .note])
        XCTAssertNoThrow(try active.library.validate())
    }

    func testMismatchedPlanIDAndArchivedDestinationNeverPass() throws {
        var person = Person("Sam")
        var library = Library(people: [person, Person("Other")])
        let csv = "title,value,date\nA,1,2021-01-01"
        let first = try Plan(.csv(csv), destination: person, library: library)
        let second = try Plan(.csv(csv), destination: person, library: library)
        let batch = try first.batch(for: 0)
        XCTAssertThrowsError(try second.prepare(batch, selected: [0], identityConfirmed: true,
                                                markActive: false, linkOriginal: false, in: library))
        person.archived = true
        library.people[0] = person
        XCTAssertThrowsError(try first.prepare(batch, selected: [0], identityConfirmed: true,
                                               markActive: false, linkOriginal: false, in: library))
    }

    func testSkippedPatientRowsCannotLeakThroughAnAttachedCSV() throws {
        let person = Person("Sam")
        let library = Library(people: [person])
        let file = try fixture("patient,title,value,date\nSam,Height,158,2020-01-02\nTaylor,Height,unknown,2020-01-02")
        let plan = try Plan(.file(file), destination: person, library: library)
        let group = try plan.batch(for: 0)
        XCTAssertEqual(plan.items.count, 1)
        XCTAssertFalse(plan.original.canInclude)
        XCTAssertThrowsError(try plan.prepare(group, selected: group.eligible, identityConfirmed: true,
                                              markActive: false, linkOriginal: true, in: library))
    }

    func testNamesSharedAcrossGenerationsRequireExplicitReview() throws {
        let parent = Person("Sam", relationship: "Parent")
        let child = Person("Sam", relationship: "Child")
        let family = Library(people: [parent, child])
        let csv = "title,value,date,patient\nHeight,158,2022-12-21,Sam"
        let plan = try Plan(.csv(csv), destination: child, library: family)
        XCTAssertTrue(try plan.batch(for: 0).needsIdentityCheck)
    }
}
