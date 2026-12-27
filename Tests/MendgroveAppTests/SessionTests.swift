import AppKit
import XCTest
import UniformTypeIdentifiers
import MendgroveCore
@testable import Mendgrove

final class SessionTests:XCTestCase {
    @MainActor private func session() throws -> Session {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Mendgrove-session-\(UUID().uuidString)",isDirectory:true)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        addTeardownBlock { try? FileManager.default.removeItem(at:root) }
        return Session(repo:Repository(directory:root),preferences:nil)
    }

    @MainActor private func settle(_ condition:() -> Bool) async throws {
        for _ in 0..<300 {
            if condition() { return }
            try await Task.sleep(for:.milliseconds(10))
        }
        XCTFail("Session did not settle")
    }

    @MainActor func testMultipleWorkoutFilesRouteToAReview() async throws {
        let app = try session()
        let urls = ["ride.FIT","swim.tcx","walk.fit"].map { app.repo.directory.appendingPathComponent($0) }
        await app.start()
        app.receive(urls)
        guard case .start(let pending) = app.panels.first?.value else { return XCTFail("Choose a personal library first") }
        XCTAssertEqual(pending,urls)
        let local = try await app.repo.create(Person("Fictional"))
        await app.activate(local)
        app.receive(urls)
        guard case .watchFiles(let files) = app.panels.first?.value else { return XCTFail("Expected watch review") }
        XCTAssertEqual(files,urls)
        app.dismiss()
        app.receive(urls+[app.repo.directory.appendingPathComponent("visit.pdf")])
        guard case .files(let mixed) = app.panels.first?.value else { return XCTFail("Expected mixed document review") }
        XCTAssertEqual(mixed.count,4)
        await app.state.store?.close()
    }

    @MainActor func testStartInSampleThenCreateEditSwitchProfilesAndRestart() async throws {
        let app = try session()
        await app.start()
        XCTAssertTrue(app.isSample)
        XCTAssertFalse(app.loading)
        XCTAssertFalse(app.hasUserLibrary)
        XCTAssertGreaterThan(app.index.records.count,0)
        let adult = Person("Test Adult")
        let child = Person("Test Child",relationship:"Child")
        let local = try await app.repo.create(adult)
        await app.activate(local)
        XCTAssertFalse(app.isSample)
        XCTAssertTrue(app.index.records.isEmpty)
        XCTAssertEqual(app.person.id,adult.id)
        app.new(.allergy)
        XCTAssertTrue(app.showSheet)
        guard case let .edit(record) = app.panels.last?.value else { return XCTFail() }
        var allergy = record
        allergy.title = "Fictional allergy"
        app.save(allergy,close:true)
        try await settle { !app.saving && !app.showSheet }
        XCTAssertEqual(app.index.byID[allergy.id]?.title,allergy.title)
        let firstRevision = app.index.id
        var family = app.library
        family.people.append(child)
        let added = await app.commit(family,selecting:child.id,expected:firstRevision)
        XCTAssertTrue(added)
        XCTAssertEqual(app.person.id,child.id)
        XCTAssertTrue(app.index.records.isEmpty)
        let rejected = await app.commit(local.library,expected:firstRevision)
        XCTAssertFalse(rejected)
        XCTAssertNotNil(app.alert)
        XCTAssertEqual(app.library.people.count,2)
        app.alert = nil
        let reading = Record(.measurement,"Test",person:child.id,reading:Reading(12,"unit",low:4,high:9,qualifier:"<"))
        app.save(reading)
        try await settle { !app.saving && app.index.byID[reading.id] != nil }
        app.new(.measurement,metric:reading)
        guard case let .edit(repeatEntry) = app.panels.last?.value else { return XCTFail() }
        XCTAssertTrue(repeatEntry.reading?.value.isNaN == true)
        XCTAssertEqual(repeatEntry.reading?.unit,reading.reading?.unit)
        XCTAssertNil(repeatEntry.reading?.low)
        XCTAssertNil(repeatEntry.reading?.high)
        XCTAssertEqual(repeatEntry.reading?.qualifier,"")
        app.dismiss()
        app.navigate(.assistant,assistant:[reading.id])
        app.choose(adult.id)
        try await settle { !app.changingProfile }
        XCTAssertTrue(app.assistantSources.isEmpty)
        XCTAssertEqual(app.selectedPage,.home)
        XCTAssertNil(app.index.byID[reading.id])
        XCTAssertNotNil(app.index.byID[allergy.id])
        app.show(reading)
        try await settle { !app.changingProfile && app.showSheet }
        XCTAssertEqual(app.person.id,child.id)
        app.push(.edit(reading))
        XCTAssertEqual(app.panels.count,2)
        app.back()
        XCTAssertEqual(app.panels.count,1)
        app.trash(reading)
        try await settle { !app.saving && !app.showSheet }
        XCTAssertEqual(app.index.trash.first?.id,reading.id)
        await app.state.store?.close()
        let restart = Session(repo:app.repo,preferences:nil)
        await restart.start()
        XCTAssertNil(restart.startupError)
        XCTAssertFalse(restart.isSample)
        XCTAssertEqual(restart.library.people.count,2)
        XCTAssertEqual(restart.library.records.count,2)
        XCTAssertNotNil(restart.library.record(reading.id)?.deleted)
        XCTAssertEqual(restart.person.id,adult.id)
        await restart.state.store?.close()
    }

