import XCTest
@testable import MendgroveCore

final class AssistantTests:XCTestCase {
    let person = Person("Private Profile Name")

    func testExcerptsExcludeOtherPeopleTrashAndFilesByDefault() throws {
        var first = Record(.measurement,"Marker",person:person.id,date:try XCTUnwrap(Day.date("2026-01-19")),source:"Fictional Lab",reading:Reading(9,"mg/dL",low:2,high:8,qualifier:"<"))
        var doc = Record(.document,"Report",person:person.id)
        doc.document = Document(filename:"UnusedFileName.png",data:Data("BinaryAttachment".utf8),pageCount:2,pages:["Page 1 Contents","Page 2 Contents"])
        first.sourceID = doc.id
        first.tags = ["No metadata"]
        var deleted = Record(.note,"Discarded",person:person.id)
        deleted.deleted = .now
        let other = Record(.note,"Other profile",person:Person().id)
        let context = AssistantContext(person:person.id,records:[first,other,deleted,first])
        XCTAssertEqual(context.sources,[first])
        XCTAssertFalse(context.truncated)
        for value in [person.name,"Page 1","Page 2","No metadata","Discarded","Other profile",person.id.uuidString,
                      doc.id.uuidString,"BinaryAttachment","UnusedFileName.png"] {
            XCTAssertFalse(context.text.contains(value),value)
        }
        for value in ["[1] 2026-01-19","Result: <9 mg/dL","Reported range: 2–8 mg/dL","Fictional Lab"] {
            XCTAssertTrue(context.text.contains(value),value)
        }
        var edited = doc
        edited.document?.correctedPages = [2]
        edited.detail = "Details for every page"
        edited.notes = "A note referencing page one"
        let second = AssistantContext(person:person.id,records:[edited],selectedPage:2)
        XCTAssertTrue(second.text.contains("Edited search text · Page 2"))
        XCTAssertTrue(second.text.contains("Page 2 Contents"))
        XCTAssertFalse(second.text.contains("Page 1 Contents"))
        XCTAssertFalse(second.text.contains("BinaryAttachment"))
        XCTAssertFalse(second.text.contains("UnusedFileName.png"))
        XCTAssertFalse(second.text.contains("Details for every page"))
        XCTAssertFalse(second.text.contains("A note referencing page one"))
        for (records,page) in [([edited,first],2),([first],1),([edited],0),([edited],3),([edited],Int.min)] {
            let blocked = AssistantContext(person:person.id,records:records,selectedPage:page)
            XCTAssertTrue(blocked.sources.isEmpty)
            XCTAssertTrue(blocked.text.isEmpty)
        }
        edited.document?.pages[1] = " "
        XCTAssertTrue(AssistantContext(person:person.id,records:[edited],selectedPage:2).text.isEmpty)
    }

    func testBudgetsAndSourceNumbersDoNotDropShortLaterRecords() {
        let long = Record(.note,"First",person:person.id,notes:String(repeating:"😀 Synthetic ",count:900))
        let next = Record(.note,"Second",person:person.id,notes:"A short entry")
        let notes = AssistantContext(person:person.id,records:[long,next],budget:500)
        XCTAssertTrue(notes.truncated)
        XCTAssertTrue(notes.text.contains("[Excerpt]"))
        XCTAssertTrue(notes.text.contains("[2]"))
        XCTAssertTrue(notes.text.contains("A short entry"))
        XCTAssertLessThanOrEqual(notes.text.count,500)
        let dozen = AssistantContext(person:person.id,records:(0..<19).map { Record(.note,"Note \($0)",person:person.id) })
        XCTAssertEqual(dozen.sources.count,12)
        XCTAssertTrue(dozen.truncated)
        XCTAssertTrue(AssistantContext(person:person.id,records:[long],budget:0).text.isEmpty)
        let prompt = AssistantContext.prompt(question:"  Review this\n",excerpts:" [1] Trimmed source  ")
        XCTAssertTrue(prompt.hasPrefix("Request: Review this"))
        XCTAssertTrue(prompt.hasSuffix("[1] Trimmed source"))
        XCTAssertFalse(prompt.contains("A short entry"))
    }

    func testCitationCheckDetectsMissingOrOutOfRangeReferencesWithoutVerifyingClaims() {
        let normal = DraftReferences("Check [1, 3] and [ 2 ] today [1].",count:3)
        XCTAssertEqual(normal.numbers,[1,2,3])
        XCTAssertNil(normal.warning)
        let mixed = DraftReferences("Review [0] [2] [4]",count:3)
        XCTAssertEqual(mixed.unknown,[0,4])
        XCTAssertEqual(mixed.numbers,[2])
        XCTAssertNotNil(mixed.warning)
        XCTAssertNotNil(DraftReferences("No references [text]",count:2).warning)
    }

