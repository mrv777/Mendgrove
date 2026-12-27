import Foundation
import XCTest
import MendgroveCore

final class StructuredFHIRTests: XCTestCase {
    private func load(_ json: String) throws -> StructuredResult { try parseSynthetic(json, as: "json") }
    private func bundle(_ resources: [String]) -> String {
        let entries = resources.map { "{\"resource\":" + $0 + "}" }.joined(separator: ",")
        return #"{"resourceType":"Bundle","type":"collection","entry":["# + entries + "]}"
    }

    func testBloodPressureComponentsAndLaterReferenceTargets() throws {
        let result = try load("""
        {"resourceType":"Bundle","type":"collection","entry":[
          {"resource":{"resourceType":"Observation","id":"bp","status":"final","code":{"text":"Blood pressure"},
           "subject":{"reference":"urn:uuid:patient-a"},"performer":[{"reference":"Organization/lab"}],
           "effectiveDateTime":"2023-09-07T10:20:30-03:00",
           "component":[
             {"code":{"coding":[{"system":"http://loinc.org","code":"8480-6","display":"Systolic"}]},
              "valueQuantity":{"value":110,"unit":"mmHg","comparator":"<="},
              "referenceRange":[{"low":{"value":90,"unit":"mmHg"},"high":{"value":130,"unit":"mmHg"}}]},
             {"code":{"text":"Diastolic"},"valueQuantity":{"value":75,"code":"mm[Hg]"}}
           ]}},
          {"resource":{"resourceType":"Organization","id":"lab","name":"Sample Clinic"}},
          {"fullUrl":"urn:uuid:patient-a","resource":{"resourceType":"Patient","id":"a","name":[{"given":["Rowan"],"family":"Chen"}]}}
        ]}
        """)
        XCTAssertEqual(result.items.map(\.title), ["Systolic", "Diastolic"])
        let a = try XCTUnwrap(result.items.first), b = try XCTUnwrap(result.items.last)
        XCTAssertEqual(a.kind, "measurement")
        XCTAssertEqual(a.value, 110)
        XCTAssertEqual(a.unit, "mmHg")
        XCTAssertEqual(a.low, 90)
        XCTAssertEqual(a.high, 130)
        XCTAssertEqual(a.qualifier, "<=")
        XCTAssertEqual(a.source, "Sample Clinic")
        XCTAssertTrue(a.notes.contains("8480-6"))
        XCTAssertTrue(a.notes.contains("Blood pressure"))
        XCTAssertEqual(a.patient, "Rowan Chen [Patient/a]")
        XCTAssertEqual(a.date, ISO8601DateFormatter().date(from: "2023-09-07T13:20:30Z"))
        XCTAssertEqual(b.patient, a.patient)
        XCTAssertEqual(b.value, 75)
        XCTAssertNil(b.high)
        XCTAssertEqual(b.unit, "mm[Hg]")
    }

    func testMixedPatientsDoNotInheritOneAnothersNames() throws {
        let result = try load(bundle([
            #"{"resourceType":"Patient","id":"1","name":[{"text":"Same Name"}]}"#,
            #"{"resourceType":"Patient","id":"2","name":[{"text":"Same Name"}]}"#,
            #"{"resourceType":"Observation","subject":{"reference":"Patient/1"},"code":{"text":"A"},"valueInteger":10}"#,
            #"{"resourceType":"Observation","subject":{"reference":"Patient/2"},"code":{"text":"A"},"valueInteger":20}"#,
            #"{"resourceType":"Observation","code":{"text":"A"},"valueInteger":30}"#,
            #"{"resourceType":"Observation","subject":{"reference":"Device/d"},"code":{"text":"A"},"valueInteger":42}"#
        ]))
        XCTAssertEqual(result.items.map(\.patient), ["Same Name [Patient/1]", "Same Name [Patient/2]", ""])
        XCTAssertTrue(result.warnings.contains { $0.contains("Multiple patient") })
        XCTAssertTrue(result.warnings.contains { $0.contains("no patient") })
    }

