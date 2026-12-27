import XCTest
@testable import MendgroveCore

extension QuantityAnswerTests {
    func testUnnamedLinkedResultsKeepTheirChartKeyEvenWithDocumentMetadata() throws {
        let document = Record(.document,"Synthetic document",person:person,date:dates[0],
                              detail:"Lab report",source:"Lab on cover")
        var earlier = point("LDL",80,"mg/dL",2,source:"",panel:"Lipids")
        var latest = point("LDL",110,"mg/dL",3,source:"",panel:"Lipids")
        earlier.sourceID = UUID()
        latest.sourceID = document.id
        let answer = try XCTUnwrap(QuantityAnswer.lookup("What was my last LDL?",in:[document,earlier,latest],
                                                       person:person,limit:8,periodDays:nil,plot:true))
        XCTAssertEqual(answer.facts.first?.metric,latest.metric)
        XCTAssertEqual(answer.chart?.key,latest.metric)
        XCTAssertEqual(answer.chart?.trend.points.map(\.id),[latest.id])
        XCTAssertFalse(words(answer.facts).contains(document.id.uuidString))
        XCTAssertFalse(words(answer.facts).contains(try XCTUnwrap(earlier.sourceID).uuidString))
    }

    func testFlagsUseEachReportedLimitAndNeverClassifyQualifiedOrTextResults() throws {
        var upper = point("LDL",100,high:100,panel:"Lipids")
        upper.reading?.upperExclusive = true
        var lower = point("Potassium",3.5,"mmol/L",2,low:3.5,high:5,panel:"Metabolic panel")
        lower.reading?.lowerExclusive = true
        let qualified = point("Glucose",123,"mg/dL",3,high:100,qualifier:"<",panel:"Chemistry")
        let normal = point("ALT",28,"U/L",2,high:28,panel:"Liver")
        let unreferenced = point("Ferritin",92,"ng/mL",4,panel:"Iron")
        let text = labText("Screen","Positive",5,"Negative")
        let rows = [upper,lower,qualified,normal,unreferenced,text]
        let flags = try ask("Which results were outside the reported range?",rows)
        XCTAssertEqual(ids(flags),[upper.id,lower.id])
        let body = words(flags)
        XCTAssertTrue(body.contains("Above") && body.contains("< 100 mg/dL"),body)
        XCTAssertTrue(body.contains("Below") && body.contains(">3.5 to ≤5 mmol/L"),body)
        XCTAssertEqual(ids(try ask("Any flags for my labs?",rows)),[upper.id,lower.id])
        XCTAssertEqual(ids(try ask("Which of my labs were high?",rows)),[upper.id])
        XCTAssertEqual(ids(try ask("Which tests were low?",rows)),[lower.id])
        let latest = try ask("What was my last glucose reference range?",rows)
        XCTAssertTrue(words(latest).contains("<123 mg/dL"))
        XCTAssertTrue(words(latest).contains("≤ 100 mg/dL"))
        XCTAssertFalse(words(latest).contains("Above"))
        XCTAssertTrue(try ask("Any lab flags?",[qualified,text,unreferenced]).isEmpty)
        let inside = try ask("Which results were out of range?",[normal,qualified,text])
        XCTAssertEqual(ids(inside),[normal.id])
        XCTAssertTrue(words(inside).contains("2 other results"),words(inside))
    }

    func testRecentLabScopeUsesOnlyTheLatestCollectionDayIncludingWhenNoFlags() throws {
        let old = point("LDL",120,"mg/dL",1,high:100,panel:"Lipids")
        let now = point("LDL",86,"mg/dL",5,high:100,panel:"Lipids")
        let text = labText("Fasting status","Yes",5,"Not established")
        var fhir = point("Sodium",139,"mmol/L",5)
        fhir.tags = ["FHIR"]
        var watch = point("Heart rate",70,"bpm",6,high:60,panel:"Manual label")
        watch.tags = ["Imported","Apple Health"]
        var doc = Record(.document,"Synthetic report",person:person,date:dates[6],detail:"Lab report",source:"North")
        var linked = point("Albumin",42,"g/L",5,source:"")
        linked.sourceID = doc.id
        let rows = [doc,old,now,text,fhir,watch,linked]
        let recent = try ask("What were my latest lab results?", rows)
        XCTAssertEqual(ids(recent),[now.id,text.id,fhir.id,linked.id])
        XCTAssertTrue(words(recent).contains("North"))
        let flags = try ask("Which of my latest lab results were outside range?",rows)
        XCTAssertEqual(ids(flags),[now.id])
        XCTAssertFalse(words(flags).contains("120"))
        XCTAssertEqual(ids(try ask("Any lab flags?",rows)),[old.id])
        doc.personID = UUID()
        XCTAssertTrue(try ask("My recent labs",[doc,linked]).isEmpty)
    }

