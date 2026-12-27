import Foundation
import CoreImage
import CoreImage.CIFilterBuiltins
import Metal
import ImageIO
import UniformTypeIdentifiers
import CoreGraphics

/// Rendering for display and OCR only. The file in the library is always the original.
public enum ScanEffects {
    private static let software = CIContext(options: [.cacheIntermediates: false, .useSoftwareRenderer: true])
    private static let context: CIContext = {
        let options: [CIContextOption: Any] = [.cacheIntermediates: false]
        if let gpu = MTLCreateSystemDefaultDevice() { return CIContext(mtlDevice: gpu, options: options) }
        return software
    }()

    public static func preview(_ data: Data, page: Int = 1, maxPixels: Int = 2800, enhance: Bool = false,
                               turns: Int = 0, perspective: ScanPerspective? = nil) -> CGImage? {
        let pixels = min(4600, max(64, maxPixels))
        guard !Task.isCancelled, (1...1_000_000).contains(page),
              !ScanDICOM.isFile(data, fileExtension: "") else { return nil }
        let base: CGImage?
        if data.prefix(1024).range(of: Data("%PDF-".utf8)) != nil {
            guard perspective == nil, let provider = CGDataProvider(data: data as CFData), let document = CGPDFDocument(provider),
                  page <= document.numberOfPages, let pdfPage = document.page(at: page) else { return nil }
            base = ScanReader.render(pdfPage, maxSide: pixels)
        } else if let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
                  let type = CGImageSourceGetType(source) as String?,
                  ![UTType.pdf.identifier, UTType.svg.identifier, "org.nema.dicom"].contains(type),
                  page <= CGImageSourceGetCount(source) {
            let index = type == UTType.tiff.identifier || page > 1 ? page - 1 : ScanReader.primaryIndex(in: source)
            // Keep small print sharp when the page occupies only part of the photo.
            let inputLimit = perspective == nil ? pixels : min(4600, pixels * 4 / 3)
            base = ScanReader.resizedImage(source, index: index, maxSide: inputLimit)
        } else { return nil }
        guard !Task.isCancelled, let base else { return nil }
        guard perspective != nil || enhance || turns % 4 != 0 else { return base }
        let orientations: [CGImagePropertyOrientation] = [.up, .right, .down, .left]
        var image = CIImage(cgImage: base)
        if let perspective {
            guard perspective.page == page, let corrected = perspective.corrected(image, maxPixels: pixels) else { return nil }
            image = corrected
        }
        image = image.oriented(orientations[(turns % 4 + 4) % 4])
        if enhance {
            image = image.applyingFilter("CIColorControls", parameters: [
                kCIInputSaturationKey: 0.0, kCIInputContrastKey: 1.26, kCIInputBrightnessKey: 0.034
            ]).applyingFilter("CISharpenLuminance", parameters: [kCIInputSharpnessKey: 0.55])
        }
        if let rendered = context.createCGImage(image, from: image.extent) { return rendered }
        guard perspective != nil, !Task.isCancelled, context !== software else { return nil }
        return software.createCGImage(image, from: image.extent)
    }

    public static func encode(_ image: CGImage, png: Bool = false) -> Data? {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, (png ? UTType.png : UTType.jpeg).identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.91] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }

    public static func portrait(_ data: Data) -> Data? {
        guard let photo = preview(data, maxPixels: 400) else { return nil }
        let d = min(photo.width, photo.height)
        guard let crop = photo.cropping(to: CGRect(x: (photo.width - d)/2, y: (photo.height - d)/2, width: d, height: d)) else { return nil }
        return encode(crop)
    }
}
