import CoreGraphics
import Foundation

/// A constrained Part 10 still for identifying an archived file. Never use this
/// rendering for diagnosis, measurement, text recognition or image enhancement.
public enum ScanDICOM {
    public static func isFile(_ data: Data, fileExtension: String) -> Bool {
        ["dcm", "dicom", "dic"].contains(fileExtension.lowercased()) || hasPrefix(data)
    }

    private static func hasPrefix(_ data: Data) -> Bool {
        data.count >= 132 && data.dropFirst(128).prefix(4).elementsEqual("DICM".utf8)
    }

    /// Read only the supplied bytes. No filesystem references, series lookup,
    /// nested image decoding or patient metadata are returned to the viewer.
    public static func preview(_ data: Data, maxPixels: Int = 1800) -> CGImage? {
        guard !Task.isCancelled, maxPixels > 0, data.count <= 128 * 1024 * 1024, hasPrefix(data) else { return nil }
        return data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> CGImage? in
            try? Reader(bytes: bytes).image(maxSide: min(maxPixels, 1800))
        }
    }

    private enum Unsupported: Error { case file }
    private struct Element {
        let tag: Int
        let vr: String
        let value: Range<Int>
    }

    private struct Reader {
        let bytes: UnsafeRawBufferPointer
        private static let headerBudget = 8 * 1024 * 1024
        private static let longVR: Set<String> = ["OB","OD","OF","OL","OV","OW","SQ","SV","UC","UN","UR","UT","UV"]
        private static let shortVR: Set<String> = [
            "AE","AS","AT","CS","DA","DS","DT","FD","FL","IS","LO","LT","PN","SH","SL","SS","ST","TM","UI","UL","US"
        ]
        // Presentation formats only. No enhanced, multi-frame or processing SOP classes.
        private static let imageClasses = Set(["1", "1.1", "1.2", "1.3", "2", "4", "6.1", "7"].map {
            "1.2.840.10008.5.1.4.1.1." + $0
        })

        // Callers have already validated the containing field's length.
        private func u16(_ start: Int) -> Int {
            Int(bytes[start]) | (Int(bytes[start + 1]) << 8)
        }

        private func u32(_ start: Int) -> Int {
            u16(start) | (u16(start + 2) << 16)
        }

        /// Explicit VR Little Endian only. Reject undefined lengths, including
        /// encapsulated pixel fragments. Never search inside a sequence for tags.
        private func element(at start: Int) throws -> Element {
            guard start <= Self.headerBudget, bytes.count - start >= 8 else { throw Unsupported.file }
            let tag = (u16(start) << 16) | u16(start + 2)
            let vr = String(decoding: bytes[(start + 4)..<(start + 6)], as: UTF8.self)
            let length: Int
            let offset: Int
            if Self.longVR.contains(vr) {
                guard bytes.count - start >= 12, u16(start + 6) == 0 else { throw Unsupported.file }
                length = u32(start + 8)
                offset = start + 12
            } else {
                guard Self.shortVR.contains(vr) else { throw Unsupported.file }
                length = u16(start + 6)
                offset = start + 8
            }
            guard offset <= Self.headerBudget, length.isMultiple(of: 2), length <= bytes.count - offset else {
                throw Unsupported.file
            }
            return Element(tag: tag, vr: vr, value: offset..<(offset + length))
        }

        private func fields() throws -> [Int: Element] {
            let group = try element(at: 132)
            guard group.tag == 0x00020000, group.vr == "UL", group.value.count == 4 else { throw Unsupported.file }
            var cursor = group.value.upperBound
            let endOfMeta = cursor + u32(group.value.lowerBound)
            guard endOfMeta <= min(bytes.count, Self.headerBudget) else { throw Unsupported.file }
            var previous = group.tag
            var found = [Int: Element]()
            for _ in 0..<32_768 {
                guard !Task.isCancelled else { throw CancellationError() }
                let field = try element(at: cursor)
                guard previous < field.tag else { throw Unsupported.file }
                if cursor < endOfMeta {
                    guard field.tag >> 16 == 2, field.value.upperBound <= endOfMeta else { throw Unsupported.file }
                } else {
                    guard field.tag >> 16 >= 8 else { throw Unsupported.file }
                }
                previous = field.tag
                cursor = field.value.upperBound
                switch field.tag {
                case 0x00020002, 0x00020003, 0x00020010, 0x00080016, 0x00080018,
                     0x00280002, 0x00280004, 0x00280008, 0x00280010, 0x00280011, 0x00280030, 0x00280034,
                     0x00280100...0x00280103, 0x00281050...0x00281053, 0x00281056, 0x20500020:
                    found[field.tag] = field
                case 0x7fe00010:
                    guard cursor == bytes.count else { throw Unsupported.file }
                    found[field.tag] = field
                    return found
                case 0x00181600, 0x00280006, 0x00283000, 0x00283010, 0x00287fe0, 0x20500010,
                     0x52000000...0x5200ffff, 0x60000000...0x60ffffff, 0x7fe00001...0x7fe00009:
                    // No shutters, planar color, LUTs, external pixels, functional
                    // groups, overlays, extended offsets or floating-point data.
                    throw Unsupported.file
                default: break
                }
            }
            throw Unsupported.file
        }

        func image(maxSide: Int) throws -> CGImage? {
            let fields = try fields()
            func word(_ tag: Int) throws -> Int {
                guard let field = fields[tag], field.vr == "US", field.value.count == 2 else { throw Unsupported.file }
                return u16(field.value.lowerBound)
            }
            func string(_ tag: Int, _ vr: String) throws -> String {
                guard let field = fields[tag], field.vr == vr, (1...64).contains(field.value.count) else {
                    throw Unsupported.file
                }
                var value = bytes[field.value]
                if vr == "UI", value.last == 0 { value = value.dropLast() }
                guard value.allSatisfy({ (32...126).contains($0) }) else { throw Unsupported.file }
                let text = String(decoding: value, as: UTF8.self)
                return vr == "UI" ? text : text.trimmingCharacters(in: .whitespaces)
            }
            func number(_ value: String) throws -> Double {
                guard value.utf8.count <= 16, value.allSatisfy({ "0123456789+-.Ee".contains($0) }),
                      let result = Double(value), result.isFinite, abs(result) <= 1e12 else { throw Unsupported.file }
                return result
            }
            let sop = try string(0x00020002, "UI")
            guard try string(0x00020010, "UI") == "1.2.840.10008.1.2.1",
                  Self.imageClasses.contains(sop), try string(0x00080016, "UI") == sop,
                  try string(0x00020003, "UI") == string(0x00080018, "UI"),
                  try word(0x00280002) == 1 else { throw Unsupported.file }
            if fields[0x00280008] != nil {
                guard try Int(string(0x00280008, "IS")) == 1 else { throw Unsupported.file }
            }
            let mode = try string(0x00280004, "CS")
            guard ["MONOCHROME1", "MONOCHROME2"].contains(mode) else { throw Unsupported.file }
            let inverted = mode == "MONOCHROME1"
            if fields[0x20500020] != nil {
                guard try string(0x20500020, "CS") == (inverted ? "INVERSE" : "IDENTITY") else { throw Unsupported.file }
            }
            for (tag, vr) in [(0x00280030, "DS"), (0x00280034, "IS")] where fields[tag] != nil {
                let pair = try string(tag, vr).components(separatedBy: "\\")
                guard pair.count == 2 else { throw Unsupported.file }
                let row = try number(pair[0].trimmingCharacters(in: .whitespaces))
                guard row > 0, try row == number(pair[1].trimmingCharacters(in: .whitespaces)) else { throw Unsupported.file }
            }
            let height = try word(0x00280010), width = try word(0x00280011)
            let allocated = try word(0x00280100), stored = try word(0x00280101), signed = try word(0x00280103)
            guard (1...8192).contains(height), (1...8192).contains(width), width * height <= 16_777_216,
                  [8, 16].contains(allocated), (1...allocated).contains(stored), try word(0x00280102) == stored - 1,
                  signed <= 1, let pixels = fields[0x7fe00010],
                  pixels.vr == "OW" || (allocated == 8 && pixels.vr == "OB") else { throw Unsupported.file }
            let stride = allocated / 8
            let length = width * height * stride
            guard pixels.value.count == length + length % 2 else { throw Unsupported.file }

            // Precompute at most 65,536 gray levels. Sign-extend only stored bits.
            // PS3.3 C.11.2.1.2 defines the linear window and the width-one threshold.
            let levels = 1 << stored
            let sign = signed == 1 ? levels / 2 : 0
            var slope = 1.0, intercept = 0.0
            if fields[0x00281052] != nil || fields[0x00281053] != nil {
                intercept = try number(string(0x00281052, "DS"))
                slope = try number(string(0x00281053, "DS"))
                guard slope > 0 else { throw Unsupported.file }
            }
            if fields[0x00281056] != nil {
                guard try string(0x00281056, "CS") == "LINEAR" else { throw Unsupported.file }
            }
            var center: Double?, span = 0.0
            if fields[0x00281050] != nil || fields[0x00281051] != nil {
                center = try number(string(0x00281050, "DS")) - 0.5
                span = try number(string(0x00281051, "DS")) - 1
                guard span >= 0 else { throw Unsupported.file }
            }
            var shades = [UInt8](repeating: 0, count: levels)
            for index in 0..<levels {
                let sample = (index ^ sign) - sign
                let gray: Double
                if let center {
                    let x = Double(sample) * slope + intercept
                    gray = span == 0 ? (x > center ? 1 : 0) : min(1, max(0, (x - center) / span + 0.5))
                } else {
                    gray = Double(sample + sign) / Double(levels - 1)
                }
                let output = UInt8((gray * 255).rounded())
                shades[index] = inverted ? 255 - output : output
            }
            let edge = max(width, height), scaled = min(edge, maxSide)
            let w = max(1, (width * scaled + edge / 2) / edge)
            let h = max(1, (height * scaled + edge / 2) / edge)
            var output = Data(count: w * h)
            try output.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) in
                for y in 0..<h {
                    try Task.checkCancellation()
                    let row = pixels.value.lowerBound + ((2 * y + 1) * height / (2 * h)) * width * stride
                    for x in 0..<w {
                        let offset = row + ((2 * x + 1) * width / (2 * w)) * stride
                        let pixel = stride == 1 ? Int(bytes[offset]) : u16(offset)
                        buffer[y * w + x] = shades[pixel & (levels - 1)]
                    }
                }
            }
            guard let provider = CGDataProvider(data: output as CFData) else { return nil }
            return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: w,
                           space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
                           provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        }
    }
}