    func testLabTextPreservesNegationReferenceAndPrintedTitleLookups() throws {
        var screen = labText("Cobalt screen","Not detected",3,"Negative")
        screen.lab?.printedName = "Cobalt assay"
        screen.lab?.method = "Test method"
        let fasting = labText("Fasting status","No",3)
        let extra = point("Cobalt screen follow-up",5)
        let rows = [screen,fasting,extra]
        for q in ["What was my latest cobalt screen result?","My cobalt assay"] {
            let answer = try ask(q,rows)
            XCTAssertEqual(ids(answer),[screen.id])
            XCTAssertNil(answer.first?.metric)
            let text = words(answer)
            XCTAssertTrue(text.contains("Not detected") && text.contains("Test method") && text.contains("Negative"),text)
        }
        XCTAssertEqual(ids(try ask("Was I fasting?",rows)),[fasting.id])
        XCTAssertEqual(ids(try ask("Show my qualitative lab results",rows)),[screen.id,fasting.id])
    }

    func testNoSubstitutionAcrossDifferentialUnitsOrPanels() throws {
        let percent = point("Neutrophils",40,"%",3,panel:"CBC with differential")
        let count = point("Neutrophils",2.4,"K/uL",2,panel:"CBC with differential")
        let abs = point("Neutrophils (absolute)",2.3,"K/uL",4,panel:"CBC with differential")
        let other = point("WBC",140,"/HPF",5,panel:"Urinalysis")
        let wbc = point("White blood cell count",7,"K/uL",1,panel:"CBC")
        let rows = [percent,count,abs,other,wbc]
        XCTAssertEqual(ids(try ask("Neutrophils %",rows)),[percent.id])
        XCTAssertEqual(ids(try ask("Absolute neutrophil count",rows)),[abs.id])
        XCTAssertEqual(ids(try ask("My latest WBC",rows)),[wbc.id])
        XCTAssertEqual(ids(try ask("Show all CBC results",rows)),[percent.id,count.id,abs.id,wbc.id])
        XCTAssertEqual(ids(try ask("My urinalysis",rows)),[other.id])
    }

    func testPressureComponentsAreDatedSeparatelyAndNeverJoinedAcrossDays() throws {
        let upper = point("Systolic blood pressure",112,"mmHg",5,source:"Cuff")
        let lower = point("Diastolic blood pressure",71,"mmHg",4,source:"Cuff")
        let older = point("Systolic blood pressure",114,"mmHg",4,source:"Cuff")
        let values = [upper,lower,older,point("Heart rate",71,"bpm",5,source:"Cuff")]
        let latest = try ask("What was my last BP?",values)
        XCTAssertEqual(ids(latest),[upper.id,lower.id])
        XCTAssertTrue(words(latest).contains("2025-04-05") && words(latest).contains("2025-04-04"))
        XCTAssertFalse(words(latest).contains("112/71"))
        let average = try ask("What was my average blood pressure?",values)
        XCTAssertEqual(average.count,2)
        XCTAssertTrue(words(average).contains("113 mmHg") && words(average).contains("71 mmHg"))
        XCTAssertEqual(ids(try ask("Show my systolic BP",values)),[upper.id])
    }

    func testCountOfOutsideResultsDistinguishesUnassessableAndMissing() throws {
        let inside = point("LDL",87,"mg/dL",5,high:100,panel:"Lipid panel")
        let outside = point("LDL",105,"mg/dL",4,high:100,panel:"Lipid panel")
        let qualified = point("LDL",105,"mg/dL",3,high:100,qualifier:"<",panel:"Lipid panel")
        let result = try ask("How many lab results were outside the reported range?",[inside,qualified,outside])
        XCTAssertEqual(result.count,1)
        XCTAssertTrue(words(result).contains("1 of 2 numeric results"),words(result))
        XCTAssertTrue(words(result).contains("1 other result"),words(result))
        XCTAssertEqual(ids(result),[inside.id,outside.id])
    }

    func testRecentTestsCanUseCustomTitlesWithoutLosingSigns() throws {
        let plus = labText("Marker+","Detected",4)
        let minus = labText("Marker-","Not detected",4)
        let other = labText("Cobalt test","Negative",3)
        let rows = [other,plus,minus]
        XCTAssertEqual(ids(try ask("My latest Marker+",rows)),[plus.id])
        XCTAssertEqual(ids(try ask("My latest Marker-",rows)),[minus.id])
        XCTAssertEqual(ids(try ask("Cobalt test",rows)),[other.id])
        XCTAssertEqual(ids(try ask("What were my recent test results?",rows)),[plus.id,minus.id])
    }

    func testOutOfReportedRangeAndNamedUncommonTestsAreNeverCrossed() throws {
        let single = point("Cobalt",2,"µg/L",3,high:1,panel:"Screen")
        let unrelated = point("LDL",112,"mg/dL",2,high:100,panel:"Lipid panel")
        let rows = [single,unrelated]
        for q in ["Which results were out of the reported range?", "Any results outside their reference ranges?",
                  "Did anything fall outside the provided limits?", "Were any labs outside normal limits?"] {
            XCTAssertEqual(ids(try ask(q,rows)),[single.id,unrelated.id],q)
        }
        XCTAssertEqual(ids(try ask("Which cobalt results were above range?",rows)),[single.id])
        XCTAssertNil(try QuantityAnswer.facts("Which cobalt results were above range?",in:[unrelated],person:person))
        XCTAssertEqual(ids(try ask("Latest cobalt lab result",rows)),[single.id])
    }
}
