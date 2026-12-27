import Foundation
import XCTest
@testable import MendgroveCore

/// Synthetic CT images for parser, study assembly and viewer tests. Defaults
/// have distinct positions and instance UIDs within the same three-image series.
enum DICOMSliceFixture {
    // Same invented cjpeg -precision 16 -lossless 1 image as LosslessJPEGTests.
    static let frame = Data(base64Encoded: "/9j/4AAQSkZJRgABAQAAAQABAAD/wwALEAADAAMBAREA/8QAGAAAAgMAAAAAAAAAAAAAAAAAAQ0CDxD/2gAIAQEAAQAAxgKAAAyNV2Wth//Z")!
    static let expected = Data([0,0, 1,0, 254,255, 255,255, 0,128, 255,127, 0x34,0x12, 0,1, 0x88,0xee])
    static let ct = "1.2.840.10008.5.1.4.1.1.2"
    static let sv1 = "1.2.840.10008.1.2.4.70"
    static let native = "1.2.840.10008.1.2.1"

    static func le16(_ n: Int) -> Data { Data([UInt8(truncatingIfNeeded: n), UInt8(truncatingIfNeeded: n >> 8)]) }
    static func le32(_ n: Int) -> Data { le16(n) + le16(n >> 16) }
    static func tag(_ key: Int) -> Data { le16(key >> 16) + le16(key) }

    static func field(_ key: Int, _ vr: String, _ string: String) -> Data {
        field(key, vr, Data(string.utf8))
    }

    static func field(_ key: Int, _ vr: String, _ bytes: Data) -> Data {
        var value = bytes
        if !value.count.isMultiple(of: 2) { value.append(["OB","OW","UI","UN"].contains(vr) ? 0 : 32) }
        let size = ["OB","OW","SQ","UN"].contains(vr) ? le16(0) + le32(value.count) : le16(value.count)
        return tag(key) + Data(vr.utf8) + size + value
    }

    static func item(_ bytes: Data) -> Data { tag(0xfffee000) + le32(bytes.count) + bytes }
    static let delimiter = tag(0xfffee0dd) + le32(0)
    static let compressedHeader = tag(0x7fe00010) + Data([79,66,0,0]) + le32(0xffffffff)

    static func encapsulated(_ parts: [Data] = [frame + Data([0])], table: Data = Data()) -> Data {
        var result = compressedHeader + item(table)
        for part in parts { result += item(part) }
        return result + delimiter
    }

    static func file(instance: Int = 1, total: Int? = 3, patientID: String = "TEST-A",
                     seriesUID: String = "2.25.222", compressed: Bool = true,
                     studyUID: String = "2.25.111", instanceUID: String? = nil, name: String = "SYNTHETIC^TEST",
                     birthDate: String = "20000229", studyDate: String = "20241230",
                     replacing: [Int: Data] = [:], omitting: Set<Int> = [], pixels: Data? = nil) -> Data {
        let uid = instanceUID ?? "2.25.333.\(instance.magnitude)"
        var fields = [Int:Data]()
        func add(_ key: Int, _ vr: String, _ value: String) { fields[key] = field(key,vr,value) }
        func word(_ key: Int, _ number: Int) { fields[key] = field(key,"US",le16(number)) }
        fields[0x00020001] = field(0x00020001,"OB",Data([0,1]))
        add(0x00020002,"UI",ct)
        add(0x00020003,"UI",uid)
        add(0x00020010,"UI",compressed ? sv1 : native)
        add(0x00020012,"UI","2.25.999")
        add(0x00080005,"CS","ISO_IR 192")
        add(0x00080016,"UI",ct)
        add(0x00080018,"UI",uid)
        add(0x00080020,"DA",studyDate)
        add(0x00080060,"CS","CT")
        add(0x0008103e,"LO","Synthetic CT")
        add(0x00100010,"PN",name)
        add(0x00100020,"LO",patientID)
        add(0x00100030,"DA",birthDate)
        add(0x00180050,"DS","1.5e0")
        add(0x0020000d,"UI",studyUID)
        add(0x0020000e,"UI",seriesUID)
        add(0x00200013,"IS","\(instance)")
        add(0x00200032,"DS","-5.5\\2E+0\\\(Double(instance) * 1.5)")
        add(0x00200037,"DS","1\\0\\0\\0\\1\\0")
        add(0x00200052,"UI","2.25.444")
        if let total { add(0x00201002,"IS","\(total)") }
        word(0x00280002,1)
        add(0x00280004,"CS","MONOCHROME2")
        word(0x00280010,3)
        word(0x00280011,3)
        add(0x00280030,"DS","6.25E-1\\0.75")
        word(0x00280100,16)
        word(0x00280101,16)
        word(0x00280102,15)
        word(0x00280103,0)
        add(0x00281050,"DS","4e1\\-500")
        add(0x00281051,"DS","400\\1.5E3")
        add(0x00281052,"DS","-1.024E+3")
        add(0x00281053,"DS","1")
        fields.merge(replacing) { _, new in new }
        var meta = Data(), dataset = Data()
        for key in fields.keys.sorted() where !omitting.contains(key) {
            if key >> 16 == 2 { meta += fields[key]! } else { dataset += fields[key]! }
        }
        var result = Data(count: 128) + Data("DICM".utf8)
        result += field(0x00020000,"UL",le32(meta.count))
        result += meta
        result += dataset
        result += pixels ?? (compressed ? encapsulated() : field(0x7fe00010,"OW",expected))
        return result
    }
}

