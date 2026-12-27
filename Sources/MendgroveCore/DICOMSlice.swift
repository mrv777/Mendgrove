import Foundation

/// One classic Part 10 CT instance for local, non-diagnostic viewing. Parsing
/// validates metadata and item boundaries without decompressing study images.
/// Call pixels() before relying on a compressed frame being decodable.
public struct DICOMSlice: Sendable {
    public let width, height, instance, bitsStored: Int
    /// Images in Acquisition (0020,1002) is a hint, not a series cardinality.
    public let totalInstances: Int?
    public let signed: Bool
    public let slope, intercept: Double
    /// First matching linear window pair, before applying any display offsets.
    public let center, widthSetting, thickness: Double?
    /// DICOM order. Spacing is row then column, positions are in patient space.
    public let spacing, orientation, position: [Double]
    public let name, patientID, birthDate, studyDate, modality, seriesDescription: String
    public let studyUID, seriesUID, instanceUID, transferSyntax: String

    private let frameUID, issuer: String
    private let bytes: Data
    private let fragments: [Range<Int>]

    private static let ct = "1.2.840.10008.5.1.4.1.1.2"
    private static let sv1 = "1.2.840.10008.1.2.4.70"
    private static let native = "1.2.840.10008.1.2.1"

    public init(_ data: Data) throws {
        try Task.checkCancellation()
        guard (144...(128 << 20)).contains(data.count) else { throw Issue.file }
        self = try data.withUnsafeBytes { raw in
            var reader = Reader(bytes: raw)
            try reader.scan()
            return try Self(data, reader)
        }
    }

    private init(_ data: Data, _ reader: Reader) throws {
        bytes = data
        fragments = reader.fragments
        transferSyntax = try reader.uid(0x00020010)
        instanceUID = try reader.uid(0x00080018)
        studyUID = try reader.uid(0x0020000d)
        seriesUID = try reader.uid(0x0020000e)
        frameUID = try reader.uid(0x00200052, optional: true)
        modality = try reader.text(0x00080060, "CS")
        guard try reader.uid(0x00020002) == Self.ct, try reader.uid(0x00080016) == Self.ct,
              try reader.uid(0x00020003) == instanceUID, modality == "CT",
              studyUID != seriesUID, studyUID != instanceUID, seriesUID != instanceUID else { throw Issue.identity }

        let encoding: String.Encoding
        switch try reader.text(0x00080005, "CS") {
        case "", "ISO_IR 6", "ISO 2022 IR 6": encoding = .ascii
        case "ISO_IR 100", "ISO 2022 IR 100": encoding = .isoLatin1
        case "ISO_IR 192": encoding = .utf8
        default: throw Issue.encoding
        }
        name = try reader.text(0x00100010, "PN", encoding)
        patientID = try reader.text(0x00100020, "LO", encoding)
        issuer = try reader.text(0x00100021, "LO", encoding)
        birthDate = try reader.date(0x00100030)
        studyDate = try reader.date(0x00080020)
        seriesDescription = try reader.text(0x0008103e, "LO", encoding)
        guard let number = try reader.integer(0x00200013) else { throw Issue.identity }
        instance = number
        totalInstances = try reader.integer(0x00201002)
        if let totalInstances, totalInstances <= 0 { throw Issue.identity }

        height = try reader.word(0x00280010)
        width = try reader.word(0x00280011)
        bitsStored = try reader.word(0x00280101)
        let representation = try reader.word(0x00280103)
        signed = representation == 1
        guard (1...8192).contains(height), (1...8192).contains(width), width * height <= 16_777_216,
              try reader.word(0x00280002) == 1, try reader.text(0x00280004, "CS") == "MONOCHROME2",
              try reader.word(0x00280100) == 16, (12...16).contains(bitsStored),
              try reader.word(0x00280102) == bitsStored - 1, representation <= 1 else { throw Issue.format }
        if reader.fields[0x00280008] != nil, try reader.integer(0x00280008) != 1 { throw Issue.format }
        if transferSyntax == Self.sv1 {
            guard !signed, bitsStored == 16 else { throw Issue.format }
        } else {
            guard fragments.count == 1, fragments[0].count == width * height * 2 else { throw Issue.pixels }
        }

        guard let m = try reader.decimals(0x00281053, count: 1).first, m > 0,
              let b = try reader.decimals(0x00281052, count: 1).first else { throw Issue.scale }
        slope = m
        intercept = b
        let centers = try reader.decimals(0x00281050), widths = try reader.decimals(0x00281051)
        guard centers.count == widths.count, widths.allSatisfy({ $0 >= 1 }),
              try ["", "LINEAR"].contains(reader.text(0x00281056, "CS")),
              try ["", "IDENTITY"].contains(reader.text(0x20500020, "CS")) else { throw Issue.scale }
        center = centers.first
        widthSetting = widths.first

        spacing = try reader.decimals(0x00280030, count: 2)
        position = try reader.decimals(0x00200032, count: 3)
        orientation = try reader.decimals(0x00200037, count: 6)
        thickness = try reader.decimals(0x00180050, count: 1).first
        guard spacing.allSatisfy({ $0 > 0 }), (thickness ?? 1) > 0,
              position.isEmpty == orientation.isEmpty else { throw Issue.geometry }
        if !orientation.isEmpty {
            let row = orientation.prefix(3), column = orientation.suffix(3)
            func dot(_ a: ArraySlice<Double>, _ b: ArraySlice<Double>) -> Double {
                zip(a,b).reduce(0) { $0 + $1.0 * $1.1 }
            }
            // Allow small decimal round-off in direction cosines.
            guard abs(dot(row, row) - 1) <= 0.001, abs(dot(column, column) - 1) <= 0.001,
                  abs(dot(row, column)) <= 0.001 else { throw Issue.geometry }
        }
    }

