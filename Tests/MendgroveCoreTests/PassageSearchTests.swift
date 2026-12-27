import Foundation
import XCTest
@testable import MendgroveCore

final class PassageSearchTests: XCTestCase {
    private let person = UUID()

    private func document(_ title: String, _ pages: [String]) -> Record {
        var record = Record(.document, title, person: person)
        record.document = Document(filename: "SYNTHETIC-PRIVATE.pdf", data: Data([0x41]),
                                   pageCount: pages.count, pages: pages, usedOCR: true)
        return record
    }

    private func search(_ question: String, _ rows: [Record], summary: Bool = false, limit: Int = 8) async throws -> [AskSource] {
        let sources = try await PassageSearch.find(question, in: rows, person: person, summary: summary, limit: limit)
        XCTAssertLessThanOrEqual(sources.count, max(0,limit))
        for source in sources {
            XCTAssertFalse(source.excerpt.isEmpty)
            XCTAssertLessThanOrEqual(source.excerpt.count,470)
            XCTAssertFalse(source.excerpt.contains("SYNTHETIC-PRIVATE.pdf"))
        }
        return sources
    }

    func testPersonTrashDraftAndLinkedFileBoundaries() async throws {
        let allowed = document("MRI knee", ["", "Findings:\nNo definite meniscal tear."])
        var other = document("MRI knee", ["Meniscal tear in another person."])
        other.personID = UUID()
        var deleted = document("MRI knee", ["Meniscal tear in deleted document."])
        deleted.deleted = .now
        var draft = Record(.note,"Meniscal tear",person:person,notes:"Fictional generated text")
        draft.tags = ["other"," AI-Draft "]
        var secondary = draft
        secondary.tags = ["AI draft"]
        let linked = Record(.note,"Travel dates",person:person,notes:"No relevant information.")
        let rows = [draft,other,secondary,deleted,allowed]
        let sources = try await search("Was there a meniscal tear on my MRI?",rows)
        XCTAssertEqual(sources.map(\.recordID),[allowed.id])
        XCTAssertEqual(sources.first?.page,2)
        XCTAssertTrue(sources.first?.excerpt.contains("No definite meniscal tear.") == true)
        let summary = try await search("",rows,summary:true)
        XCTAssertEqual(summary.map(\.recordID),[allowed.id])
        let none = try await search("meniscal tear", [linked])
        XCTAssertTrue(none.isEmpty)
    }

    func testLongOCRKeepsQualifiersAndCitesActualPage() async throws {
        let filler = String(repeating:"Routine context and surrounding information. ",count:220)
        let answer = "The right kidney has no definite hydronephrosis. No obstructing calculus was identified."
        let page = filler + answer + " " + filler
        let ct = document("CT abdomen", ["Patient name: Not included","",page,"Follow-up in four weeks."])
        let wrong = document("MRI abdomen", [answer])
        let result = try await search("What did my abdominal CT report about hydronephrosis?",[wrong,ct])
        let first = try XCTUnwrap(result.first)
        XCTAssertEqual(first.recordID,ct.id)
        XCTAssertEqual(first.page,3)
        XCTAssertTrue(first.excerpt.contains("no definite hydronephrosis."))
        XCTAssertFalse(first.excerpt.contains("Not included"))
        XCTAssertTrue(result.allSatisfy { $0.page == 3 && $0.recordID == ct.id })
    }

    func testMarkdownTablePreservesHeadingHeaderValuesUnitsFlagsAndQualifier() async throws {
        var lines = ["# Synthetic lab report","## Thyroid panel",
                     "| Test | Result | Unit | Reference |", "| --- | ---: | --- | --- |"]
        for index in 1...180 { lines.append("| Marker \(index) | 2 | ng/mL | 0–5 |") }
        lines.append("| **TSH** | **<0.02** L | mIU/L | 0.45–4.50 |")
        lines.append("| Thyroglobulin | 2 | ng/mL | 0–5 |")
        let doc = document("December", [lines.joined(separator:"\n")])
        let matches = try await search("What was my thyroid stimulating hormone level?",[doc])
        let text = try XCTUnwrap(matches.first?.excerpt)
        XCTAssertTrue(text.contains("## Thyroid panel"))
        XCTAssertTrue(text.contains("| Test | Result | Unit | Reference |"))
        XCTAssertTrue(text.contains("| **TSH** | **<0.02** L | mIU/L | 0.45–4.50 |"))
        XCTAssertFalse(text.contains("Marker 1"))
    }

