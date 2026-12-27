import XCTest
@testable import MendgroveCore

extension AskRecordsTests {
    func testOnlySameMethodAndRequestedPeriodAppearInChart() async throws {
        var one = reading("LDL",100,day:"2026-01-09")
        var two = reading("LDL",109,day:"2026-02-22")
        one.lab?.method = "Assay A"
        two.lab?.method = "Assay A"
        var other = reading("LDL",88,day:"2026-01-11")
        other.lab?.method = "Assay B"
        var older = reading("LDL",93,day:"2025-12-24")
        older.lab?.method = "Assay A"
        let index = make([one,other,two,older,reading("LDL",52,day:"2026-01-18",unit:"mmol/L")])
        let answer = try await lookup("What was my latest LDL this year?",index)
        let chart = try XCTUnwrap(answer.chart)
        XCTAssertEqual(chart.result?.id,two.id)
        XCTAssertEqual(chart.trend.points.map(\.id),[one.id,two.id])
        XCTAssertTrue(chart.source.contains("Assay A"))
        XCTAssertEqual(answer.citations.map(\.recordID),[two.id])
    }

    func testPageSummaryAndCollectionAreSeparateAndDontNeedGeneration() async throws {
        var file = doc(["Glucose, LDL and fasting status.","An unrelated result."],title:"Sample Panel")
        file.detail = "Lab report"
        var fasting = row(.labText,"Fasting")
        fasting.detail = "Yes"
        var linked = [reading("LDL",123),reading("Glucose",99),fasting,reading("Calcium",56),reading("Albumin",3),reading("Sodium",150)]
        linked[3].reading?.qualifier = "<"
        linked[4].reading?.high = nil
        for i in linked.indices {
            linked[i].sourceID = file.id
            linked[i].sourcePage = i == 5 ? 2:1
            linked[i].source = "North lab"
        }
        let index = make(linked+[file,reading("Another",244)])
        let answer = try await lookup("Summarize this page in plain English.",index,scope:AskScope(records:[file.id],page:1))
        let summary = try XCTUnwrap(answer.labSummary)
        XCTAssertEqual(summary.count,5)
        XCTAssertEqual(summary.outside,1)
        XCTAssertEqual(summary.inside,1)
        XCTAssertEqual(summary.text,1)
        XCTAssertEqual(summary.qualified,1)
        XCTAssertEqual(summary.missing,1)
        XCTAssertEqual(answer.kind,.report)
        XCTAssertEqual(answer.citations.first?.recordID,linked[0].id)
        XCTAssertEqual(Set(answer.citations.map(\.recordID)),Set(linked.prefix(5).map(\.id)))
        XCTAssertNil(answer.input)
        let all = try await lookup("Summarize my latest lab report",index)
        XCTAssertEqual(all.labSummary?.count,7)
        XCTAssertEqual(all.labSummary?.outside,3)
        XCTAssertNil(all.input)
    }

    func testSuggestionQuestionsPreferSavedRecords() async throws {
        var old = row(.medication,"Example 2")
        old.completed = today
        let med = row(.medication,"Example 1")
        let vaccine = row(.immunization,"First example")
        let family = row(.familyHistory,"Recorded relative")
        let index = make([med,old,vaccine,family])
        for (q,id) in [("Which medications are marked active?",med.id),("What vaccines are on file?",vaccine.id),("What does my family history include?",family.id),("List my inactive medications",old.id)] {
            let result = try await lookup(q,index)
            XCTAssertEqual(result.kind,.list,q)
            XCTAssertEqual(result.citations.map(\.recordID),[id],q)
        }
    }

    func testPersonalMeaningCannotBecomeAFreeFormModelRequest() async throws {
        let index = make([reading("eGFR",100),doc(["Your eGFR is a calculation."])])
        let reply = try await lookup("What does my eGFR mean?", index)
        XCTAssertEqual(reply.kind,.limited)
        XCTAssertNil(reply.input)
    }
}

