import CoreGraphics
import Foundation
import XCTest
@testable import MendgroveCore

final class StudyImageTests: XCTestCase {
    private typealias F = DICOMSliceFixture
    private let identity = StudyWindow(center:128, width:256)

    private func slice(_ level: Int = 0, bits: Int = 16, signed: Bool = false, slope: String = "1",
                       intercept: String = "0", patient: String = "SYNTHETIC", omit: Set<Int> = [],
                       override: [Int:Data] = [:], words: [Int]? = nil) throws -> DICOMSlice {
        func word(_ key: Int, _ n: Int) -> Data { F.field(key,"US",F.le16(n)) }
        var fields = [
            0x00280010:word(0x00280010,2), 0x00280101:word(0x00280101,bits),
            0x00280102:word(0x00280102,bits - 1), 0x00280103:word(0x00280103,signed ? 1 : 0),
            0x00281052:F.field(0x00281052,"DS",intercept), 0x00281053:F.field(0x00281053,"DS",slope),
            0x00200032:F.field(0x00200032,"DS","0\\0\\\(Double(level) * 1.5)")
        ]
        fields.merge(override) { _, value in value }
        var pixels = Data()
        for value in words ?? (0..<6).map({ 10 * level + $0 }) { pixels += F.le16(value) }
        // Instance numbers run in the opposite direction to physical Z.
        return try DICOMSlice(F.file(instance:4-level,total:4,patientID:patient,compressed:false,
                                     replacing:fields,omitting:omit.union([0x00281050,0x00281051]),
                                     pixels:F.field(0x7fe00010,"OW",pixels)))
    }

    private func grays(_ plane: StudyImage, _ window: StudyWindow) throws -> [UInt8] {
        let image = try plane.image(window:window)
        XCTAssertEqual(image.bitsPerComponent,8)
        XCTAssertEqual(image.bitsPerPixel,8)
        XCTAssertEqual(image.bytesPerRow,plane.width)
        XCTAssertEqual(image.width,plane.width)
        XCTAssertEqual(image.height,plane.height)
        XCTAssertFalse(image.shouldInterpolate)
        return Array(try XCTUnwrap(image.dataProvider?.data) as Data)
    }

    func testFirstWindowPairAndOriginalUnsignedJPEGValues() throws {
        let source = try DICOMSlice(F.file())
        let window = StudyWindow(source)
        XCTAssertEqual(window,StudyWindow(center:40,width:400))
        let bytes = try source.pixels()
        let plane = try StudyImage(slice:source,pixels:bytes)
        XCTAssertEqual(plane.aspect,1.2,accuracy:1e-10)
        XCTAssertEqual(try grays(plane,window),[0,0,255,255,255,255,255,0,255])
        _ = try plane.image(window:StudyWindow(center:0,width:1))
        XCTAssertEqual(try source.pixels(),F.expected)
    }

    func testMasksPaddingSignExtendsThenRescalesBeforeWindowing() throws {
        for bits in 12...16 {
            let sign = 1 << (bits - 1)
            let source = try slice(bits:bits,signed:true,slope:"2",intercept:"10",
                                   words:[sign,0xffff,0,1,sign - 1,0x10000 - sign])
            let bytes = try source.pixels()
            let plane = try StudyImage(slice:source,pixels:(Data([77]) + bytes).dropFirst())
            XCTAssertEqual(StudyWindow(source),StudyWindow(center:9.5,width:Double(4 * sign - 1)))
            XCTAssertEqual(try grays(plane,StudyWindow(center:10.5,width:5)),[0,0,128,255,255,0])
            // Exact threshold, including the pixel equal to c − 0.5.
            XCTAssertEqual(try grays(plane,StudyWindow(center:10.5,width:1)),[0,0,0,255,255,0])
        }
        let source = try slice(bits:12,slope:"0.5",intercept:"-100",words:[0,1,2,3,4095,0xf002])
        XCTAssertEqual(StudyWindow(source),StudyWindow(center:924.25,width:2048.5))
        let plane = try StudyImage(slice:source,pixels:source.pixels())
        XCTAssertEqual(try grays(plane,StudyWindow(center:-99,width:2)),[0,128,255,255,255,255])
    }

    func testNoSpacingUsesPixelAspectAndRejectsBadBuffersAndWindows() throws {
        let source = try slice(omit:[0x00280030])
        let plane = try StudyImage(slice:source,pixels:source.pixels())
        XCTAssertEqual(plane.aspect,1.5)
        XCTAssertEqual(try grays(plane,identity),[0,1,2,3,4,5])
        for size in [0,11,13] { XCTAssertThrowsError(try StudyImage(slice:source,pixels:Data(count:size))) }
        for window in [StudyWindow(center:0,width:0.99),StudyWindow(center:.nan,width:1),
                       StudyWindow(center:1,width:.infinity),StudyWindow(center:1,width:.nan)] {
            XCTAssertThrowsError(try plane.image(window:window))
        }
    }

