import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

/// A temporary crop in the upright photo's normalized, bottom-left coordinates.
/// All render sizes and recognition passes reuse the exact same corners.
public struct ScanPerspective: Sendable, Hashable {
    let page: Int
    let topLeft: CGPoint
    let topRight: CGPoint
    let bottomRight: CGPoint
    let bottomLeft: CGPoint

    /// Run only when requested, off the main actor. Generic rectangles can find
    /// an interior table instead of the sheet, so require a document observation.
    public static func detect(_ data: Data, filename: String, page: Int = 1) throws -> Self? {
        try Task.checkCancellation()
        let ext = (filename as NSString).pathExtension.lowercased()
        guard page > 0, data.count <= ScanReader.maxInputBytes, ext != "pdf",
              !ScanDICOM.isFile(data, fileExtension: ext),
              let source = ScanReader.imageSource(data), page <= CGImageSourceGetCount(source) else { return nil }
        let tiff = CGImageSourceGetType(source) as String? == UTType.tiff.identifier
        guard tiff || page == 1,
              let photo = ScanReader.resizedImage(source, index: tiff ? page - 1 : ScanReader.primaryIndex(in: source),
                                                   maxSide: 1536),
              min(photo.width, photo.height) >= 420 else { return nil }
        try Task.checkCancellation()
        let request = VNDetectDocumentSegmentationRequest()
        try VNImageRequestHandler(cgImage: photo, orientation: .up).perform([request])
        try Task.checkCancellation()
        guard let results = request.results, results.count == 1, let document = results.first else { return nil }
        return Self(page: page, size: CGSize(width: photo.width, height: photo.height),
                    confidence: document.confidence, corners: [document.topLeft, document.topRight,
                                                               document.bottomRight, document.bottomLeft])
    }

    init?(page: Int, size: CGSize, confidence: Float, corners: [CGPoint]) {
        guard page > 0, (0.85...1).contains(confidence), corners.count == 4,
              size.width > 0, size.height > 0, size.width.isFinite, size.height.isFinite,
              corners.allSatisfy({ (0.015...0.985).contains($0.x) && (0.015...0.985).contains($0.y) }) else {
            return nil
        }
        let points = corners.map { CGPoint(x: $0.x * size.width, y: $0.y * size.height) }
        var area = CGFloat.zero
        var edges = [CGVector]()
        var lengths = [CGFloat]()
        var skew = CGFloat.zero
        for i in 0..<4 {
            let a = points[i], b = points[(i + 1) % 4]
            let side = CGVector(dx: b.x - a.x, dy: b.y - a.y)
            let length = hypot(side.dx, side.dy)
            guard length > 0 else { return nil }
            area += b.x * a.y - a.x * b.y
            edges.append(side)
            lengths.append(length)
            skew = max(skew, abs(i.isMultiple(of: 2) ? side.dy : side.dx) / length)
        }
        // Require a substantial, visibly tilted sheet with plausible opposing
        // sides. A small item can score very highly even far from the camera.
        guard let shortest = lengths.min(), let longest = lengths.max(), shortest >= longest * 0.36,
              area * 0.5 >= size.width * size.height * 0.28, (0.025...0.72).contains(skew),
              edges[0].dx > 0, edges[1].dy < 0, edges[2].dx < 0, edges[3].dy > 0 else { return nil }
        for i in 0..<4 {
            let j = (i + 1) % 4
            let cross = edges[i].dy * edges[j].dx - edges[i].dx * edges[j].dy
            guard cross >= lengths[i] * lengths[j] * 0.81,
                  lengths[i] >= lengths[(i + 2) % 4] * 0.55 else { return nil }
        }
        // Keep a narrow border outside the detected edges to avoid clipping ink.
        let center = CGPoint(x: corners.reduce(0) { $0 + $1.x } / 4, y: corners.reduce(0) { $0 + $1.y } / 4)
        func padded(_ p: CGPoint) -> CGPoint {
            CGPoint(x: p.x + (p.x - center.x) * 0.016, y: p.y + (p.y - center.y) * 0.016)
        }
        self.page = page
        topLeft = padded(corners[0])
        topRight = padded(corners[1])
        bottomRight = padded(corners[2])
        bottomLeft = padded(corners[3])
    }

    func corrected(_ image: CIImage, maxPixels: Int) -> CIImage? {
        let bounds = image.extent
        func location(_ point: CGPoint) -> CGPoint {
            CGPoint(x: bounds.minX + point.x * bounds.width, y: bounds.minY + point.y * bounds.height)
        }
        let filter = CIFilter.perspectiveCorrection()
        filter.inputImage = image
        filter.topLeft = location(topLeft)
        filter.topRight = location(topRight)
        filter.bottomRight = location(bottomRight)
        filter.bottomLeft = location(bottomLeft)
        filter.crop = true
        guard let result = filter.outputImage else { return nil }
        let rect = result.extent
        guard rect.minX.isFinite, rect.minY.isFinite, min(rect.width, rect.height) >= 16,
              max(rect.width, rect.height) <= 2.4 * max(bounds.width, bounds.height),
              rect.width * rect.height <= 2.5 * bounds.width * bounds.height else { return nil }
        let scale = min(1, CGFloat(maxPixels) / max(rect.width, rect.height))
        let transform = CGAffineTransform(translationX: -rect.minX, y: -rect.minY)
            .concatenating(CGAffineTransform(scaleX: scale, y: scale))
        return result.transformed(by: transform).cropped(to: CGRect(
            x: 0, y: 0, width: floor(rect.width * scale), height: floor(rect.height * scale)
        ))
    }
}
