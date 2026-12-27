import XCTest
import Foundation
@testable import MendgroveCore

final class TransferTests: XCTestCase {
    func testFamilyCorrectionMovesOriginalAndLinkedHistoryInOneSave() async throws {
        var sample = Samples.family()
        let owner = sample.selected, child = sample.library.people[2]
        let doc = try XCTUnwrap(sample.index.documents.first { $0.title == "Lipid panel" })
        let source = try XCTUnwrap(doc.document)
        let first = try await sample.original(source)
        var family = sample.library
        let i = try XCTUnwrap(family.records.firstIndex { $0.sourceID == doc.id })
        family.records[i].deleted = .now
        sample = try await sample.replacing(family)
        let plan = try TransferPlan(in:family,id:doc.id,withSource:false)
        XCTAssertTrue(plan.grouped)
        XCTAssertEqual(plan.entries.count,4)
        XCTAssertEqual(plan.archivedCount,1)
        let corrected = try plan.moving(to:child.id)
        try corrected.validate()
        let displayed = try await sample.replacing(corrected,selecting:child.id)
        XCTAssertEqual(displayed.index.trash.count,1)
        XCTAssertEqual(displayed.index.byID[doc.id]?.document?.digest,source.digest)
        XCTAssertEqual(displayed.index.records.filter { $0.sourceID == doc.id }.count,2)
        let read = try await displayed.original(source)
        XCTAssertEqual(read,first)
        let previous = await displayed.selecting(owner.id)
        XCTAssertNil(previous.index.byID[doc.id])
        XCTAssertTrue(previous.index.records.filter { $0.sourceID == doc.id }.isEmpty)
        XCTAssertEqual(previous.library.attachmentIDs,family.attachmentIDs)
        XCTAssertEqual(family.record(doc.id)?.personID,owner.id)
    }

    func testMoveJustOneReadingDetachesOnlyTheSelectedLink() throws {
        let state = Samples.family()
        let source = try XCTUnwrap(state.index.documents.first { $0.title == "Lipid panel" })
        let row = try XCTUnwrap(state.index.records.first { $0.sourceID == source.id && $0.reading != nil })
        let plan = try TransferPlan(in:state.library,id:row.id,withSource:false)
        XCTAssertEqual(plan.entries.count,1)
        XCTAssertTrue(plan.detaching)
        let target = state.library.people[1].id
        let edited = try plan.moving(to:target)
        let reading = try XCTUnwrap(edited.record(row.id))
        XCTAssertNil(reading.sourceID)
        XCTAssertNil(reading.sourcePage)
        XCTAssertEqual(reading.reading,row.reading)
        XCTAssertEqual(edited.record(row.sourceID)?.personID,state.selected.id)
        XCTAssertEqual(edited.records.filter { $0.sourceID == row.sourceID }.count,2)
        XCTAssertEqual(reading.personID,target)
        try edited.validate()
        let entire = try TransferPlan(in:state.library,id:row.id,withSource:true)
        XCTAssertEqual(entire.entries.count,4)
        XCTAssertFalse(entire.detaching)
    }

    func testTransferGroupCountsIncludeTextResultsFromOneOfTwoSameDayPDFs() throws {
        let app = Samples.family()
        let document = try XCTUnwrap(app.index.documents.first { $0.title == "Metabolic panel" })
        let fasting = try XCTUnwrap(app.index.records.first { $0.kind == .labText && $0.sourceID == document.id })
        let source = try TransferPlan(in:app.library,id:fasting.id,withSource:true)
        XCTAssertEqual(source.entries.count,10)
        let moved = try source.moving(to:app.library.people[1].id)
        try moved.validate()
        XCTAssertEqual(moved.records.filter { $0.sourceID == document.id && $0.personID == app.library.people[1].id }.count,9)
        XCTAssertEqual(moved.records.filter { $0.title == "Lipid panel" && $0.personID == app.selected.id }.count,1)
    }

    func testTransferBlocksDuplicatesMissingAndArchivedTargets() throws {
        let state = Samples.family()
        let doc = try XCTUnwrap(state.index.documents.first)
        var family = state.library
        let other = family.people[1].id
        var duplicate = doc
        duplicate.id = UUID();duplicate.personID = other;duplicate.document?.id = UUID()
        family.records.append(duplicate)
        family.people[2].archived = true
        let plan = try TransferPlan(in:family,id:doc.id,withSource:true)
        for target in [other,doc.personID,family.people[2].id,UUID()] {
            XCTAssertThrowsError(try plan.moving(to:target))
        }
        XCTAssertThrowsError(try TransferPlan(in:family,id:UUID(),withSource:false))
    }

    func testSeparatingTwoOccurrencesCannotLeaveAnInterprofilePointer() throws {
        let first = Person("A"), second = Person("B")
        var event = Record(.appointment,"Annual exam",person:first.id)
        event.recurrence = .yearly
        var data = Library(people:[first,second],records:[event])
        try data.setCompleted(event.id,done:true)
        let next = try XCTUnwrap(data.record(event.id)?.nextID)
        let move = try TransferPlan(in:data,id:next,withSource:false)
        XCTAssertTrue(move.separatesRecurrence)
        let new = try move.moving(to:second.id)
        XCTAssertNil(new.record(event.id)?.nextID)
        XCTAssertEqual(new.record(event.id)?.recurrence,.never)
        XCTAssertEqual(new.record(next)?.recurrence,.yearly)
        XCTAssertEqual(new.record(next)?.personID,second.id)
        try new.validate()
    }