    @MainActor func testRouteImportsAndGuardAgainstOverwritingWork() async throws {
        let app = try session()
        let file = app.repo.directory.appendingPathComponent("fixture.PdF")
        app.receive([file])
        await app.start()
        guard case let .start(files) = app.panels.last?.value else { return XCTFail() }
        XCTAssertEqual(files,[file])
        let local = try await app.repo.create(Person("Case"))
        await app.activate(local)
        for ext in ["csv","json","tsv","XML","zip","cda","ccda"] {
            let url = file.deletingPathExtension().appendingPathExtension(ext)
            app.receive([url])
            guard case let .structured(source) = app.panels.last?.value else { return XCTFail(ext) }
            XCTAssertEqual(url,source)
            app.dismiss()
        }
        app.receive([file])
        guard case let .files(incoming) = app.panels.last?.value else { return XCTFail() }
        XCTAssertEqual(incoming,[file])
        let backup = file.appendingPathExtension("mendgrove")
        app.receive([backup])
        XCTAssertNotNil(app.alert)
        guard case .files = app.panels.last?.value else { return XCTFail("Replaced existing review") }
        app.dismiss()
        app.alert = nil
        app.receive([backup,file])
        XCTAssertNotNil(app.alert)
        XCTAssertFalse(app.showSheet)
        app.alert = nil
        app.receive([backup])
        guard case let .restore(selected) = app.panels.last?.value else { return XCTFail() }
        XCTAssertEqual(selected,backup)
        await app.state.store?.close()
    }

    @MainActor func testFailedSaveDoesNotPublishAndRapidSelectionUsesLastChoice() async throws {
        let app = try session()
        await app.start()
        let family = app.library, start = app.index.id
        var invalid = family
        invalid.records.append(family.records[0])
        let success = await app.commit(invalid)
        XCTAssertFalse(success)
        XCTAssertNotNil(app.alert)
        XCTAssertEqual(start,app.index.id)
        app.alert = nil
        app.choose(family.people[1].id)
        app.choose(family.people[2].id)
        app.choose(family.people[3].id)
        try await settle { !app.changingProfile }
        XCTAssertEqual(app.person.id,family.people[3].id)
        XCTAssertTrue(app.index.records.allSatisfy { $0.personID == app.person.id })
    }