final class DICOMSliceTests: XCTestCase {
    private typealias F = DICOMSliceFixture

    private func replacing(_ tag: Int, _ vr: String, _ value: String) -> Data {
        F.file(replacing: [tag: F.field(tag,vr,value)])
    }

    private func replacing(_ tag: Int, word: Int) -> Data {
        F.file(replacing: [tag: F.field(tag,"US",F.le16(word))])
    }

    func testLosslessSV1AndMetadataIncludingExponentsAndMultipleWindows() throws {
        let file = F.file(instance: 2, name: "Prueba^María=山田^テスト")
        let slice = try DICOMSlice((Data([4,3,2]) + file).dropFirst(3))
        XCTAssertEqual(slice.name, "Prueba^María=山田^テスト")
        XCTAssertEqual(slice.patientID, "TEST-A")
        XCTAssertEqual(slice.birthDate, "20000229")
        XCTAssertEqual(slice.studyDate, "20241230")
        XCTAssertEqual(slice.modality, "CT")
        XCTAssertEqual(slice.seriesDescription, "Synthetic CT")
        XCTAssertEqual(slice.studyUID, "2.25.111")
        XCTAssertEqual(slice.seriesUID, "2.25.222")
        XCTAssertEqual(slice.instanceUID, "2.25.333.2")
        XCTAssertEqual(slice.transferSyntax, F.sv1)
        XCTAssertEqual(slice.instance, 2)
        XCTAssertEqual(slice.totalInstances, 3)
        XCTAssertEqual(slice.spacing, [0.625, 0.75])
        XCTAssertEqual(slice.orientation, [1,0,0,0,1,0])
        XCTAssertEqual(slice.position, [-5.5,2,3])
        XCTAssertEqual(slice.thickness, 1.5)
        XCTAssertEqual(slice.width, 3)
        XCTAssertEqual(slice.height, 3)
        XCTAssertEqual(slice.bitsStored, 16)
        XCTAssertFalse(slice.signed)
        XCTAssertEqual(slice.slope, 1)
        XCTAssertEqual(slice.intercept, -1024)
        XCTAssertEqual(slice.center, 40)
        XCTAssertEqual(slice.widthSetting, 400)
        XCTAssertEqual(try slice.pixels(), F.expected)
    }

    func testNativeSignedSubwordAndUnusedHighBitsAreUnmodified() throws {
        let data = F.file(compressed: false, replacing: [
            0x00280101: F.field(0x00280101,"US",F.le16(12)),
            0x00280102: F.field(0x00280102,"US",F.le16(11)),
            0x00280103: F.field(0x00280103,"US",F.le16(1))
        ])
        let native = try DICOMSlice((Data([1]) + data).dropFirst())
        XCTAssertEqual(native.transferSyntax, F.native)
        XCTAssertTrue(native.signed)
        XCTAssertEqual(native.bitsStored, 12)
        let pixels = try native.pixels()
        XCTAssertEqual(pixels.startIndex, 0)
        XCTAssertEqual(pixels, F.expected)
        XCTAssertEqual(try DICOMSlice(F.file(compressed: false)).pixels(), F.expected)
    }