    func testDocumentSearchCacheInvalidatesEditedPageAndDoesntMakeHiddenExcerpts() throws {
        let owner = Person("One")
        var row = Record(.document,"Statement",person:owner.id,detail:"Lab")
        row.document = Document(filename:"report.pdf",data:Data([1]),pageCount:2,pages:["Title","Fünf µg/dL"])
        let index = RecordsIndex(Library(people:[owner],records:[row]),person:owner)
        for _ in 0..<3 {
            XCTAssertEqual(index.search("FUNF").first?.page,2)
            XCTAssertEqual(index.search("funf",excerpts:false).first?.excerpt,"")
            XCTAssertTrue(index.search("funf",documentCategory:"Other").isEmpty)
            XCTAssertEqual(index.search("statement",documentCategory:"Lab").first?.record.id,row.id)
            XCTAssertTrue(index.search("",documentCategory:"Other").isEmpty)
        }
        row.document?.pages[1] = "Secónd result"
        let revised = RecordsIndex(Library(people:[owner],records:[row]),person:owner,previous:index)
        XCTAssertTrue(revised.search("funf").isEmpty)
        XCTAssertEqual(revised.search("second").first?.excerpt,"Secónd result")
        XCTAssertEqual(index.search("funf").first?.excerpt,"Fünf µg/dL")
    }
}

extension TransferTests {
    func testStudyWithAttachedReportsAndNotes() throws {
        let p = Person("Avery"),q = Person("Robin")
        var a = Record(.document,"Study",person:p.id)
        a.document = Document(filename:"Study.zip",data:Data([1]))
        var b = Record(.document,"Report",person:p.id)
        b.document = Document(filename:"Report.pdf",data:Data([2]))
        b.sourceID = a.id
        var note = Record(.note,"Question",person:p.id)
        note.sourceID = b.id
        let data = Library(people:[p,q],records:[a,b,note])
        try data.validate()
        for id in [a.id,b.id,note.id] {
            let together = try TransferPlan(in:data,id:id,withSource:true)
            XCTAssertEqual(together.entries.count,3)
            XCTAssertEqual(together.source?.id,a.id)
            let moved = try together.moving(to:q.id)
            XCTAssertTrue(moved.records.allSatisfy { $0.personID == q.id })
            try moved.validate()
        }
        let subtree = try TransferPlan(in:data,id:b.id,withSource:false)
        XCTAssertTrue(subtree.detaching)
        let moved = try subtree.moving(to:q.id)
        XCTAssertEqual(moved.record(a.id)?.personID,p.id)
        XCTAssertNil(moved.record(b.id)?.sourceID)
        XCTAssertEqual(moved.record(note.id)?.sourceID,b.id)
        try moved.validate()
        a.sourceID = b.id
        XCTAssertThrowsError(try Library(people:[p],records:[a,b]).validate())
    }
}

extension TransferTests {
    func testMoveReconcilesOnlyTheOriginalPersonsPins() throws {
        var origin = Person("Alex")
        var destination = Person("Taylor")
        var doc = Record(.document, "Report", person: origin.id)
        doc.document = Document(filename: "Example.pdf", data: Data([1]))
        var result = Record(.measurement, "Score", person: origin.id, reading: Reading(5, "U"))
        result.sourceID = doc.id
        let other = Record(.measurement, "Distance", person: origin.id, reading: Reading(7, "km"))
        var prior = other
        prior.id = UUID()
        prior.deleted = .now
        let destinationRow = Record(.measurement, "Water", person: destination.id, reading: Reading(2, "L"))
        origin.pins = [try XCTUnwrap(result.metric), try XCTUnwrap(other.metric)]
        destination.pins = [try XCTUnwrap(destinationRow.metric)]
        let library = Library(people: [origin, destination], records: [doc, result, other, prior, destinationRow])
        let grouped = try TransferPlan(in: library, id: result.id, withSource: true).moving(to: destination.id)
        XCTAssertEqual(grouped.person(origin.id)?.pins, [origin.pins[1]])
        XCTAssertEqual(grouped.person(destination.id)?.pins, destination.pins)
        let one = try TransferPlan(in: grouped, id: other.id, withSource: false).moving(to: destination.id)
        XCTAssertEqual(one.person(origin.id)?.pins, [origin.pins[1]], "The reading in Recently deleted is still restorable")
        XCTAssertEqual(one.person(destination.id)?.pins, destination.pins)
        try one.validate()
    }

    func testMoveIdentifiesDuplicateInTargetTrash() throws {
        let owner = Person("Alex"), relative = Person("Taylor")
        var file = Record(.document, "Example", person: owner.id)
        file.document = Document(filename: "Example.pdf", data: Data([9]))
        var copy = Record(.document, "Other title", person: relative.id)
        copy.document = Document(filename: "Other.pdf", data: Data([9]))
        copy.deleted = .now
        let library = Library(people: [owner, relative], records: [file, copy])
        let plan = try TransferPlan(in: library, id: file.id, withSource: true)
        XCTAssertThrowsError(try plan.moving(to: relative.id)) { error in
            XCTAssertTrue(error.localizedDescription.contains("Recently deleted"))
        }
        XCTAssertEqual(library.record(file.id)?.personID, owner.id)
    }

    func testDocumentCategoryIsOnlyAppliedToDocumentsWithOrWithoutTerms() {
        let owner = Person("Casey")
        var file = Record(.document, "Example report", person: owner.id, detail: "Lab")
        file.document = Document(filename: "Example.pdf", data: Data([1]))
        let note = Record(.note, "Example note", person: owner.id, detail: "Lab")
        let index = RecordsIndex(Library(people: [owner], records: [file, note]), person: owner)
        for query in ["", "example", "   "] {
            XCTAssertEqual(index.search(query, documentCategory: "Lab").map(\.id), [file.id])
            XCTAssertTrue(index.search(query, kind: .note, documentCategory: "Lab").isEmpty)
            XCTAssertEqual(index.search(query, kind: .note).map(\.id), [note.id])
        }
    }
}