    @MainActor func testScanAndPasteMemorySource() async throws {
        let app = try session()
        await app.start()
        let sample = app.state
        let source = try XCTUnwrap(sample.index.documents.first(where:{ $0.title == "Lipid panel" })?.document)
        let pdf = try await sample.original(source)
        let input = DocumentInput.capture(name:"Scan 2026-01-01.pdf",data:pdf)
        let file = try FileDraft.inspect(input,person:sample.selected.id,existing:[])
        XCTAssertFalse(file.inferredDate)
        XCTAssertEqual(file.suggestions.count,3)
        XCTAssertNil(file.input.url)
        XCTAssertFalse(file.dateReviewed)
        let batch = try FileDraft.prepare([file],for:sample.selected.id,in:Library(people:[sample.selected]))
        XCTAssertEqual(batch.contents.values.first,pdf)
        XCTAssertThrowsError(try DocumentInput.capture(name:"../scan.pdf",data:pdf).bytes())
        XCTAssertTrue(CaptureReader.accepts(.pdf))
        XCTAssertTrue(CaptureReader.accepts(.tiff))
        XCTAssertTrue(CaptureReader.accepts(NSPasteboard.PasteboardType(UTType.heic.identifier)))
        XCTAssertFalse(CaptureReader.accepts(.string))
        XCTAssertFalse(CaptureReader.accepts(nil))
        app.receiveCapture([input])
        guard case .capture = app.panels.first?.value else { return XCTFail() }
    }

    @MainActor func testSystemCaptureCallbackOnPrivatePasteboard() async throws {
        guard ProcessInfo.processInfo.environment["MENDGROVE_TEST_HARDWARE"] == "1" else {
            throw XCTSkip("Optional macOS pasteboard service integration. Set MENDGROVE_TEST_HARDWARE=1.")
        }
        let app = try session()
        await app.start()
        let source = try XCTUnwrap(app.index.documents.first?.document)
        let content = try await app.state.original(source)
        let temporaryBoard = NSPasteboard.withUniqueName()
        defer { temporaryBoard.releaseGlobally() }
        temporaryBoard.clearContents()
        let object = NSPasteboardItem()
        object.setData(Data([255,0,255]),forType:.png)
        object.setData(content,forType:.pdf)
        XCTAssertTrue(temporaryBoard.writeObjects([object]))
        let control = CaptureControl.ScanButton(frame:.zero)
        control.session = app
        XCTAssertTrue((control.validRequestor(forSendType:nil,returnType:.pdf) as? CaptureControl.ScanButton) === control)
        XCTAssertTrue(control.readSelection(from:temporaryBoard))
        guard case let .capture(items) = app.panels.first?.value else { return XCTFail() }
        XCTAssertEqual(items.count,1)
        XCTAssertEqual(items[0].fileExtension,"pdf")
        XCTAssertEqual(try items[0].bytes(),content)
        app.dismiss()
        temporaryBoard.clearContents()
        temporaryBoard.setString("text only",forType:.string)
        XCTAssertFalse(control.readSelection(from:temporaryBoard))
        XCTAssertTrue(app.panels.isEmpty)
        XCTAssertNotNil(app.alert)
    }

