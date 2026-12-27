import CoreGraphics
import Foundation
import XCTest
@testable import MendgroveCore

/// Tiny Part 10 files built from invented tags, UIDs and gray levels in memory.
final class ScanDICOMTests: XCTestCase {
    func testPixelOrderPolarityAndPadding() throws {
        XCTAssertEqual(try shades(file()), [0, 64, 128, 255])
        XCTAssertEqual(try shades(file(mode: "MONOCHROME1")), [255, 191, 127, 0])
        XCTAssertEqual(try shades(file(frames: "1", height: 1, width: 3, pixels: [0, 1, 2])), [0, 1, 2])
        XCTAssertEqual(try shades(file(allocated: 16, pixels: [0, 257, 32768, 65535])), [0, 1, 128, 255])
        let signed = file(allocated: 16, stored: 12, signed: 1, pixels: [0xf800, 0xffff, 0, 0xa7ff])
        XCTAssertEqual(try shades(signed), [0, 127, 128, 255])
        XCTAssertEqual(try shades(Data([9, 9]) + signed, skipping: 2), [0, 127, 128, 255])
    }

    func testLinearWindowAndRescale() throws {
        let linear = file(center: "2", span: "4", pixels: [0, 1, 2, 3])
        XCTAssertEqual(try shades(linear), [0, 85, 170, 255])
        let threshold = file(allocated: 16, center: "0", span: "1", intercept: "-1024", slope: "2",
                             pixels: [0, 511, 512, 513])
        XCTAssertEqual(try shades(threshold), [0, 0, 255, 255])
    }

    func testBoundedPreviewPreservesShape() throws {
        let data = file(height: 2, width: 3600, pixels: Array(repeating: 10, count: 7200))
        let image = try XCTUnwrap(ScanDICOM.preview(data, maxPixels: Int.max))
        XCTAssertEqual(image.width, 1800)
        XCTAssertEqual(image.height, 1)
        XCTAssertEqual(image.bitsPerPixel, 8)
        XCTAssertNil(ScanDICOM.preview(data, maxPixels: 0))
        XCTAssertEqual(ScanDICOM.preview(data, maxPixels: 25)?.width, 25)
        XCTAssertEqual(ScanDICOM.preview(file(), maxPixels: 400)?.width, 2)
    }

    func testUnsupportedAndInconsistentFilesRemainOpaque() {
        let cases = [
            file(syntax: "1.2.840.10008.1.2"), file(syntax: "1.2.840.10008.1.2.2"),
            file(syntax: "1.2.840.10008.1.2.4.50"), file(syntax: "1.2.840.10008.1.2.5"),
            file(sop: "1.2.840.10008.5.1.4.1.1.7.2"), file(samples: 3), file(mode: "RGB"),
            file(frames: "2"), file(frames: "0"), file(height: 0), file(width: 0),
            file(height: 8193), file(height: 8192, width: 8192), file(allocated: 32),
            file(stored: 0), file(stored: 9), file(high: 5), file(signed: 2),
            file(center: "10"), file(span: "200"), file(center: "0", span: "0"),
            file(center: "0", span: "INF"), file(center: "1e999", span: "1"),
            file(center: "0\\1", span: "1\\2"), file(slope: "1"), file(intercept: "0", slope: "0"),
            file(extra: element(0x00281056, "CS", "SIGMOID")),
            file(extra: element(0x00283010, "SQ", Data())),
            file(extra: element(0x00280103, "US", le16(0))),
            file(extra: element(0x00281056, "XX", "BAD")),
            file(pixels: [1, 2]), file(pixels: [1, 2, 3, 4, 5, 6]), file() + Data([1, 2])
        ]
        for (index, bytes) in cases.enumerated() {
            XCTAssertNil(ScanDICOM.preview(bytes), "Unsupported fixture \(index)")
        }
    }

    func testEveryTruncationAndUnboundedLengthsFailClosed() {
        let bytes = file()
        for end in 0..<bytes.count {
            XCTAssertNil(ScanDICOM.preview(bytes.prefix(end)), "Accepted truncation at \(end)")
        }
        for start in [140, bytes.count - 8] {
            var broken = bytes
            broken.replaceSubrange(start..<(start + 4), with: [255, 255, 255, 255])
            XCTAssertNil(ScanDICOM.preview(broken))
        }
        XCTAssertNil(ScanDICOM.preview(bytes.dropFirst(132)))
    }

