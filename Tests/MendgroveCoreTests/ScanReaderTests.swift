import CoreGraphics
import CoreText
import CoreVideo
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import XCTest
@testable import MendgroveCore

/// Every fixture is generated in memory from imaginary data.
final class ScanReaderTests: XCTestCase {
    func testReviewRowsCarryProvenanceAndPreserveQualifiers() throws {
        let rows: [(String, String, Double, String, String, Double?, Double?)] = [
            ("Glucose 97 mg/dL 70 - 99", "Glucose", 97, "", "mg/dL", 70, 99),
            ("LDL Cholesterol, Calculated: 117 H mg/dL <100", "LDL Cholesterol, Calculated", 117, "", "mg/dL", nil, nil),
            ("Glucose (mmol/L) 5.7 (3.9 - 6.1)", "Glucose", 5.7, "", "mmol/L", 3.9, 6.1),
            ("A1c 5.6 % 4.0–5.6", "A1c", 5.6, "", "%", 4, 5.6),
            ("WBC 5.1 10^3/uL 4.0–10.0", "WBC", 5.1, "", "10^3/uL", 4, 10),
            ("25-OH Vitamin D, Total 29.2 ng/mL", "25-OH Vitamin D, Total", 29.2, "", "ng/mL", nil, nil),
            ("| TSH | 1.64 | mIU/L | 0.40-4.50 |", "TSH", 1.64, "", "mIU/L", 0.4, 4.5),
            ("Hemoglobin A1c 5.5 4.0 - 5.6 %", "Hemoglobin A1c", 5.5, "", "%", 4, 5.6),
            ("Platelet Count\t234\tx10^3/µL\t140 - 440", "Platelet Count", 234, "", "x10^3/µL", 140, 440),
            ("Troponin: < 0.01 ng/mL", "Troponin", 0.01, "<", "ng/mL", nil, nil),
            ("eGFR ≥90 mL/min/1.73 m²", "eGFR", 90, "≥", "mL/min/1.73 m²", nil, nil),
            ("Thyrotropin <= .35 uIU/mL", "Thyrotropin", 0.35, "≤", "uIU/mL", nil, nil),
            ("**Basophils** 2% (H) 0 to 1", "Basophils", 2, "", "%", 0, 1),
            ("Albumin 4.1 g/dL Ref: 3.2 – 5.4", "Albumin", 4.1, "", "g/dL", 3.2, 5.4),
            ("Albumin 5.5 g⁄dL 3.2-5.4 H", "Albumin", 5.5, "", "g/dL", 3.2, 5.4),
            ("Alkaline phosphatase 129 U/L (Reference range: 45-122 U/L)", "Alkaline phosphatase", 129, "", "U/L", 45, 122),
            ("Resting heart rate 67 bpm", "Resting heart rate", 67, "", "bpm", nil, nil),
            ("Systolic 110 mmHg", "Systolic", 110, "", "mmHg", nil, nil)
        ]
        for (source, name, value, relation, units, low, high) in rows {
            let candidates = ScanReader.candidates(in: ["unrelated", "", source])
            XCTAssertEqual(candidates.count, 1, source)
            guard let reading = candidates.first else { continue }
            XCTAssertEqual(reading.title, name, source)
            XCTAssertEqual(reading.value, value, source)
            XCTAssertEqual(reading.qualifier, relation, source)
            XCTAssertEqual(reading.unit, units, source)
            XCTAssertEqual(reading.low, low, source)
            XCTAssertEqual(reading.high, high, source)
            XCTAssertEqual(reading.page, 3, source)
            XCTAssertEqual(reading.line, source)
        }
    }

