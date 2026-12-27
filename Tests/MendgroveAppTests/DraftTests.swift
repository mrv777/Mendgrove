import XCTest
import SwiftUI
import MendgroveCore
@testable import Mendgrove

final class DraftTests:XCTestCase {
    @MainActor func testDraftAndServerApprovalRequireTheRequestedPageAndText() async {
        let p = Person("Reader")
        var row = Record(.document,"Pages",person:p.id)
        row.document = Document(filename:"Pages.pdf",data:Data(),pageCount:2,pages:["First","Second"])
        let index = RecordsIndex(Library(people:[p],records:[row]),person:p)
        let pad = WorkingDrafts()
        pad.assistants[p.id] = AssistantDraft(selected:[row.id],sources:[row],provider:.apple,question:"Summarize",
            goal:.summarize,page:1,preview:"First",truncated:false,output:"One [1]",source:"Test",prompt:"",
            saved:nil,savedContent:"")
        XCTAssertNotNil(pad.assistant(for:p.id,index:index,requested:[row.id],requestedPage:1))
        XCTAssertNil(pad.assistant(for:p.id,index:index,requested:[row.id],requestedPage:2))
        XCTAssertNil(pad.assistant(for:p.id,index:index,requested:[row.id]))
        func request(_ page:Int = 1,_ model:String = "Example",_ text:String = "First") -> ReviewedPrompt {
            ReviewedPrompt(person:p.id,records:[row.id],page:page,server:ServerChoice(provider:.ollama,model:model),
                           question:"Summarize",excerpts:text)
        }
        let approved = request()
        XCTAssertNotEqual(approved,request(2))
        XCTAssertNotEqual(approved,request(1,"Another model"))
        XCTAssertNotEqual(approved,request(1,"Example","Changed"))
    }

    @MainActor func testPerPersonAndLibraryDraftIsolation() async throws {
        let app = Session(preferences:nil)
        let a = Person("First")
        let b = Person("Second")
        let note = Record(.note,"First note",person:a.id)
        let other = Record(.note,"Other note",person:b.id)
        let library = Library(people:[a,b],records:[note,other])
        await app.activate(LoadedLibrary(library:library))
        let set: Set<UUID> = [note.id,other.id,UUID()]
        app.drafts.visits[a.id] = VisitDraft(selected:set,priority:set,questions:"Visit A",notes:true,birth:false,contacts:true)
        let existing = try XCTUnwrap(app.drafts.visit(for:a.id,index:app.index))
        XCTAssertEqual(existing.selected,[note.id])
        XCTAssertEqual(existing.priority,[note.id])
        XCTAssertNil(app.drafts.visit(for:b.id,index:app.index))
        app.drafts.assistants[a.id] = AssistantDraft(selected:[note.id],sources:[note],provider:.apple,question:"Summarize",
            goal:.summarize,page:nil,preview:"A",truncated:false,output:"A [1]",source:"Local",prompt:"Summary",
            saved:nil,savedContent:"")
        XCTAssertEqual(app.drafts.assistant(for:a.id,index:app.index,requested:[])?.output,"A [1]")
        XCTAssertNil(app.drafts.assistant(for:b.id,index:app.index,requested:[]))
        XCTAssertNil(app.drafts.assistant(for:a.id,index:app.index,requested:[other.id]))
        var changed = note
        changed.notes = "Edited"
        let newIndex = RecordsIndex(Library(people:[a,b],records:[changed,other]),person:a)
        XCTAssertNil(app.drafts.assistant(for:a.id,index:newIndex,requested:[]))
        XCTAssertNil(app.drafts.assistant(for:a.id,index:RecordsIndex(library,person:b),requested:[]))
        await app.activate(LoadedLibrary(library:library))
        XCTAssertTrue(app.drafts.assistants.isEmpty)
        XCTAssertTrue(app.drafts.visits.isEmpty)
    }

    @MainActor func testNavigationKeepsCurrentPageAndCommandsRespectSheets() async throws {
        let app = Session(preferences:nil)
        XCTAssertTrue(CommandStatus(app).disabled)
        await app.activate(LoadedLibrary(library:Library(people:[Person("A")])))
        XCTAssertFalse(CommandStatus(app).disabled)
        let marker = NSObject()
        app.sheetWindows.insert(ObjectIdentifier(marker))
        XCTAssertTrue(CommandStatus(app).disabled)
        app.sheetWindows.removeAll()
        app.go(.prep)
        let token = app.pageToken
        app.go(.prep); app.switchProfile(app.person.id)
        XCTAssertEqual(token,app.pageToken)
        XCTAssertFalse(app.changingProfile)
        app.present(.about)
        XCTAssertTrue(CommandStatus(app).disabled)
        app.push(.updates)
        app.back()
        XCTAssertTrue(CommandStatus(app).disabled)
        app.back()
        XCTAssertFalse(CommandStatus(app).disabled)
        app.go(.trends)
        XCTAssertNotEqual(token,app.pageToken)
        let pages = SectionPage.allCases.compactMap(\.shortcut)
        XCTAssertEqual(Set(pages).count,pages.count)
        XCTAssertEqual(pages.count,12)
        XCTAssertEqual(pages.count,SectionPage.primary.count + SectionPage.records.count + SectionPage.care.count)
        XCTAssertEqual(SectionPage.assistant.shortcut?.key.character,"j")
        XCTAssertTrue(SectionPage.assistant.helpTag.contains("⌘J"))
    }

    @MainActor func testLibraryExtensionsStayOutOfOrdinaryImports() async throws {
        let app = Session(preferences:nil)
        await app.activate(LoadedLibrary(library:Library(people:[Person("First")])))
        for suffix in ["mendgrove","Linden","MENDGROVE"] {
            let url = URL(fileURLWithPath:"/example/Library."+suffix)
            app.receive([url])
            guard case let .restore(source) = app.panels.last?.value else { return XCTFail("Backup treated as a scan") }
            XCTAssertEqual(source,url)
            app.dismiss()
        }
    }

    @MainActor func testMarkdownOpensFormattedAndKeepsOriginalText() async throws {
        let example = "# A title\n\nThe body."
        let data = Data(example.utf8)
        let doc = Document(filename:"Demo.MD",data:data,pages:[example])
        let a = Person("First")
        var note = Record(.document,"First note",person:a.id)
        note.document = doc
        let app = LoadedLibrary(library:Library(people:[a],records:[note]),demoData:[doc.id:data])
        let viewer = DocumentReader()
        await viewer.load(doc,library:app,initial:1)
        XCTAssertEqual(viewer.source,.text)
        XCTAssertEqual(viewer.tab,.preview)
        XCTAssertEqual(viewer.text(doc,on:1),example)
        viewer.tab = .text
        XCTAssertEqual(viewer.original,data)
    }
}
