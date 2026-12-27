import XCTest
@testable import MendgroveCore

extension QuantityAnswerTests {
    func testArithmeticPartitionsBySourceUnitMethodAndCalculatedStatus() throws {
        var set = [point("LDL",91,"mg/dL",1),point("LDL",95,"mg/dL",2),point("LDL",101,"mg/dL",4),
                   point("LDL",103,"mg/dL",3),point("LDL",2.8,"mmol/L",6),
                   point("LDL",115,"mg/dL",5,source:"Second Lab"),point("LDL",121,"MG/DL",7)]
        for i in set.indices { set[i].lab = LabInfo("Lipid panel",method:"Method A") }
        set[2].lab?.method = "Method B"
        set[3].lab?.calculated = true
        let answers = try ask("What is my average LDL?",set)
        XCTAssertEqual(answers.count,6)
        let mean = try XCTUnwrap(answers.first { $0.sources.count == 2 })
        XCTAssertEqual(ids([mean]),[set[0].id,set[1].id])
        XCTAssertTrue(mean.text.contains("93 mg/dL") && mean.text.contains("Method A"))
        XCTAssertTrue(words(answers).contains("Method B"))
        let calculated = try ask("My last calculated LDL",set)
        XCTAssertEqual(ids(calculated),[set[3].id])
        XCTAssertTrue(words(calculated).contains("calculated"))
        XCTAssertEqual(ids(try ask("My latest LDL in mmol/L",set)),[set[4].id])
        let comparisons = try ask("How did my LDL change?",set)
        XCTAssertEqual(comparisons.count,6)
        XCTAssertEqual(comparisons.filter { $0.text.contains("net change") }.count,1)
        XCTAssertTrue(words(comparisons).contains("+4 mg/dL"))
    }

    func testHighestAndLowestPreserveNegativeValuesAndAnchorSupportingRows() throws {
        let values = (1...19).map { point("Base excess",-Double($0),"mmol/L",$0) }
        let facts = try ask("Highest and lowest base excess",values)
        XCTAssertEqual(facts.count,2)
        let high = try XCTUnwrap(facts.first { $0.text.contains("Highest") })
        let low = try XCTUnwrap(facts.first { $0.text.contains("Lowest") })
        XCTAssertTrue(high.text.contains("-1 mmol/L") && high.text.contains("2025-04-01"),high.text)
        XCTAssertTrue(low.text.contains("-19 mmol/L") && low.text.contains("2025-04-19"),low.text)
        XCTAssertEqual(high.sources.first?.recordID,values.first?.id)
        XCTAssertEqual(low.sources.first?.recordID,values.last?.id)
        XCTAssertEqual(high.sources.count,8)
        XCTAssertEqual(low.sources.count,8)
        let mean = try ask("What was my mean base excess?",values)
        XCTAssertTrue(words(mean).contains("-10 mmol/L"),words(mean))
        XCTAssertEqual(mean.first?.metric,values.first?.metric)
    }

    func testQualifiedResultsNeverBecomeNumbersForArithmetic() throws {
        let values = [point("Glucose",85,"mg/dL",1),point("Glucose",91,"mg/dL",2),
                      point("Glucose",125,"mg/dL",3,qualifier:">")]
        let latest = try ask("My latest glucose",values)
        XCTAssertTrue(words(latest).contains(">125"))
        let compare = try ask("How has my glucose changed?",values)
        XCTAssertTrue(words(compare).contains(">125"))
        XCTAssertFalse(words(compare).contains("+40"))
        let mean = try ask("My average glucose",values)
        XCTAssertTrue(words(mean).contains("88 mg/dL") && words(mean).contains("qualified"),words(mean))
        let text = labText("Fasting status","No",4)
        let noNumbers = try ask("Average fasting status",[text])
        XCTAssertTrue(words(noNumbers).contains("No exact numeric values"))
        XCTAssertFalse(words(noNumbers).contains("averaged"))
    }