extension AskRecordsTests {
    func testSelectedLabScopeIncludesEveryResultAndStaysOnCollection() async throws {
        let first = (1...30).map { reading("Test \($0)",Double($0),day:"2026-05-05") }
        let second = (1...30).map { reading("Test \($0)",Double($0+1),day:"2026-05-11") }
        let unrelated = reading("Test 1",245,day:"2026-05-19")
        let index = make(first+second+[unrelated])
        let labs = LabReportIndex(index:index)
        let a = try XCTUnwrap(labs.report(containing:first[0].id))
        let b = try XCTUnwrap(labs.report(containing:second[0].id))
        let scope = AskScope(report:a)
        let result = try await lookup("Summarize this lab report.",index,scope:scope)
        XCTAssertEqual(result.labSummary?.count,30)
        XCTAssertEqual(result.labSummary?.inside,30)
        XCTAssertEqual(result.reports,[a.id])
        XCTAssertEqual(result.facts.count,6)
        XCTAssertFalse(result.explanation.contains("flags first"))
        let comparison = try await lookup("What changed between these two lab reports?",index,scope:AskScope(report:a,comparison:b))
        XCTAssertEqual(comparison.reports,[b.id,a.id])
        XCTAssertTrue(comparison.title.contains("30 of 30"))
        XCTAssertFalse(comparison.citations.contains { $0.recordID == unrelated.id })
        do {
            _ = try await lookup("Summarize",index,scope:AskScope(records:scope.records))
            XCTFail("Arbitrary, oversized selections are not reports")
        } catch LibraryError.stale {}
        do {
            _ = try await lookup("Summarize",make(Array(first.dropLast())),scope:scope)
            XCTFail("A changed report must be reselected")
        } catch LibraryError.stale {}
    }
    func testFollowUpKeepsPanelAndAssayEvenForAnEarlierDate() async throws {
        var early = reading("LDL",90,day:"2025-06-01")
        var later = reading("LDL",95,day:"2026-05-05")
        early.lab?.method = "Example A"
        later.lab?.method = "Example A"
        var different = reading("LDL",120,day:"2026-04-20")
        different.lab?.method = "Example B"
        let index = make([early,different,later])
        let answer = try await lookup("What was my latest LDL?",index)
        let previous = try await lookup("And the one before?",index,previous:answer)
        XCTAssertEqual(previous.citations.map(\.recordID),[early.id])
        let change = try await lookup("How has it changed?",index,previous:answer)
        XCTAssertEqual(change.kind,.readings)
        XCTAssertEqual(change.facts.count,1)
        XCTAssertEqual(change.chart?.trend.points.map(\.id),[early.id,later.id])
        XCTAssertTrue(change.facts.first?.text.contains("+5") == true)
    }
    func testOldStructuredRecordsCannotStandInForCurrentOnes() async throws {
        var former = row(.medication,"Previous medicine",notes:"Medication list from a past visit.")
        former.completed = today
        var appointment = row(.appointment,"Past appointment")
        appointment.completed = today
        let index = make([former,appointment,doc(["Medication instructions. An appointment was requested."])])
        for q in ["What am I taking?","Which medications are marked active?","Do I have an upcoming appointment?","When is my next appointment?"] {
            let result = try await lookup(q,index)
            XCTAssertEqual(result.kind,.empty,q)
            XCTAssertTrue(result.title.hasPrefix("No "),q)
            XCTAssertTrue(result.citations.isEmpty)
            XCTAssertNil(result.input)
        }
        let task = row(.reminder,"Call for a visit",day:"2026-06-20")
        let request = try await lookup("When is my next appointment?",make([task]))
        XCTAssertTrue(request.citations.isEmpty)
    }
    func testAverageLabelAndCoverageComeFromTheSameCalculation() async throws {
        let rows = (6...15).map { reading("Sleep",7.5,day:String(format:"2026-06-%02d",$0),unit:"hr",source:"Garmin",lab:false) }
        let index = make(rows)
        let result = try await lookup("What was my average sleep in the past 14 days?",index)
        let fact = try XCTUnwrap(result.facts.first)
        let label = try XCTUnwrap(fact.statistic)
        XCTAssertTrue(fact.text.contains(label.value))
        XCTAssertTrue(label.detail.contains("10 of 14"),label.detail)
        XCTAssertEqual(fact.sourceCount,10)
        XCTAssertEqual(fact.sources.count,8)
    }
}

extension AskRecordsTests {
    func testMeasurementChartsUseLabContextAndResolveLegacyPins() async throws {
        let one = reading("Glucose",90,day:"2026-04-05")
        var urine = reading("Glucose",91,day:"2026-04-06")
        urine.lab = LabInfo("Urinalysis")
        var method = reading("Glucose",92,day:"2026-04-07")
        method.lab?.method = "Example method"
        var calculated = reading("Glucose",93,day:"2026-04-08")
        calculated.lab?.calculated = true
        let later = reading("Glucose",95,day:"2026-04-10")
        let old = try JSONDecoder().decode(MetricKey.self,from:Data(#"{"title":"glucose","unit":"mg/dL","source":"north lab"}"#.utf8))
        var profile = person
        profile.pins = [old]
        let all = [one,urine,method,calculated,later]
        let index = RecordsIndex(Library(people:[profile],records:all),person:profile)
        XCTAssertEqual(index.series.count,4)
        XCTAssertEqual(index.pins,[try XCTUnwrap(later.metric)])
        XCTAssertEqual(index.series.first?.rows.map(\.id),[later.id,one.id])
        XCTAssertEqual(index.series.first?.id,one.metric)
        let prior = try await lookup("What was my last glucose?",index)
        XCTAssertEqual(prior.chart?.key,index.pins.first)
        XCTAssertEqual(prior.chart?.trend.points.map(\.id),[one.id,later.id])
        let specific = try XCTUnwrap(method.metric)
        profile.pins = [specific]
        let library = Library(people:[profile],records:all)
        let loaded = try LibraryCodec.decode(LibraryCodec.encode(library))
        XCTAssertEqual(loaded.people.first?.pins,[specific])
        XCTAssertEqual(RecordsIndex(loaded,person:profile).series.first?.rows.map(\.id),[method.id])
    }
}

extension AskRecordsTests {
    func testUnrelatedMaterialNeverFillsInForAMissingVisitOrLab() async throws {
        let file = doc(["Bring a blood pressure log to the next appointment. Family history reviewed."],title:"Background")
        let index = make([file,row(.reminder,"Bring the folder",day:"2026-06-22")])
        for q in ["Summarize the most recent visit.","Summarize my last lab report.","Summarize my latest note.","Summarize my medications"] {
            let answer = try await lookup(q,index)
            XCTAssertEqual(answer.kind,.empty,q)
            XCTAssertTrue(answer.citations.isEmpty,q)
            XCTAssertNil(answer.input)
        }
        let mentions = try await lookup("What was my latest blood pressure?",index)
        XCTAssertEqual(mentions.title,"No matching reading saved")
        XCTAssertNil(mentions.input)
        XCTAssertNil(mentions.chart)
        XCTAssertTrue(mentions.facts.isEmpty)
        let planned = try await lookup("What’s on my calendar?",index)
        XCTAssertTrue(planned.facts.first?.text.contains("Task") == true)
    }
}