    func testLegalOffsetTablesFragmentSplitsAndTerminalPadding() throws {
        // Odd JPEG length. Split at every even position, including inside EOI.
        let padded = F.frame + Data([0])
        for i in stride(from: 2, to: padded.count, by: 2) {
            let compressed = F.encapsulated([padded.prefix(i), padded.dropFirst(i)], table: F.le32(0))
            XCTAssertEqual(try DICOMSlice(F.file(pixels: compressed)).pixels(), F.expected, "Split at \(i)")
        }
        // Same image with an extra JPEG COM segment of odd size, now unpadded.
        var even = F.frame
        even.insert(contentsOf: [0xff,0xfe,0,3,65], at: 2)
        let parts = stride(from: 0, to: even.count, by: 2).map { even[$0..<($0+2)] }
        for table in [Data(), F.le32(0)] {
            for fragments in [[even], parts] {
                let slice = try DICOMSlice(F.file(pixels: F.encapsulated(fragments, table: table)))
                XCTAssertEqual(try slice.pixels(), F.expected)
            }
        }
    }

    func testKnownLengthNestedDataAndPaddingNeverOverrideTopLevelIdentity() throws {
        let nested = F.item(F.field(0x00100010,"PN","DIFFERENT^PERSON") + F.encapsulated())
        let data = F.file(replacing: [
            0x00081140: F.field(0x00081140,"SQ",nested),
            0x00111001: F.field(0x00111001,"SQ",nested),
            0x00111003: F.field(0x00111003,"UN",F.delimiter)
        ])
        let slice = try DICOMSlice(data + F.field(0xfffcfffc,"OB",Data(count: 20)))
        XCTAssertEqual(slice.name, "SYNTHETIC^TEST")
        XCTAssertEqual(try slice.pixels(), F.expected)
        XCTAssertThrowsError(try DICOMSlice(data + F.field(0xfffcfffc,"OW",Data())))
        XCTAssertThrowsError(try DICOMSlice(data + Data([0,0])))
    }

    func testAbsentOptionalFieldsAndLatin1Identity() throws {
        let slice = try DICOMSlice(F.file(total: nil, omitting: [
            0x00080005,0x00080020,0x0008103e,0x00100010,0x00100020,0x00100030,0x00180050,
            0x00200032,0x00200037,0x00200052,0x00280030,0x00281050,0x00281051
        ]))
        XCTAssertEqual(slice.name, "")
        XCTAssertEqual(slice.birthDate, "")
        XCTAssertEqual(slice.studyDate, "")
        XCTAssertEqual(slice.seriesDescription, "")
        XCTAssertEqual(slice.position, [])
        XCTAssertEqual(slice.orientation, [])
        XCTAssertEqual(slice.spacing, [])
        XCTAssertNil(slice.totalInstances)
        XCTAssertNil(slice.thickness)
        XCTAssertNil(slice.center)
        XCTAssertNil(slice.widthSetting)
        let latin = F.file(replacing: [
            0x00080005: F.field(0x00080005,"CS","ISO_IR 100"),
            0x00100010: F.field(0x00100010,"PN",Data([0x4a,0x6f,0x73,0xe9]))
        ])
        XCTAssertEqual(try DICOMSlice(latin).name, "José")
        XCTAssertEqual(try DICOMSlice(replacing(0x00280008,"IS","01")).pixels(), F.expected)
        XCTAssertEqual(try DICOMSlice(replacing(0x00281053,"DS"," +1.25e-1 ")).slope,0.125)
    }

