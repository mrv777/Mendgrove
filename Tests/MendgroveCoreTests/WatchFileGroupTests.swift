import Foundation
import XCTest
@testable import MendgroveCore

final class WatchFileGroupTests:XCTestCase {
    private typealias F = FITFixture
    private typealias Plan = StructuredReviewPlan
    private let person = Person("Taylor")
    private var folder:URL!
    private var library:Library { Library(people:[person]) }
    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("MendgroveGroup-\(UUID().uuidString)",isDirectory:true)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
    }
    override func tearDownWithError() throws {
        if let folder { try FileManager.default.removeItem(at:folder) }
    }

    private func write(_ name:String,_ bytes:Data) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try bytes.write(to:url)
        return url
    }
    private func pulse(_ start:Int,_ hr:UInt8) -> Data {
        var stream = F.identity(28)
        stream += F.definition(103,fields:[(253,4,0x86),(0,4,0x86)])
        stream += [0]
        stream += F.bytes(start,4)
        stream += F.bytes(start,4)
        stream += F.definition(55,fields:[(253,4,0x86),(27,1,2)])
        stream += [0]
        stream += F.bytes(start,4)
        stream += [hr]
        return F.packet(stream)
    }

    private var ride:Data { Data("""
        <TrainingCenterDatabase><Activities><Activity Sport="Biking">
        <Id>2026-05-12T10:01:02Z</Id>
        <Lap StartTime="2026-05-12T10:01:02Z">
        <TotalTimeSeconds>600</TotalTimeSeconds><DistanceMeters>3800</DistanceMeters>
        <Track><Trackpoint><Position><LatitudeDegrees>44.121212</LatitudeDegrees></Position></Trackpoint></Track>
        </Lap></Activity></Activities></TrainingCenterDatabase>
        """.utf8) }

    func testReviewLinkAndReopenAcrossTypesAndDuplicateFiles() async throws {
        let a = try write("run.fit",F.activity()), b = try write("bike.TCX",ride)
        let copy = try write("run-copy.FIT",F.activity())
        let urls = [a,b,copy]
        let plan = try Plan(.watchFiles(urls),destination:person,library:library)
        XCTAssertEqual(plan.format,"FIT + TCX")
        XCTAssertEqual(plan.watchFileCount,2)
        XCTAssertEqual(plan.items.count,5)
        XCTAssertTrue(plan.warnings.contains { $0.contains("identical copies") })
        let batch = try plan.batch(for:0)
        XCTAssertTrue(batch.needsIdentityCheck)
        XCTAssertThrowsError(try plan.prepare(batch,selected:batch.eligible,identityConfirmed:false,markActive:false,
                                              linkOriginal:true,in:library))
        let save = try plan.prepare(batch,selected:batch.eligible,identityConfirmed:true,markActive:false,linkOriginal:true,in:library)
        XCTAssertEqual(save.originals.count,2)
        try save.library.validate()
        let repo = Repository(directory:folder.appendingPathComponent("Storage",isDirectory:true))
        let first = try await repo.create(person)
        let committed = try await first.replacing(save.library,adding:save.originals)
        let url = try XCTUnwrap(committed.url)
        await committed.store?.close()
        let opened = try await repo.open(url)
        XCTAssertEqual(opened.index.documents.count,2)
        XCTAssertTrue(opened.index.search("44.121212").isEmpty)
        for item in opened.index.records where item.reading != nil {
            let target = try XCTUnwrap(item.sourceID.flatMap { opened.index.byID[$0] })
            let data = try await opened.original(try XCTUnwrap(target.document))
            XCTAssertEqual(data,item.source?.contains("FIT") == true ? F.activity():ride)
        }
        let again = try Plan(.watchFiles([b,a]),destination:person,library:opened.library)
        XCTAssertEqual(try again.batch(for:0).duplicates.count,5)
        let single = try Plan(.file(b),destination:person,library:opened.library)
        XCTAssertTrue(try single.batch(for:0).eligible.isEmpty)
        await opened.store?.close()
    }

    func testCombinedDayHasNoFalseSingleOriginal() throws {
        let a = try write("early.fit",pulse(F.start,60))
        let b = try write("late.fit",pulse(F.start+30,66))
        let c = try write("next.fit",pulse(F.start+86400,71))
        let plan = try Plan(.watchFiles([a,b,c]),destination:person,library:library)
        let batch = try plan.batch(for:0)
        XCTAssertEqual(batch.eligible.count,2)
        XCTAssertEqual(plan.items.map(\.value),[63,71])
        let save = try plan.prepare(batch,selected:batch.eligible,identityConfirmed:true,markActive:false,linkOriginal:true,in:library)
        XCTAssertEqual(save.originals.count,3)
        let combined = try XCTUnwrap(save.library.records.first(where:{ $0.reading?.value == 63 }))
        XCTAssertNil(combined.sourceID)
        let second = try XCTUnwrap(save.library.records.first(where:{ $0.reading?.value == 71 }))
        XCTAssertEqual(second.sourceID.flatMap { save.library.record($0)?.document?.filename },"next.fit")
        let next = try Plan(.watchFiles([b,c,a]),destination:person,library:save.library)
        XCTAssertTrue(try next.batch(for:0).eligible.isEmpty)
    }

    func testReuseIsProfileSpecificAndOriginalsAreOptional() throws {
        let a = try write("run.fit",F.activity()), b = try write("ride.tcx",ride)
        let plan = try Plan(.watchFiles([a,b]),destination:person,library:library)
        let batch = try plan.batch(for:0)
        let no = try plan.prepare(batch,selected:batch.eligible,identityConfirmed:true,markActive:false,linkOriginal:false,in:library)
        XCTAssertTrue(no.originals.isEmpty)
        XCTAssertTrue(no.library.records.allSatisfy { $0.sourceID == nil })
        let one = try plan.prepare(batch,selected:[0],identityConfirmed:true,markActive:false,linkOriginal:true,in:library)
        let next = try Plan(.watchFiles([b,a]),destination:person,library:one.library)
        let group = try next.batch(for:0)
        XCTAssertEqual(group.eligible.count,4)
        let rest = try next.prepare(group,selected:group.eligible,identityConfirmed:true,markActive:false,linkOriginal:true,in:one.library)
        XCTAssertTrue(rest.originals.isEmpty)
        XCTAssertEqual(rest.library.records.count,7)
        var family = rest.library
        let child = Person("Casey")
        family.people.append(child)
        let sibling = try Plan(.watchFiles([a,b]),destination:child,library:family)
        let both = try sibling.batch(for:0)
        let inserted = try sibling.prepare(both,selected:both.eligible,identityConfirmed:true,markActive:false,linkOriginal:true,in:family)
        for incoming in inserted.library.records where incoming.personID == child.id && incoming.reading != nil {
            XCTAssertEqual(incoming.sourceID.flatMap { inserted.library.record($0)?.personID },child.id)
        }
        try inserted.library.validate()
    }

    func testChangedDamagedNonLocalAndSymbolicLinkAreRejected() throws {
        let a = try write("run.fit",F.activity()), b = try write("ride.tcx",ride)
        let plan = try Plan(.watchFiles([a,b]),destination:person,library:library)
        let batch = try plan.batch(for:0)
        var altered = ride
        altered[29] ^= 4
        try altered.write(to:b)
        XCTAssertThrowsError(try plan.prepare(batch,selected:batch.eligible,identityConfirmed:true,markActive:false,
                                              linkOriginal:true,in:library))
        let bad = try write("bad.fit",Data([1,2,3]))
        let link = folder.appendingPathComponent("link.fit")
        try FileManager.default.createSymbolicLink(at:link,withDestinationURL:a)
        let remote = try XCTUnwrap(URL(string:"https://example.org/test.fit"))
        for mix in [[a],[a,bad],[a,remote],[a,link],Array(repeating:a,count:301)] {
            XCTAssertThrowsError(try Plan(.watchFiles(mix),destination:person,library:library))
        }
    }
}