    func testMultilineLabAndCorrectedTranscript() async throws {
        var report = document("CBC",["See next page","RESULTS\nWhite blood cell count\n3.4 L\n10^9/L\n3.8–10.5"])
        report.document?.correctedPages = [2]
        let matches = try await search("What was my WBC result?", [report])
        XCTAssertEqual(matches.first?.page,2)
        XCTAssertTrue(matches.first?.excerpt.contains("3.4 L\n10^9/L\n3.8–10.5") == true)
        let linked = Record(.measurement,"C-reactive protein",person:person,reading:Reading(0.25,"mg/L",high:3,qualifier:"<"))
        var withLink = linked
        withLink.sourceID = report.id
        withLink.sourcePage = 2
        let measured = try await search("CRP",[withLink])
        XCTAssertEqual(measured.first?.recordID,linked.id)
        XCTAssertNil(measured.first?.page)
        XCTAssertTrue(measured.first?.excerpt.contains("<0.25 mg/L") == true)
    }

    func testA1CIsDistinctFromHemoglobinAndLDLFromHDL() async throws {
        let raw = """
        | Test | Value |
        | --- | ---: |
        | Hemoglobin | 13.7 g/dL |
        | Hemoglobin A1c | 5.3% |
        | Total cholesterol | 145 mg/dL |
        | LDL-C | 87 mg/dL |
        | HDL cholesterol | 61 mg/dL |
        """
        let lab = document("Routine results",[raw])
        for (question, expected, excluded) in [
            ("What's my HbA1c?", "5.3%", "13.7"),
            ("What does my hemoglobin test say?", "13.7", "5.3%"),
            ("What is my bad cholesterol result?", "87 mg/dL", "61 mg/dL"),
            ("How was my HDL?", "61 mg/dL", "87 mg/dL"),
            ("Low density lipoprotein", "87 mg/dL", "145 mg/dL")
        ] {
            let sources = try await search(question,[lab])
            XCTAssertTrue(sources.first?.excerpt.contains(expected) == true,question)
            XCTAssertFalse(sources.contains { $0.excerpt.contains(excluded) },question)
        }
    }

    func testOrdinaryQuestionsWithRelatedDistractors() async throws {
        let cases: [(String,String,[String])] = [
            ("Which side was the ovarian cyst on?", "Ultrasound noted a 3.1 cm right ovarian cyst.",
             ["Family history of ovarian cancer.","Left thyroid cyst under review."]),
            ("Do I have an allergy to penicillin?", "Allergies: Penicillin caused hives.",
             ["Allergies: no reaction to ibuprofen.","Penicillin V listed on historic prescription."]),
            ("What did they recommend for follow-up after my colonoscopy?", "Colonoscopy plan: repeat exam in five years.",
             ["Colonoscopy preparation before the exam.","Routine mammogram follow-up."]),
            ("What did the scan say about lung nodules?", "CT impression: No pulmonary nodules or effusion.",
             ["No wheezing on lung examination.","No thyroid nodules."]),
            ("Were there any concerns about sleep apnea?", "Sleep apnoea evaluation was negative.",
             ["Patient tracks sleep nightly."]),
            ("What was my estimated glomerular filtration rate?", "Renal panel: eGFR 78 mL/min/1.73 m².",
             ["Liver function markers within range."]),
            ("What was my blood sugar?", "Fasting glucose was 97 mg/dL.",
             ["CBC and glucose testing ordered.","HbA1c 5.6%."])
        ]
        for (question,answer,distractors) in cases {
            let doc = document("Example report",distractors + [answer])
            let result = try await search(question,[doc])
            XCTAssertEqual(result.first?.page,distractors.count + 1,question)
        }
    }