    func testInclusiveAndStrictReferencesRequireExplicitSource() throws {
        let rows = [
            "HDL cholesterol 65 mg/dL Reference: ≥ 40",
            "LDL cholesterol 102 mg/dL Reference: ≤ 100",
            "Troponin < 0.04 ng/mL (Ref: <= 0.08 ng/mL)",
            "eGFR ≥90 mL/min/1.73 m² Reference range: >= 60",
            "LDL cholesterol 102 mg/dL Reference: < 100",
            "HDL cholesterol 65 mg/dL Reference: > 40",
            "HDL cholesterol 65 mg/dL ≥40"
        ]
        let found = ScanReader.candidates(in: [rows.joined(separator: "\n")])
        XCTAssertEqual(found.map(\.line), rows)
        XCTAssertEqual(found.map(\.low), [40, nil, nil, 60, nil, 40, nil])
        XCTAssertEqual(found.map(\.high), [nil, 100, 0.08, nil, 100, nil, nil])
        XCTAssertEqual(found.filter(\.upperExclusive).map(\.high),[100])
        XCTAssertEqual(found.filter(\.lowerExclusive).map(\.low),[40])
        XCTAssertEqual(found.map(\.qualifier), ["", "", "<", "≥", "", "", ""])
        let table = [["Test", "Value", "Unit", "Reference interval"], ["HDL", "65", "mg/dL", "≥ 40"]]
        let item = try XCTUnwrap(ScanReader.tableCandidates(table, page: 2).first)
        XCTAssertEqual(item.low, 40)
        XCTAssertEqual(item.line, "HDL\t65\tmg/dL\t≥ 40")
        for bad in ["≥ 40 mmol/L", "≥ 40 mg/dL 2026", "≥ 40 and ≤90", "≤ 1,000", "< = 40"] {
            XCTAssertTrue(ScanReader.candidates(in: ["HDL 65 mg/dL Reference: " + bad]).isEmpty, bad)
        }
    }

    func testAmbiguousRowsAreNotConverted() throws {
        let rows = [
            "Room 243", "Patient 43 years", "DOB 12/12/1998", "Normal range: 70-99 mg/dL",
            "Reference: <100 mg/dL", "Target LDL 50 mg/dL", "Total 7%",
            "Metformin 500 mg", "Dextrose 5%", "Acetaminophen 10 mg/mL every 4 hours",
            "Risk 12.5%", "Glucose 97 95 mg/dL", "Glucose 97 mg/dL 95 mg/dL", "Glucose 97 mg/dL 70-99 mmol/L",
            "Glucose 95 mg/dL 140-5", "Glucose 1,234 mg/dL", "Glucose 4,2 mmol/L",
            "Blood pressure 125/85 mmHg", "White count 12", "Glucose 75 - 100 mg/dL", "Glucose 75-100 mg/dL",
            "Glucose 70 to 99 mg/dL", "Glucose less than 95 mg/dL", "Iron between 45 and 170 ug/dL",
            "Glucose 3.1\nmg/dL", "Weight 115 lb", "Patient ID: 9 mg/dL",
            "Value 123 mg/dL", "Result: 123 mg/dL", "HbA1c previous value 7.2%",
            "1 mg/dL", "Glucose infinity mg/dL", "ALT 1.2 U/L 1.0 to 1.0", "example 12 mg/dL",
            "Glucose\n90 mg/dL", "—", "E-mail: person@example.org", "ALT 23 U/L prior 20"
        ]
        for row in rows { XCTAssertTrue(ScanReader.candidates(in: [row]).isEmpty, row) }
    }