    func testMedicationsConditionsAllergiesImmunizationsVisitsAndProcedures() throws {
        let result = try load(bundle([
            #"{"resourceType":"Medication","id":"m","code":{"text":"Sample medicine"}}"#,
            #"{"resourceType":"MedicationRequest","status":"active","authoredOn":"2024-05-01","medicationReference":{"reference":"Medication/m"},"dosageInstruction":[{"text":"Check label","doseAndRate":[{"doseQuantity":{"value":5,"unit":"mg"}}]}]}"#,
            #"{"resourceType":"MedicationStatement","status":"active","medicationCodeableConcept":{"text":"Sample tablet"},"effectivePeriod":{"start":"2024-01-01"}}"#,
            #"{"resourceType":"Condition","code":{"text":"Sample condition"},"onsetDateTime":"2024-09-01"}"#,
            #"{"resourceType":"AllergyIntolerance","code":{"text":"Sample allergen"},"criticality":"high","reaction":[{"manifestation":[{"text":"Rash"}],"severity":"mild"}],"recordedDate":"2022-01-01"}"#,
            #"{"resourceType":"Immunization","status":"completed","vaccineCode":{"text":"Sample vaccine"},"lotNumber":"X123","occurrenceDateTime":"2025-02-01"}"#,
            #"{"resourceType":"Encounter","status":"finished","type":[{"text":"Checkup"}],"period":{"start":"2024-01-01"}}"#,
            #"{"resourceType":"Procedure","status":"completed","code":{"text":"Sample procedure"},"performedDateTime":"2023-04-01"}"#,
            #"{"resourceType":"DiagnosticReport","code":{"text":"Sample summary"},"conclusion":"Review result","issued":"2025-01-01"}"#
        ]))
        XCTAssertEqual(result.items.map(\.kind), ["medication", "medication", "condition", "allergy", "immunization", "visit", "procedure", "note"])
        XCTAssertTrue(result.items.allSatisfy { $0.date != nil })
        XCTAssertEqual(result.items.first?.title, "Sample medicine")
        XCTAssertTrue(result.items.first?.notes.contains("5.0 mg") == true)
        XCTAssertTrue(result.items.contains { $0.kind == "allergy" && $0.notes.contains("Rash") })
        XCTAssertTrue(result.items.contains { $0.kind == "immunization" && $0.notes.contains("X123") })
    }

    func testNegatedAndHistoricalEntriesCannotBecomeCurrentCare() throws {
        let result = try load(bundle([
            #"{"resourceType":"MedicationRequest","status":"active","doNotPerform":true,"medicationCodeableConcept":{"text":"Never prescribe"}}"#,
            #"{"resourceType":"MedicationStatement","status":"stopped","medicationCodeableConcept":{"text":"Stopped"}}"#,
            #"{"resourceType":"Condition","clinicalStatus":{"coding":[{"code":"resolved"}]},"code":{"text":"Resolved"}}"#,
            #"{"resourceType":"Condition","verificationStatus":{"coding":[{"code":"refuted"}]},"code":{"text":"Not established"}}"#,
            #"{"resourceType":"Observation","status":"entered-in-error","code":{"text":"Bad"},"valueInteger":9}"#,
            #"{"resourceType":"Observation","modifierExtension":[{"url":"https://example.invalid/negative"}],"code":{"text":"Modified"},"valueInteger":10}"#,
            #"{"resourceType":"Immunization","status":"not-done","vaccineCode":{"text":"Not given"}}"#,
            #"{"resourceType":"Procedure","status":"preparation","code":{"text":"Planned"}}"#
        ]))
        XCTAssertEqual(result.items.map(\.title), ["Stopped", "Resolved", "Planned"])
        XCTAssertTrue(result.items.allSatisfy { $0.kind == "note" })
        XCTAssertFalse(result.warnings.isEmpty)
    }

