import XCTest
@testable import MendgroveCore

/// Fictional values and labels. No external model, file, or patient library.
final class QuantityAnswerTests:XCTestCase {
    let person = UUID()
    let dates = (1...24).map { Day.date(String(format:"2025-04-%02d",$0))! }

    func point(_ title:String, _ value:Double, _ unit:String = "mg/dL", _ day:Int = 1,
               source:String = "Test Lab", low:Double? = nil, high:Double? = nil,
               qualifier:String = "", panel:String? = nil) -> Record {
        var row = Record(.measurement,title,person:person,date:dates[day-1],source:source,
                         reading:Reading(value,unit,low:low,high:high,qualifier:qualifier))
        if let panel { row.lab = LabInfo(panel) }
        return row
    }

    func labText(_ title:String,_ result:String,_ day:Int = 1,_ reference:String? = nil) -> Record {
        var row = Record(.labText,title,person:person,date:dates[day-1],detail:result,source:"Test Lab")
        row.lab = LabInfo("Tests",referenceText:reference)
        return row
    }

    func ask(_ q:String,_ rows:[Record],limit:Int = 8,file:StaticString = #filePath,line:UInt = #line) throws -> [AnswerFact] {
        let result = try XCTUnwrap(QuantityAnswer.facts(q,in:rows,person:person,limit:limit),
                                   "Unrecognized question \(q)",file:file,line:line)
        XCTAssertLessThanOrEqual(result.count,max(0,limit),file:file,line:line)
        for fact in result {
            XCTAssertFalse(fact.text.isEmpty,file:file,line:line)
            XCTAssertTrue((1...8).contains(fact.sources.count),file:file,line:line)
            XCTAssertTrue(fact.sources.allSatisfy { $0.page == nil && !$0.excerpt.isEmpty },file:file,line:line)
        }
        return result
    }
    func ids(_ facts:[AnswerFact]) -> Set<UUID> { Set(facts.flatMap { $0.sources.map(\.recordID) }) }
    func words(_ facts:[AnswerFact]) -> String { facts.map(\.text).joined(separator:"\n") }

    func testLastLDLIsExactAndPrivate() throws {
        var ldl = point("LDL cholesterol",95,"mg/dL",3,high:100,panel:"Lipids")
        ldl.sourceID = UUID()
        ldl.sourcePage = 5
        ldl.notes = "Private text from attachment"
        let first = point("LDL cholesterol",110,"mg/dL",1)
        var other = point("LDL",152,"mg/dL",5)
        other.personID = UUID()
        var deleted = point("LDL",164,"mg/dL",6)
        deleted.deleted = .now
        var ai = point("LDL",127,"mg/dL",7)
        ai.tags = ["Imported","AI draft"]
        let values = [ldl,first,other,deleted,ai,point("VLDL",24,"mg/dL",9),point("LDL/HDL ratio",4,"",10),
                      Record(.medication,"LDL",person:person,date:dates[10],reading:Reading(220,"mg/dL"))]
        for question in ["What was my last LDL?","Latest LDL-C","What is my low-density lipoprotein cholesterol?",
                         "Show me my bad cholesterol","Chart my LDL"] {
            let answer = try ask(question,values)
            XCTAssertEqual(ids(answer),[ldl.id],question)
            XCTAssertEqual(answer.first?.metric,ldl.metric)
            let body = words(answer)
            XCTAssertTrue(body.contains("95 mg/dL") && body.contains("2025-04-03") && body.contains("≤ 100"),body)
            XCTAssertFalse(String(describing:answer).contains("Private text"))
        }
        XCTAssertTrue(try ask("What was my latest LDL?",[other,deleted,ai]).isEmpty)
    }

    func testCholesterolComponentsStayDistinctAndNoTotalIsInvented() throws {
        let ldl = point("LDL Cholesterol (Calc)",96), hdl = point("HDL",61)
        let non = point("Non-HDL cholesterol",122), tg = point("Triglycerides",135)
        let rows = [ldl,hdl,non,tg,point("LDL/HDL Ratio",2),point("BMI",20)]
        XCTAssertEqual(ids(try ask("What were my cholesterol levels?",rows)),[ldl.id,hdl.id,non.id])
        XCTAssertEqual(ids(try ask("Show my lipid panel",rows)),[ldl.id,hdl.id,non.id,tg.id])
        XCTAssertEqual(ids(try ask("What were my LDL and HDL?",rows)),[ldl.id,hdl.id])
        XCTAssertEqual(ids(try ask("High density lipoprotein",rows)),[hdl.id])
        XCTAssertEqual(ids(try ask("Non HDL",rows)),[non.id])
        XCTAssertTrue(try ask("What was my total cholesterol?",rows).isEmpty)
    }

