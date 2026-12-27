import XCTest
@testable import MendgroveCore

final class StudySeriesTests:XCTestCase {
    private typealias Slice = DICOMSliceFixture
    private var folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory:true)
    override func setUpWithError() throws { try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true) }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at:folder) }
    private func file(_ name:String, _ content:Data) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try content.write(to:url)
        return url
    }
    func testOrderedSeriesAndImportAgainFromExactZIP() throws {
        let a = try file("one.dcm",Slice.file(instance:2))
        let b = try file("two.dicom",Slice.file(instance:1))
        let c = try file("three.DCM",Slice.file(instance:3))
        _ = try file("notes.txt",Data("ignore me".utf8))
        var completed = [Int]()
        let prepared = try StudyImport.prepare(files:[folder]) { i,total in completed.append(i); XCTAssertEqual(total,3) }
        XCTAssertEqual(completed,[0,1,2,3])
        XCTAssertEqual(prepared.patientName,"SYNTHETIC TEST")
        XCTAssertEqual(prepared.birth,"2000-02-29")
        XCTAssertEqual(prepared.date,Day.date("2024-12-30"))
        XCTAssertEqual(prepared.skipped,1)
        XCTAssertTrue(prepared.warnings.isEmpty)
        XCTAssertEqual(prepared.info.step,1.5)
        XCTAssertTrue(prepared.info.permitsVolume)
        let series = try prepared.series
        XCTAssertEqual(try (0..<3).map { try series.slice(at:$0).instance },[1,2,3])
        XCTAssertEqual(try series.ascending(1).pixels(),Slice.expected)
        XCTAssertThrowsError(try series.slice(at:-1))
        XCTAssertThrowsError(try series.ascending(3))
        let zip = try file("CT study.zip",prepared.data)
        XCTAssertTrue(StudyImport.looksLikeExport(zip))
        XCTAssertFalse(StudyImport.looksLikeExport(a))
        XCTAssertEqual(try StudyImport.prepare(files:[zip]).data,prepared.data)
        XCTAssertEqual(try StudyImport.prepare(files:[c,b,a]).digest,prepared.digest)
        let user = Person("Avery")
        var row = Record(.document,"Synthetic",person:user.id)
        row.document = prepared.document()
        let roundTrip = try LibraryCodec.decode(LibraryCodec.encode(Library(people:[user],records:[row])))
        XCTAssertEqual(roundTrip.records.first?.document?.study,prepared.info)
        XCTAssertTrue(row.document?.summary.contains("3 slices") == true)
    }
    func testGapsAndOtherPatientsAndMalformedPixelsAreNeverSaved() throws {
        let a = try file("a.dcm",Slice.file())
        for bad in [Slice.file(instance:1),Slice.file(instance:2,patientID:"OTHER"),Slice.file(instance:3),
                    Slice.file(instance:2,seriesUID:"2.25.99"),Slice.file(instance:2,instanceUID:"2.25.333.1"),
                    Slice.file(instance:2,omitting:[0x00200037]),Slice.file(instance:2,pixels:Data([9]))] {
            let b = try file("b.dcm",bad)
            XCTAssertThrowsError(try StudyImport.prepare(files:[a,b]))
        }
        let partial = try StudyImport.prepare(files:[a])
        XCTAssertEqual(partial.info.count,1)
        XCTAssertFalse(partial.warnings.isEmpty)
        XCTAssertFalse(partial.info.permitsVolume)
    }
    func testDescendingOrderAndNonuniformSpacing() throws {
        func make(_ n:Int,z:Double) -> Data {
            Slice.file(instance:n,replacing:[0x00200032:Slice.field(0x00200032,"DS","-5.5\\2\\\(z)")])
        }
        let a = try file("a.dcm",make(1,z:6))
        let b = try file("b.dcm",make(2,z:4.5))
        let c = try file("c.dcm",make(3,z:3))
        let item = try StudyImport.prepare(files:[a,b,c])
        XCTAssertEqual(item.info.step,-1.5)
        XCTAssertTrue(item.info.permitsVolume)
        XCTAssertEqual(try item.series.ascending(0).instance,3)
        XCTAssertEqual(try item.series.slice(at:0).instance,1)
        try make(2,z:5.1).write(to:b)
        let uneven = try StudyImport.prepare(files:[a,b,c])
        XCTAssertFalse(uneven.info.permitsVolume)
        XCTAssertFalse(uneven.warnings.isEmpty)
    }
}
