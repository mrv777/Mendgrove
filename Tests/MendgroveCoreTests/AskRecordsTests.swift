import XCTest
@testable import MendgroveCore

final class AskRecordsTests: XCTestCase {
    let person = Person("Harper Example")
    let other = Person("Sam Example")
    let today = Day.date("2026-06-15")!
    func date(_ key:String) -> Date { Day.date(key)! }
    func row(_ kind:Kind, _ name:String, day:String = "2026-05-11", notes:String? = nil) -> Record {
        Record(kind,name,person:person.id,date:date(day),notes:notes)
    }
    func reading(_ title:String, _ value:Double, day:String = "2026-05-11", unit:String = "mg/dL", source:String = "North lab", lab:Bool = true) -> Record {
        var item = row(.measurement,title,day:day)
        item.reading = Reading(value,unit,high:110)
        item.source = source
        if lab { item.lab = LabInfo("Panel") }
        return item
    }
    func doc(_ pages:[String],title:String = "Visit letter") -> Record {
        var record = row(.document,title)
        record.document = Document(filename:"report.pdf",data:Data("Not a PDF".utf8),pageCount:pages.count,pages:pages)
        return record
    }
    func make(_ records:[Record]) -> RecordsIndex {
        RecordsIndex(Library(people:[person,other],records:records),person:person)
    }
    func lookup(_ text:String, _ index:RecordsIndex, scope:AskScope = AskScope(), previous:RecordAnswer? = nil) async throws -> RecordAnswer {
        let result = try await AskRecords.answer(text,index:index,person:person.id,scope:scope,previous:previous,now:today)
        XCTAssertTrue(result.isCurrent(index,person:person.id))
        return result
    }

    func testPracticalVisitQuestionsReachTheCorrectOriginalPage() async throws {
        let file = doc(["Before your appointment, please bring your walking log.",
                        "This page lists our opening hours."])
        let question = row(.note,"Questions",day:"2026-06-14",notes:"I asked what to bring to the appointment.")
        let input = make([question,file])
        for text in ["What did they ask me to bring to the appointment?", "What was I told to bring?"] {
            let answer = try await lookup(text,input)
            XCTAssertEqual(answer.kind,.excerpts,text)
            XCTAssertEqual(answer.excerpts.first?.recordID,file.id,text)
            XCTAssertEqual(answer.excerpts.first?.page,1,text)
            XCTAssertEqual(answer.input?.excerpts.first?.page,1,text)
        }
        let selected = try await lookup("What did they ask me to bring?",input,scope:AskScope(records:[file.id],page:2))
        XCTAssertTrue(selected.excerpts.isEmpty)
        XCTAssertNil(selected.input)
    }

    func testLatestFollowUpAndExactReferencesAreFromOneProfileAndUnit() async throws {
        let a = reading("LDL cholesterol",90,day:"2025-09-08")
        let b = reading("LDL cholesterol",101,day:"2026-01-18")
        let c = reading("LDL cholesterol",85,day:"2026-04-21")
        var otherChild = reading("LDL cholesterol",167)
        otherChild.personID = other.id
        var deleted = reading("LDL cholesterol",143)
        deleted.deleted = today
        let alt = reading("LDL cholesterol",2.5,day:"2026-04-11",unit:"mmol/L")
        let index = make([a,b,c,otherChild,deleted,alt])
        let latest = try await lookup("What was my last LDL?",index)
        XCTAssertEqual(latest.kind,.readings)
        XCTAssertEqual(latest.citations.map(\.recordID),[c.id])
        XCTAssertNil(latest.input)
        let prior = try await lookup("And the one before that?",index,previous:latest)
        XCTAssertEqual(prior.citations.map(\.recordID),[b.id])
        let older = try await lookup("And the one before?",index,previous:prior)
        XCTAssertEqual(older.citations.map(\.recordID),[a.id])
        let earlier = try await lookup("What about last year?",index,previous:latest)
        XCTAssertEqual(earlier.citations.map(\.recordID),[a.id])
        let explain = try await lookup("Where did you find that?",index,previous:latest)
        XCTAssertEqual(explain.citations,latest.citations)
        XCTAssertNil(explain.input)
        XCTAssertFalse(latest.isCurrent(index,person:other.id))
        XCTAssertFalse(latest.isCurrent(make([a,b,c,alt]),person:person.id))
    }