    func testPreferAnswersToQuestionsWithoutHidingTheirContext() async throws {
        let examples = [
            ("What did the clinic ask me to bring?", "Please bring the paper form to the clinic.",
             "I forgot to ask the clinic what to bring."),
            ("Who was I referred to for imaging?", "Imaging referral sent to Dr. River.",
             "Imaging referral to be discussed at the next visit."),
            ("Where should I collect the paperwork?", "Collect the paperwork at reception.",
             "I asked where to collect the paperwork."),
            ("When was the next review?", "The next review was planned for August.",
             "I wondered when the next review might be.")
        ]
        for (question,answer,distractor) in examples {
            let doc = document("Example letter",[distractor,answer])
            let hits = try await search(question,[doc])
            XCTAssertEqual(hits.first?.page,2,question)
            XCTAssertTrue(hits.contains { $0.page == 1 },question)
        }
        let file = document("Notebook",["I asked where to collect the paperwork.","Collect the paperwork at reception."])
        let original = try await search("What did I ask about the paperwork?",[file])
        XCTAssertEqual(original.first?.page,1)
    }

    func testUnknownQuestionRefusesGenericOverlapAndSubstrings() async throws {
        let doc = document("Thyroid CT scan",["Findings: throat nodule.","Assessment: no adverse events.","Recommendations: repeat CT after 6 months."])
        let note = Record(.note,"A routine visit",person:person,notes:"Last visit on Friday. Assessment pending. No symptoms.")
        for ask in ["", "?", "What does my report show?", "What does my MRI show?",
                    "What did my CT scan show about a kidney stone?", "Were my AST results very high?",
                    "Does my scan mention pulmonary fibrosis?", "What about potassium?",
                    "Does my glucose result indicate diabetes?", "Did anyone recommend a colonoscopy?"] {
            let rows = try await search(ask,[doc,note])
            XCTAssertTrue(rows.isEmpty,ask)
        }
    }

    func testQuotedPhraseDiacriticsAndWholeWordBoundaries() async throws {
        let doc = document("Visit notes",["Migraine with aura. Treatment is effective.",
                                           "Mild pain. No change with caffeine.","Mild migraine pain."])
        let quoted = try await search("Find “mild pain”", [doc])
        XCTAssertEqual(quoted.map(\.page), [2])
        let names = try await search("García", [Record(.provider,"Dr. Garcia", person:person)])
        XCTAssertEqual(names.count, 1)
        let absent = try await search("AST",[doc])
        XCTAssertTrue(absent.isEmpty)
    }

    func testNaturalPhrasingAndExplicitSubjectRequirements() async throws {
        let doc = document("Fictional record", [
            "Tetanus vaccine administered in clinic, left deltoid.",
            "Cardiology follow-up in six weeks.", "Insulin 10 units nightly.",
            "Left knee MRI: no ligament injury identified.", "Right knee ligament injury noted after fall.",
            "Heart rate variability was 52 ms.", "Resting heart rate 61 bpm."
        ])
        for (question,page) in [
            ("Was I given a tetanus vaccine?",1), ("When should I see cardiology again?",2),
            ("How much insulin am I taking?",3), ("Any evidence of a left knee ligament injury?",4),
            ("What was my HRV?",6), ("What was my resting pulse?",7)
        ] {
            let sources = try await search(question,[doc])
            XCTAssertEqual(sources.map(\.page), [page], question)
        }
    }

    func testQuestionIntentDistinguishesPlaceReasonTimeAndChange() async throws {
        let examples = [
            ("Where did the pain start?","The pain started last Tuesday.","The pain started behind the right eye."),
            ("When did the pain start?","The pain started behind the right eye.","The pain started last Tuesday."),
            ("Why was the visit cancelled?","The visit was cancelled on Monday.","The visit was cancelled due to weather."),
            ("How did the swelling change?","The swelling involved the right ankle.","The swelling decreased over time.")
        ]
        for (question,incidental,answer) in examples {
            let doc = document("Note",[incidental,answer])
            let sources = try await search(question,[doc])
            XCTAssertEqual(sources.first?.page,2,question)
        }
    }