    func testUnsupportedValuesAndRangesNeverInventLimits() throws {
        let result = try load(bundle([
            #"{"resourceType":"Observation","code":{"text":"Units"},"valueQuantity":{"value":4,"unit":"mmol/L"},"referenceRange":[{"high":{"value":100,"unit":"mg/dL"}}]}"#,
            #"{"resourceType":"Observation","code":{"text":"Several"},"valueQuantity":{"value":5},"referenceRange":[{"low":{"value":2}},{"low":{"value":3}}]}"#,
            #"{"resourceType":"Observation","code":{"text":"Qualitative"},"valueCodeableConcept":{"text":"Detected"}}"#,
            #"{"resourceType":"Observation","code":{"text":"Boolean"},"valueQuantity":{"value":true}}"#,
            #"{"resourceType":"Observation","code":{"text":"Absent"},"dataAbsentReason":{"text":"unknown"}}"#
        ]))
        XCTAssertEqual(result.items.map(\.title), ["Units", "Several", "Qualitative"])
        XCTAssertTrue(result.items.allSatisfy { $0.low == nil && $0.high == nil })
        XCTAssertTrue(result.items.first?.notes.contains("mg/dL") == true)
        XCTAssertEqual(result.items.last?.kind, "note")
        XCTAssertNil(result.items.last?.value)
    }

    func testFHIRSingleResourceAndMalformedInput() throws {
        let entry = try load(#"{"resourceType":"Observation","code":{"coding":[{"code":"123"}]},"subject":{"reference":"Patient/abc"},"valueQuantity":{"value":0,"unit":"g"},"effectiveDateTime":"2020-02"}"#)
        XCTAssertEqual(entry.items.first?.title, "123")
        XCTAssertEqual(entry.items.first?.patient, "Patient/abc")
        XCTAssertNil(entry.items.first?.date)
        XCTAssertTrue(entry.items.first?.notes.contains("2020-02") == true)
        XCTAssertThrowsError(try load("{}"))
        XCTAssertThrowsError(try load("[]"))
        XCTAssertThrowsError(try load("broken"))
        let patient = #"{"resourceType":"Patient","id":"p"}"#
        XCTAssertThrowsError(try load(bundle([patient, patient])))
    }

    func testConflictingDisplayNamesAndNonPatientReferences() throws {
        let result = try load("""
        {"resourceType":"Bundle","entry":[
         {"fullUrl":"urn:uuid:person","resource":{"resourceType":"Patient","id":"p","name":[{"text":"Pat Smith"}]}},
         {"fullUrl":"urn:uuid:org","resource":{"resourceType":"Organization","name":"Clinic"}},
         {"resource":{"resourceType":"Observation","code":{"text":"Weight"},"subject":{"reference":"urn:uuid:person","display":"Sam Jones"},"valueInteger":42}},
         {"resource":{"resourceType":"Observation","code":{"text":"Weight"},"subject":{"reference":"urn:uuid:org"},"valueInteger":61}},
         {"resource":{"resourceType":"Observation","code":{"text":"Weight"},"subject":{"reference":"Patient/1"},"patient":{"reference":"Patient/2"},"valueInteger":33}}
        ]}
        """)
        XCTAssertEqual(result.items.count, 1)
        let person = try XCTUnwrap(result.items.first?.patient)
        XCTAssertTrue(person.contains("Pat Smith") && person.contains("Sam Jones"))
        XCTAssertTrue(result.warnings.contains { $0.contains("display name differs") })
    }

    func testBoundedJSONAndEscapedStructuralCharacters() throws {
        XCTAssertThrowsError(try load(String(repeating: "[", count: 70) + String(repeating: "]", count: 70)))
        let result = try load(#"{"resourceType":"Observation","code":{"text":"\"{{sample]]\""},"valueInteger":3}"#)
        XCTAssertEqual(result.items.first?.title, "\"{{sample]]\"")
    }
}
