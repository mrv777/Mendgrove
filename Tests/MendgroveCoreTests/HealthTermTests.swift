import XCTest
@testable import MendgroveCore

final class HealthTermTests:XCTestCase {
    func testDefinitionsAreLocalFixedAndSearchable() throws {
        let listings = HealthTerm.all
        XCTAssertEqual(Set(listings.map(\.title)).count,listings.count)
        XCTAssertGreaterThanOrEqual(listings.count,110)
        for term in listings {
            XCTAssertFalse(term.explanation.isEmpty)
            XCTAssertEqual(HealthTerm.named(term.title.uppercased()),term)
            XCTAssertEqual(HealthTerm.matching(term.title).first,term)
            XCTAssertEqual(term.reference.host,"medlineplus.gov")
            XCTAssertEqual(term.reference.scheme,"https")
            XCTAssertNil(term.reference.query)
            XCTAssertNil(term.reference.fragment)
        }
        XCTAssertEqual(HealthTerm.matching("LDL").first?.title,"LDL cholesterol")
        XCTAssertEqual(HealthTerm.named("TSH")?.title,"Thyroid-stimulating hormone")
        XCTAssertEqual(HealthTerm.named("  A1C ")?.title,"Hemoglobin A1c")
        XCTAssertNotEqual(HealthTerm.named("HGB"),HealthTerm.named("Hgb A1c"))
        XCTAssertNil(HealthTerm.named("LDL / HDL ratio"))
        XCTAssertNil(HealthTerm.named("anti-Tsh antibody"))
        XCTAssertNil(HealthTerm.named("LDL-P"))
    }

    func testSpecimenAndKindAreSignificant() throws {
        var row = Record(.measurement,"Glucose",person:UUID(),reading:Reading(95,"mg/dL"))
        XCTAssertEqual(HealthTerm.forReading(row)?.title,"Blood glucose")
        row.lab = LabInfo("Urinalysis")
        XCTAssertEqual(HealthTerm.forReading(row)?.title,"Urine glucose")
        row.title = "RBC"
        XCTAssertEqual(HealthTerm.forReading(row)?.title,"Urine red blood cells")
        row.title = "Creatinine"
        XCTAssertEqual(HealthTerm.forReading(row)?.title,"Urine creatinine")
        row.title = "Sodium"
        XCTAssertNil(HealthTerm.forReading(row))
        row.title = "Pregnancy test"
        XCTAssertEqual(HealthTerm.forReading(row)?.title,"Urine pregnancy test")
        row.title = "WBC"
        XCTAssertEqual(HealthTerm.forReading(row)?.title,"Urine white blood cells")
        row.title = "Cystatin C"
        XCTAssertNil(HealthTerm.forReading(row))
        row.title = "Protein"
        XCTAssertEqual(HealthTerm.forReading(row)?.title,"Urine protein")
        row.lab = LabInfo("Other")
        for title in ["Glucose, UA","Urine glucose","Glucose (urine)","UA Glucose"] {
            row.title = title
            XCTAssertEqual(HealthTerm.forReading(row)?.title,"Urine glucose")
        }
        row.title = "Glucose"
        row.lab = LabInfo("Spinal fluid")
        XCTAssertNil(HealthTerm.forReading(row))
        XCTAssertNil(HealthTerm.forReading(Record(.medication,"Calcium",person:row.personID)))
    }

    func testAskingForDefinitionsIsDifferentFromPersonalInterpretation() async throws {
        let person = Person("Taylor Sample")
        let row = Record(.measurement,"eGFR",person:person.id,reading:Reading(100,"mL/min/1.73 m²"))
        let index = RecordsIndex(Library(people:[person],records:[row]),person:person)
        for question in ["What does eGFR mean?", "Define eGFR", "Explain the eGFR test in simple terms.", "What is an eGFR?"] {
            let item = try await AskRecords.answer(question,index:index,person:person.id)
            XCTAssertEqual(item.kind,.definition,question)
            XCTAssertEqual(item.term?.title,"Estimated kidney filtration rate")
            XCTAssertTrue(item.citations.isEmpty)
            XCTAssertNil(item.input)
        }
        for question in ["What does my eGFR mean?","What should I do about my eGFR?", "What was my last eGFR?", "eGFR"] {
            XCTAssertNil(HealthTerm.definition(question))
        }
        let result = try await AskRecords.answer("What was my last eGFR?",index:index,person:person.id)
        XCTAssertEqual(result.kind,.readings)
        XCTAssertEqual(result.chart?.result?.id,row.id)
        XCTAssertNil(result.term)
    }
}

extension HealthTermTests {
    func testSimilarNamesHaveDistinctMeanings() throws {
        for (a,b) in [("CRP","hs-CRP"),("Magnesium","Magnesium, RBC"),("T3, free","total T3"),
                      ("T4, free","total T4"),("Apo B","Lp(a)"),("TC/HDL ratio","Non HDL"),
                      ("urea nitrogen","BUN/Creatinine ratio"),("FSH","LH"),("Serum folate","B12"),
                      ("Iron, serum","TSAT"),("Urine albumin","UACR"),("NRBC","RBC"),("TIBC","UIBC")] {
            XCTAssertNotEqual(try XCTUnwrap(HealthTerm.named(a)),try XCTUnwrap(HealthTerm.named(b)))
        }
        XCTAssertNil(HealthTerm.named("free T4 index"))
        XCTAssertNil(HealthTerm.named("amylase (fluid)"))
        var row = Record(.measurement,"Sodium",person:UUID(),reading:Reading(121,"mmol/L"))
        row.lab = LabInfo("UA, routine")
        XCTAssertNil(HealthTerm.forReading(row))
        row.lab = LabInfo("Blood during exercise")
        XCTAssertEqual(HealthTerm.forReading(row)?.title,"Sodium")
    }
}