    @MainActor func testCreateAndReviewIsOneTransitionForEveryInputKind() async throws {
        let app = try session()
        await app.start()
        let url = app.repo.directory.appendingPathComponent("Synthetic.pdf")
        let capture = DocumentInput.capture(name:"Sample scan.png",data:Data([1,2,3]))
        app.receiveCapture([capture])
        let person = Person("Example person")
        app.createLibrary(person,pending:.captures([capture]))
        XCTAssertEqual(app.phase,.replacing(.creating))
        XCTAssertTrue(app.commandsDisabled)
        app.useSample()
        app.choose(app.library.people[1].id)
        app.createLibrary(Person("Other"),pending:.files([url]))
        XCTAssertEqual(app.phase,.replacing(.creating))
        try await settle { app.phase == .ready && app.person.id == person.id }
        XCTAssertFalse(app.isSample)
        XCTAssertEqual(app.panels.count,1)
        guard case .capture(let inputs) = app.panels.first?.value else { return XCTFail("Lost scan during handoff") }
        XCTAssertEqual(try inputs.first?.bytes(),Data([1,2,3]))
        XCTAssertEqual(try app.repo.locations().count,1)
        app.dismiss()
        let another = Person("Different person")
        app.present(.start([url]))
        app.createLibrary(another,pending:.files([url]))
        try await settle { app.phase == .ready && app.person.id == another.id }
        guard case .files(let items) = app.panels.first?.value else { return XCTFail("Lost file during handoff") }
        XCTAssertEqual(items,[url])
        XCTAssertEqual(try app.repo.locations().count,2)
        let dir = app.repo.directory
        guard case .studyFiles = IncomingRecords.study([dir]).review else { return XCTFail("Lost explicit CT selection") }
        guard case .folder = IncomingRecords.files([dir]).review else { return XCTFail("Folder incorrectly routed") }
        XCTAssertNil(IncomingRecords.files([]).review)
        await app.state.store?.close()
    }

    @MainActor func testLocalSheetBlocksIncomingFilesAndSelectionCanReturnToTheOriginalProfile() async throws {
        let app = try session()
        await app.start()
        let marker = NSObject()
        app.sheetWindows.insert(ObjectIdentifier(marker))
        app.receive([app.repo.directory.appendingPathComponent("Example.mendgrove")])
        XCTAssertFalse(app.showSheet)
        XCTAssertNotNil(app.alert)
        app.alert = nil
        app.sheetWindows.removeAll()
        let original = app.person.id
        let next = app.library.people[1].id
        app.switchProfile(next)
        XCTAssertEqual(app.phase,.selecting(next))
        app.switchProfile(original)
        XCTAssertEqual(app.phase,.selecting(original))
        try await settle { app.phase == .ready }
        XCTAssertEqual(app.person.id,original)
    }

    @MainActor func testRestoreRequiresOneVerifiedPreviewAndCanRecoverFromWrongPassword() async throws {
        let app = try session()
        await app.start()
        let local = try await app.repo.create(Person("Test subject"))
        await app.activate(local)
        let copy = app.repo.directory.deletingLastPathComponent().appendingPathComponent("\(UUID()).mendgrove")
        addTeardownBlock { try? FileManager.default.removeItem(at:copy) }
        let plan = try await local.backupPlan()
        let secret = "Fictional test passphrase"
        try await plan.write(to:copy,password:secret)
        app.present(.restore(copy))
        let flow = RestoreFlow()
        flow.choose(copy)
        flow.cancel()
        XCTAssertNil(flow.url)
        XCTAssertNil(flow.summary)
        flow.choose(copy)
        try await settle { flow.locked }
        flow.password = "Different test passphrase"
        flow.unlock()
        try await settle { !flow.busy }
        XCTAssertTrue(flow.locked)
        XCTAssertNotNil(flow.issue)
        XCTAssertNil(flow.summary)
        XCTAssertTrue(flow.password.isEmpty)
        flow.restore(in:app)
        XCTAssertFalse(flow.restoring)
        flow.password = secret
        flow.unlock()
        try await settle { flow.summary != nil || !flow.busy }
        XCTAssertNil(flow.issue)
        XCTAssertEqual(flow.summary?.people.first?.id,local.selected.id)
        XCTAssertFalse(flow.locked)
        flow.restore(in:app)
        flow.restore(in:app)
        XCTAssertTrue(flow.restoring)
        flow.cancel()
        try await settle { !flow.restoring && !app.showSheet }
        XCTAssertNil(flow.url)
        XCTAssertEqual(app.phase,.ready)
        XCTAssertNotEqual(app.state.url,local.url)
        XCTAssertEqual(app.person.id,local.selected.id)
        XCTAssertEqual(try app.repo.locations().count,2)
        await app.state.store?.close()
    }
}

