import Foundation
import XCTest
@testable import MendgroveCore

final class IntakeLifecycleTests: XCTestCase {
    private func folder() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Mendgrove-intake-\(UUID().uuidString)",isDirectory:true)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        addTeardownBlock { try? FileManager.default.removeItem(at:root) }
        return root
    }

    private func report(in root:URL, name:String = "Synthetic.pdf") throws -> (URL,Data) {
        let sample = Samples.family(now:try XCTUnwrap(Day.date("2026-05-17")))
        let file = try XCTUnwrap(sample.index.documents.first(where:{ $0.title == "Lipid panel" })?.document)
        let source = try XCTUnwrap(sample.demoData[file.id])
        let url = root.appendingPathComponent(name)
        try source.write(to:url,options:.withoutOverwriting)
        return (url,source)
    }

    func testPDFToVerifiedReadingsBackupAndRestoreToOtherComputer() async throws {
        let root = try folder()
        let (url,source) = try report(in:root)
        let repository = Repository(directory:root.appendingPathComponent("Mac A"))
        let other = Repository(directory:root.appendingPathComponent("Mac B"))
        XCTAssertNil(try repository.current())
        let household = Samples.family().library.people
        let patient = household[0]
        var open = try await repository.create(patient)
        var library = open.library
        library.people = household
        let allProfiles = try await open.replacing(library)
        XCTAssertEqual(allProfiles.library.people.count,4)
        var file = try FileDraft.inspect(url,person:patient.id,existing:[])
        XCTAssertNil(file.problem)
        XCTAssertFalse(file.inferredDate)
        XCTAssertFalse(file.dateReviewed)
        XCTAssertEqual(file.suggestions.count,3)
        XCTAssertTrue(file.suggestions.allSatisfy { !$0.selected })
        let date = try XCTUnwrap(file.dateSuggestions.first)
        XCTAssertEqual(date.page,1)
        XCTAssertEqual(Day.key(date.date),"2026-05-14")
        file.record.date = date.date
        file.record.title = "Annual lipid panel"
        file.record.source = "Brookside Lab"
        for i in file.suggestions.indices where file.suggestions[i].title.contains("LDL") || file.suggestions[i].title.contains("HDL") {
            file.suggestions[i].selected = true
        }
        let batch = try FileDraft.prepare([file],for:patient.id,in:library)
        XCTAssertEqual(batch.contents.count,1)
        XCTAssertEqual(batch.records.count,3)
        let document = try XCTUnwrap(batch.records.first?.document)
        XCTAssertEqual(batch.contents[document.id],source)
        for row in batch.records.dropFirst() {
            XCTAssertEqual(row.personID,patient.id)
            XCTAssertEqual(row.sourceID,file.record.id)
            XCTAssertEqual(row.sourcePage,1)
            XCTAssertEqual(row.date,date.date)
            XCTAssertEqual(row.source,"Brookside Lab")
        }
        XCTAssertEqual(batch.records.first(where: { $0.title.contains("LDL") })?.reading?.high,100)
        XCTAssertEqual(batch.records.first(where: { $0.title.contains("HDL") })?.reading?.low,40)
        library.records += batch.records
        var removed = Record(.note,"A deleted sample",person:patient.id,notes:"Keep in the trash")
        removed.deleted = .now
        library.records += [removed, Record(.visit,"Exam",person:household[1].id)]
        library.people[3].archived = true
        open = try await allProfiles.replacing(library,adding:batch.contents)
        let store = try XCTUnwrap(open.store)
        let working = try XCTUnwrap(open.url)
        try await store.verify()
        XCTAssertEqual(open.index.trash.count,1)
        XCTAssertEqual(open.index.documents.count,1)
        XCTAssertEqual(open.index.series.count,2)
        XCTAssertEqual(open.index.search("triglycerides").first?.record.id,file.record.id)
        XCTAssertEqual(open.index.search("triglycerides").first?.page,1)
        let spouse = await open.selecting(household[1].id)
        XCTAssertEqual(spouse.index.records.count,1)
        XCTAssertTrue(spouse.index.documents.isEmpty)
        let plain = root.appendingPathComponent("Transfer.mendgrove")
        let protected = root.appendingPathComponent("Protected.mendgrove")
        let password = "synthetic test passphrase"
        try await store.backup(to:plain,password:"")
        try await store.backup(to:protected,password:password)
        XCTAssertFalse(try VaultStore.needsPassword(at:plain))
        XCTAssertTrue(try VaultStore.needsPassword(at:protected))
        await store.close()
        try FileManager.default.removeItem(at:url)
        let reopened = try await repository.open(working)
        let original = try await reopened.original(document)
        XCTAssertEqual(original,source)
        XCTAssertEqual(reopened.library.records,library.records)
        XCTAssertEqual(reopened.library.people,library.people)
        await reopened.store?.close()
        do {
            let (_,failed) = try await Repository.preview(source:protected,password:"intentionally incorrect")
            await failed.close()
            XCTFail("A wrong password was accepted.")
        } catch { XCTAssertEqual(error as? VaultError,.cannotUnlock) }
        let (summary,verified) = try await Repository.preview(source:protected,password:password)
        XCTAssertEqual(summary.records.count,library.records.count)
        XCTAssertTrue(verified.isReadOnly)
        let restored = try await other.restore(verified:verified)
        await verified.close()
        let restoredURL = try XCTUnwrap(restored.url)
        XCTAssertFalse(try VaultStore.needsPassword(at:restoredURL))
        XCTAssertEqual(try other.current()?.resolvingSymlinksInPath().path,restoredURL.resolvingSymlinksInPath().path)
        XCTAssertEqual(restored.library.people,household.enumerated().map { i,item in var value = item; value.archived = i == 3; return value })
        XCTAssertEqual(restored.index.trash.first?.id,removed.id)
        let bytes = try await restored.original(document)
        XCTAssertEqual(bytes,source)
        var changed = restored.library
        changed.records[0].title = "Local change on B"
        let modified = try await restored.replacing(changed)
        await modified.store?.close()
        let (_,unprotected) = try await Repository.preview(source:plain,password:"")
        let second = try await other.restore(verified:unprotected)
        await unprotected.close()
        XCTAssertEqual(try other.locations().count,2)
        XCTAssertNotEqual(second.url,restoredURL)
        XCTAssertEqual(second.library.records,library.records)
        await second.store?.close()
        let first = try await other.open(restoredURL)
        XCTAssertEqual(first.library.records[0].title,"Local change on B")
        await first.store?.close()
        let untouched = try await repository.open(working)
        XCTAssertEqual(untouched.library.records,library.records)
        await untouched.store?.close()
    }

    func testNoImplicitReadingsDuplicateAttachmentScopeAndChangedInput() throws {
        let root = try folder()
        let (url,content) = try report(in:root,name:"Normal 2024_02_29.pdf")
        let a = Person("One"), b = Person("Two")
        let empty = Library(people:[a,b])
        let file = try FileDraft.inspect(url,person:a.id,existing:[])
        XCTAssertTrue(file.inferredDate)
        XCTAssertEqual(Day.key(file.record.date),"2024-02-29")
        let batch = try FileDraft.prepare([file],for:a.id,in:empty)
        XCTAssertEqual(batch.records.count,1)
        let data = Library(people:empty.people,records:batch.records)
        XCTAssertThrowsError(try FileDraft.prepare([file],for:a.id,in:data))
        XCTAssertThrowsError(try FileDraft.prepare([file],for:b.id,in:empty))
        XCTAssertThrowsError(try FileDraft.prepare([file,file],for:a.id,in:empty))
        var other = file
        other.record.personID = b.id
        other.record.id = UUID()
        other.record.document?.id = UUID()
        XCTAssertEqual(try FileDraft.prepare([other],for:b.id,in:data).records.count,1)
        let dup = try FileDraft.inspect(url,person:a.id,existing:[Document.hash(content)])
        XCTAssertFalse(dup.selected)
        XCTAssertNotNil(dup.problem)
        var newer = content
        newer.append(10)
        try newer.write(to:url)
        XCTAssertThrowsError(try FileDraft.prepare([file],for:a.id,in:empty))
        var ignored = file
        ignored.selected = false
        XCTAssertTrue(try FileDraft.prepare([dup,ignored],for:a.id,in:data).contents.isEmpty)
    }

    func testRecentlyDeletedFileBlocksAnotherCopyOnlyForItsOwnerUntilPurged() throws {
        let owner = Person("Sam"), relative = Person("Taylor")
        let bytes = Data("Synthetic report".utf8)
        let input = DocumentInput.capture(name: "Renamed.txt", data: bytes)
        let digest = Document.hash(bytes)
        let draft = try FileDraft.inspect(input, person: owner.id, existing: [])
        var saved = Record(.document, "Original report", person: owner.id)
        saved.document = Document(filename: "Report.txt", data: bytes)
        saved.deleted = .now
        var other = Record(.document, "Different profile", person: relative.id)
        other.document = Document(filename: "Different.txt", data: bytes)
        other.deleted = .now
        var library = Library(people: [owner, relative], records: [other, saved])

        let removed = FileDraft.recentlyDeleted(in: library.records, for: owner.id)
        XCTAssertEqual(removed, [digest: saved.title])
        let match = try FileDraft.inspect(input, person: owner.id, existing: [], recentlyDeleted: removed)
        XCTAssertFalse(match.selected)
        XCTAssertNil(match.record.document)
        XCTAssertTrue(match.inRecentlyDeleted)
        XCTAssertTrue(match.problem?.contains(saved.title) == true)
        XCTAssertTrue(match.problem?.contains("Recently deleted") == true)
        XCTAssertTrue(match.problem?.contains("Restore") == true)
        XCTAssertFalse(match.problem?.contains(other.title) == true)
        XCTAssertThrowsError(try FileDraft.prepare([draft], for: owner.id, in: library)) { error in
            XCTAssertEqual(error.localizedDescription, match.problem)
        }
        // An active match has priority over an older copy in Recently deleted.
        let existing = try FileDraft.inspect(input, person: owner.id, existing: [digest], recentlyDeleted: removed)
        XCTAssertFalse(existing.inRecentlyDeleted)
        XCTAssertEqual(existing.problem, LibraryError.duplicate.localizedDescription)

        // An older library can contain multiple independently linked copies.
        var older = saved
        older.id = UUID()
        older.document?.id = UUID()
        older.title = "Older report"
        library.records.append(older)
        XCTAssertNoThrow(try library.validate())
        XCTAssertEqual(FileDraft.recentlyDeleted(in: library.records, for: owner.id).count, 1)
        library.purge([saved.id])
        XCTAssertThrowsError(try FileDraft.prepare([draft], for: owner.id, in: library))
        library.purge([older.id])
        XCTAssertTrue(FileDraft.recentlyDeleted(in: library.records, for: owner.id).isEmpty)
        let result = try FileDraft.prepare([draft], for: owner.id, in: library)
        XCTAssertEqual(result.contents.values.first, bytes)
        XCTAssertEqual(library.records, [other])
    }

    func testIntakeErrorsStayLocalAndCancelledWorkIsDistinct() async throws {
        let folder = try folder()
        let owner = Person("Test")
        let empty = folder.appendingPathComponent("Empty.txt")
        try Data().write(to:empty)
        for url in [folder,empty,folder.appendingPathComponent("missing.dat")] {
            let skipped = try FileDraft.inspect(url,person:owner.id,existing:[])
            XCTAssertFalse(skipped.selected)
            XCTAssertNotNil(skipped.problem)
            XCTAssertNil(skipped.record.document)
        }
        let fixture = folder.appendingPathComponent("raw.datafile")
        let bytes = Data([0,254,0,2,252,254,124,0,0,0,0,0])
        try bytes.write(to:fixture)
        let kept = try FileDraft.inspect(fixture,person:owner.id,existing:[])
        XCTAssertEqual(kept.record.document?.size,bytes.count)
        let result = try FileDraft.prepare([kept],for:owner.id,in:Library(people:[owner]))
        XCTAssertEqual(result.contents.values.first,bytes)
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try FileDraft.inspect(fixture,person:owner.id,existing:[])
        }
        do { _ = try await cancelled.value; XCTFail() } catch { XCTAssertTrue(error is CancellationError) }
    }

    func testLinkedCandidatesDoNotAttachWithoutSelection() throws {
        let person = Person("One")
        var file = Record(.document,"Report",person:person.id)
        file.document = Document(filename:"review.txt",data:Data([2]),pageCount:2)
        let row = ScanCandidate(title:"Example",value:12,qualifier:"<",unit:"g",low:4,high:8,page:2,line:"Example <12 g")
        let item = SuggestedReading(candidate:row)
        let linked = try item.record(for:file)
        XCTAssertEqual(linked.reading?.status,.qualified)
        XCTAssertEqual(linked.sourcePage,2)
        XCTAssertFalse(item.selected)
        let duplicate = SuggestedReading(candidate:row,linked:[linked])
        XCTAssertTrue(duplicate.existing)
        XCTAssertFalse(duplicate.selected)
        var copy = duplicate
        copy.title = " "
        XCTAssertThrowsError(try copy.record(for:file))
    }

    func testMetadataPreflightDoesNotReadOversizeFileContents() throws {
        let dir = try folder()
        let url = dir.appendingPathComponent("Large.xml")
        let second = dir.appendingPathComponent("Small.txt")
        try Data().write(to:url)
        try Data("X".utf8).write(to:second)
        let handle = try FileHandle(forWritingTo:url)
        try handle.truncate(atOffset:UInt64(VaultStore.maximumAttachmentBytes))
        try handle.close()
        XCTAssertFalse(DocumentInput.needsBatchSelection([.file(url)]))
        XCTAssertTrue(DocumentInput.needsBatchSelection([.file(url),.file(second)]))
        XCTAssertFalse(DocumentInput.needsBatchSelection([.file(second),.file(second)]))
        XCTAssertTrue(DocumentInput.needsBatchSelection(Array(repeating:.file(second),count:301)))
    }

    func testBatchFieldsRespectOriginalEditsSelectionsAndTags() throws {
        let person = Person("Mika")
        var files = try (0...3).map {
            try FileDraft.inspect(.capture(name:"Test-\($0).txt",data:Data("Content \($0)".utf8)),person:person.id,existing:[])
        }
        files[0].record.source = "Original"
        files[0].record.tags = [" Family ","A"]
        files[1].record.detail = "Lab report"
        files[2].selected = false
        files[3].problem = "Unavailable"
        let old = files
        let shared = DocumentFields(source:"New clinic ",category:"Claim",tags:" family, B, b ,")
        XCTAssertFalse(shared.isEmpty)
        XCTAssertTrue(DocumentFields(tags:",, ").isEmpty)
        FileDraft.apply(shared,to:&files)
        XCTAssertEqual(files[0].record.source,"Original")
        XCTAssertEqual(files[0].record.detail,"Claim")
        XCTAssertEqual(files[0].record.tags,[" Family ","A","B"])
        XCTAssertEqual(files[1].record.source,"New clinic")
        XCTAssertEqual(files[1].record.detail,"Lab report")
        XCTAssertEqual(files[2].record,old[2].record)
        XCTAssertEqual(files[3].record,old[3].record)
        FileDraft.apply(DocumentFields(source:"Final",replace:true),to:&files)
        let batch = try FileDraft.prepare(files,for:person.id,in:Library(people:[person]))
        XCTAssertEqual(batch.contents.count,2)
        XCTAssertEqual(batch.records.first?.tags,["Family","A","B"])
        XCTAssertEqual(batch.records.last?.tags,["family","B"])
        XCTAssertEqual(batch.records.map(\.source),["Final","Final"])
        XCTAssertEqual(batch.records.last?.detail,"Lab report")
        XCTAssertEqual(batch.records.map(\.date),old.prefix(2).map(\.record.date))
    }
}
