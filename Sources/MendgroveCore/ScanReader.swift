import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import Vision

/// A suggested transcription, never a medical interpretation or an accepted observation.
public struct ScanCandidate: Sendable, Identifiable {
    public var id: UUID
    public var title: String
    public var value: Double
    public var qualifier: String
    public var unit: String
    public var low: Double?
    public var high: Double?
    public var lowerExclusive: Bool
    public var upperExclusive: Bool
    /// One-based page number in the original.
    public var page: Int
    public var line: String

    public init(id: UUID = UUID(), title: String, value: Double, qualifier: String = "", unit: String,
                low: Double? = nil, high: Double? = nil, page: Int, line: String,
                lowerExclusive:Bool = false, upperExclusive:Bool = false) {
        self.lowerExclusive = lowerExclusive
        self.upperExclusive = upperExclusive
        self.id = id
        self.title = title
        self.value = value
        self.qualifier = qualifier
        self.unit = unit
        self.low = low
        self.high = high
        self.page = page
        self.line = line
    }
}

public struct ScanResult: Sendable {
    /// Index zero corresponds to the first page. Empty entries preserve source page numbers.
    public var pages: [String]
    /// Total pages in the original when known, which can exceed the indexing limit.
    public var pageCount: Int
    public var usedOCR: Bool
    public var warnings: [String]
    public var candidates: [ScanCandidate]
    public var requiresPassword: Bool
    /// Transient only. Ordinary import doesn't keep per-row geometry.
    package var regions: [ScanTextRegion] = []

    public init(pages: [String] = [], pageCount: Int = 0, usedOCR: Bool = false,
                warnings: [String] = [], candidates: [ScanCandidate] = [], requiresPassword: Bool = false) {
        self.pages = pages
        self.pageCount = pageCount
        self.usedOCR = usedOCR
        self.warnings = warnings
        self.candidates = candidates
        self.requiresPassword = requiresPassword
    }
}

/// UTF-16 text range and row position in the visible page. Normalized coordinates
/// start at the lower left, as in Vision. These never go into the library.
package struct ScanTextRegion: Sendable {
    package let range: NSRange
    package let bounds: CGRect
}

extension CGRect {
    static let scanPage = CGRect(x: 0, y: 0, width: 1, height: 1)

    /// Convert a Vision region relative to a cropped input back to full-page space.
    func onScanPage(_ crop: CGRect) -> CGRect {
        guard !isEmpty, minX.isFinite, minY.isFinite, width.isFinite, height.isFinite else { return .null }
        return applying(CGAffineTransform(a: crop.width, b: 0, c: 0, d: crop.height,
                                          tx: crop.minX, ty: crop.minY)).intersection(.scanPage)
    }
}

/// Synchronous in-memory extraction. Call off the main actor, ideally one document at a time.
/// Errors in a particular format are warnings so that original bytes can still be archived.
public enum ScanReader {
    static let maxCandidates = 500
    static let maxTextBytes = 2_000_000
    static let maxPages = 200
    static let maxInputBytes = 256 * 1024 * 1024
    private static let maxOCRPages = 40
    package static let maxPDFSide = 2400
    package static let maxPhotoSide = 1800
    private static let textTypes: Set<String> = [
        "txt", "md", "markdown", "text", "csv", "tsv", "json", "xml", "log", "mdown", "mdx"
    ]
    // Image I/O identifies these from the bytes. UTType conformance lookups may be
    // unavailable in extension processes or when Launch Services is inaccessible.
    private static let rasterTypes: Set<String> = [
        "public.jpeg", "public.jpeg-2000", "public.png", "public.heic", "public.heif", "public.avif",
        "public.tiff", "com.microsoft.bmp", "com.compuserve.gif", "org.webmproject.webp", "public.webp",
        "public.heics", "public.heifs", "public.jxl", "public.camera-raw-image", "com.adobe.raw-image"
    ]

