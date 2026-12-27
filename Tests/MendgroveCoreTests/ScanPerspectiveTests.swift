import CoreGraphics
import Foundation
import XCTest
@testable import MendgroveCore

final class ScanPerspectiveTests: XCTestCase {
    private let large = [CGPoint(x: 0.18, y: 0.87), CGPoint(x: 0.85, y: 0.92),
                         CGPoint(x: 0.94, y: 0.13), CGPoint(x: 0.07, y: 0.06)]

    private func proposed(_ points: [CGPoint], confidence: Float = 0.99, page: Int = 1) -> ScanPerspective? {
        ScanPerspective(page: page, size: CGSize(width: 1200, height: 1600), confidence: confidence, corners: points)
    }

    func testRejectUncertainFlatSmallClippedAndImplausibleCrops() {
        XCTAssertNotNil(proposed(large))
        XCTAssertNil(proposed(large, confidence: 0.8))
        XCTAssertNil(proposed(large, confidence: .nan))
        XCTAssertNil(proposed(large, page: 0))
        XCTAssertNil(proposed(Array(large.dropLast())))
        XCTAssertNil(proposed([large[0], large[2], large[1], large[3]]))
        XCTAssertNil(proposed([large[0], large[1], large[2], large[2]]))
        XCTAssertNil(proposed(large.map { CGPoint(x: $0.x / 2, y: $0.y / 2) }))
        XCTAssertNil(proposed([CGPoint(x: 0.2, y: 0.9), CGPoint(x: 0.8, y: 0.9),
                               CGPoint(x: 0.8, y: 0.1), CGPoint(x: 0.2, y: 0.1)]))
        for x in [CGFloat.nan, .infinity, -1, 0.005, 1.01] {
            var clipped = large
            clipped[0].x = x
            XCTAssertNil(proposed(clipped))
        }
    }

    func testPreviewSizeRotationAndWrongPageRejection() throws {
        try requireVisionBuffers()
        let bitmap = try XCTUnwrap(CGContext(data: nil, width: 1200, height: 1600, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        bitmap.setFillColor(CGColor(gray: 0.97, alpha: 1))
        bitmap.fill(CGRect(x: 0, y: 0, width: 1200, height: 1600))
        let bytes = try XCTUnwrap(ScanEffects.encode(try XCTUnwrap(bitmap.makeImage())))
        let crop = try XCTUnwrap(proposed(large))
        let first = try XCTUnwrap(ScanEffects.preview(bytes, maxPixels: 720, perspective: crop))
        let rotated = try XCTUnwrap(ScanEffects.preview(bytes, maxPixels: 720, enhance: true, turns: 1, perspective: crop))
        XCTAssertLessThanOrEqual(max(first.width, first.height), 720)
        XCTAssertGreaterThan(first.height, first.width)
        XCTAssertEqual(rotated.width, first.height)
        XCTAssertEqual(rotated.height, first.width)
        XCTAssertNil(ScanEffects.preview(bytes, perspective: proposed(large, page: 2)))
    }

    func testUnsupportedInputsAndDICOMRemainExcluded() throws {
        let bytes = Data("Invalid image".utf8)
        let crop = try XCTUnwrap(proposed(large))
        XCTAssertNil(try ScanPerspective.detect(bytes, filename: "frame.dcm"))
        XCTAssertNil(try ScanPerspective.detect(bytes, filename: "page.pdf"))
        XCTAssertNil(try ScanPerspective.detect(bytes, filename: "page.jpeg", page: 2))
        let dicom = Data(repeating: 0, count: 128) + Data("DICM".utf8)
        XCTAssertNil(try ScanPerspective.detect(dicom, filename: "photo.jpg"))
        XCTAssertNil(ScanEffects.preview(dicom, perspective: crop))
    }
}