    func testPageBoundaryCannotDriftBetweenTurns() async throws {
        var file = doc(["Visit instructions. Bring a blue paper notebook to the office.","Discuss the bicycle at the follow-up."])
        file.notes = "Shared reference to a bicycle."
        var value = reading("LDL cholesterol",94)
        value.sourceID = file.id
        value.sourcePage = 2
        let second = doc(["Her bicycle is a commuter model."])
        let index = make([file,value,second])
        let scope = AskScope(records:[file.id],page:1)
        let summary = try await lookup("Summarize this page",index,scope:scope)
        XCTAssertEqual(summary.scope,scope)
        XCTAssertTrue(summary.citations.contains(where:{$0.excerpt.contains("blue paper notebook")}))
        XCTAssertTrue(summary.citations.allSatisfy{$0.page == 1 && $0.recordID == file.id})
        let none = try await lookup("bicycle",index,scope:scope,previous:summary)
        XCTAssertTrue(none.citations.isEmpty)
        let lab = try await lookup("What was my LDL?",index,scope:scope)
        XCTAssertTrue(lab.citations.isEmpty)
        let found = try await lookup("What was my LDL?",index,scope:AskScope(records:[file.id]))
        XCTAssertEqual(found.citations.map(\.recordID),[value.id])
    }

    func testDocumentSearchReturnsRealPageAndOmitsGeneratedNotes() async throws {
        let important = doc(["Background only", "Visit plan. Bring a printed route map to the clinic on Friday."])
        var fake = row(.note,"Claim",notes:"Bring a printed route map. Wrong instruction.")
        fake.tags = ["AI draft"]
        var removed = row(.note,"Claim",notes:"Bring a route map.")
        removed.deleted = today
        let index = make([important,fake,removed])
        let result = try await lookup("What did the visit plan say about a route map?",index)
        let source = try XCTUnwrap(result.input?.excerpts.first)
        XCTAssertEqual(source.page,2)
        XCTAssertTrue(result.citations.allSatisfy { $0.recordID == important.id })
        XCTAssertTrue(source.excerpt.contains("printed route map"))
        let missing = try await lookup("Aeronautical zippers",index)
        XCTAssertEqual(missing.kind,.empty)
        XCTAssertNil(missing.input)
        do {
            _ = try await lookup("map",index,scope:AskScope(records:[UUID()]))
            XCTFail("Unknown explicit source must not widen scope")
        } catch LibraryError.stale {}
    }

    func testComparisonSetsAsideDifferentUnitsMethodsAndQualifiers() async throws {
        let earlier = "2026-03-14"
        let a = reading("LDL cholesterol",89,day:earlier)
        let b = reading("LDL cholesterol",104)
        var old = reading("Glucose",4.2,day:earlier,unit:"mmol/L")
        old.lab?.calculated = true
        var new = reading("A1c",6,unit:"%")
        new.reading?.qualifier = "<"
        let index = make([a,b,old,new,reading("Glucose",77),reading("A1c",5,day:earlier,unit:"%"),reading("Albumin",45)])
        let answer = try await lookup("What changed between my last two lab reports?",index)
        XCTAssertEqual(answer.kind,.report)
        XCTAssertEqual(answer.reports.count,2)
        XCTAssertEqual(answer.facts.count,1,answer.facts.map(\.text).description)
        XCTAssertEqual(answer.citations.map(\.recordID),[a.id,b.id])
        XCTAssertTrue(answer.explanation.contains("2 pairs"))
        XCTAssertTrue(answer.facts.first?.text.contains("89 mg/dL") == true)
    }

    func testTimeFilterPrecedesWatchCalculationsAndDoesNotFillMissingDays() async throws {
        let index = make([reading("Steps",8000,day:"2026-06-10",unit:"steps",source:"Garmin Connect",lab:false),
                          reading("Steps",6000,day:"2026-06-13",unit:"steps",source:"Garmin Connect",lab:false),
                          reading("Steps",1000,day:"2026-06-08",unit:"steps",source:"Garmin Connect",lab:false)])
        let result = try await lookup("What was my average steps over the last 7 days?",index)
        let fact = try XCTUnwrap(result.facts.first)
        XCTAssertTrue(fact.text.replacingOccurrences(of:",",with:"").contains("7000"),fact.text)
        XCTAssertEqual(fact.sources.count,2)
        XCTAssertNotNil(result.period)
        let noRecent = try await lookup("What were my steps yesterday?",index)
        XCTAssertTrue(noRecent.citations.isEmpty)
        XCTAssertEqual(noRecent.kind,.empty)
    }