    /// Original little-endian words. Mask to bitsStored and sign-extend in the
    /// display pipeline. Never alter the source by rescaling or windowing here.
    public func pixels() throws -> Data {
        try Task.checkCancellation()
        func payload(_ range: Range<Int>) -> Data {
            bytes[(bytes.startIndex + range.lowerBound)..<(bytes.startIndex + range.upperBound)]
        }
        if transferSyntax == Self.native { return Data(payload(fragments[0])) }
        let jpeg: Data
        if fragments.count == 1 {
            jpeg = payload(fragments[0])
        } else {
            var joined = Data(capacity: fragments.reduce(0) { $0 + $1.count })
            for range in fragments {
                try Task.checkCancellation()
                joined.append(payload(range))
            }
            jpeg = joined
        }
        return try LosslessJPEG.decode(jpeg, width: width, height: height)
    }

    /// Spatial positions, instance numbers, compression and display settings
    /// can vary per instance. Ordering and duplicate detection belong to the series.
    public func validateSeries(with other: DICOMSlice) throws {
        try Task.checkCancellation()
        guard patientID == other.patientID, issuer == other.issuer, name == other.name,
              birthDate == other.birthDate else { throw Issue.patient }
        guard studyUID == other.studyUID, seriesUID == other.seriesUID, studyDate == other.studyDate,
              frameUID == other.frameUID else { throw Issue.series }
        func close(_ a: Double, _ b: Double) -> Bool {
            abs(a - b) <= 0.00001 * max(1, abs(a), abs(b))
        }
        guard width == other.width, height == other.height,
              bitsStored == other.bitsStored, signed == other.signed,
              spacing.elementsEqual(other.spacing, by: close),
              orientation.elementsEqual(other.orientation, by: close),
              position.count == other.position.count, (thickness != nil) == (other.thickness != nil),
              close(thickness ?? 0, other.thickness ?? 0) else { throw Issue.geometry }
    }

    private struct Field {
        let vr: String
        let range: Range<Int>
    }

    private struct Reader {
        let bytes: UnsafeRawBufferPointer
        var fields = [Int: Field]()
        var fragments: [Range<Int>] = []
        private static let limit = 16 << 20
        private static let short: Set<String> = [
            "AE","AS","AT","CS","DA","DS","DT","FD","FL","IS","LO","LT","PN","SH","SL","SS","ST","TM","UI","UL","US"
        ]
        private static let long: Set<String> = ["OB","OD","OF","OL","OV","OW","SQ","SV","UC","UN","UR","UT","UV"]

        // All callers have already checked the enclosing value or header's bounds.
        private func u16(_ i: Int) -> Int { Int(bytes[i]) | Int(bytes[i+1]) << 8 }
        private func u32(_ i: Int) -> Int { u16(i) | u16(i+2) << 16 }
        private func tag(_ i: Int) -> Int { u16(i) << 16 | u16(i+2) }