    func testPlanesStartAtHighestZAndUsePhysicalSpacing() throws {
        let stack = try (0..<4).map { try slice($0) }
        var loaded = [Int](), progress = [Int]()
        let volume = try StudyVolume(first:stack[0],count:4,zSpacing:1.5,load:{ i in
            loaded.append(i)
            return stack[i]
        },progress:{ progress.append($0) })
        XCTAssertEqual(loaded,[0,1,2,3])
        XCTAssertEqual(progress,[1,2,3,4])
        let coronal = try volume.coronal(row:1)
        XCTAssertEqual(coronal.width,3)
        XCTAssertEqual(coronal.height,4)
        XCTAssertEqual(coronal.aspect,3 * 0.75 / (4 * 1.5),accuracy:1e-10)
        XCTAssertEqual(try grays(coronal,identity),[33,34,35,23,24,25,13,14,15,3,4,5])
        let sagittal = try volume.sagittal(column:1)
        XCTAssertEqual(sagittal.width,2)
        XCTAssertEqual(sagittal.height,4)
        XCTAssertEqual(sagittal.aspect,2 * 0.625 / (4 * 1.5),accuracy:1e-10)
        XCTAssertEqual(try grays(sagittal,identity),[31,34,21,24,11,14,1,4])
        XCTAssertEqual(try grays(volume.sagittal(column:2),identity),[32,35,22,25,12,15,2,5])
        XCTAssertThrowsError(try volume.coronal(row:2))
        XCTAssertThrowsError(try volume.sagittal(column:3))
        XCTAssertThrowsError(try volume.coronal(row:Int.min))
        XCTAssertThrowsError(try volume.sagittal(column:Int.max))
    }

    func testRejectsShiftedReorderedInconsistentOrUnscaledStacks() throws {
        let first = try slice(), next = try slice(1)
        let invalid = try [
            first, slice(2), slice(1,patient:"OTHER"), slice(1,slope:"1.01"), slice(1,intercept:"12"),
            slice(1,signed:true), slice(1,omit:[0x00280030]),
            slice(1,override:[0x00200032:F.field(0x00200032,"DS","0.02\\0\\1.5")]),
            slice(1,override:[0x00200032:F.field(0x00200032,"DS","0\\0\\1.51")]),
            slice(1,override:[0x00200037:F.field(0x00200037,"DS","0\\1\\0\\1\\0\\0")])
        ]
        for wrong in invalid {
            var progress = [Int]()
            XCTAssertThrowsError(try StudyVolume(first:first,count:2,zSpacing:1.5,
                                                 load:{ $0 == 0 ? first : wrong },progress:{ progress.append($0) }))
            XCTAssertEqual(progress,[1])
        }
        XCTAssertThrowsError(try StudyVolume(first:next,count:2,zSpacing:1.5,load:{ $0 == 0 ? next : first }))
        for spacing in [0,-1,1e-7,Double.nan,Double.infinity] {
            XCTAssertThrowsError(try StudyVolume(first:first,count:2,zSpacing:spacing,load:{ _ in XCTFail(); return first }))
        }
        let missing = try slice(omit:[0x00200032,0x00200037])
        XCTAssertThrowsError(try StudyVolume(first:missing,count:2,zSpacing:1.5,load:{ _ in XCTFail(); return first }))
    }

    func testRejectsUnsafeVolumeBeforeLoadingOrAllocating() throws {
        let size = 144
        let source = try DICOMSlice(F.file(compressed:false,replacing:[
            0x00280010:F.field(0x00280010,"US",F.le16(size)),
            0x00280011:F.field(0x00280011,"US",F.le16(size))
        ],pixels:F.field(0x7fe00010,"OW",Data(count:size * size * 2))))
        for count in [Int.min,0,1,18_000,Int.max] {
            XCTAssertThrowsError(try StudyVolume(first:source,count:count,zSpacing:1.5,load:{ _ in XCTFail(); return source }))
        }
    }

    func testCancellationDoesNotYieldAPartialVolume() async throws {
        let stack = try [slice(),slice(1),slice(2)]
        let task = Task.detached {
            try StudyVolume(first:stack[0],count:3,zSpacing:1.5,load:{ i in
                XCTAssertEqual(i,0)
                return stack[i]
            },progress:{ _ in withUnsafeCurrentTask { $0?.cancel() } })
        }
        do { _ = try await task.value; XCTFail("Expected cancellation") }
        catch is CancellationError {}
    }
}