extension SessionTests {
    @MainActor func testQueuedBackupSurvivesAMissingLastLibrary() async throws {
        let app = try session()
        let root = app.repo.directory
        try "Missing.mendgrove".write(to: root.appendingPathComponent("Current"), atomically: true, encoding: .utf8)
        let backup = root.appendingPathComponent("Recovery.mendgrove")
        app.receive([backup])
        await app.start()
        XCTAssertNotNil(app.startupError)
        guard case .restore(let file) = app.panels.last?.value else { return XCTFail("Backup was dropped on startup") }
        XCTAssertEqual(file, backup)
        app.dismiss()
        await app.start()
        XCTAssertTrue(app.panels.isEmpty)
    }

    @MainActor func testTransferApprovalIsBoundToGroupingPanelAndRevision() async throws {
        let app = try session()
        await app.start()
        let row = try XCTUnwrap(app.index.records.first { $0.sourceID != nil && $0.reading != nil })
        let source = try XCTUnwrap(row.sourceID)
        let original = app.person.id
        let target = app.library.people[1].id
        app.present(.transfer(row.id))
        let flow = TransferFlow()
        flow.select(target)
        flow.prepare(row.id, withSource: true, in: app)
        try await settle { flow.canMove(in: app) }
        XCTAssertGreaterThan(try XCTUnwrap(flow.plan).entries.count, 1)
        flow.prepare(row.id, withSource: false, in: app)
        XCTAssertNil(flow.plan)
        XCTAssertFalse(flow.canMove(in: app))
        flow.move(in: app)
        XCTAssertFalse(flow.moving)
        flow.prepare(row.id, withSource: true, in: app)
        flow.prepare(row.id, withSource: false, in: app)
        try await settle { flow.canMove(in: app) }
        XCTAssertEqual(flow.plan?.entries.count, 1)
        let saved = await app.commit(app.library)
        XCTAssertTrue(saved)
        XCTAssertFalse(flow.canMove(in: app))
        flow.move(in: app)
        XCTAssertFalse(flow.moving)
        flow.prepare(row.id, withSource: true, in: app)
        try await settle { flow.canMove(in: app) }
        app.present(.transfer(row.id))
        flow.move(in: app)
        XCTAssertFalse(flow.moving)
        flow.prepare(row.id, withSource: false, in: app)
        try await settle { flow.canMove(in: app) }
        flow.move(in: app)
        XCTAssertTrue(flow.moving)
        flow.select(app.library.people[2].id)
        flow.prepare(row.id, withSource: true, in: app)
        flow.move(in: app)
        XCTAssertEqual(flow.target, target)
        try await settle { !flow.moving }
        XCTAssertEqual(app.person.id, target)
        XCTAssertEqual(app.library.record(source)?.personID, original)
        XCTAssertEqual(app.library.record(row.id)?.personID, target)
        XCTAssertNil(app.library.record(row.id)?.sourceID)
        XCTAssertFalse(app.showSheet)
    }

    @MainActor func testTransferCanceledOrReplacedPanelCannotCommit() async throws {
        let app = try session()
        await app.start()
        let row = try XCTUnwrap(app.index.documents.first)
        let flow = TransferFlow()
        app.present(.transfer(row.id))
        flow.prepare(row.id, withSource: true, in: app)
        flow.select(app.library.people[1].id)
        flow.cancel()
        XCTAssertNil(flow.plan)
        flow.prepare(row.id, withSource: true, in: app)
        try await settle { flow.canMove(in: app) }
        let revision = app.index.id
        flow.move(in: app)
        app.present(.about)
        try await settle { !flow.moving }
        XCTAssertEqual(app.index.id, revision)
        XCTAssertFalse(flow.canMove(in: app))
        XCTAssertNotNil(flow.issue)
        guard case .about = app.panels.last?.value else { return XCTFail("A late move replaced the new sheet") }
    }
}