    func testDoesNotSubstituteAPlanRelativeOrPrescriptionForAnAnswer() async throws {
        let doc = document("Family Medicine", [
            "Family history of asthma in a sibling.", "Penicillin V was prescribed.",
            "Ultrasound shows thyroid nodule.", "No new medications today.",
            "Follow-up scheduled next week for skin check."
        ])
        for question in ["Do I have asthma?", "Am I allergic to penicillin?", "What is my thyroid medication?"] {
            let absent = try await search(question,[doc])
            XCTAssertTrue(absent.isEmpty,question)
        }
        let family = try await search("Family history of asthma?",[doc])
        XCTAssertEqual(family.first?.page,1)
        let note = Record(.note,"Outside records",person:person,notes:"Imported from clinic. Sensitivity to aspirin.")
        let result = try await search("aspirin", [note])
        XCTAssertTrue(result.first?.excerpt.contains("Sensitivity to aspirin.") == true)
    }

    func testLongUnbrokenTextAndPersonalNotesAreEligible() async throws {
        let notes = String(repeating:"filler ",count:8192) + "Unusual event: photosensitivity after the hike."
        let note = Record(.visit,"Urgent care",person:person,notes:notes)
        let rows = try await search("Did I mention photosensitivity?", [note])
        XCTAssertTrue(rows.first?.excerpt.contains("photosensitivity after the hike") == true)
        XCTAssertNil(rows.first?.page)
        let other = document("Dense",[String(repeating:"🩺",count:1300)+" leukocytes 9.2"])
        let words = try await search("leukocytes",[other])
        XCTAssertEqual(words.count,1)
        let zero = try await search("photosensitivity",[note],limit:-1)
        XCTAssertTrue(zero.isEmpty)
    }

    func testSummaryCoversDistinctDocumentsAndSectionsWithoutHeaderNoise() async throws {
        let first = document("Cardiology", [
            "Page 1 of 4\nCONFIDENTIAL: For intended recipient only\nPatient name: Test User\nMRN: 222",
            "Impression:\nSinus rhythm at 72 bpm.\n\nPlan:\nContinue event monitor for two weeks.",
            "IMPRESSION:\nSinus rhythm at 72 bpm.",
            "History:\nNo palpitations reported in January.\nElectronically signed by Dr. Example"
        ])
        let second = document("Eye clinic",["## Recommendations\nReturn for full examination in one year."])
        let sources = try await search("Summarize", [first,second], summary:true,limit:4)
        let joined = sources.map(\.excerpt).joined(separator:"\n")
        XCTAssertEqual(Set(sources.map(\.recordID)), [first.id,second.id])
        XCTAssertTrue(joined.contains("Continue event monitor"))
        XCTAssertTrue(joined.contains("Sinus rhythm at 72 bpm."))
        XCTAssertTrue(joined.contains("Return for full examination"))
        XCTAssertEqual(sources.filter { $0.excerpt.contains("Sinus rhythm") }.count,1)
        XCTAssertFalse(joined.contains("CONFIDENTIAL"))
        XCTAssertFalse(joined.contains("MRN"))
        XCTAssertFalse(joined.contains("signed by"))
    }

    func testCancellationAndTieBreakBounds() async throws {
        let row = document("Sample",["Test result."])
        let who = person
        let operation = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await PassageSearch.find("result",in:[row],person:who,summary:true,semantic:true)
        }
        do { _ = try await operation.value; XCTFail("Expected cancellation") }
        catch is CancellationError { }
        let values = try PassageModel.bonuses(question:"question",excerpts:["distant","close"]) { text in
            text == "distant" ? [0,1] : [1,0]
        }
        XCTAssertEqual(values,[0,0.75])
        XCTAssertTrue(try PassageModel.bonuses(question:"Q",excerpts:["A","B"]) { _ in [0,0] }.isEmpty)
        XCTAssertTrue(try PassageModel.bonuses(question:"Q",excerpts:["A","B"]) { _ in [1,2] }.isEmpty)
    }
}
