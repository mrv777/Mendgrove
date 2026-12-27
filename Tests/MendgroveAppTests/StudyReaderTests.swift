#if DEBUG
import AppKit
import XCTest
import MendgroveCore
@testable import Mendgrove

final class StudyReaderTests:XCTestCase {
    @MainActor func testReviewSessionsNeverReuseLocalLibraryOrSettings() throws {
        let a = ReviewRunner.sampleSession()
        let b = ReviewRunner.sampleSession()
        XCTAssertNotEqual(a.repo.directory, Repository().directory)
        XCTAssertNotEqual(a.repo.directory, b.repo.directory)
        XCTAssertFalse(a.hasUserLibrary)
        let prefs = try XCTUnwrap(a.preferences)
        XCTAssertFalse(prefs === UserDefaults.standard)
        XCTAssertFalse(prefs === b.preferences)
        // Exercise the same suite lookup as @AppStorage. Named volatile
        // domains are process-wide and are unrelated to the suite name.
        let key = "releaseRepository"
        prefs.set("fictional/example", forKey: key)
        defer { prefs.removeObject(forKey: key) }
        XCTAssertEqual(prefs.string(forKey: key), "fictional/example")
        XCTAssertNil(b.preferences?.string(forKey: key))
    }

    @MainActor func testExportRequiresDisplayedSourceAndOriginalViewer() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:root) }
        let sample = try ReviewExamples.imagingAndLabs(root:root)
        let app = Session(repo:Repository(directory:root),preferences:nil,initial:sample)
        let row = try XCTUnwrap(app.index.documents.first { $0.document?.study != nil })
        let document = try XCTUnwrap(row.document)
        let info = try XCTUnwrap(document.study)
        let reader = StudyReader(info:info,initialPage:2)
        app.show(row,page:2)
        await reader.open(document,state:sample)
        XCTAssertNil(reader.visibleSource)
        XCTAssertNil(reader.exportSource(for:row,in:app,slice:true))
        await reader.render(reader.request)
        let file = try XCTUnwrap(reader.exportSource(for:row,in:app,slice:true))
        XCTAssertEqual(file.offset,1)
        let bytes = try await reader.originalBytes(for:file,record:row,in:app)
        let original = try await sample.original(document)
        let archive = try StudyArchive(original)
        XCTAssertEqual(file.filename,archive.entries[info.order[1]].name)
        XCTAssertEqual(bytes,try archive.data(at:info.order[1]))
        XCTAssertEqual(try DICOMSlice(bytes).instance,info.firstInstance + 1)

        // The canvas retains slice 2 while the slider requests slice 3.
        reader.position = 2
        XCTAssertEqual(reader.frame?.location.offset,1)
        XCTAssertNil(reader.visibleSource)
        XCTAssertNil(reader.exportSource(for:row,in:app,slice:true))
        await reader.render(reader.request)
        XCTAssertEqual(reader.visibleSource,2)
        do {
            _ = try await reader.originalBytes(for:file,record:row,in:app)
            XCTFail("An old slice remained exportable")
        } catch LibraryError.stale {}
        reader.plane = .front
        await reader.render(reader.request)
        XCTAssertNil(reader.visibleSource)
        XCTAssertNil(reader.exportSource(for:row,in:app,slice:true))
        let zip = try XCTUnwrap(reader.exportSource(for:row,in:app,slice:false))
        let zipBytes = try await reader.originalBytes(for:zip,record:row,in:app)
        XCTAssertEqual(zipBytes,original)

        reader.plane = .source
        reader.position = 1
        await reader.render(reader.request)
        XCTAssertEqual(reader.exportSource(for:row,in:app,slice:true),file)
        let cancelled = Task { @MainActor in try await reader.originalBytes(for:file,record:row,in:app) }
        cancelled.cancel()
        do {
            _ = try await cancelled.value
            XCTFail("Cancelled extraction returned a file")
        } catch is CancellationError {}
        app.dismiss()
        XCTAssertNil(reader.exportSource(for:row,in:app,slice:true))
        app.show(row,page:2)
        XCTAssertNotEqual(reader.exportSource(for:row,in:app,slice:true),file)
        do {
            _ = try await reader.originalBytes(for:zip,record:row,in:app)
            XCTFail("Reopening the same study revived an old export")
        } catch LibraryError.stale {}

        let other = Person("Another profile")
        var family = sample.library
        family.people.append(other)
        await app.activate(LoadedLibrary(library:family,selectedID:other.id))
        app.present(.detail(row.id,2))
        XCTAssertNil(reader.exportSource(for:row,in:app,slice:false))
        XCTAssertNil(reader.exportSource(for:row,in:app,slice:true))
    }

    @MainActor func testPhantomNavigation() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:root) }
        let data = try ReviewExamples.imagingAndLabs(root:root)
        let record = try XCTUnwrap(data.index.documents.first { $0.document?.study != nil })
        let document = try XCTUnwrap(record.document)
        let info = try XCTUnwrap(document.study)
        XCTAssertTrue(info.permitsVolume)
        let feed = try ActivityFeed(data.index.history,index:data.index,group:true,includeReadings:true)
        guard case .study(let files)? = feed.groups[record.id] else { return XCTFail("Missing study group") }
        XCTAssertEqual(files,4)
        for linked in data.index.documents where linked.sourceID == record.id {
            XCTAssertFalse(feed.records.contains(linked))
            XCTAssertNotNil(data.index.byID[linked.id])
        }
        let digest = OverviewDigest(index:data.index,pins:[])
        XCTAssertTrue(digest.showLabsFirst)
        XCTAssertEqual(digest.studies,[record])
        XCTAssertEqual(digest.recentLabs.map { $0.records.count },[90,42])

        let reader = StudyReader(info:info,initialPage:record.startingPage)
        XCTAssertNil(reader.request)
        XCTAssertEqual(reader.position,info.count / 2)
        await reader.open(document,state:data)
        XCTAssertNil(reader.error)
        XCTAssertTrue(reader.ready)
        await reader.render(reader.request)
        let source = try XCTUnwrap(reader.frame)
        XCTAssertEqual(source.raster.width,info.width)
        XCTAssertEqual(source.raster.height,info.height)
        XCTAssertEqual(source.location.plane,.source)
        reader.pick(CGPoint(x:0.25,y:0.75))
        XCTAssertTrue(reader.guides)
        XCTAssertEqual(reader.x,info.width/4)
        XCTAssertEqual(reader.y,info.height*3/4)
        let oldRequest = reader.request
        reader.plane = .front
        await reader.render(reader.request)
        let front = try XCTUnwrap(reader.frame)
        XCTAssertEqual(front.location,StudyLocation(plane:.front,offset:info.height*3/4))
        XCTAssertEqual(front.raster.height,info.count)
        XCTAssertEqual(front.raster.width,info.width)
        XCTAssertEqual(reader.crosshair.y,0.5,accuracy:0.0001)
        reader.pick(CGPoint(x:0.75,y:0))
        XCTAssertEqual(reader.z,info.count-1)
        reader.plane = .side
        await reader.render(reader.request)
        await reader.render(oldRequest)
        let side = try XCTUnwrap(reader.frame)
        XCTAssertEqual(side.location.plane,.side)
        XCTAssertEqual(side.raster.height,info.count)
        XCTAssertEqual(side.raster.width,info.height)
        XCTAssertEqual(side.location.offset,info.width*3/4)
        reader.pick(CGPoint(x:1.5,y:1.5))
        XCTAssertEqual(reader.y,info.height-1)
        XCTAssertEqual(reader.z,0)
        reader.position = -10
        XCTAssertEqual(reader.x,0)
        reader.position = Int.max
        XCTAssertEqual(reader.x,info.width-1)
        reader.zoom = 2.7
        reader.override = StudyWindow(center:800,width:2100)
        await reader.render(reader.request)
        XCTAssertEqual(reader.frame?.window,reader.override)
        reader.reset()
        XCTAssertEqual(reader.x,info.width/2)
        XCTAssertEqual(reader.y,info.height/2)
        XCTAssertEqual(reader.z,info.count/2)
        XCTAssertNil(reader.override)
        XCTAssertFalse(reader.guides)
        XCTAssertEqual(reader.zoom,1)
    }
}
#endif