    public static func scan(
        _ data: Data, filename: String,
        progress: @Sendable (Int, Int) -> Void = { _, _ in }
    ) throws -> ScanResult {
        try Task.checkCancellation()
        guard !data.isEmpty else { return ScanResult(warnings: ["This file is empty."]) }
        guard data.count <= maxInputBytes else {
            return ScanResult(warnings: ["Files larger than 256 MB can be kept as originals without text indexing."])
        }
        var state = Extraction()
        let ext = (filename as NSString).pathExtension.lowercased()
        if ScanDICOM.isFile(data, fileExtension: ext) {
            return ScanResult(warnings: ["DICOM originals are kept without text recognition or measurement extraction."])
        } else if isPDF(data, ext: ext) {
            try state.readPDF(data, progress: progress)
        } else if textTypes.contains(ext) {
            state.readText(data)
            progress(1, 1)
        } else if let source = imageSource(data) {
            try state.readImage(source, progress: progress)
        } else if ext.isEmpty && !data.prefix(1024).contains(0) {
            state.readText(data)
            progress(1, 1)
        } else {
            state.warn("No text preview is available for this file. You can still keep the original.")
        }
        try Task.checkCancellation()
        if !state.result.pages.isEmpty && state.result.pages.allSatisfy({ $0.isEmpty }) {
            state.warn("No readable text was found. The original can still be kept.")
        }
        state.result.candidates = candidates(in: state.result.pages)
        if state.result.candidates.count == maxCandidates {
            state.warn("Review is limited to the first \(maxCandidates) suggested readings.")
        }
        try Task.checkCancellation()
        return state.result
    }