    func testStructuredRowsUseOnlyIdentifiedCurrentResults() throws {
        let rows = [
            ["Test name", "Current\nresult", "Previous result", "Date", "Units", "Reference interval"],
            ["Glucose", "91", "103", "12/15", "mg/dL", "70-99"],
            ["Glucose", "", "101", "12/14", "mg/dL", "70-99"],
            ["Albumin", "4.0", "4.6", "12/14", "g/dL", "3.2-5.1"],
            ["Chloride", "104", "103", "12/14", "mmol/L", "95-110"],
            ["Custom", "120\n121", "91", "12/14", "mg/dL", "70-99"],
            ["Creatinine", "0.8", "1.2", "mg/dL", "0.7-1.3"]
        ]
        let candidates = ScanReader.tableCandidates(rows, page: 8, skipping: [4])
        XCTAssertEqual(candidates.map(\.title), ["Glucose", "Albumin"])
        XCTAssertEqual(candidates.map(\.value), [91, 4])
        XCTAssertEqual(candidates.first?.line, rows[1].joined(separator: "\t"))
        XCTAssertEqual(candidates.first?.page, 8)
        XCTAssertEqual(candidates.first?.low, 70)
        let ambiguous = [["Test", "Value", "Result", "Unit"], ["Glucose", "91", "103", "mg/dL"]]
        XCTAssertTrue(ScanReader.tableCandidates(ambiguous, page: 1).isEmpty)
    }

    func testUnicodeTextAndMarkdown() throws {
        let text = """
        # Sample report
        - Glucose: 91 mg/dL
        - CRP: 0.5 mg/L
        """
        for encoding in [String.Encoding.utf8, .utf16, .utf32] {
            let bytes = try XCTUnwrap(text.data(using: encoding))
            let scan = try ScanReader.scan(bytes, filename: "fixture.MD")
            XCTAssertEqual(scan.pages, [text])
            XCTAssertEqual(scan.candidates.map(\.title), ["Glucose", "CRP"])
            XCTAssertEqual(scan.pageCount, 1)
            XCTAssertFalse(scan.usedOCR)
            XCTAssertFalse(scan.requiresPassword)
            XCTAssertTrue(scan.warnings.isEmpty)
            XCTAssertNil(ScanReader.thumbnail(bytes, filename: "fixture.MD", maxPixels: 500))
        }
    }

    func testPDFColumnsResumeReadingOrderAndTrackPages() throws {
        let data = try syntheticPDF(pageCount: 2)
        let progress = ProgressLog()
        let result = try ScanReader.scan(data, filename: "fixture.PDF") { progress.add($0, $1) }
        XCTAssertFalse(result.usedOCR)
        XCTAssertTrue(result.warnings.isEmpty)
        XCTAssertEqual(result.pages.count, 2)
        XCTAssertEqual(result.pageCount, 2)
        XCTAssertEqual(progress.items, [[1, 2], [2, 2]])
        XCTAssertEqual(result.candidates.map(\.title), ["Glucose", "Albumin", "Glucose", "Albumin"], "\(result.pages)")
        XCTAssertEqual(result.candidates.map(\.value), [91, 4.2, 92, 4.2], "\(result.pages)")
        XCTAssertEqual(result.candidates.map(\.page), [1, 1, 2, 2])
        let text = result.pages[1]
        let positions = try ScanReader.pdfRegions(data, page: 2, matching: text)
        let glucose = try XCTUnwrap(positions.first { (text as NSString).substring(with: $0.range).contains("Glucose") })
        XCTAssertTrue(glucose.bounds.contains(CGPoint(x: 0.10, y: 0.85)), "\(glucose.bounds)")
        XCTAssertTrue(glucose.bounds.contains(CGPoint(x: 0.75, y: 0.85)), "Locate all cells on the matching row")
        XCTAssertTrue(try ScanReader.pdfRegions(data, page: 2, matching: "different").isEmpty)
        XCTAssertTrue(try ScanReader.pdfRegions(data, page: 3, matching: text).isEmpty)
        let changed = (text as NSString).substring(with: glucose.range).replacingOccurrences(of: "\t", with: "   ")
        let aligned = try ScanReader.pdfRegions(data, page: 2, matching: changed)
        XCTAssertEqual(aligned.first?.bounds, glucose.bounds)
        XCTAssertEqual(aligned.first?.range, NSRange(location: 0, length: changed.utf16.count))
        let duplicate = changed + "\n" + changed
        XCTAssertTrue(try ScanReader.pdfRegions(data, page: 2, matching: duplicate).isEmpty)
        let thumb = try XCTUnwrap(ScanReader.thumbnail(data, filename: "fixture.data", maxPixels: 310))
        let image = try preview(thumb)
        XCTAssertEqual(max(image.width, image.height), 310)
        XCTAssertTrue(image.height > image.width)
    }