    func testSleepAverageAndDeviceScopeExcludeStagesAndWorkouts() throws {
        let garmin = (1...7).map { point("Sleep",Double($0+3),"hr",$0,source:"Garmin Connect") }
        var apple = point("Sleep · daily total",7.5,"h",6,source:"Apple Watch")
        apple.tags = ["Apple Health"]
        let rows = garmin + [apple,point("Deep sleep",71,"min",6),point("Sleep score",80,"points",7),
                             point("Awake during sleep",32,"min",7),point("Workout duration",82,"min",6)]
        let result = try ask("What was my average sleep in the past 7 days?",rows)
        XCTAssertEqual(result.count,2)
        let mean = try XCTUnwrap(result.first { $0.metric == garmin.first?.metric })
        XCTAssertTrue(mean.text.contains("7 hr") && mean.text.contains("7 readings"),mean.text)
        XCTAssertTrue(mean.text.contains("2025-04-01") && mean.text.contains("2025-04-07"))
        XCTAssertEqual(ids([mean]),Set(garmin.map(\.id)))
        XCTAssertEqual(ids(try ask("Average sleep according to Apple Health",rows)),[apple.id])
        XCTAssertEqual(ids(try ask("Average Garmin sleep",rows)),Set(garmin.map(\.id)))
        XCTAssertTrue(try ask("What are my WHOOP sleep scores?",rows).isEmpty)
        XCTAssertEqual(ids(try ask("Sleep stages",rows)),[rows[8].id,rows[10].id])
    }

    func testReadableDurationsAndPartialDailyCoverage() throws {
        let rows = (1...6).map { point("Sleep",$0 == 2 ? 7.7:7,"hr",$0,source:"Garmin Connect") }
        let text = words(try ask("What was my average sleep in the past 7 days?",rows))
        XCTAssertTrue(text.contains("7 hr 7 min"),text)
        XCTAssertTrue(text.contains("6 of 7 days"),text)
        XCTAssertFalse(text.contains("7.1166"))
        let change = words(try ask("How has sleep changed?",[rows[0],rows[1]]))
        XCTAssertTrue(change.contains("+42 min"),change)
        let mean = words(try ask("What is my average glucose?",[point("Glucose",91),point("Glucose",92),point("Glucose",91)]))
        XCTAssertTrue(mean.contains("about 91.333"),mean)
        let steps = (1...4).map { point("Steps",200,"steps",$0) }
        let partial = try XCTUnwrap(QuantityAnswer.facts("Total steps",in:steps,person:person,periodDays:5))
        XCTAssertTrue(words(partial).contains("Gaps"))
    }

    func testGlucoseExcludesA1CAndUrineEvenWhenPrintedNamesOverlap() throws {
        let sugar = point("Blood glucose",103), fasting = point("Fasting glucose",94)
        let a1c = point("Hemoglobin A1c",5.4,"%",2), estimated = point("Estimated average glucose",109,"mg/dL",2)
        let urine = point("Glucose",0,"mg/dL",4,panel:"Urinalysis"), hb = point("Hemoglobin",13.4,"g/dL",3)
        let rows = [sugar,fasting,a1c,estimated,urine,hb]
        XCTAssertEqual(ids(try ask("Show my blood sugar",rows)),[sugar.id,fasting.id])
        XCTAssertEqual(ids(try ask("What was my fasting blood glucose?",rows)),[fasting.id])
        XCTAssertEqual(ids(try ask("Urine glucose",rows)),[urine.id])
        XCTAssertEqual(ids(try ask("My A1C",rows)),[a1c.id])
        XCTAssertEqual(ids(try ask("Last HbA1c",rows)),[a1c.id])
        XCTAssertEqual(ids(try ask("What was my hemoglobin?",rows)),[hb.id])
        XCTAssertEqual(ids(try ask("My eAG",rows)),[estimated.id])
        XCTAssertTrue(try ask("Show my blood sugar",[a1c,estimated,urine,hb]).isEmpty)
    }

    func testRestingHeartRateChangeDatesAndPriorComparison() throws {
        let resting = [point("Resting heart rate",72,"bpm",1),point("Resting heart rate",65,"bpm",5),
                       point("Resting heart rate",68,"bpm",10)]
        let rows = [resting[2],resting[0],point("Workout average heart rate",130,"bpm",12),
                    point("Heart rate",76,"bpm",12),point("Heart rate variability",50,"ms",3),resting[1]]
        let trend = try ask("How has my resting heart rate changed?",rows)
        XCTAssertEqual(ids(trend),Set(resting.map(\.id)))
        let text = words(trend)
        XCTAssertTrue(text.contains("-4 bpm") && text.contains("3 readings"),text)
        XCTAssertTrue(text.contains("2025-04-01") && text.contains("2025-04-10"),text)
        let compare = try ask("Compare my latest RHR with the previous reading",rows)
        XCTAssertEqual(ids(compare),[resting[1].id,resting[2].id])
        XCTAssertTrue(words(compare).contains("+3 bpm"),words(compare))
        XCTAssertEqual(ids(try ask("Last heart rate",rows)),[rows[3].id])
        XCTAssertEqual(ids(try ask("My HRV",rows)),[rows[4].id])
    }
}