    /// A bounded, metadata-free preview. No temporary plaintext files or system preview cache.
    public static func thumbnail(_ data: Data, filename: String, maxPixels: Int) -> Data? {
        guard !Task.isCancelled, maxPixels > 0, !data.isEmpty, data.count <= maxInputBytes else { return nil }
        let limit = min(4096, maxPixels)
        return autoreleasepool {
            let image: CGImage?
            let ext = (filename as NSString).pathExtension.lowercased()
            guard !ScanDICOM.isFile(data, fileExtension: ext) else { return nil }
            if isPDF(data, ext: ext) {
                guard let pdf = PDFDocument(data: data), !pdf.isLocked, pdf.allowsCopying,
                      pdf.pageCount > 0, let page = pdf.page(at: 0) else { return nil }
                image = render(page, maxSide: limit)
            } else if !textTypes.contains(ext), let source = imageSource(data) {
                image = resizedImage(source, index: primaryIndex(in: source), maxSide: limit)
            } else {
                return nil
            }
            guard !Task.isCancelled, let image, let data = CFDataCreateMutable(nil, 0),
                  let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
            else { return nil }
            CGImageDestinationAddImage(destination, image, [
                kCGImageDestinationLossyCompressionQuality: 0.9,
                kCGImageDestinationBackgroundColor: CGColor(gray: 1, alpha: 1)
            ] as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { return nil }
            return data as Data
        }
    }

    private struct Extraction {
        var result = ScanResult()
        var remaining = maxTextBytes
        var ocrPages = 0

        mutating func warn(_ message: String) {
            guard !result.warnings.contains(message) else { return }
            result.warnings.append(message)
        }

        mutating func append(_ raw: String) {
            var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.utf8.count > remaining {
                text = String(decoding: text.utf8.prefix(remaining), as: UTF8.self)
                if text.last == "\u{fffd}" { text.removeLast() }
                // Don't treat a clipped numeric measurement as a complete source row.
                if let boundary = text.lastIndex(where: { $0.isNewline }) {
                    text = String(text.prefix(upTo: boundary))
                } else if remaining >= 3 {
                    while text.utf8.count > remaining - 3 { text.removeLast() }
                    text.append("…")
                } else { text = "" }
                remaining = 0
                warn("Text indexing stops at 2 MB. The original file is unchanged.")
            } else {
                remaining -= text.utf8.count
            }
            result.pages.append(text)
        }

        mutating func readText(_ data: Data) {
            // Decode just enough for the index. Allow room for a UTF-16/32 byte-order mark and code units.
            let slice = data.prefix(maxTextBytes * 4 + 4)
            let encoding: String.Encoding
            if slice.starts(with: [0, 0, 0xfe, 0xff]) || slice.starts(with: [0xff, 0xfe, 0, 0]) {
                encoding = .utf32
            } else if slice.starts(with: [0xfe, 0xff]) || slice.starts(with: [0xff, 0xfe]) {
                encoding = .utf16
            } else {
                encoding = .utf8
            }
            var decoded = String(data: slice, encoding: encoding)
            if decoded == nil, data.count > slice.count {
                // This particular boundary may split a surrogate pair or UTF-8 scalar.
                for i in 1...3 {
                    decoded = String(data: slice.dropLast(i), encoding: encoding)
                    if decoded != nil { break }
                }
            }
            guard var text = decoded, !text.utf8.contains(0) else {
                warn("Text could not be decoded. Use UTF-8 or a Unicode file with a byte-order mark.")
                return
            }
            if text.first == "\u{feff}" { text.removeFirst() }
            if data.count > slice.count { warn("Text indexing stops at 2 MB. The original file is unchanged.") }
            result.pageCount = 1
            append(text)
        }

        mutating func readPDF(_ data: Data, progress: @Sendable (Int, Int) -> Void) throws {
            guard let document = PDFDocument(data: data) else {
                warn("This PDF could not be opened. Check the original file.")
                return
            }
            guard !document.isLocked else {
                result.requiresPassword = true
                warn("This PDF needs a password. You can keep it as supplied or index an unlocked copy.")
                return
            }
            result.pageCount = document.pageCount
            guard document.allowsCopying else {
                warn("This PDF restricts copying. Text extraction is unavailable.")
                return
            }
            guard result.pageCount > 0 else {
                warn("This PDF has no readable pages.")
                return
            }
            let count = min(result.pageCount, maxPages)
            if count < result.pageCount { warn("Only the first \(count) pages are indexed.") }
            for index in 0..<count {
                try Task.checkCancellation()
                guard remaining > 0 else {
                    warn("Text indexing stops at 2 MB. The original file is unchanged.")
                    break
                }
                try autoreleasepool {
                    guard let page = document.page(at: index) else {
                        warn("Some PDF pages could not be read.")
                        append("")
                        return
                    }
                    let selectable = try selectableText(page)
                    let quality = textScore(selectable)
                    let needsOCR = quality == 0 || (quality < 180 && hasPageArtwork(page))
                    if needsOCR, let text = try recognize({ render(page, maxSide: maxPDFSide, forRecognition: true) }) {
                        // Preserve a good text layer if OCR only found an isolated logo or a page number.
                        if quality == 0 || textScore(text) > quality {
                            append(text)
                            return
                        }
                    }
                    append(selectable)
                }
                progress(index + 1, count)
            }
        }

        mutating func readImage(_ source: CGImageSource, progress: @Sendable (Int, Int) -> Void) throws {
            let isTIFF = CGImageSourceGetType(source) as String? == UTType.tiff.identifier
            result.pageCount = isTIFF ? CGImageSourceGetCount(source) : 1
            let count = min(result.pageCount, maxOCRPages)
            if count < result.pageCount { warn("Only the first \(count) image pages are indexed.") }
            if !isTIFF, CGImageSourceGetCount(source) > 1 {
                warn("This image contains several frames. Only its primary frame is indexed.")
            }
            for index in 0..<count {
                try Task.checkCancellation()
                guard remaining > 0 else {
                    warn("Text indexing stops at 2 MB. The original file is unchanged.")
                    break
                }
                try autoreleasepool {
                    let imageIndex = isTIFF ? index : primaryIndex(in: source)
                    let text = try recognize({ resizedImage(source, index: imageIndex, maxSide: maxPhotoSide) })
                    append(text ?? "")
                }
                progress(index + 1, count)
            }
        }

        mutating func recognize(_ makeImage: () -> CGImage?, trackIn crop: CGRect? = nil) throws -> String? {
            guard ocrPages < maxOCRPages else {
                warn("Text recognition is limited to \(maxOCRPages) image pages per file. Selectable text is still indexed.")
                return nil
            }
            ocrPages += 1
            guard let image = makeImage() else {
                warn("Some images could not be decoded or exceeded the image size limit.")
                return nil
            }
            try Task.checkCancellation()
            result.usedOCR = true
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.automaticallyDetectsLanguage = true
            request.usesLanguageCorrection = false
            // A printed 9-point row can occupy less than 1% of a whole letter page.
            request.minimumTextHeight = 0.005
            do {
                // Image I/O and PDF rendering have already applied the source orientation.
                try VNImageRequestHandler(cgImage: image, orientation: .up).perform([request])
            } catch {
                try Task.checkCancellation()
                warn("On-device text recognition was unavailable for some pages.")
                return nil
            }
            try Task.checkCancellation()
            let observations = request.results ?? []
            if observations.count > 4096 { warn("Only the first 4,096 text regions per image are indexed.") }
            let fragments = observations.prefix(4096).compactMap { observation -> Fragment? in
                guard let text = observation.topCandidates(1).first?.string else { return nil }
                return Fragment(text: text, bounds: observation.boundingBox)
            }
            guard let crop else { return rows(fragments) }
            var regions: [ScanTextRegion] = []
            let text = rows(fragments) { range, rect in
                let bounds = rect.onScanPage(crop)
                if !bounds.isEmpty { regions.append(ScanTextRegion(range: range, bounds: bounds)) }
            }
            result.regions = regions
            return text
        }
    }

    private static func isPDF(_ data: Data, ext: String) -> Bool {
        ext == "pdf" || data.prefix(5).elementsEqual("%PDF-".utf8)
    }

    static func imageSource(_ data: Data) -> CGImageSource? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [
            kCGImageSourceShouldCache: false
        ] as CFDictionary), CGImageSourceGetCount(source) > 0,
              let name = CGImageSourceGetType(source) as String?, rasterTypes.contains(name) else { return nil }
        return source
    }

    static func primaryIndex(in source: CGImageSource) -> Int {
        let index = CGImageSourceGetPrimaryImageIndex(source)
        return index >= 0 && index < CGImageSourceGetCount(source) ? index : 0
    }

    static func resizedImage(_ source: CGImageSource, index: Int, maxSide: Int) -> CGImage? {
        guard let info = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
              let w = (info[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let h = (info[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              w > 0, h > 0, w <= 65_536, h <= 65_536, w * h <= 125_000_000
        else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, index, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSide
        ] as CFDictionary)
    }

    private static func render(_ page: PDFPage, maxSide: Int, forRecognition: Bool = false,
                               didCrop: ((CGRect) -> Void)? = nil) -> CGImage? {
        guard let pdf = page.pageRef else { return nil }
        return render(pdf, maxSide: maxSide, forRecognition: forRecognition, didCrop: didCrop)
    }

    static func render(_ pdf: CGPDFPage, maxSide: Int, forRecognition: Bool = false,
                       didCrop: ((CGRect) -> Void)? = nil) -> CGImage? {
        guard !Task.isCancelled, (1...4600).contains(maxSide) else { return nil }
        var size = pdf.getBoxRect(.cropBox).standardized.size
        if abs(Int(pdf.rotationAngle)) % 180 == 90 {
            size = CGSize(width: size.height, height: size.width)
        }
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return nil }
        let side = max(size.width, size.height)
        let width = max(1, Int((size.width / side * CGFloat(maxSide)).rounded()))
        let height = max(1, Int((size.height / side * CGFloat(maxSide)).rounded()))
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(rect)
        let white = context.data?.load(as: UInt32.self)
        // Core Graphics can shrink a page to a target rectangle but may leave an
        // enlarged target at 72 dpi. Scale the context, then place the cropped,
        // rotated page into its native point-sized rectangle.
        let sx = CGFloat(width) / size.width, sy = CGFloat(height) / size.height
        guard sx.isFinite, sy.isFinite else { return nil }
        context.scaleBy(x: sx, y: sy)
        let native = CGRect(origin: .zero, size: size)
        context.concatenate(pdf.getDrawingTransform(.cropBox, rect: native, rotate: 0, preserveAspectRatio: true))
        context.drawPDFPage(pdf)
        guard !Task.isCancelled else { return nil }
        if forRecognition, let white, let box = textBounds(context: context, background: white),
           let image = context.makeImage(), let cropped = image.cropping(to: box) {
            // CGImage cropping takes top-left pixel coordinates.
            didCrop?(CGRect(x: box.minX / CGFloat(width), y: 1 - box.maxY / CGFloat(height),
                            width: box.width / CGFloat(width), height: box.height / CGFloat(height)))
            return cropped
        }
        return context.makeImage()
    }

    // Keep every drawn pixel and a small margin around it. Full page geometry is
    // still used for previews. Blank borders dilute text in the Vision model.
    private static func textBounds(context: CGContext, background: UInt32) -> CGRect? {
        guard let data = context.data, context.bitsPerPixel == 32 else { return nil }
        let w = context.width, h = context.height
        var x0 = w, y0 = h, x1 = 0, y1 = 0
        let blank = [UInt32](repeating: background, count: w)
        blank.withUnsafeBytes { row in
            guard let first = row.baseAddress else { return }
            for y in 0..<h {
                let start = data.advanced(by: y * context.bytesPerRow)
                guard memcmp(start, first, w * 4) != 0 else { continue }
                y0 = min(y0, y)
                y1 = y
                let pixels = start.assumingMemoryBound(to: UInt32.self)
                var x = 0
                while x < x0 && pixels[x] == background { x += 1 }
                x0 = min(x0, x)
                x = w - 1
                while x > x1 && pixels[x] == background { x -= 1 }
                x1 = max(x1, x)
            }
        }
        guard x1 >= x0, y1 >= y0 else { return nil }
        let extra = max(16, max(w, h) / 60)
        let crop = CGRect(x: x0, y: y0, width: x1 - x0 + 1, height: y1 - y0 + 1)
            .insetBy(dx: -CGFloat(extra), dy: -CGFloat(extra))
            .intersection(CGRect(x: 0, y: 0, width: w, height: h))
        guard crop.width * crop.height < CGFloat(w * h) * 0.85 else { return nil }
        return crop
    }

    private static func hasPageArtwork(_ page: PDFPage) -> Bool {
        // A scan often has a selectable portal header or footer and an image containing the actual report.
        // A short digital page with only fonts needs no OCR.
        var resources: CGPDFDictionaryRef?
        var objects: CGPDFDictionaryRef?
        guard let dictionary = page.pageRef?.dictionary,
              CGPDFDictionaryGetDictionary(dictionary, "Resources", &resources), let resources,
              CGPDFDictionaryGetDictionary(resources, "XObject", &objects), let objects
        else { return false }
        return CGPDFDictionaryGetCount(objects) > 0
    }

    private static func textScore(_ string: String) -> Int {
        string.unicodeScalars.reduce(0) { $0 + (CharacterSet.alphanumerics.contains($1) ? 1 : 0) }
    }

    private static func selectableText(_ page: PDFPage, record: ((NSRange, CGRect) -> Void)? = nil) throws -> String {
        let original = page.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let count = page.numberOfCharacters
        guard !original.isEmpty, count > 0, count < 32_768,
              let selection = page.selection(for: NSRange(location: 0, length: count))
        else { return original }
        let lines = selection.selectionsByLine()
        guard !lines.isEmpty, lines.count <= 4096 else { return original }
        let transform = page.pageRef?.getDrawingTransform(.cropBox,
            rect: .scanPage, rotate: 0, preserveAspectRatio: false) ?? .identity
        var fragments: [Fragment] = []
        for (i, line) in lines.enumerated() {
            if i.isMultiple(of: 100) { try Task.checkCancellation() }
            guard let string = line.string else { continue }
            fragments.append(Fragment(text: string, bounds: line.bounds(for: page).applying(transform)))
        }
        var positions: [(NSRange, CGRect)] = []
        let rebuilt = record == nil ? rows(fragments) : rows(fragments) { positions.append(($0, $1)) }
        // PDFKit selections can omit glyphs in malformed or unconventional text layers.
        // Every non-whitespace glyph matters, including inequalities, decimals and signs.
        guard sameGlyphs(rebuilt, original) else { return original }
        if let record { for (range, bounds) in positions { record(range, bounds) } }
        return rebuilt
    }

    private static func sameGlyphs(_ first: String, _ second: String) -> Bool {
        var counts: [Unicode.Scalar: Int] = [:]
        for scalar in first.unicodeScalars where !scalar.properties.isWhitespace {
            counts[scalar, default: 0] += 1
        }
        for scalar in second.unicodeScalars where !scalar.properties.isWhitespace {
            guard let count = counts[scalar], count > 0 else { return false }
            counts[scalar] = count - 1
        }
        return counts.values.allSatisfy { $0 == 0 }
    }

    private struct Fragment {
        var text: String
        var bounds: CGRect
    }

    /// Vision and PDFKit use a bottom-left origin. Gather cells on one baseline before
    /// sorting horizontally so small y differences don't scramble tabular data.
    private static func rows(_ fragments: [Fragment], record: ((NSRange, CGRect) -> Void)? = nil) -> String {
        let cells = fragments.filter {
            !$0.text.isEmpty && $0.bounds.midX.isFinite && $0.bounds.midY.isFinite &&
                $0.bounds.height.isFinite && $0.bounds.height > 0
        }.sorted { $0.bounds.midY > $1.bounds.midY }
        var lines: [String] = []
        var offset = 0
        var current: [Fragment] = []
        func flush() {
            guard !current.isEmpty else { return }
            let text = current.sorted { $0.bounds.minX < $1.bounds.minX }
                .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }.joined(separator: "\t")
            if !text.isEmpty {
                if let record {
                    let range = NSRange(location: offset, length: text.utf16.count)
                    record(range, current.reduce(CGRect.null) { $0.union($1.bounds) })
                    offset = NSMaxRange(range) + 1
                }
                lines.append(text)
            }
            current.removeAll(keepingCapacity: true)
        }
        for cell in cells {
            if let anchor = current.first?.bounds,
               abs(cell.bounds.midY - anchor.midY) > 0.48 * min(cell.bounds.height, anchor.height) {
                flush()
            }
            current.append(cell)
        }
        flush()
        return lines.joined(separator: "\n")
    }
}

