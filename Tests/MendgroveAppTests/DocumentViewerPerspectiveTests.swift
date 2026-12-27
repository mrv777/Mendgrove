import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import CoreText
import CoreVideo
import Foundation
import MendgroveCore
import XCTest
@testable import Mendgrove

final class DocumentViewerPerspectiveTests: XCTestCase {
    private let skew = [CGPoint(x: 250, y: 1650), CGPoint(x: 1295, y: 1750),
                        CGPoint(x: 1470, y: 250), CGPoint(x: 105, y: 105)]

    /// Project a typeset page onto a dark desk. The interior grid is intentionally
    /// prominent enough to confuse a generic rectangle detector.
    private func photograph(_ corners: [CGPoint]) throws -> Data {
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(nil, 64, 64, kCVPixelFormatType_32BGRA,
            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer)
        guard status == kCVReturnSuccess else { throw XCTSkip("Core Video pixel buffers unavailable (\(status)).") }
        let page = try XCTUnwrap(CGContext(data: nil, width: 1200, height: 1600, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        page.setFillColor(CGColor(gray: 0.98, alpha: 1))
        page.fill(CGRect(x: 0, y: 0, width: 1200, height: 1600))
        func write(_ text: String, y: CGFloat, size: CGFloat) {
            let line = NSAttributedString(string: text, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, size, nil),
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0.08, alpha: 1)
            ])
            page.textPosition = CGPoint(x: 95, y: y)
            CTLineDraw(CTLineCreateWithAttributedString(line), page)
        }
        write("Lakeview | Diagnostic services", y: 1450, size: 55)
        write("Synthetic reading summary       Collection date: March 4, 2026", y: 1360, size: 32)
        write("Glucose 91 mg/dL", y: 1220, size: 46)
        write("Albumin 4.2 g/dL", y: 1140, size: 46)
        page.setStrokeColor(CGColor(gray: 0.22, alpha: 1))
        page.setLineWidth(3)
        page.stroke(CGRect(x: 70, y: 100, width: 1060, height: 930))
        for y in stride(from: 960, through: 140, by: -80) {
            write("Collection details     |     Example reference       |    Sample only", y: CGFloat(y), size: 30)
            page.move(to: CGPoint(x: 70, y: y - 24))
            page.addLine(to: CGPoint(x: 1130, y: y - 24))
            page.strokePath()
        }
        let projection = CIFilter.perspectiveTransform()
        projection.inputImage = CIImage(cgImage: try XCTUnwrap(page.makeImage()))
        projection.topLeft = corners[0]
        projection.topRight = corners[1]
        projection.bottomRight = corners[2]
        projection.bottomLeft = corners[3]
        let desk = CIImage(color: CIColor(red: 0.24, green: 0.20, blue: 0.18))
        let scene = try XCTUnwrap(projection.outputImage).composited(over: desk)
        let renderer = CIContext(options: [.useSoftwareRenderer: true])
        let image = try XCTUnwrap(renderer.createCGImage(scene, from: CGRect(x: 0, y: 0, width: 1536, height: 1920)))
        return try XCTUnwrap(ScanEffects.encode(image))
    }

    @MainActor func testStraightenRecognizeAndRestoreMatchingHighlight() async throws {
        let bytes = try photograph(skew)
        let doc = Document(filename: "phone.jpg", data: bytes, pages: ["Old text"])
        let snapshot = LoadedLibrary(library: Library(people: [Person("Sample")]), demoData: [doc.id: bytes])
        let reader = DocumentReader()
        await reader.load(doc, library: snapshot, initial: 1)
        await reader.displayImage()
        XCTAssertNil(reader.page.perspective)
        XCTAssertEqual(reader.bitmap?.width, 1536)
        reader.togglePerspective()
        await reader.recognize(doc)
        let crop = try XCTUnwrap(reader.page.perspective, reader.recognitionError ?? "No corners found")
        let corrected = try XCTUnwrap(reader.bitmap)
        XCTAssertLessThan(corrected.width, 1536)
        XCTAssertTrue(reader.page.adjusted)
        XCTAssertNil(reader.editedText)
        XCTAssertEqual(reader.text(doc, on: 1), "Old text")
        XCTAssertEqual(reader.original, bytes)
        reader.start(.text)
        await reader.recognize(doc)
        let scan = try XCTUnwrap(reader.editedText)
        XCTAssertEqual(scan.page.perspective, crop)
        XCTAssertTrue(scan.candidates.contains { $0.title.lowercased() == "glucose" && $0.value == 91 }, scan.text)
        let row = try XCTUnwrap(scan.regions.first { (scan.text as NSString).substring(with: $0.range).contains("Glucose") })
        XCTAssertEqual(row.bounds.midY, 0.77, accuracy: 0.05)
        reader.togglePerspective()
        XCTAssertNil(reader.page.perspective)
        XCTAssertNil(reader.highlight)
        reader.rotate()
        reader.start(.locate(row.range))
        await reader.recognize(doc)
        XCTAssertEqual(reader.page.perspective, crop)
        XCTAssertEqual(try XCTUnwrap(reader.highlight).bounds.midX, row.bounds.midY, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(reader.highlight).bounds.midY, 1 - row.bounds.midX, accuracy: 0.0001)
        reader.reset()
        XCTAssertNil(reader.highlight)
        XCTAssertNil(reader.page.perspective)
        reader.restoreText()
        XCTAssertEqual(reader.text(doc, on: 1), "Old text")
        XCTAssertEqual(reader.original, bytes)
    }

    @MainActor func testSmallAndAlreadyFlatPagesKeepThePriorPreview() async throws {
        let flat = [CGPoint(x: 128, y: 1730), CGPoint(x: 1408, y: 1730),
                    CGPoint(x: 1408, y: 190), CGPoint(x: 128, y: 190)]
        let small = [CGPoint(x: 390, y: 1190), CGPoint(x: 940, y: 1160),
                     CGPoint(x: 930, y: 530), CGPoint(x: 420, y: 510)]
        for corners in [flat, small] {
            let bytes = try photograph(corners)
            let doc = Document(filename: "phone.jpg", data: bytes)
            let snapshot = LoadedLibrary(library: Library(people: [Person("Sample")]), demoData: [doc.id: bytes])
            let reader = DocumentReader()
            await reader.load(doc, library: snapshot, initial: 1)
            await reader.displayImage()
            let before = try XCTUnwrap(reader.bitmap)
            reader.togglePerspective()
            await reader.recognize(doc)
            XCTAssertNotNil(reader.recognitionError)
            XCTAssertNil(reader.page.perspective)
            XCTAssertTrue(reader.bitmap === before)
        }
    }

    @MainActor func testFullPhotoPositionsNeverAppearOverTheStraightenedPreview() async throws {
        let tilted = [CGPoint(x: 390, y: 1710), CGPoint(x: 1440, y: 1510),
                      CGPoint(x: 1180, y: 95), CGPoint(x: 90, y: 320)]
        let bytes = try photograph(tilted)
        let doc = Document(filename: "tilt.jpg", data: bytes)
        let snapshot = LoadedLibrary(library: Library(people: [Person("Sample")]), demoData: [doc.id: bytes])
        let reader = DocumentReader()
        await reader.load(doc, library: snapshot, initial: 1)
        reader.start(.text)
        await reader.recognize(doc)
        let originalRow = try XCTUnwrap(reader.editedText?.regions.first)
        reader.enhance()
        reader.togglePerspective()
        await reader.recognize(doc)
        XCTAssertNotNil(reader.page.perspective)
        XCTAssertTrue(reader.page.enhanced)
        reader.start(.locate(originalRow.range))
        await reader.recognize(doc)
        XCTAssertNil(reader.page.perspective)
        XCTAssertTrue(reader.page.enhanced)
        XCTAssertEqual(reader.highlight?.bounds, originalRow.bounds)
        XCTAssertEqual(reader.highlight?.label, "Matching row · Full photo")
    }

    @MainActor func testDICOMAndPDFHaveNoStraightenAction() {
        let reader = DocumentReader()
        for source: DocumentReader.Source in [.dicom, .pdf, .locked, .text] {
            reader.source = source
            reader.togglePerspective()
            XCTAssertNil(reader.request)
            XCTAssertNil(reader.page.perspective)
        }
    }
}
