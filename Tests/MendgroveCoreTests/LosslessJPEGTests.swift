import Foundation
import XCTest
@testable import MendgroveCore

final class LosslessJPEGTests: XCTestCase {
    // Fictional 3x3, 16-bit PGM encoded with cjpeg -precision 16 -lossless 1.
    // The second version uses -restart 1, with a restart after each row.
    private let frame = Data(base64Encoded:"/9j/4AAQSkZJRgABAQAAAQABAAD/wwALEAADAAMBAREA/8QAGAAAAgMAAAAAAAAAAAAAAAAAAQ0CDxD/2gAIAQEAAQAAxgKAAAyNV2Wth//Z")!
    private let restart = Data(base64Encoded:"/9j/4AAQSkZJRgABAQAAAQABAAD/wwALEAADAAMBAREA/8QAGAAAAwEBAAAAAAAAAAAAAAAAAQ0PAhD/3QAEAAP/2gAIAQEAAQAA44//0L//AMAAB//RiRmuy1sP/9k=")!
    private let expected = Data([0,0, 1,0, 254,255, 255,255, 0,128, 255,127, 0x34,0x12, 0,1, 0x88,0xee])

    func testAllUnsignedBitsAndLittleEndianRowOrderArePreserved() throws {
        XCTAssertEqual(try decode(frame),expected)
        XCTAssertEqual(try decode(restart),expected)
        // Exclude a DICOM item prefix, including a nonzero Data.startIndex.
        let fragment = Data([1,2,3]) + frame
        XCTAssertEqual(try decode(fragment.dropFirst(3)),expected)
    }

    func testTinyFrameWithoutJFIFMetadataUsesOneOriginalSample() throws {
        // A single value of 32768, with the JFIF APP0 segment omitted.
        let one = Data(base64Encoded:"/9j/wwALEAABAAEBAREA/8QAFAABAAAAAAAAAAAAAAAAAAAAAP/aAAgBAQABAAB//9k=")!
        XCTAssertEqual(try LosslessJPEG.decode(one,width:1,height:1),Data([0,128]))
    }

    func testRejectsImpossibleDimensionsBeforeAllocatingPixels() {
        for (w,h) in [(2,3),(3,4),(0,0),(-1,3),(Int.max,Int.max),(Int.min,1),(8193,1),(4096,4097)] {
            XCTAssertThrowsError(try LosslessJPEG.decode(frame,width:w,height:h))
        }
        var huge = frame
        huge.replaceSubrange(25..<29,with:[0x20,0,0x20,0])
        XCTAssertThrowsError(try LosslessJPEG.decode(huge,width:8192,height:8192))
    }

    func testRejectsOtherFormatsAndPointTransforms() {
        for (offset,value) in [(0,1),(3,0xc0),(21,0xc0),(21,0xc2),(21,0xcb),(24,8),(24,12),(24,15),
                               (29,3),(31,0x22),(63,3),(64,2),(66,2),(67,1),(68,1),(68,0x10)] {
            var changed = frame
            changed[offset] = UInt8(value)
            XCTAssertThrowsError(try decode(changed),"Offset \(offset)")
        }
        // An APP payload containing the right marker cannot disguise a wrong SOF.
        var changed = frame
        changed[21] = 0xc0
        changed.insert(contentsOf:[0xff,0xe2,0,4,0xff,0xc3],at:2)
        XCTAssertThrowsError(try decode(changed))
    }

    func testMalformedOrIncompleteDataNeverReturnsPartialPixels() throws {
        for end in 0..<frame.count { XCTAssertThrowsError(try decode(frame.prefix(end))) }
        XCTAssertThrowsError(try decode(frame + Data([0])))
        XCTAssertThrowsError(try decode(frame + frame))
        var early = frame
        early.removeSubrange(71..<79) // preserve EOI, exercising warning handling
        XCTAssertThrowsError(try decode(early))
        var invalidTable = frame
        invalidTable[38] = 255
        XCTAssertThrowsError(try decode(invalidTable))
        var oversizedSegment = frame
        oversizedSegment[4] = 255
        XCTAssertThrowsError(try decode(oversizedSegment))
        XCTAssertEqual(try decode(frame),expected)
    }

    func testConcurrentReadsKeepDecoderStateSeparate() async throws {
        let valid = frame, other = restart, invalid = Data(frame.prefix(71)) + Data([255,217])
        let outputs = try await withThrowingTaskGroup(of:Data.self) { group in
            for i in 0..<32 {
                group.addTask {
                    if (try? LosslessJPEG.decode(invalid,width:3,height:3)) != nil { return Data() }
                    return try LosslessJPEG.decode(i.isMultiple(of:2) ? valid : other,width:3,height:3)
                }
            }
            var results = [Data]()
            for try await data in group { results.append(data) }
            return results
        }
        XCTAssertEqual(outputs.count,32)
        XCTAssertTrue(outputs.allSatisfy { $0 == expected })
    }

    private func decode(_ data:Data) throws -> Data {
        try LosslessJPEG.decode(data,width:3,height:3)
    }
}