public struct ScanTableResult: Sendable {
    /// Each table contains rows of cells. The cells remain text until the user reviews them.
    public var tables: [[[String]]]
    public var candidates: [ScanCandidate]
    public var warnings: [String]
    public var page: Int
    /// Same table and row indices as tables. Empty rectangles have no reliable location.
    package var rowBounds: [[CGRect]] = []

    public init(tables: [[[String]]] = [], candidates: [ScanCandidate] = [],
                warnings: [String] = [], page: Int = 1) {
        self.tables = tables
        self.candidates = candidates
        self.warnings = warnings
        self.page = page
    }
}

extension ScanReader {
    /// Rebuild positions from this PDF page only. Verify the exact transcript before
    /// matching UTF-16 offsets. Never assume PDF content-stream order is visual order.
    package static func pdfRegions(_ data: Data, page: Int, matching expected: String) throws -> [ScanTextRegion] {
        try Task.checkCancellation()
        guard !expected.isEmpty, page > 0, data.count <= maxInputBytes,
              !ScanDICOM.isFile(data, fileExtension: ""), let document = PDFDocument(data: data),
              !document.isLocked, document.allowsCopying, page <= document.pageCount,
              let source = document.page(at: page - 1) else { return [] }
        var output: [ScanTextRegion] = []
        let actual = try selectableText(source) { range, rect in
            let bounds = rect.onScanPage(.scanPage)
            if !bounds.isEmpty { output.append(ScanTextRegion(range: range, bounds: bounds)) }
        }
        return verifiedRegions(output, actual: actual, expected: expected)
    }