        /// Only top-level, explicit-VR LE fields. A defined-length SQ (including
        /// private or icon sequences) is wholly opaque. Never scan its payload for tags.
        mutating func scan() throws {
            guard bytes[128..<132].elementsEqual("DICM".utf8), tag(132) == 0x00020000,
                  bytes[136..<138].elementsEqual("UL".utf8), u16(138) == 4 else { throw Issue.file }
            let metaEnd = 144 + u32(140)
            guard metaEnd <= min(Self.limit, bytes.count) else { throw Issue.file }
            var i = 144, previous = 0x00020000
            for _ in 0..<32_768 {
                try Task.checkCancellation()
                guard i <= Self.limit, bytes.count - i >= 8 else { throw Issue.file }
                let code = tag(i)
                let meta = i < metaEnd
                guard previous < code, meta ? code >> 16 == 2 : code >> 16 >= 8 else { throw Issue.file }
                previous = code
                let vr = String(decoding: bytes[(i+4)..<(i+6)], as: UTF8.self)
                let size: Int
                if Self.long.contains(vr) {
                    guard bytes.count - i >= 12, u16(i+6) == 0 else { throw Issue.file }
                    size = u32(i+8)
                    i += 12
                } else {
                    guard Self.short.contains(vr) else { throw Issue.file }
                    size = u16(i+6)
                    i += 8
                }
                if code == 0x7fe00010 {
                    let syntax = try uid(0x00020010)
                    if syntax == DICOMSlice.sv1 {
                        guard vr == "OB", size == 0xffffffff else { throw Issue.pixels }
                        i = try encapsulated(i)
                    } else if syntax == DICOMSlice.native {
                        guard vr == "OW", size > 0, size <= bytes.count - i else { throw Issue.pixels }
                        fragments = [i..<(i+size)]
                        i += size
                    } else { throw Issue.format }
                    // Optional Data Set Trailing Padding, PS3.5 section 7.1.
                    if i != bytes.count {
                        guard bytes.count - i >= 12, tag(i) == 0xfffcfffc,
                              bytes[(i+4)..<(i+8)].elementsEqual([79, 66, 0, 0]),
                              u32(i+8).isMultiple(of: 2), u32(i+8) == bytes.count - i - 12 else { throw Issue.file }
                    }
                    return
                }
                guard size.isMultiple(of: 2), i + size <= min(bytes.count, meta ? metaEnd : Self.limit) else {
                    throw Issue.file
                }
                let range = i..<(i+size)
                switch code {
                case 0x00020001:
                    guard vr == "OB", size == 2, bytes[i+1] & 1 == 1 else { throw Issue.file }
                case 0x00020002, 0x00020003, 0x00020010, 0x00080005, 0x00080016, 0x00080018, 0x00080020,
                     0x00080060, 0x0008103e, 0x00100010, 0x00100020, 0x00100021, 0x00100030, 0x00180050,
                     0x0020000d, 0x0020000e, 0x00200013, 0x00200032, 0x00200037, 0x00200052, 0x00201002,
                     0x00280002, 0x00280004, 0x00280008, 0x00280010, 0x00280011, 0x00280030,
                     0x00280100...0x00280103, 0x00281050...0x00281053, 0x00281056, 0x20500020:
                    fields[code] = Field(vr: vr, range: range)
                case 0x00181600, 0x00280006, 0x00283000, 0x00283010, 0x00287fe0, 0x20500010,
                     0x52000000...0x5200ffff, 0x60000000...0x60ffffff, 0x7fe00001...0x7fe0000f:
                    // No shutters, color planes, LUTs, external pixels, functional
                    // groups, overlays, extended offsets or floating-point data.
                    throw Issue.format
                default: break
                }
                i += size
            }
            throw Issue.file
        }

        /// PS3.5 A.4. Basic Offset Table is empty or a single offset of zero.
        /// An even-sized item can split a marker. Strip at most one terminal NUL
        /// after EOI, including when the final fragment is just D9 00.
        private mutating func encapsulated(_ start: Int) throws -> Int {
            guard bytes.count - start >= 8, tag(start) == 0xfffee000 else { throw Issue.pixels }
            let table = u32(start+4)
            guard table == 0 || (table == 4 && bytes.count - start >= 12 && u32(start+8) == 0) else {
                throw Issue.pixels
            }
            var i = start + 8 + table, total = 0
            while bytes.count - i >= 8 {
                try Task.checkCancellation()
                let code = tag(i), size = u32(i+4)
                i += 8
                if code == 0xfffee0dd {
                    guard size == 0, total >= 28, let first = fragments.first, let last = fragments.last,
                          bytes[first.lowerBound] == 0xff, bytes[first.lowerBound+1] == 0xd8 else { throw Issue.pixels }
                    let end = last.upperBound
                    if bytes[end-1] == 0 {
                        let previous = last.count > 2 ? end-3 : fragments[fragments.count-2].upperBound - 1
                        guard bytes[end-2] == 0xd9, bytes[previous] == 0xff else { throw Issue.pixels }
                        fragments[fragments.count-1] = last.lowerBound..<(end-1)
                    } else {
                        guard bytes[end-2] == 0xff, bytes[end-1] == 0xd9 else { throw Issue.pixels }
                    }
                    return i
                }
                guard code == 0xfffee000, fragments.count < 32_768,
                      size >= 2, size.isMultiple(of: 2), size <= bytes.count - i,
                      total + size <= 64 << 20 else { throw Issue.pixels }
                fragments.append(i..<(i+size))
                total += size
                i += size
            }
            throw Issue.pixels
        }

