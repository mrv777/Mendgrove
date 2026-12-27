import Foundation
import CoreGraphics

/// DICOM LINEAR window in modality units, after applying slope and intercept.
public struct StudyWindow: Sendable, Hashable {
    public var center, width: Double

    public init(center: Double, width: Double) {
        self.center = center
        self.width = width
    }

    public init(_ slice: DICOMSlice) {
        if let center = slice.center, let width = slice.widthSetting {
            self.init(center:center, width:width)
        } else {
            // Without a scanner preset, use one consistent scale for every
            // slice, including any isolated slices with a narrow pixel range.
            let levels = 1 << slice.bitsStored
            let minimum = Double(slice.signed ? -(levels / 2) : 0) * slice.slope + slice.intercept
            let width = Double(levels - 1) * slice.slope + 1
            self.init(center:minimum + width / 2, width:width)
        }
    }
}

private enum ImageIssue: LocalizedError {
    case pixels, window, geometry, capacity, index

    var errorDescription: String? {
        switch self {
        case .pixels: "The CT image does not contain the expected pixels."
        case .window: "Enter a finite window center and a width of at least 1."
        case .geometry: "These images do not form an aligned stack with consistent spacing and scale. View the original slices instead."
        case .capacity: "This stack is too large for the 700 MiB side-view limit. View the original slices instead."
        case .index: "That position is outside the CT image."
        }
    }
}

/// Keep only the information needed to display the raw words. Holding a
/// DICOMSlice here would also retain the entire source file.
private struct SampleFormat: Sendable {
    let levels, sign: Int
    let slope, intercept: Double

    init(_ slice: DICOMSlice) {
        levels = 1 << slice.bitsStored
        sign = slice.signed ? levels / 2 : 0
        slope = slice.slope
        intercept = slice.intercept
    }

    // PS3.3 C.11.2.1.2.1. One 4–64 KiB lookup table per window, not a
    // floating-point volume. At width 1 the threshold has no linear segment.
    func lookup(_ window: StudyWindow) throws -> [UInt8] {
        guard window.center.isFinite, window.width.isFinite, window.width >= 1 else { throw ImageIssue.window }
        let center = window.center - 0.5, span = window.width - 1
        let low = center - span / 2, high = center + span / 2
        var table = [UInt8](repeating:0, count:levels)
        for index in 0..<levels {
            let sample = (index ^ sign) - sign
            let x = Double(sample) * slope + intercept
            if x <= low { continue }
            if x > high { table[index] = 255 }
            else {
                let fraction = (x - center) / span + 0.5
                table[index] = UInt8((min(1, max(0, fraction)) * 255).rounded())
            }
        }
        return table
    }
}

/// A single monochrome plane. Changes to the window never alter its source data.
public struct StudyImage: Sendable {
    public let width, height: Int
    public let aspect: Double
    private let format: SampleFormat
    private let pixels: Data

    public init(slice: DICOMSlice, pixels: Data) throws {
        try self.init(width:slice.width, height:slice.height,
                      dx:slice.spacing.last ?? 1, dy:slice.spacing.first ?? 1,
                      format:SampleFormat(slice), pixels:pixels)
    }

    fileprivate init(width: Int, height: Int, dx: Double, dy: Double, format: SampleFormat, pixels: Data) throws {
        try Task.checkCancellation()
        guard pixels.count == width * height * 2 else { throw ImageIssue.pixels }
        let aspect = Double(width) * dx / (Double(height) * dy)
        guard aspect.isFinite, aspect > 0 else { throw ImageIssue.geometry }
        self.width = width
        self.height = height
        self.aspect = aspect
        self.format = format
        self.pixels = pixels
    }

    public func image(window: StudyWindow) throws -> CGImage {
        try Task.checkCancellation()
        let table = try format.lookup(window), mask = format.levels - 1
        let count = width * height
        var output = Data(count:count)
        try output.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
            let target = raw.bindMemory(to:UInt8.self)
            try pixels.withUnsafeBytes { (source: UnsafeRawBufferPointer) in
                for start in stride(from:0, to:count, by:65536) {
                    try Task.checkCancellation()
                    for i in start..<min(start + 65536, count) {
                        let word = source.loadUnaligned(fromByteOffset:i * 2, as:UInt16.self)
                        target[i] = table[Int(UInt16(littleEndian:word)) & mask]
                    }
                }
            }
        }
        try Task.checkCancellation()
        guard let provider = CGDataProvider(data:output as CFData),
              let result = CGImage(width:width, height:height, bitsPerComponent:8, bitsPerPixel:8,
                                   bytesPerRow:width, space:CGColorSpaceCreateDeviceGray(),
                                   bitmapInfo:CGBitmapInfo(rawValue:0), provider:provider,
                                   decode:nil, shouldInterpolate:false, intent:.defaultIntent) else { throw ImageIssue.pixels }
        return result
    }
}