    /// An older transcript may use different spacing or omit headers. In that
    /// case only relocate a whole line that is unique on both sides.
    package static func verifiedRegions(_ locations: [ScanTextRegion], actual: String, expected: String) -> [ScanTextRegion] {
        guard !locations.isEmpty, !expected.isEmpty, expected.utf8.count <= maxTextBytes else { return [] }
        if actual.utf8.elementsEqual(expected.utf8) { return locations }
        func key(_ text: String) -> String { text.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        let source = actual as NSString
        var positions: [String: CGRect] = [:]
        for location in locations where location.range.length <= 1024 && NSMaxRange(location.range) <= source.length {
            let row = key(source.substring(with: location.range))
            if !row.isEmpty { positions[row] = positions[row] == nil ? location.bounds : .null }
        }
        var offset = 0
        var lines: [String: NSRange] = [:]
        for line in expected.split(separator: "\n", maxSplits: 4096, omittingEmptySubsequences: false) {
            let range = NSRange(location: offset, length: line.utf16.count)
            offset = NSMaxRange(range) + 1
            guard range.length <= 1024 else { continue }
            let row = key(String(line))
            if lines[row] == nil { lines[row] = range }
            else { positions[row] = .null }
        }
        return lines.compactMap { row, range in
            guard let bounds = positions[row], !bounds.isEmpty else { return nil }
            return ScanTextRegion(range: range, bounds: bounds)
        }
    }

    /// Use the same raster at import and when repeating recognition from the viewer.
    /// A manual retry processes only the requested page, even for a large PDF.
    package static func recognitionImage(_ data: Data, filename: String, page: Int,
                                         didCrop: ((CGRect) -> Void)? = nil) -> CGImage? {
        let ext = (filename as NSString).pathExtension.lowercased()
        guard !Task.isCancelled, page > 0, !data.isEmpty, data.count <= maxInputBytes,
              !ScanDICOM.isFile(data, fileExtension: ext) else { return nil }
        return autoreleasepool {
            if isPDF(data, ext: ext) {
                guard let pdf = PDFDocument(data: data), !pdf.isLocked, pdf.allowsCopying,
                      page <= pdf.pageCount, let sourcePage = pdf.page(at: page - 1) else { return nil }
                return render(sourcePage, maxSide: maxPDFSide, forRecognition: true, didCrop: didCrop)
            }
            guard let source = imageSource(data) else { return nil }
            let tiff = CGImageSourceGetType(source) as String? == UTType.tiff.identifier
            guard page <= (tiff ? CGImageSourceGetCount(source) : 1) else { return nil }
            return resizedImage(source, index: tiff ? page - 1 : primaryIndex(in: source), maxSide: maxPhotoSide)
        }
    }

    /// The input is a single rendered page. Pass it directly to Vision without
    /// a PNG encode/decode cycle or another resize through the photo scanner.
    package static func recognizeRenderedPage(_ image: CGImage, crop: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)) throws -> ScanResult {
        try Task.checkCancellation()
        guard max(image.width, image.height) <= maxPDFSide + 1 else {
            return ScanResult(warnings: ["This preview exceeds the text recognition size limit."])
        }
        var state = Extraction()
        state.result.pageCount = 1
        let text = try state.recognize({ image }, trackIn: crop)
        state.append(text ?? "")
        state.result.candidates = candidates(in: state.result.pages)
        try Task.checkCancellation()
        return state.result
    }