    func testNoTextMetadataThumbnailOrTableExtraction() async throws {
        let bytes = file()
        XCTAssertTrue(ScanDICOM.isFile(bytes, fileExtension: ""))
        XCTAssertNil(ScanEffects.preview(bytes))
        XCTAssertNil(ScanEffects.preview(bytes, enhance: true, turns: 1))
        XCTAssertNil(ScanEffects.portrait(bytes))
        XCTAssertTrue(ScanDICOM.isFile(Data(), fileExtension: "DCM"))
        XCTAssertFalse(ScanDICOM.isFile(Data("ordinary".utf8), fileExtension: "txt"))
        for name in ["image.dcm", "report.txt", "attachment.pdf", "document", "renamed.jpg"] {
            let result = try ScanReader.scan(bytes, filename: name)
            XCTAssertTrue(result.pages.isEmpty && result.candidates.isEmpty)
            XCTAssertFalse(result.usedOCR)
            XCTAssertNil(ScanReader.thumbnail(bytes, filename: name, maxPixels: 100))
            if #available(macOS 26, *) {
                let tables = try await ScanReader.recognizeTables(bytes, filename: name)
                XCTAssertTrue(tables.tables.isEmpty && tables.candidates.isEmpty)
            }
        }
        let cancelled = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return ScanDICOM.preview(bytes) == nil
        }
        let stopped = await cancelled.value
        XCTAssertTrue(stopped)
    }
}

private func shades(_ bytes: Data, skipping start: Int = 0) throws -> [UInt8] {
    let image = try XCTUnwrap(ScanDICOM.preview(bytes.dropFirst(start)))
    let data = try XCTUnwrap(image.dataProvider?.data)
    return Array(data as Data)
}

private func le16(_ value: Int) -> Data {
    Data([UInt8(truncatingIfNeeded: value), UInt8(truncatingIfNeeded: value >> 8)])
}
private func le32(_ value: Int) -> Data { le16(value) + le16(value >> 16) }

private func element(_ tag: Int, _ vr: String, _ value: String) -> Data {
    element(tag, vr, Data(value.utf8))
}

private func element(_ tag: Int, _ vr: String, _ raw: Data) -> Data {
    var value = raw
    if value.count % 2 != 0 { value.append(["OB", "OW", "UI"].contains(vr) ? 0 : 32) }
    let header = le16(tag >> 16) + le16(tag) + Data(vr.utf8)
    let size = ["OB", "OW", "SQ"].contains(vr) ? le16(0) + le32(value.count) : le16(value.count)
    return header + size + value
}

private func file(syntax: String = "1.2.840.10008.1.2.1", sop: String = "1.2.840.10008.5.1.4.1.1.7",
                  samples: Int = 1, mode: String = "MONOCHROME2", frames: String? = nil,
                  height: Int = 2, width: Int = 2, allocated: Int = 8, stored: Int? = nil,
                  high: Int? = nil, signed: Int = 0, center: String? = nil, span: String? = nil,
                  intercept: String? = nil, slope: String? = nil, extra: Data = Data(),
                  pixels: [Int] = [0, 64, 128, 255]) -> Data {
    let uid = "2.25.112233445566"
    var meta = element(0x00020001, "OB", Data([0, 1]))
    meta += element(0x00020002, "UI", sop)
    meta += element(0x00020003, "UI", uid)
    meta += element(0x00020010, "UI", syntax)
    meta += element(0x00020012, "UI", "2.25.123456")
    var bytes = Data(count: 128) + Data("DICM".utf8)
    bytes += element(0x00020000, "UL", le32(meta.count))
    bytes += meta
    bytes += element(0x00080016, "UI", sop)
    bytes += element(0x00080018, "UI", uid)
    bytes += element(0x00100010, "PN", "SYNTHETIC^TEST")
    bytes += element(0x00280002, "US", le16(samples))
    bytes += element(0x00280004, "CS", mode)
    if let frames { bytes += element(0x00280008, "IS", frames) }
    bytes += element(0x00280010, "US", le16(height))
    bytes += element(0x00280011, "US", le16(width))
    bytes += element(0x00280100, "US", le16(allocated))
    bytes += element(0x00280101, "US", le16(stored ?? allocated))
    bytes += element(0x00280102, "US", le16(high ?? ((stored ?? allocated) - 1)))
    bytes += element(0x00280103, "US", le16(signed))
    if let center { bytes += element(0x00281050, "DS", center) }
    if let span { bytes += element(0x00281051, "DS", span) }
    if let intercept { bytes += element(0x00281052, "DS", intercept) }
    if let slope { bytes += element(0x00281053, "DS", slope) }
    bytes += extra
    let raw = allocated == 8 ? Data(pixels.map { UInt8(truncatingIfNeeded: $0) }) : pixels.reduce(into: Data()) { $0 += le16($1) }
    return bytes + element(0x7fe00010, allocated == 8 ? "OB" : "OW", raw)
}
