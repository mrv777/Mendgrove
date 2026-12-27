import Foundation
import XCTest
import MendgroveCore
@testable import Mendgrove

@MainActor final class AskControllerTests:XCTestCase {
    private func app() throws -> Session {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Mendgrove-questions-\(UUID())",isDirectory:true)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        let preferences = try XCTUnwrap(UserDefaults(suiteName:root.lastPathComponent))
        preferences.set(true,forKey:"askMatchesOnly")
        addTeardownBlock {
            UserDefaults.standard.removePersistentDomain(forName:root.lastPathComponent)
            try? FileManager.default.removeItem(at:root)
        }
        let a = Person("Alex Parker")
        let b = Person("Casey Parker",relationship:"Spouse")
        let rows = [
            Record(.measurement,"LDL",person:a.id,reading:Reading(95,"mg/dL")),
            Record(.measurement,"LDL",person:b.id,reading:Reading(104,"mg/dL")),
            Record(.note,"Walking plan",person:a.id,notes:"Bring the paper notebook."),
            Record(.medication,"Fictional record",person:b.id)
        ]
        let session = Session(repo:Repository(directory:root),preferences:preferences,
                              initial:LoadedLibrary(library:Library(people:[a,b],records:rows)))
        session.navigate(.assistant)
        return session
    }

    private func settle(_ condition:()->Bool) async throws {
        for _ in 0..<250 {
            if condition() { return }
            try await Task.sleep(for:.milliseconds(10))
        }
        XCTFail("Question did not settle")
    }

    func testExplicitSwitchPreservesTextButDoesNotSendOrMixAnswers() async throws {
        let app = try app()
        let a = app.person.id
        let b = app.library.active[1].id
        let desk = AskController()
        desk.load(app)
        desk.send(app,text:"What was my latest LDL?")
        try await settle { !desk.busy }
        XCTAssertEqual(desk.current?.answer.chart?.result?.reading?.value,95)
        let prompt = "What was my wife’s latest LDL?"
        desk.send(app,text:prompt)
        XCTAssertEqual(desk.switchTarget?.id,b)
        XCTAssertFalse(desk.busy)
        XCTAssertEqual(desk.current?.answer.personID,a)
        desk.switchProfile(app)
        desk.leave()
        try await settle { !app.changingProfile }
        XCTAssertEqual(app.person.id,b)
        let second = AskController()
        second.load(app)
        XCTAssertTrue(second.turns.isEmpty)
        XCTAssertEqual(second.question,prompt)
        XCTAssertFalse(second.busy)
        second.send(app)
        try await settle { !second.busy }
        XCTAssertEqual(second.current?.answer.personID,b)
        XCTAssertEqual(second.current?.answer.chart?.result?.reading?.value,104)
        XCTAssertEqual(second.current?.answer.question,prompt)
        second.send(app,text:"Which medications are marked active for Casey?")
        try await settle { !second.busy }
        XCTAssertEqual(second.current?.answer.kind,.list)
        XCTAssertTrue(second.current?.answer.facts.first?.text.contains("Fictional record") == true)
    }

    func testAmbiguousNamesAndCrossProfileQuestionsHaveNoImplicitRoute() throws {
        let app = try app()
        let desk = AskController()
        desk.load(app)
        for text in ["All profiles","What are my son’s medications?", "Compare Alex's LDL to Casey's LDL","Everyone in the family"] {
            desk.send(app,text:text)
            XCTAssertFalse(desk.busy,text)
            XCTAssertNil(desk.switchTarget,text)
            XCTAssertNotNil(desk.error,text)
            XCTAssertTrue(desk.turns.isEmpty)
        }
        let ambiguous = [Person("Jean Sample"),Person("Jean Simon")]
        XCTAssertEqual(AskController.namedProfiles(in:"Jean's history",people:ambiguous).count,2)
        XCTAssertTrue(AskController.namedProfiles(in:"What did Jeanette say?",people:ambiguous).isEmpty)
        XCTAssertEqual(AskController.namedProfiles(in:"What were Casey Parker’s results?",people:app.library.active).count,1)
        XCTAssertTrue(AskController.mentionsSpouse("my spouse's results"))
        XCTAssertFalse(AskController.mentionsSpouse("I saw my spousehood listed"))
    }