    func testTotalsOnlyCoverUnambiguousRecordedDays() throws {
        let steps = (1...7).map { point("Steps",Double($0*100),"steps",$0,source:"Garmin") }
        let q = "How many steps did I take in the last seven days?"
        let complete = try ask(q,steps)
        XCTAssertTrue(words(complete).contains("2800 steps") && words(complete).contains("7 readings"),words(complete))
        XCTAssertEqual(ids(complete),Set(steps.map(\.id)))
        var incomplete = steps
        incomplete.remove(at:2)
        XCTAssertFalse(words(try ask(q,incomplete)).contains("2500 steps"))
        XCTAssertTrue(words(try ask(q,incomplete)).contains("Gaps"))
        let duplicate = point("Steps",475,"steps",4,source:"Garmin")
        let overlap = try ask(q,steps+[duplicate])
        XCTAssertTrue(words(overlap).contains("multiple") && words(overlap).contains("2025-04-04"),words(overlap))
        XCTAssertFalse(words(overlap).contains("3275"))
        let bound = point("Steps",2000,"steps",8,source:"Garmin",qualifier:"<")
        let partial = try ask("Total steps",steps+[bound])
        XCTAssertFalse(words(partial).contains("4800") || words(partial).contains("2800"))
        XCTAssertTrue(words(partial).contains("qualified"))
        XCTAssertEqual(ids(try ask("Total steps",steps+[steps[0]])),Set(steps.map(\.id)))
    }

    func testChronologySubsetsAndListLimit() throws {
        let rows = (1...12).map { point("Weight",Double($0+65),"kg",$0,source:"Scale") }
        XCTAssertEqual(ids(try ask("First weight",rows)),[rows[0].id])
        XCTAssertEqual(ids(try ask("My previous weight",rows)),[rows[10].id])
        XCTAssertEqual(ids(try ask("Show the last 3 weight readings",rows)),Set(rows.suffix(3).map(\.id)))
        XCTAssertEqual(ids(try ask("Average of my last two weights",rows)),Set(rows.suffix(2).map(\.id)))
        XCTAssertTrue(words(try ask("Average of my last two weights", rows)).contains("76.5 kg"))
        let list = try ask("My weight history",rows,limit:2)
        XCTAssertEqual(ids(list),Set(rows.suffix(2).map(\.id)))
        XCTAssertTrue(words(list).contains("2 of 12"))
        XCTAssertTrue(try ask("My weight history",rows,limit:0).isEmpty)
    }

    func testTiedObservationsAndConflictingTimestampsDoNotCreateDeltas() throws {
        let a = point("Weight",66,"kg",2), b = point("Weight",64,"kg",2)
        let old = point("Weight",62,"kg",1)
        let ties = try ask("Latest weight",[old,b,a])
        XCTAssertEqual(ids(ties),[a.id,b.id])
        let ambiguous = try ask("Weight trend",[a,b,old])
        XCTAssertFalse(words(ambiguous).contains("net change"))
        let ascending = try ask("Weight trend",[a,b,point("Weight",67,"kg",3)])
        XCTAssertFalse(words(ascending).contains("net change"))
    }

    func testUnsupportedIntentsNeverMasqueradeAsAnExactRecordLookup() throws {
        let rows = [point("LDL",98),point("Weight",96,"kg"),point("Heart rate",62,"bpm"),
                    point("Glucose",101),point("Systolic blood pressure",124,"mmHg")]
        for question in ["Why is my LDL elevated?","Should I lower my weight?","How to lower my LDL?",
                         "How can I improve my glucose?","What does my glucose mean?","Is my LDL normal for my age?",
                         "Does my medication affect my weight?","What is LDL?","How often was my glucose above 100?",
                         "What is my risk from LDL?","What are my LDL goals?","Do I have high blood pressure?",
                         "Do I have diabetes based on my glucose?","What was my workout heart rate?",
                         "How does my weight affect blood pressure?","Which LDL particle number is recorded?",
                         "What changed between my last two lab reports?","What was the average LDL vs last month?",
                         "List appointments", "Summarize my doctor's notes about glucose", "Sum my LDL values",
                         "Is my HDL high enough?", "Was LDL associated with weight gain?", ""] {
            XCTAssertNil(try QuantityAnswer.facts(question,in:rows,person:person),question)
        }
    }