    func testLocalModelListRestrictsNonChatAndRemoteChoices() throws {
        let data = Data(#"{"models":[{"name":"alpha"},{"name":"embed-v5"},{"name":"beta"},{"name":"z:cloud"},{"name":"https://example.invalid"},{"name":"Cloud"},{"name":"   "},{"name":" Remote:Beta"},{"name":"app","remote_host":"test"},{"name":"another","remote_model":"chat"},{"name":"alpha"}]}"#.utf8)
        XCTAssertEqual(try LocalWriter.modelNames(data,provider:.ollama),["alpha","beta"])
        let studio = Data(#"{"data":[{"id":"my-model"},{"id":"a-embedding-v1"},{"id":"test-cloud"}]}"#.utf8)
        XCTAssertEqual(try LocalWriter.modelNames(studio,provider:.studio),["my-model"])
        XCTAssertThrowsError(try LocalWriter.modelNames(data,provider:.studio))
        XCTAssertNil(ModelProvider.apple.address)
        XCTAssertEqual(ModelProvider.ollama.address,"http://127.0.0.1:11434")
        XCTAssertEqual(ModelProvider.studio.address,"http://127.0.0.1:1234")
    }

    func testDecodingRejectsIncompleteDrafts() throws {
        let complete = Data(#"{"message":{"content":" text "},"done":true}"#.utf8)
        XCTAssertEqual(try LocalWriter.decode(complete,provider:.ollama),"text")
        for example in [#"{"message":{"content":"partial"},"done":false}"#,
                        #"{"message":{"content":"partial"},"done_reason":"length"}"#,
                        #"{"message":{"content":" "}}"#,"{}"] {
            XCTAssertThrowsError(try LocalWriter.decode(Data(example.utf8),provider:.ollama))
        }
        let truncated = Data(#"{"choices":[{"message":{"content":"partial"},"finish_reason":"length"}]}"#.utf8)
        XCTAssertThrowsError(try LocalWriter.decode(truncated,provider:.studio))
    }

    func testOfflineStructuredReadingOfFictionalNotes() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MENDGROVE_TEST_APPLE_MODEL"] == "1","Requires explicit local model testing")
        if let issue = LocalWriter.appleUnavailable { throw XCTSkip(issue) }
        let input = AskInput(question:"What did the nurse ask me to bring to the visit?",excerpts:[
            AskSource(recordID:UUID(),page:4,excerpt:"The nurse asked me to bring my green paper walking log to the next visit."),
            AskSource(recordID:UUID(),page:9,excerpt:"The reception desk moved to the entrance facing the garden.")
        ])
        let result = try await AskWriter.read(input,provider:.apple)
        print("Structured local reading ·",result.points.map { $0.sentence },"omitted",result.omitted)
        XCTAssertEqual(result.usedCount,2)
        let point = try XCTUnwrap(result.points.first)
        XCTAssertEqual(point.source,input.excerpts[0])
        XCTAssertTrue(point.sentence.lowercased().contains("log"))
    }

    func testOfflineAppleModelWithFictionalNotes() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MENDGROVE_TEST_APPLE_MODEL"] == "1","Requires an eligible Mac and explicit local-model test flag")
        if let issue = LocalWriter.appleUnavailable { throw XCTSkip(issue) }
        let prompt = """
        Organize these two fictional visit notes as two short bullet points with source numbers.
        [1] June 13. Bring a printed record of the morning walks to the next appointment.
        [2] June 19. Ask about the date of the next follow-up with the practice.
        """
        let answer = try await LocalWriter.respond(provider:.apple,model:"On this Mac",prompt:prompt)
        XCTAssertFalse(answer.trim.isEmpty)
        print("On-device draft on fictional notes · \(answer.count) characters · Source numbers \(DraftReferences(answer,count:2).numbers.sorted())")
    }

    func testBothServerContractsOnLoopback() async throws {
        guard let token = ProcessInfo.processInfo.environment["MENDGROVE_TEST_LOCAL_FIXTURE"],UUID(uuidString:token) != nil
        else { throw XCTSkip("Use Scripts/model-tests.py to start both loopback fixtures.") }
        for provider:ModelProvider in [.ollama,.studio] {
            let names = try await LocalWriter.available(provider)
            guard names == [token] else { XCTFail("Fixture identity mismatch"); return }
            let output = try await LocalWriter.respond(provider:provider,model:token,prompt:"Fictional request [1] · " + token)
            XCTAssertEqual(output,"Fixture [1] " + token)
            let input = AskInput(question:"Which log do I bring?",excerpts:[
                AskSource(recordID:UUID(),page:2,excerpt:"Bring the blue travel log to the next visit.")
            ])
            let summary = try await AskWriter.read(input,provider:provider,model:token)
            XCTAssertEqual(summary.points.first?.source,input.excerpts.first)
            XCTAssertEqual(summary.points.first?.sentence,"The note asks for the blue travel log.")
            do {
                _ = try await LocalWriter.respond(provider:provider,model:token,prompt:"Redirect " + token)
                XCTFail("Redirect should be rejected")
            } catch is WriterIssue {}
            do {
                _ = try await LocalWriter.respond(provider:provider,model:"unlisted",prompt:"Do not transmit")
                XCTFail("Unlisted model should be rejected")
            } catch is WriterIssue {}
        }
    }
}