    func testOnlyDatedVisitsServeAsAnchor() async throws {
        let first = row(.visit,"Annual visit",day:"2026-03-30")
        let future = row(.appointment,"Next checkup",day:"2026-07-01")
        let appointment = row(.appointment,"Planned only",day:"2026-04-02")
        let later = row(.immunization,"Annual vaccine",day:"2026-04-01")
        let earlier = row(.note,"Older letter",day:"2026-03-29")
        let result = try await lookup("What changed since my last visit?",make([first,future,appointment,later,earlier]))
        XCTAssertEqual(result.kind,.changes)
        XCTAssertEqual(result.citations.map(\.recordID),[first.id,later.id])
        let none = try await lookup("What changed since my last visit?",make([appointment,later]))
        XCTAssertTrue(none.citations.isEmpty)
        XCTAssertTrue(none.title.contains("No past visit"))
    }

    func testListsAndActionBoundaries() async throws {
        var historical = row(.medication,"Historical entry")
        historical.completed = today
        let current = row(.medication,"Current entry")
        let future = row(.appointment,"Next visit",day:"2026-06-30")
        let later = row(.appointment,"Later visit",day:"2026-08-03")
        let index = make([historical,current,future,later])
        let medication = try await lookup("List my active medications",index)
        XCTAssertEqual(medication.citations.map(\.recordID),[current.id])
        let next = try await lookup("When is my next appointment?",index)
        XCTAssertEqual(next.citations.map(\.recordID),[future.id])
        for question in ["Should I double it?", "Do I have diabetes?", "Should I change my medication?", "What caused my pain?"] {
            let answer = try await lookup(question,index,previous:medication)
            XCTAssertEqual(answer.kind,.limited,question)
            XCTAssertNil(answer.input)
        }
    }

    func testNextAppointmentAndTaskSkipElapsedTimesWithoutClosingOpenItems() async throws {
        let now = Day.time(17*60,on:today)
        var past = row(.appointment,"Morning check",day:"2026-06-15")
        past.date = Day.time(9*60,on:today)
        let future = row(.appointment,"Next check",day:"2026-06-16")
        let old = row(.reminder,"Old reminder",day:"2026-05-02")
        let next = row(.reminder,"Follow-up reminder",day:"2026-06-17")
        let previous = row(.visit,"Previous visit",day:"2026-06-13")
        let index = make([past,future,old,next,previous])
        func ask(_ text:String) async throws -> RecordAnswer {
            try await AskRecords.answer(text,index:index,person:person.id,now:now)
        }
        for question in ["When is my next appointment?", "Show all upcoming appointments",
                         "When is my next visit?", "Do I have any upcoming visits?",
                         "When is my next appointment after June 1, 2026?"] {
            let response = try await ask(question)
            XCTAssertEqual(response.citations.map(\.recordID),[future.id],question)
        }
        let upcoming = try await ask("When is my next reminder?")
        XCTAssertEqual(upcoming.citations.map(\.recordID),[next.id])
        let task = try await ask("What is my next task?")
        XCTAssertEqual(task.citations.map(\.recordID),[next.id])
        let history = try await ask("When was my last visit?")
        XCTAssertEqual(history.citations.map(\.recordID),[previous.id])
        let open = try await ask("List my open reminders")
        XCTAssertEqual(Set(open.citations.map(\.recordID)),[old.id,next.id])
        let calendar = try await ask("Show all appointments today")
        XCTAssertEqual(calendar.citations.map(\.recordID),[past.id])
        var dayOnly = past
        dayOnly.dateOnly = true
        let dayMatch = try await AskRecords.answer("When is my next appointment?",index:make([dayOnly,future]),
                                                    person:person.id,now:now)
        XCTAssertEqual(dayMatch.citations.map(\.recordID),[past.id])
    }

    func testVisitQuestionSkipsDraftVisitsAndMeasurementsAtBothEnds() async throws {
        let visit = row(.visit,"Consultation",day:"2026-06-08")
        let before = reading("LDL",86,day:"2026-06-01")
        let recent = reading("LDL",91,day:"2026-06-10")
        var earlierDraft = reading("LDL",901,day:"2026-06-07")
        var latestDraft = reading("LDL",902,day:"2026-06-14")
        var draftVisit = row(.visit,"Draft appointment",day:"2026-06-13")
        earlierDraft.tags = ["AI-generated draft"]
        latestDraft.tags = ["AI draft"]
        draftVisit.tags = ["Assistant draft"]
        let index = make([draftVisit,earlierDraft,latestDraft,visit,before,recent])
        let answer = try await lookup("What changed since my last visit?",index)
        XCTAssertEqual(answer.kind,.changes)
        XCTAssertEqual(Set(answer.citations.map(\.recordID)),[visit.id,before.id,recent.id])
        XCTAssertEqual(answer.citations.first?.recordID,visit.id)
    }