    func testExplicitSourceRequestDoesNotSilentlyUseAnotherLab() throws {
        let a = point("LDL",89,"mg/dL",1,source:"Northshore Labs")
        let b = point("LDL",112,"mg/dL",4,source:"Southshore Labs")
        XCTAssertEqual(ids(try ask("What was my last LDL from Northshore Labs?",[a,b])),[a.id])
        XCTAssertTrue(try ask("What was my last LDL at Westlake Lab?",[a,b]).isEmpty)
    }

    func testLastTwoResultsCannotReachBackToAnOlderCompatibleSource() throws {
        let first = point("LDL",130,"mg/dL",1,source:"North")
        let second = point("LDL",114,"mg/dL",4,source:"South")
        let third = point("LDL",96,"mg/dL",6,source:"North")
        let onlyLast = try ask("Compare my last two LDL results",[second,first,third])
        XCTAssertEqual(ids(onlyLast),[second.id,third.id])
        XCTAssertFalse(words(onlyLast).contains("net change"))
        let average = try ask("Average of the latest two LDL readings",[third,second,first])
        XCTAssertEqual(ids(average),[second.id,third.id])
        XCTAssertFalse(words(average).contains("105 mg/dL"))
    }

    func testWatchPeaksRequirePeakOrIndividualMeasurements() throws {
        let mean = point("Heart rate · daily mean",75,"bpm",1,source:"Garmin Connect")
        let high = point("Highest heart rate",140,"bpm",1,source:"Garmin Connect")
        let low = point("Lowest heart rate",47,"bpm",1,source:"Garmin Connect")
        let other = point("Highest heart rate",157,"bpm",2,source:"Garmin Connect")
        let readings = [mean,low,high,other]
        let q = "What was my highest heart rate?"
        XCTAssertTrue(try ask(q,[mean]).isEmpty)
        let highest = try ask(q,readings)
        XCTAssertEqual(ids(highest),[high.id,other.id])
        XCTAssertTrue(words(highest).contains("157 bpm"))
        XCTAssertEqual(ids(try ask("Average heart rate",readings)),[mean.id])
        XCTAssertEqual(ids(try ask("Lowest pulse",readings)),[low.id])
        let wrongUnit = point("Steps",47,"kg",1)
        XCTAssertFalse(words(try ask("Total steps",[wrongUnit])).contains("totaled"))
    }

    func testSensitiveUnknownModifiersCannotFallBackToAPartialMetric() throws {
        let values = [point("LDL",88),point("Calcium",9),point("Heart rate",92),point("Resting heart rate",65)]
        for q in ["What is my LDL-P?","Resting heart rate variability","Show my calcium score",
                  "Latest LDL percentage reduction", "What was my sister's LDL?", "Which drug changed my heart rate?"] {
            XCTAssertNil(try QuantityAnswer.facts(q,in:values,person:person),q)
        }
    }

    func testPerDayQuestionsDoNotBecomeSums() throws {
        let steps = (1...7).map { point("Steps",Double(100*$0),"steps",$0,source:"Garmin") }
        let mean = try ask("How many steps per day did I take last week?",steps)
        XCTAssertTrue(words(mean).contains("400 steps") && words(mean).contains("averaged"),words(mean))
        XCTAssertFalse(words(mean).contains("2800 steps"))
        let daily = try ask("List my steps per day last week",steps)
        XCTAssertEqual(daily.count,7)
    }
}
