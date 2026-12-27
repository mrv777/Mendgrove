import Foundation
import XCTest
import MendgroveCore
@testable import Mendgrove

@MainActor final class VisitExportTests: XCTestCase {
    private func fixture() -> (LoadedLibrary, VisitExport.Content) {
        var person = Person("Example One")
        person.birth = "1982-01-17"
        person.emergencyName = "Private contact"
        let other = Person("Example Two")
        let reading = Record(.measurement,"Shown value",person:person.id,notes:"Optional note",reading:Reading(12,"unit"))
        let omit = Record(.note,"Unselected",person:person.id)
        let unrelated = Record(.note,"Other profile",person:other.id)
        let library = Library(people:[person,other],records:[reading,omit,unrelated])
        let snapshot = LoadedLibrary(library:library,revision:UUID())
        let input = VisitExport.Content(personID:person.id,revision:snapshot.revision,indexID:snapshot.index.id,
            pageToken:UUID(),selected:[reading.id],questions:"Example question",birth:false,contacts:false,notes:false)
        return (snapshot,input)
    }

    func testLateResultRequiresSamePersonPageRevisionAndEveryChoice() {
        let (_,input) = fixture()
        let job = VisitExport.Request(format:.pdf,content:input)
        let export = VisitExport.preparing(job)
        XCTAssertTrue(export.accepts(job,current:input))
        func changed(_ edit: (inout VisitExport.Content) -> Void) {
            var next = input
            edit(&next)
            XCTAssertFalse(export.accepts(job,current:next))
        }
        changed { $0.personID = UUID() }
        changed { $0.pageToken = UUID() }
        changed { $0.indexID = UUID() }
        changed { $0.revision = UUID() }
        changed { $0.selected.removeAll() }
        changed { $0.questions = "Revised" }
        changed { $0.notes.toggle() }
        changed { $0.birth.toggle() }
        changed { $0.contacts.toggle() }

        // Returning to the same page or asking twice with identical fields
        // must not publish the first operation's completion over its successor.
        let newer = VisitExport.Request(format:.pdf,content:input)
        XCTAssertFalse(VisitExport.idle.accepts(job,current:input))
        XCTAssertFalse(VisitExport.preparing(newer).accepts(job,current:input))
        XCTAssertFalse(VisitExport.writing(newer).accepts(job,current:input))
    }

    func testSelectedContentAndPrivacyOptionsDriveRenderedData() async throws {
        let (snapshot,input) = fixture()
        for format in [VisitExport.Format.json, .csv] {
            let data = try await VisitExport.Request(format:format,content:input).render(in:snapshot)
            let text = String(decoding:data,as:UTF8.self)
            XCTAssertTrue(text.contains("Shown value"))
            for word in ["Other profile","Unselected","1982-01-17","Private contact","Optional note"] {
                XCTAssertFalse(text.contains(word))
            }
        }
        var included = input
        included.birth = true
        included.contacts = true
        included.notes = true
        let data = try await VisitExport.Request(format:.json,content:included).render(in:snapshot)
        let text = String(decoding:data,as:UTF8.self)
        for word in ["1982-01-17","Private contact","Optional note","Example question"] {
            XCTAssertTrue(text.contains(word))
        }
    }

    func testCancelledOrStaleRequestsCannotProducePartialOutput() async throws {
        let (snapshot,input) = fixture()
        let job = VisitExport.Request(format:.pdf,content:input)
        let task = Task { @MainActor in try await job.render(in:snapshot) }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Cancelled render produced data")
        } catch is CancellationError {}

        var invalid = input
        invalid.selected.insert(try XCTUnwrap(snapshot.library.records.last?.id))
        let switched = await snapshot.selecting(snapshot.library.people[1].id)
        for (content,state) in [(input,switched),(invalid,snapshot)] {
            do {
                _ = try await VisitExport.Request(format:.json,content:content).render(in:state)
                XCTFail("Unexpected output for a different profile or missing record")
            } catch LibraryError.stale {}
        }
    }

    func testFilterChangesImmediatelyInvalidateOpenAndSelectAll() throws {
        let (snapshot,input) = fixture()
        let key = RecordFilter(query:"Shown",kind:nil,indexID:snapshot.index.id)
        let rows = snapshot.index.search(key.query)
        let id = try XCTUnwrap(input.selected.first)
        let hits = RecordMatches(filter:key,rows:rows)
        let chooser = RecordMatches(filter:key,rows:rows.map(\.record))
        let prior = UUID()
        XCTAssertEqual(hits.hit(id,for:key)?.record.id,id)
        XCTAssertEqual(chooser.selectingAll([prior],for:key,maximum:2),[prior,id])
        XCTAssertNil(chooser.selectingAll([prior],for:key,maximum:1))
        XCTAssertEqual(chooser.selectingAll([id],for:key,maximum:1),[id])
        for next in [
            RecordFilter(query:"Other",kind:nil,indexID:key.indexID),
            RecordFilter(query:key.query,kind:.note,indexID:key.indexID),
            RecordFilter(query:key.query,kind:nil,indexID:UUID()),
            RecordFilter(query:key.query,kind:nil,indexID:key.indexID,selected:[id]),
            RecordFilter(query:key.query,kind:nil,indexID:key.indexID,preferred:[id])
        ] {
            XCTAssertNil(hits.hit(id,for:next))
            XCTAssertNil(chooser.selectingAll([],for:next,maximum:800))
        }
    }
}
