import Foundation
import CMendgroveJPEG

public enum LosslessJPEG {
    private enum Failure: LocalizedError {
        case unsupported, incomplete
        var errorDescription: String? {
            switch self {
            case .unsupported: "This image is outside the supported 16-bit lossless JPEG format or size limits."
            case .incomplete: "The lossless JPEG frame could not be decoded completely."
            }
        }
    }

    /// One complete JPEG SV1 frame, from SOI through EOI without item padding.
    /// Returns the original unsigned 16-bit grayscale samples in little-endian
    /// row order. DICOM metadata, polarity and display windowing belong to the caller.
    public static func decode(_ jpeg: Data, width: Int, height: Int) throws -> Data {
        try Task.checkCancellation()
        return try jpeg.withUnsafeBytes { (source: UnsafeRawBufferPointer) -> Data in
            let bytes = source.bindMemory(to: UInt8.self).baseAddress
            let size = mendgrove_sv1_size(bytes, source.count, width, height)
            guard size > 0 else { throw Failure.unsupported }
            var pixels = Data(count:size)
            let success = pixels.withUnsafeMutableBytes { (destination: UnsafeMutableRawBufferPointer) in
                mendgrove_sv1_decode(bytes, source.count, width, height,
                                 destination.bindMemory(to:UInt8.self).baseAddress, destination.count)
            }
            guard success == 1 else { throw Failure.incomplete }
            try Task.checkCancellation()
            return pixels
        }
    }
}