    func testPDFRasterFillsTargetAtDifferentScalesAndRotations() throws {
        let output = try XCTUnwrap(CFDataCreateMutable(nil, 0))
        let consumer = try XCTUnwrap(CGDataConsumer(data: output))
        var media = CGRect(x: 0, y: 0, width: 200, height: 220)
        let crop = CGRect(x: 20, y: 30, width: 100, height: 150)
        let pdf = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &media, nil))
        pdf.beginPDFPage(nil)
        pdf.setFillColor(gray: 0, alpha: 1)
        pdf.fill(crop)
        pdf.endPDFPage()
        pdf.closePDF()
        for rotation in [0, 90, 180, 270] {
            let document = try XCTUnwrap(PDFDocument(data: output as Data))
            let page = try XCTUnwrap(document.page(at: 0))
            page.setBounds(crop, for: .cropBox)
            page.rotation = rotation
            let data = try XCTUnwrap(document.dataRepresentation())
            for side in [75, 2100] {
                let thumbnail = try XCTUnwrap(ScanReader.thumbnail(data, filename: "crop.pdf", maxPixels: side))
                let image = try preview(thumbnail)
                let portrait = rotation % 180 == 0
                XCTAssertEqual(image.width, portrait ? side * 2 / 3 : side)
                XCTAssertEqual(image.height, portrait ? side : side * 2 / 3)
                let gray = try XCTUnwrap(CGContext(data: nil, width: 10, height: 10, bitsPerComponent: 8,
                                                  bytesPerRow: 10, space: CGColorSpaceCreateDeviceGray(),
                                                  bitmapInfo: CGImageAlphaInfo.none.rawValue))
                gray.draw(image, in: CGRect(x: 0, y: 0, width: 10, height: 10))
                let samples = UnsafeRawBufferPointer(start: try XCTUnwrap(gray.data), count: 100)
                XCTAssertTrue(samples.allSatisfy { $0 < 30 }, "Unfilled crop at \(side) pixels, rotation \(rotation)")
            }
        }
    }

    func testPDFPasswordRemainsRequired() throws {
        let data = try syntheticPDF(pageCount: 1, password: "synthetic-test")
        let result = try ScanReader.scan(data, filename: "fixture.pdf")
        XCTAssertTrue(result.requiresPassword)
        XCTAssertTrue(result.warnings.first?.contains("password") == true)
        XCTAssertTrue(result.pages.isEmpty)
        XCTAssertTrue(result.candidates.isEmpty)
        XCTAssertNil(ScanReader.thumbnail(data, filename: "fixture.pdf", maxPixels: 200))
        XCTAssertNil(ScanReader.recognitionImage(data, filename: "fixture.pdf", page: 1))
        XCTAssertTrue(try ScanReader.pdfRegions(data, page: 1, matching: "Glucose").isEmpty)
        let unlocked = try XCTUnwrap(PDFDocument(data: data))
        XCTAssertTrue(unlocked.unlock(withPassword: "synthetic-test"))
        let doc = Document(filename: "fixture.pdf", data: data)
        XCTAssertThrowsError(try ScanCorrection.replacing("no", on: 1, in: doc, original: data))
    }

    func testCorrectionUsesActualPDFPageCount() throws {
        let data = try syntheticPDF(pageCount: 2)
        let doc = Document(filename: "report", data: data, pageCount: 3, pages: ["old", "other"])
        let updated = try ScanCorrection.replacing("revised", on: 1, in: doc, original: data)
        XCTAssertEqual(updated.pages, ["revised", "other"])
        XCTAssertEqual(updated.correctedPages, [1])
        XCTAssertThrowsError(try ScanCorrection.replacing("missing", on: 3, in: doc, original: data))
    }

    func testPDFPageLimitAndSourcePageNumbers() throws {
        let data = try syntheticPDF(pageCount: 201)
        let result = try ScanReader.scan(data, filename: "large.pdf")
        XCTAssertEqual(result.pageCount, 201)
        XCTAssertEqual(result.pages.count, 200)
        XCTAssertEqual(result.candidates.last?.page, 200)
        XCTAssertTrue(result.warnings.contains(where: { $0.contains("200") }))
    }

    func testEmptyAndUnsupportedFilesHaveClearWarnings() throws {
        for (data, filename) in [
            (Data(), "empty.txt"), (Data([0, 0, 5, 1, 2, 3]), "test.dcm"),
            (Data([0, 0xFF, 0]), "binary.md"), (Data("not an image".utf8), "x.jpg")
        ] {
            let result = try ScanReader.scan(data, filename: filename)
            XCTAssertTrue(result.pages.isEmpty)
            XCTAssertTrue(result.candidates.isEmpty)
            XCTAssertFalse(result.warnings.isEmpty)
            XCTAssertNil(ScanReader.thumbnail(data, filename: filename, maxPixels: 250))
        }
    }

    func testTextAndCandidateLimits() throws {
        let data = Data(String(repeating: "Glucose 91 mg/dL\n", count: 130_000).utf8)
        let scan = try ScanReader.scan(data, filename: "large.txt")
        XCTAssertEqual(scan.candidates.count, 500)
        XCTAssertLessThanOrEqual(try XCTUnwrap(scan.pages.first).utf8.count, 2_000_000)
        XCTAssertTrue(scan.warnings.contains { $0.contains("500") })
        XCTAssertTrue(scan.warnings.contains { $0.contains("2 MB") })
        let noBreak = try ScanReader.scan(Data(String(repeating: "é", count: 1_050_000).utf8), filename: "large.md")
        XCTAssertLessThanOrEqual(try XCTUnwrap(noBreak.pages.first).utf8.count, 2_000_000)
        XCTAssertTrue(try XCTUnwrap(noBreak.pages.first).hasPrefix("ééé"))
    }

    func testCancellationIsObservedBetweenPages() async throws {
        let data = try syntheticPDF(pageCount: 5)
        let log = ProgressLog()
        let task = Task.detached {
            try ScanReader.scan(data, filename: "test.pdf") { page, total in
                log.add(page, total)
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        do {
            _ = try await task.value
            XCTFail("Scan completed after cancellation")
        } catch is CancellationError {
            XCTAssertEqual(log.items, [[1, 5]])
        }
    }

    func testThumbnailOrientationAndPrivateMetadata() throws {
        let data = try syntheticImageData(orientation: .right)
        XCTAssertNotNil(data.range(of: Data("PRIVATE_FIXTURE".utf8)))
        let thumb = try XCTUnwrap(ScanReader.thumbnail(data, filename: "scan.jpg", maxPixels: 220))
        let image = try preview(thumb)
        XCTAssertEqual(image.height, 220)
        XCTAssertLessThan(image.width, image.height)
        XCTAssertNil(thumb.range(of: Data("PRIVATE_FIXTURE".utf8)))
        XCTAssertNil(ScanReader.thumbnail(data, filename: "scan.jpg", maxPixels: -1))
        XCTAssertNil(ScanReader.thumbnail(data, filename: "scan.jpg", maxPixels: 0))
        XCTAssertNotNil(ScanReader.thumbnail(data, filename: "attachment.bin", maxPixels: 220))
    }

    func testViewerLargeImageLimitsAndOrientation() throws {
        // An intentionally wide synthetic strip exercises detail levels without
        // allocating a full-size photograph in the test runner.
        let context = try XCTUnwrap(CGContext(data: nil, width: 6400, height: 480, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 6400, height: 480))
        draw(context, "Fictional test strip", x: 45, y: 210, size: 30)
        let image = try XCTUnwrap(context.makeImage())
        let data = try XCTUnwrap(ScanEffects.encode(image, png: true))
        let standard = try XCTUnwrap(ScanEffects.preview(data))
        XCTAssertEqual(standard.width, 2800)
        let more = try XCTUnwrap(ScanEffects.preview(data, maxPixels: Int.max))
        XCTAssertEqual(more.width, 4600)
        XCTAssertEqual(more.height, 345)
        let recognition = try XCTUnwrap(ScanReader.recognitionImage(data, filename: "strip.png", page: 1))
        XCTAssertEqual(recognition.width, 1800)
        XCTAssertNil(ScanEffects.preview(data, page: 2))
        XCTAssertNil(ScanEffects.preview(data, page: 0))
        let rotated = try XCTUnwrap(ScanEffects.preview(syntheticImageData(orientation: .right), maxPixels: 300))
        XCTAssertEqual(rotated.height, 300)
        XCTAssertLessThan(rotated.width, rotated.height)
    }

    func testVisionAccurateOCRAndSourcePage() throws {
        try requireVisionBuffers()
        let image = try syntheticImageData()
        let result = try ScanReader.scan(image, filename: "scan.jpg")
        XCTAssertTrue(result.usedOCR)
        XCTAssertEqual(result.pageCount, 1)
        XCTAssertEqual(result.pages.count, 1)
        XCTAssertTrue(try XCTUnwrap(result.pages.first, "\(result.warnings)").localizedCaseInsensitiveContains("Glucose"), "\(result.warnings) \(result.pages)")
        XCTAssertTrue(result.candidates.contains { $0.title.lowercased() == "glucose" && $0.value == 91 }, "\(result.pages)")
    }

    func testVisionFindsImageInPDFWithSparseHeader() throws {
        try requireVisionBuffers()
        let image = try syntheticImage()
        for width: CGFloat in [600, 300] {
            let pdf = try syntheticPDF(pageCount: 1, image: image, width: width)
            let result = try ScanReader.scan(pdf, filename: "embedded.pdf")
            XCTAssertTrue(result.usedOCR, "\(result.pages)")
            XCTAssertEqual(result.pageCount, 1)
            XCTAssertTrue(result.pages.first?.localizedCaseInsensitiveContains("Glucose") == true, "\(result.warnings) \(result.pages)")
            XCTAssertTrue(result.candidates.contains { $0.title.lowercased() == "glucose" && $0.value == 91 }, "\(result.pages)")
        }
    }

    func testVisionRespectsPhotoMetadataAndTIFFPageNumbers() throws {
        try requireVisionBuffers()
        let image = try syntheticImage()
        let canvas = try XCTUnwrap(CGContext(data: nil, width: image.height, height: image.width, bitsPerComponent: 8,
                                            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        canvas.translateBy(x: CGFloat(image.height), y: 0)
        canvas.rotate(by: .pi / 2)
        canvas.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let output = try XCTUnwrap(CFDataCreateMutable(nil, 0))
        let writer = try XCTUnwrap(CGImageDestinationCreateWithData(output, UTType.tiff.identifier as CFString, 2, nil))
        CGImageDestinationAddImage(writer, try XCTUnwrap(canvas.makeImage()),
                                   [kCGImagePropertyOrientation: CGImagePropertyOrientation.right.rawValue] as CFDictionary)
        CGImageDestinationAddImage(writer, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(writer))
        let result = try ScanReader.scan(output as Data, filename: "pages.tiff")
        XCTAssertEqual(result.pageCount, 2)
        XCTAssertEqual(result.candidates.filter { $0.title.lowercased() == "glucose" && $0.value == 91 }.map(\.page),
                       [1, 2], "\(result.warnings) \(result.pages)")
    }

    func testVisionManualRetryReadsOnlyRequestedPage() async throws {
        try requireVisionBuffers()
        let pdf = try syntheticPDF(pageCount: 3, image: syntheticImage(), width: 300)
        XCTAssertNil(ScanReader.recognitionImage(pdf, filename: "report.pdf", page: 0))
        XCTAssertNil(ScanReader.recognitionImage(pdf, filename: "report.pdf", page: 4))
        var crop = CGRect.scanPage
        let image = try XCTUnwrap(ScanReader.recognitionImage(pdf, filename: "report.pdf", page: 2) { crop = $0 })
        XCTAssertLessThan(crop.width, 0.6)
        let retry = try ScanReader.recognizeRenderedPage(image, crop: crop)
        XCTAssertEqual(retry.pageCount, 1)
        XCTAssertTrue(retry.pages.first?.localizedCaseInsensitiveContains("specimen 2") == true, "\(retry.pages)")
        XCTAssertTrue(retry.candidates.contains { $0.title.lowercased() == "glucose" && $0.value == 91 }, "\(retry.pages)")
        let transcript = try XCTUnwrap(retry.pages.first) as NSString
        let glucose = try XCTUnwrap(retry.regions.first { transcript.substring(with: $0.range).contains("Glucose") })
        XCTAssertEqual(glucose.bounds.midY, 0.515, accuracy: 0.01, "Restore position after trimming blank margins")
        XCTAssertLessThan(glucose.bounds.maxX, 0.52)
        if #available(macOS 26, *) {
            let tables = try await ScanReader.recognizeTables(on: syntheticImage(), page: 2)
            XCTAssertEqual(tables.page, 2)
            XCTAssertFalse(tables.candidates.isEmpty)
            XCTAssertTrue(tables.candidates.allSatisfy { $0.page == 2 })
            XCTAssertEqual(tables.tables.map(\.count), tables.rowBounds.map(\.count))
            let rows = try XCTUnwrap(tables.tables.first)
            let index = try XCTUnwrap(rows.firstIndex { $0.contains { $0.localizedCaseInsensitiveContains("Glucose") } })
            let region = tables.rowBounds[0][index]
            XCTAssertEqual(region.midY, 0.665, accuracy: 0.035)
            XCTAssertGreaterThan(region.width, 0.6)
        }
    }

    func testVisionTableRecognitionIfAvailable() async throws {
        guard #available(macOS 26, *) else { throw XCTSkip("Structured document recognition requires macOS 26.") }
        try requireVisionBuffers()
        let image = try syntheticImageData()
        let invalidPage = try await ScanReader.recognizeTables(image, filename: "scan.jpg", page: 2)
        XCTAssertFalse(invalidPage.warnings.isEmpty)
        XCTAssertTrue(invalidPage.tables.isEmpty)
        let result = try await ScanReader.recognizeTables(image, filename: "scan.jpg")
        XCTAssertFalse(result.tables.isEmpty, "\(result.warnings)")
        XCTAssertTrue(result.tables.joined().joined().contains { $0.localizedCaseInsensitiveContains("Glucose") })
        XCTAssertTrue(result.candidates.contains { $0.title.lowercased() == "glucose" && $0.value == 91 }, "\(result.tables)")
    }
}

/// Headless or restricted environments may prohibit even tiny IOSurface allocations.
/// Skip only on a failed system prerequisite. Recognition errors still fail tests.
func requireVisionBuffers() throws {
    var buffer: CVPixelBuffer?
    let status = CVPixelBufferCreate(nil, 64, 64, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
        [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer)
    guard status == kCVReturnSuccess else {
        throw XCTSkip("Vision needs an IOSurface-backed pixel buffer. Core Video returned \(status).")
    }
}

private final class ProgressLog: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [[Int]] = []
    var items: [[Int]] { lock.withLock { events } }
    func add(_ page: Int, _ count: Int) { lock.withLock { events.append([page, count]) } }
}

private func draw(_ context: CGContext, _ text: String, x: CGFloat, y: CGFloat, size: CGFloat = 14) {
    let font = CTFontCreateWithName("Helvetica" as CFString, size, nil)
    let attributed = NSAttributedString(string: text, attributes: [
        NSAttributedString.Key(kCTFontAttributeName as String): font,
        NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1)
    ])
    context.textMatrix = .identity
    context.textPosition = CGPoint(x: x, y: y)
    CTLineDraw(CTLineCreateWithAttributedString(attributed), context)
}

private func syntheticPDF(pageCount: Int, password: String? = nil, image: CGImage? = nil, width: CGFloat = 600) throws -> Data {
    let output = try XCTUnwrap(CFDataCreateMutable(nil, 0))
    let consumer = try XCTUnwrap(CGDataConsumer(data: output))
    var rect = CGRect(x: 0, y: 0, width: 612, height: 792)
    var options: [String: Any] = [:]
    if let password {
        options[kCGPDFContextUserPassword as String] = password
        options[kCGPDFContextOwnerPassword as String] = "synthetic-owner"
    }
    let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &rect, options as CFDictionary))
    for i in 0..<pageCount {
        context.beginPDFPage(nil)
        draw(context, "Synthetic specimen \(i + 1)", x: 36, y: 740, size: 18)
        if let image {
            context.draw(image, in: CGRect(x: 6, y: 275, width: width, height: width * 2 / 3))
        } else {
            // A column-major PDF whose content stream is not in reading order.
            draw(context, "Glucose", x: 36, y: 670)
            draw(context, "Albumin", x: 36, y: 640)
            draw(context, "4.2", x: 215, y: 640)
            draw(context, "\(91 + i)", x: 215, y: 670)
            draw(context, "mg/dL", x: 310, y: 670)
            draw(context, "g/dL", x: 310, y: 640)
            draw(context, "70-99", x: 450, y: 670)
            draw(context, "3.1-5.2", x: 450, y: 640)
        }
        context.endPDFPage()
    }
    context.closePDF()
    return output as Data
}