/// In-memory reformats for an axis-aligned stack. Store one copy of the
/// original words and allocate only the requested side plane on demand.
public struct StudyVolume: Sendable {
    private let width, height, depth: Int
    private let dx, dy, dz: Double
    private let format: SampleFormat
    private let words: Data

    /// load(0) is the lowest physical Z, including for descending instance
    /// numbers. Progress reports completed slices from 1 through count.
    public init(first: DICOMSlice, count: Int, zSpacing: Double, load: (Int) throws -> DICOMSlice,
                progress: (Int) -> Void = { _ in }) throws {
        try Task.checkCancellation()
        let axial = [1.0,0,0,0,1,0]
        func aligned(_ slice: DICOMSlice) -> Bool {
            slice.orientation.elementsEqual(axial) { abs($0 - $1) < 1e-6 }
        }
        guard count > 1, zSpacing.isFinite, zSpacing >= 1e-6, first.spacing.count == 2,
              first.position.count == 3, aligned(first) else { throw ImageIssue.geometry }
        let bytes = first.width * first.height * 2
        guard count <= StudyArchive.maximumEntries, count <= (700 << 20) / bytes else { throw ImageIssue.capacity }

        var buffer = Data(count:count * bytes)
        let origin = first.position, tolerance = max(1e-5, zSpacing * 0.001)
        var previousZ = -Double.infinity
        var identifiers = Set<String>()
        try buffer.withUnsafeMutableBytes { (target: UnsafeMutableRawBufferPointer) in
            for index in 0..<count {
                try Task.checkCancellation()
                try autoreleasepool {
                    let slice = try load(index)
                    try first.validateSeries(with:slice)
                    let position = slice.position
                    guard (index > 0 || slice.instanceUID == first.instanceUID),
                          identifiers.insert(slice.instanceUID).inserted, aligned(slice),
                          slice.slope == first.slope, slice.intercept == first.intercept,
                          abs(position[0] - origin[0]) < 1e-5, abs(position[1] - origin[1]) < 1e-5,
                          position[2] > previousZ,
                          abs(position[2] - (origin[2] + Double(index) * zSpacing)) <= tolerance else {
                        throw ImageIssue.geometry
                    }
                    previousZ = position[2]
                    let frame = try slice.pixels()
                    guard frame.count == bytes else { throw ImageIssue.pixels }
                    // Store highest Z first, so extracted planes are top down.
                    let start = (count - 1 - index) * bytes
                    frame.copyBytes(to:UnsafeMutableRawBufferPointer(rebasing:target[start..<(start + bytes)]))
                }
                progress(index + 1)
            }
        }
        try Task.checkCancellation()
        width = first.width
        height = first.height
        depth = count
        dx = first.spacing[1]
        dy = first.spacing[0]
        dz = zSpacing
        format = SampleFormat(first)
        words = buffer
    }

    public func coronal(row: Int) throws -> StudyImage {
        guard (0..<height).contains(row) else { throw ImageIssue.index }
        return try plane(length:width, step:1, offset:row * width, spacing:dx)
    }

    public func sagittal(column: Int) throws -> StudyImage {
        guard (0..<width).contains(column) else { throw ImageIssue.index }
        return try plane(length:height, step:width, offset:column, spacing:dy)
    }

    private func plane(length: Int, step: Int, offset: Int, spacing: Double) throws -> StudyImage {
        try Task.checkCancellation()
        var result = Data(count:length * depth * 2)
        try words.withUnsafeBytes { (source: UnsafeRawBufferPointer) in
            try result.withUnsafeMutableBytes { (target: UnsafeMutableRawBufferPointer) in
                for z in 0..<depth {
                    try Task.checkCancellation()
                    let input = (z * width * height + offset) * 2, output = z * length * 2
                    if step == 1 {
                        let row = UnsafeRawBufferPointer(rebasing:source[input..<(input + 2 * length)])
                        let destination = UnsafeMutableRawBufferPointer(rebasing:target[output..<(output + 2 * length)])
                        destination.copyMemory(from:row)
                    } else {
                        for i in 0..<length {
                            let word = source.loadUnaligned(fromByteOffset:input + i * step * 2, as:UInt16.self)
                            target.storeBytes(of:word, toByteOffset:output + i * 2, as:UInt16.self)
                        }
                    }
                }
            }
        }
        return try StudyImage(width:length, height:depth, dx:spacing, dy:dz, format:format, pixels:result)
    }
}