    /// Deliberately separate from scan(_:filename:progress:). The structured document
    /// model runs only when someone asks for tables from one specific page.
    @available(macOS 26, *)
    public static func recognizeTables(_ data: Data, filename: String, page: Int = 1) async throws -> ScanTableResult {
        try Task.checkCancellation()
        guard page > 0, !data.isEmpty, data.count <= maxInputBytes else {
            return ScanTableResult(warnings: ["Choose an image or PDF page in a file up to 256 MB."], page: page)
        }
        let ext = (filename as NSString).pathExtension.lowercased()
        guard !ScanDICOM.isFile(data, fileExtension: ext) else {
            return ScanTableResult(warnings: ["Table reading is unavailable for DICOM files."], page: page)
        }
        var crop = CGRect.scanPage
        guard let image = recognitionImage(data, filename: filename, page: page, didCrop: { crop = $0 }) else {
            try Task.checkCancellation()
            return ScanTableResult(warnings: ["Choose an accessible image or unlocked PDF page."], page: page)
        }
        return try await recognizeTables(on: image, page: page, crop: crop)
    }

    @available(macOS 26, *)
    package static func recognizeTables(on image: CGImage, page: Int, crop: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)) async throws -> ScanTableResult {
        try Task.checkCancellation()
        guard page > 0, max(image.width, image.height) <= maxPDFSide + 1 else {
            return ScanTableResult(warnings: ["Choose a page within the table recognition size limit."], page: page)
        }
        var request = RecognizeDocumentsRequest()
        request.barcodeDetectionOptions.enabled = false
        request.textRecognitionOptions.automaticallyDetectLanguage = true
        request.textRecognitionOptions.useLanguageCorrection = false
        request.textRecognitionOptions.minimumTextHeightFraction = 0.005
        // Leave compute stages unassigned so Vision can select appropriate hardware on this Mac.
        let observations = try await request.perform(on: image, orientation: .up)
        try Task.checkCancellation()
        var result = ScanTableResult(page: page)
        var remaining = maxTextBytes
        var rowsRead = 0
        observationLoop: for observation in observations {
            for table in observation.document.tables {
                var extracted: [[String]] = []
                var positions: [CGRect] = []
                var mergedRows = Set<Int>()
                var clipped = false
                for row in table.rows {
                    try Task.checkCancellation()
                    guard rowsRead < 1000, result.tables.count < 30, row.count <= 128 else {
                        clipped = true
                        break
                    }
                    let cells = row.map { $0.content.text.transcript.trimmingCharacters(in: .whitespacesAndNewlines) }
                    let bytes = cells.reduce(0) { $0 + $1.utf8.count }
                    guard bytes <= remaining else { clipped = true; break }
                    remaining -= bytes
                    rowsRead += 1
                    if row.contains(where: { $0.rowRange.lowerBound != $0.rowRange.upperBound }) {
                        mergedRows.insert(extracted.count)
                    }
                    let rect = row.reduce(CGRect.null) { partial, cell in
                        guard cell.rowRange.lowerBound == cell.rowRange.upperBound,
                              !cell.content.text.transcript.isEmpty else { return partial }
                        let bounds = cell.content.text.boundingRegion.boundingBox.cgRect.onScanPage(crop)
                        return partial.union(bounds)
                    }
                    positions.append(rect)
                    extracted.append(cells)
                }
                if !extracted.isEmpty {
                    result.tables.append(extracted)
                    result.rowBounds.append(positions)
                    result.candidates += tableCandidates(extracted, page: page, skipping: mergedRows,
                                                         limit: maxCandidates - result.candidates.count)
                }
                if clipped {
                    result.warnings.append("Table review reached its display limit. Check the remaining rows in the original.")
                    break observationLoop
                }
            }
        }
        if result.tables.isEmpty, result.warnings.isEmpty {
            result.warnings.append("No table was detected on this page. The original is unchanged.")
        }
        if result.candidates.count == maxCandidates {
            result.warnings.append("Review is limited to the first \(maxCandidates) suggested readings.")
        }
        try Task.checkCancellation()
        return result
    }
}