private func syntheticImage() throws -> CGImage {
    let context = try XCTUnwrap(CGContext(data: nil, width: 1800, height: 1200, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    context.setFillColor(CGColor(gray: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 1800, height: 1200))
    draw(context, "Synthetic laboratory report", x: 90, y: 1060, size: 58)
    let rows = [
        ["Test", "Result", "Unit", "Reference"],
        ["Glucose", "91", "mg/dL", "70-99"],
        ["Albumin", "4.2", "g/dL", "3.1-5.2"],
        ["Sodium", "141", "mmol/L", "135-145"],
        ["Chloride", "103", "mmol/L", "98-107"],
        ["Calcium", "9.5", "mg/dL", "8.1-10.3"],
        ["Potassium", "4.3", "mmol/L", "3.5-5.1"]
    ]
    for (r, line) in rows.enumerated() {
        for (c, text) in line.enumerated() {
            let box = CGRect(x: 90 + c * 400, y: 850 - r * 115, width: 400, height: 115)
            context.setStrokeColor(CGColor(gray: 0.6, alpha: 1))
            context.stroke(box, width: 2)
            draw(context, text, x: box.minX + 40, y: box.minY + 44, size: 48)
        }
    }
    return try XCTUnwrap(context.makeImage())
}

private func syntheticImageData(orientation: CGImagePropertyOrientation = .up) throws -> Data {
    let output = try XCTUnwrap(CFDataCreateMutable(nil, 0))
    let writer = try XCTUnwrap(CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(writer, try syntheticImage(), [
        kCGImagePropertyOrientation: orientation.rawValue,
        kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFArtist: "PRIVATE_FIXTURE"],
        kCGImageDestinationLossyCompressionQuality: 0.95
    ] as CFDictionary)
    XCTAssertTrue(CGImageDestinationFinalize(writer))
    return output as Data
}

private func preview(_ data: Data) throws -> CGImage {
    let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
    return try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
}