        func word(_ key: Int) throws -> Int {
            guard let field = fields[key], field.vr == "US", field.range.count == 2 else { throw Issue.format }
            return u16(field.range.lowerBound)
        }

        func uid(_ key: Int, optional: Bool = false) throws -> String {
            guard let field = fields[key] else {
                if optional { return "" }
                throw Issue.identity
            }
            guard field.vr == "UI", (1...64).contains(field.range.count) else { throw Issue.identity }
            var value = bytes[field.range]
            if value.last == 0 { value = value.dropLast() }
            let parts = value.split(separator: 46, omittingEmptySubsequences: false)
            guard parts.count > 1, parts.allSatisfy({ part in
                !part.isEmpty && (part.count == 1 || part.first != 48) && part.allSatisfy { (48...57).contains($0) }
            }) else { throw Issue.identity }
            return String(decoding: value, as: UTF8.self)
        }

        func text(_ key: Int, _ vr: String, _ encoding: String.Encoding = .ascii) throws -> String {
            guard let field = fields[key] else { return "" }
            guard field.vr == vr, field.range.count <= 1024,
                  let value = String(bytes: bytes[field.range], encoding: encoding),
                  value.rangeOfCharacter(from: .controlCharacters) == nil,
                  !value.contains("\u{2028}"), !value.contains("\u{2029}"),
                  vr == "DS" || !value.utf8.contains(92) else { throw Issue.encoding }
            return value.trimmingCharacters(in: CharacterSet(charactersIn: " "))
        }

        func date(_ key: Int) throws -> String {
            let date = try text(key, "DA")
            if date.isEmpty { return "" }
            guard date.utf8.count == 8, date.utf8.allSatisfy({ (48...57).contains($0) }),
                  let year = Int(date.prefix(4)), year > 0, let month = Int(date.dropFirst(4).prefix(2)),
                  (1...12).contains(month), let day = Int(date.suffix(2)) else { throw Issue.identity }
            let leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
            let days = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
            guard (1...days[month-1]).contains(day) else { throw Issue.identity }
            return date
        }

        func integer(_ key: Int) throws -> Int? {
            let value = try text(key, "IS")
            if value.isEmpty { return nil }
            guard value.utf8.count <= 12, let number = Int32(value) else { throw Issue.file }
            return Int(number)
        }

        func decimals(_ key: Int, count: Int? = nil) throws -> [Double] {
            let raw = try text(key, "DS")
            if raw.isEmpty { return [] }
            let values = raw.split(separator: "\\", omittingEmptySubsequences: false)
            guard values.count <= 32, count == nil || count == values.count else { throw Issue.number }
            return try values.map {
                let value = $0.trimmingCharacters(in: .whitespaces)
                guard value.utf8.count <= 16, value.allSatisfy({ "0123456789.+-Ee".contains($0) }),
                      let result = Double(value), result.isFinite, abs(result) <= 1e12 else { throw Issue.number }
                return result
            }
        }
    }

    private enum Issue: LocalizedError {
        case file, identity, format, encoding, pixels, number, scale, geometry, patient, series
        var errorDescription: String? {
            switch self {
            case .file: "This DICOM file is incomplete or uses an unsupported structure."
            case .identity: "The DICOM identifiers, date or instance number are missing or inconsistent."
            case .format: "Choose single-frame grayscale CT images in explicit little-endian or 16-bit lossless JPEG SV1 format."
            case .encoding: "A DICOM text field uses an unsupported encoding or contains invalid characters."
            case .pixels: "The DICOM image data is incomplete or inconsistent."
            case .number: "A DICOM numeric field is invalid."
            case .scale: "This CT image has an invalid rescale or unsupported window settings."
            case .geometry: "The CT images have invalid or inconsistent dimensions or slice geometry."
            case .patient: "The DICOM patient details differ. Choose images for one person."
            case .series: "Choose images from one study, series and frame of reference."
            }
        }
    }
}