    func testSeriesComparisonAllowsOrderAndPositionChangesOnlyWithinTheSameSeries() throws {
        let three = try DICOMSlice(F.file(instance: 3))
        let one = try DICOMSlice(F.file(instance: 1, total: nil, compressed: false))
        try three.validateSeries(with: one)
        try one.validateSeries(with: three)
        let rounded = try DICOMSlice(replacing(0x00200037,"DS","1\\0.000001\\0\\-0.000001\\1\\0"))
        try one.validateSeries(with: rounded)
        let conflicts = [
            F.file(name: "OTHER^SYNTHETIC"), F.file(patientID: "TEST-B"), F.file(birthDate: "20000301"),
            F.file(studyDate: "20241231"), F.file(studyUID: "2.25.11"), F.file(seriesUID: "2.25.22"),
            replacing(0x00100021,"LO","Another issuer"), replacing(0x00200052,"UI","2.25.555"),
            replacing(0x00200037,"DS","-1\\0\\0\\0\\1\\0"), replacing(0x00280030,"DS",".75\\.625"),
            replacing(0x00180050,"DS","3.0"), F.file(omitting: [0x00200032,0x00200037]),
            F.file(compressed: false, replacing: [0x00280103: F.field(0x00280103,"US",F.le16(1))]),
            F.file(compressed: false, replacing: [
                0x00280010: F.field(0x00280010,"US",F.le16(9)),
                0x00280011: F.field(0x00280011,"US",F.le16(1))
            ])
        ]
        for (i, bytes) in conflicts.enumerated() {
            let other = try DICOMSlice(bytes)
            XCTAssertThrowsError(try three.validateSeries(with: other), "Conflict \(i)")
            XCTAssertThrowsError(try other.validateSeries(with: three), "Conflict \(i)")
        }
    }

    func testMalformedIdentityTextNumericAndGeometricFields() {
        let malformed: [(Int, String, String)] = [
            (0x00020002,"UI",F.ct + ".1"), (0x00020003,"UI","2.25.999"),
            (0x00020010,"UI","1.2.840.10008.1.2.4.50"), (0x00020010,"UI","1.2.840.10008.1.2"),
            (0x00080016,"UI",F.ct + ".1"), (0x00080018,"UI","2.25.123"),
            (0x00080060,"CS","MR"), (0x00080005,"CS","NONSTANDARD"),
            (0x00100010,"PN","Bad\nName"), (0x00100020,"LO","ONE\\TWO"),
            (0x00100030,"DA","19000229"), (0x00080020,"DA","20241331"),
            (0x0020000d,"UI","1.02.3"), (0x0020000e,"UI","1..3"), (0x0020000e,"UI","1.2.3."),
            (0x0020000e,"UI","2.25.111"), (0x0020000e,"UI","1.\u{0}2"),
            (0x00200013,"IS","2147483648"), (0x00200013,"IS","1.0"), (0x00201002,"IS","-1"),
            (0x00200032,"DS","0\\0"), (0x00200037,"DS","1\\0\\0\\1\\0\\0"),
            (0x00200037,"DS","1\\0\\0\\0\\0\\0"), (0x00280030,"DS","1\\-1"),
            (0x00280030,"DS","1\\"), (0x00180050,"DS","0"), (0x00280004,"CS","MONOCHROME1"),
            (0x00280008,"IS","2"), (0x00280008,"IS",""), (0x00280010,"IS","3"),
            (0x00281050,"DS","12"), (0x00281051,"DS","0\\100"),
            (0x00281053,"DS","0"), (0x00281053,"DS","1e999"), (0x00281052,"DS","NaN"),
            (0x00281052,"DS","12345678901234567"), (0x00281052,"DS","0x08"),
            (0x00281053,"DS","1\\2"), (0x00281056,"CS","SIGMOID"), (0x20500020,"CS","INVERSE")
        ]
        for (i, item) in malformed.enumerated() {
            XCTAssertThrowsError(try DICOMSlice(replacing(item.0,item.1,item.2)), "Invalid field \(i)")
        }
        for key in [0x00020002,0x00020003,0x00020010,0x00080016,0x00080018,0x00080060,
                    0x0020000d,0x0020000e,0x00200013,0x00200032,0x00200037,
                    0x00280002,0x00280004,0x00280010,0x00280011,0x00280100,0x00280101,
                    0x00280102,0x00280103,0x00281050,0x00281051,0x00281052,0x00281053] {
            XCTAssertThrowsError(try DICOMSlice(F.file(omitting: [key])), "Absent tag \(key)")
        }
        for (tag, value) in [(0x00280002,3),(0x00280010,0),(0x00280011,8193),(0x00280100,8),
                             (0x00280101,17),(0x00280102,14),(0x00280103,1),(0x00280103,2)] {
            XCTAssertThrowsError(try DICOMSlice(replacing(tag,word: value)))
        }
        for tag in [0x00181600,0x00280006,0x00283000,0x00283010,0x00287fe0,0x20500010,
                    0x52009229,0x60003000,0x7fe00001,0x7fe00008] {
            XCTAssertThrowsError(try DICOMSlice(replacing(tag,"SQ","")))
        }
    }