    func testFutureDaysCannotFillAGapInRetrospectiveTotalsOrInflateAverageCoverage() async throws {
        let values = ["2026-06-14","2026-06-15","2026-06-16"].map {
            reading("Steps",100,day:$0,unit:"steps",source:"Garmin",lab:false)
        }
        let input = make(values)
        let total = try await lookup("Total steps since June 13, 2026",input)
        XCTAssertEqual(total.kind,.readings)
        XCTAssertFalse(total.facts.map(\.text).joined().contains("300 steps"))
        XCTAssertEqual(total.selectedCount,2)
        let mean = try await lookup("What was my average steps since June 13, 2026?",input)
        let detail = try XCTUnwrap(mean.facts.first?.statistic?.detail)
        XCTAssertTrue(detail.contains("2 of 3"),detail)
        XCTAssertEqual(mean.chart?.trend.points.map(\.id),[values[0].id,values[1].id])
        XCTAssertFalse(mean.citations.contains { $0.recordID == values[2].id })
    }

    func testLabCollectionDateCanPrecedeTheLinkedPDFWithoutIncludingItsText() async throws {
        var file = doc(["EXCLUDED page text"],title:"EXCLUDED title")
        file.detail = "Lab report"
        file.notes = "EXCLUDED notes"
        file.source = "EXCLUDED origin"
        file.date = date("2026-06-06")
        var lab = reading("LDL",180,day:"2026-06-01",source:"",lab:false)
        lab.sourceID = file.id
        lab.sourcePage = 1
        var sibling = reading("HDL",135,day:"2026-06-02",lab:false)
        sibling.sourceID = file.id
        let index = make([file,lab,sibling])
        let query = "Which of my labs were high on June 1, 2026?"
        for scope in [AskScope(),AskScope(records:[lab.id]),AskScope(records:[file.id],page:1)] {
            let answer = try await lookup(query,index,scope:scope)
            XCTAssertEqual(answer.kind,.readings)
            XCTAssertEqual(answer.selectedCount,1)
            XCTAssertEqual(answer.citations.map(\.recordID),[lab.id])
            XCTAssertNil(answer.input)
            let visible = answer.facts.map(\.text) + answer.citations.map(\.excerpt) +
                          [answer.explanation,answer.title,answer.chart?.source ?? ""]
            XCTAssertFalse(visible.joined().contains("EXCLUDED"))
        }
        let byTitle = try await lookup("Which of my labs were high?",index,scope:AskScope(records:[lab.id]))
        XCTAssertEqual(byTitle.citations.map(\.recordID),[lab.id])
        var draft = file, trash = file, foreign = file
        draft.tags = ["AI draft"]
        trash.deleted = today
        foreign.personID = other.id
        for hidden in [draft,trash,foreign] {
            let result = try await lookup(query,make([lab,hidden]))
            XCTAssertNotEqual(result.kind,.readings)
        }
    }

    func testNextVaccineRequiresAScheduledItemAndNeverInfersADueDate() async throws {
        let past = row(.immunization,"Flu vaccine",day:"2026-05-01")
        let unrelated = row(.appointment,"Dental check",day:"2026-06-16")
        var completed = row(.reminder,"Flu shot",day:"2026-06-17")
        completed.completed = today
        let next = row(.appointment,"Flu vaccination",day:"2026-06-25")
        let another = row(.appointment,"Example vaccine",day:"2026-06-20")
        let prior = make([past,unrelated,completed])
        for q in ["When is my next vaccine?", "When is my next flu shot?", "When is my vaccine due?"] {
            let answer = try await lookup(q,prior)
            XCTAssertTrue(answer.citations.isEmpty,q)
            XCTAssertEqual(answer.kind,.empty,q)
            XCTAssertNil(answer.input)
        }
        let all = make([past,unrelated,completed,next,another])
        let upcoming = try await lookup("When is my next flu shot?",all)
        XCTAssertEqual(upcoming.citations.map(\.recordID),[next.id])
        let history = try await lookup("When was my last vaccine?",all)
        XCTAssertEqual(history.citations.map(\.recordID),[past.id])
        let scoped = try await lookup("When is my next vaccine?",all,scope:AskScope(records:[past.id]))
        XCTAssertTrue(scoped.citations.isEmpty)
    }

    func testPartialAndUnavailableFilesAreDisclosed() async throws {
        let empty = doc(["",""])
        let index = make([empty])
        let answer = try await lookup("Summarize this file",index,scope:AskScope(records:[empty.id]))
        XCTAssertEqual(answer.kind,.empty)
        XCTAssertEqual(answer.incompleteFiles,1)
        XCTAssertNil(answer.input)
    }
}