    func testStopRestoreHistoryAndInvalidateOnRevision() async throws {
        let app = try app()
        let desk = AskController()
        desk.load(app)
        let q = "What was my last LDL?"
        desk.send(app,text:q)
        desk.stop()
        XCTAssertFalse(desk.busy)
        XCTAssertEqual(desk.question,q)
        await Task.yield()
        XCTAssertTrue(desk.turns.isEmpty)
        desk.send(app)
        try await settle { !desk.busy }
        XCTAssertEqual(desk.current?.answer.citations.count,1)
        let id = desk.current?.id
        desk.question = "What about this year?"
        desk.server = .init(provider:.ollama,model:"Sample")
        desk.leave()
        XCTAssertNil(desk.server)
        app.navigate(.home)
        app.navigate(.assistant)
        let again = AskController()
        again.load(app)
        XCTAssertEqual(again.current?.id,id)
        XCTAssertEqual(again.question,desk.question)
        app.state = LoadedLibrary(library:app.library)
        again.changed(app)
        XCTAssertTrue(again.turns.isEmpty)
        XCTAssertNotNil(again.error)
        XCTAssertNil(app.drafts.queries[app.person.id])
    }

    func testModelDiscoveryDiscardsStaleResultsAndKeepsAValidSelection() async throws {
        let models = ModelDiscovery { provider in
            if provider == .apple {
                try? await Task.sleep(for:.milliseconds(80))
                return ["Old"]
            }
            return ["A","B"]
        }
        models.find(.apple)
        await Task.yield()
        models.reset(keeping:"B")
        models.find(.ollama)
        try await settle { !models.checking }
        try await Task.sleep(for:.milliseconds(100))
        XCTAssertEqual(models.models,["A","B"])
        XCTAssertEqual(models.selected,"B")
        models.selected = "Unlisted"
        XCTAssertEqual(models.selected,"B")
        models.selected = "A"
        XCTAssertEqual(models.selected,"A")
        models.reset()
        XCTAssertTrue(models.models.isEmpty)
        let missing = ModelDiscovery { _ in [] }
        missing.find(.ollama)
        try await settle { !missing.checking }
        XCTAssertNotNil(missing.issue)
        XCTAssertTrue(missing.selected.isEmpty)
    }

    func testServerReviewIsBoundToCurrentAnswerAndModel() async throws {
        let app = try app()
        let note = try XCTUnwrap(app.index.records.first { $0.kind == .note })
        app.ask("Summarize this note",records:[note.id],submit:true)
        let desk = AskController()
        desk.load(app)
        try await settle { !desk.busy }
        let turn = try XCTUnwrap(desk.current)
        XCTAssertNotNil(turn.answer.input)
        let server = ServerChoice(provider:.ollama,model:"Example")
        desk.server = server
        desk.generate(app,for:turn.id,using:server)
        XCTAssertEqual(desk.work,.idle)
        desk.review(UUID())
        XCTAssertEqual(desk.work,.idle)
        desk.review(turn.id)
        XCTAssertEqual(desk.work,.reviewing(turn.id,server))
        desk.server = ServerChoice(provider:.ollama,model:"Changed")
        XCTAssertEqual(desk.work,.idle)
        desk.generate(app,for:turn.id,using:server)
        XCTAssertEqual(desk.work,.idle)
        desk.review(turn.id)
        desk.dismissReview()
        XCTAssertFalse(desk.busy)
        desk.review(turn.id)
        desk.leave()
        XCTAssertFalse(desk.busy)
    }

    func testExplicitSourceCanNeverRevertToAllRecordsOnFailure() async throws {
        let app = try app()
        let row = try XCTUnwrap(app.index.records.first { $0.kind == .note })
        app.ask("What was my latest LDL?",records:[row.id],submit:true)
        let desk = AskController()
        desk.load(app)
        try await settle { !desk.busy }
        XCTAssertEqual(desk.scope.records,[row.id])
        XCTAssertTrue(desk.current?.answer.citations.isEmpty == true)
        desk.send(app,text:"What does this note say?")
        try await settle { !desk.busy }
        XCTAssertNil(desk.current?.reading)
        XCTAssertTrue(desk.turns.allSatisfy { $0.answer.citations.allSatisfy { $0.recordID == row.id } })
        desk.leave()
        let backup = app.library
        app.state = LoadedLibrary(library:Library(people:backup.people,records:backup.records.filter { $0.id != row.id }))
        desk.changed(app)
        desk.send(app,text:"What was my latest LDL?")
        try await settle { !desk.busy }
        XCTAssertEqual(desk.scope.records,[row.id])
        XCTAssertNotNil(desk.error)
        XCTAssertNil(desk.current)
    }
}