    func testEveryTruncatedPrefixBadMetaLengthsAndDuplicateTagsFail() {
        for compressed in [true,false] {
            let original = F.file(compressed: compressed)
            for end in 0..<original.count {
                XCTAssertThrowsError(try DICOMSlice(original.prefix(end)), "Prefix \(end)")
            }
            for offset in [128,132,136,138,140,144,150,152] {
                var changed = original
                changed[offset] ^= 1
                XCTAssertThrowsError(try DICOMSlice(changed), "Changed byte \(offset)")
            }
        }
        let item = F.field(0x00100020,"LO","FAKE")
        let sq = F.tag(0x00111001) + Data([83,81,0,0])
        for malformed in [item + item, F.field(0x00100020,"XX","UNKNOWN"),
                          sq + F.le32(0xffffffff), sq + F.le32(0xfffffff0),
                          F.field(0x00100020,"LO",Data([255,254]))] {
            XCTAssertThrowsError(try DICOMSlice(F.file(replacing: [0x00100020:malformed])))
        }
    }

    func testMalformedOffsetsFragmentsPaddingAndDelimiter() {
        let framed = F.frame + Data([0])
        let prefix = F.compressedHeader + F.item(Data())
        let body = prefix + F.item(framed)
        let invalid: [Data] = [
            F.encapsulated([],table: Data()), F.encapsulated(table: F.le32(1)),
            F.encapsulated(table: F.le16(0)), F.encapsulated(table: F.le32(0) + F.le32(0)),
            F.encapsulated([Data(),framed]), F.encapsulated([F.frame]),
            F.encapsulated([F.frame + Data([1])]), F.encapsulated([framed + Data([0,0])]),
            F.encapsulated([framed.dropFirst(2)]), F.encapsulated([framed.dropLast(2)]),
            F.compressedHeader + F.item(framed) + F.delimiter,
            prefix + F.tag(0xfffee000) + F.le32(0xffffffff) + F.delimiter,
            prefix + F.tag(0xfffee000) + F.le32(0xfffffff0) + F.delimiter,
            body + F.tag(0xfffee00d) + F.le32(0), body + F.tag(0xfffee0dd) + F.le32(2),
            body + F.delimiter + F.delimiter, F.field(0x7fe00010,"OB",framed),
            F.field(0x7fe00010,"OW",F.expected)
        ]
        for (i, bytes) in invalid.enumerated() {
            XCTAssertThrowsError(try DICOMSlice(F.file(pixels: bytes)), "Invalid encapsulation \(i)")
        }
        for native in [F.encapsulated(), F.field(0x7fe00010,"OB",F.expected),
                       F.field(0x7fe00010,"OW",F.expected.dropLast(2)),
                       F.field(0x7fe00010,"OW",F.expected + F.le16(1))] {
            XCTAssertThrowsError(try DICOMSlice(F.file(compressed: false, pixels: native)))
        }
    }

    func testDecoderVerifiesJPEGContentAndDimensionsBeforeReturningPixels() throws {
        let badDimensions = try DICOMSlice(replacing(0x00280011,word: 4))
        XCTAssertThrowsError(try badDimensions.pixels())
        var bad = F.frame
        bad[21] = 0xc0
        for invalid in [bad + Data([0]), F.frame + F.frame] {
            let image = try DICOMSlice(F.file(pixels: F.encapsulated([invalid])))
            XCTAssertThrowsError(try image.pixels())
        }
    }

    func testCancellation() async throws {
        let data = F.file()
        let slice = try DICOMSlice(data)
        let native = try DICOMSlice(F.file(compressed: false))
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            XCTAssertThrowsError(try DICOMSlice(data)) { XCTAssertTrue($0 is CancellationError) }
            XCTAssertThrowsError(try slice.validateSeries(with: native)) { XCTAssertTrue($0 is CancellationError) }
            XCTAssertThrowsError(try slice.pixels()) { XCTAssertTrue($0 is CancellationError) }
            XCTAssertThrowsError(try native.pixels()) { XCTAssertTrue($0 is CancellationError) }
        }
        try await task.value
    }
}
