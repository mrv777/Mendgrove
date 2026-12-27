import Foundation

/// Read the public FIT wire format, using local message definitions rather than
/// offsets tied to one watch. Only explicitly selected scalar fields leave the
/// reader. Coordinates, addresses, device IDs and developer payloads are skipped.
enum FITStream {
    static let epoch = 631_065_600
    static let minimumTimestamp = 0x1000_0000
    static let maximumTimestamp = 0xffff_fffe
    private static let malformed = ImportIssue("This FIT file is incomplete or has an invalid message definition.")
    private static let damaged = ImportIssue("The FIT checksum doesn’t match. Download a fresh export before importing.")
    private static let table: [UInt16] = (0..<256).map { initial in
        var entry = UInt16(initial)
        for _ in 0..<8 { entry = (entry >> 1) ^ ((entry & 1) == 0 ? 0 : 0xa001) }
        return entry
    }

    private struct Field {
        let number:Int
        let offset:Int
        let type:Int
        let size:Int
    }
    private struct Layout {
        let message:Int
        let bigEndian:Bool
        let size:Int
        let fields:[Field]
    }
    private static func wanted(_ message:Int, _ number:Int) -> Bool {
        if number == 253 { return true }
        switch message {
        case 0: return number <= 2
        case 18: return number == 2 || number == 5 || number == 7 || number == 8 || number == 9 || number == 11 ||
                number == 16 || number == 17 || number == 20 || number == 22
        case 20: return number == 3 || number == 5
        case 30: return number <= 5 || number == 12 || number == 13
        case 34: return number == 0 || number == 5
        case 51: return number <= 1 || number == 6 || number == 8 || number == 9
        case 55: return number == 3 || number == 5 || number == 11 || number == 24 || (25...27).contains(number)
        case 103, 269, 275, 297, 371: return number == 0
        case 211, 227, 370: return number <= 1
        default: return false
        }
    }

    static func date(_ stamp:Int?) -> Date? {
        guard let stamp, (minimumTimestamp...maximumTimestamp).contains(stamp) else { return nil }
        return Date(timeIntervalSince1970:Double(stamp + epoch))
    }

    /// One segment per header. Chained segments never share local fields,
    /// timestamp state, or device metadata.
    static func read(_ data:Data, begin:() -> Void,
                     message:(Int, [Int:Int]) throws -> Void, end:() throws -> Void) throws {
        try Task.checkCancellation()
        guard (14...(64<<20)).contains(data.count) else { throw ImportIssue("Choose a FIT file up to 64 MiB.") }
        try data.withUnsafeBytes { (raw:UnsafeRawBufferPointer) in
            let bytes = raw.bindMemory(to:UInt8.self)
            @inline(__always) func word(_ i:Int, big:Bool = false) -> Int {
                let a = Int(bytes[i]), b = Int(bytes[i+1])
                return big ? a << 8 | b : b << 8 | a
            }
            @inline(__always) func dword(_ i:Int, big:Bool = false) -> Int {
                let a = word(i,big:big), b = word(i+2,big:big)
                return big ? a << 16 | b : b << 16 | a
            }
            func crc(_ range:Range<Int>) throws -> Int {
                var value:UInt16 = 0
                for offset in range {
                    if offset & 0x3ffff == 0 { try Task.checkCancellation() }
                    value = (value >> 8) ^ table[Int(UInt8(truncatingIfNeeded:value) ^ bytes[offset])]
                }
                return Int(value)
            }
            func scalar(_ field:Field, at base:Int, big:Bool) -> Int? {
                let start = base+field.offset
                let v:Int
                switch field.size {
                case 1: v = Int(bytes[start])
                case 2: v = word(start,big:big)
                case 4: v = dword(start,big:big)
                default: return nil
                }
                switch field.type {
                case 0,2,13: return field.size == 1 && v != 255 ? v:nil
                case 1: return field.size == 1 && v != 127 ? Int(Int8(truncatingIfNeeded:v)):nil
                case 3: return field.size == 2 && v != 32767 ? Int(Int16(truncatingIfNeeded:v)):nil
                case 4: return field.size == 2 && v != 65535 ? v:nil
                case 5: return field.size == 4 && v != 0x7fff_ffff ? Int(Int32(truncatingIfNeeded:v)):nil
                case 6: return field.size == 4 && v != 0xffff_ffff ? v:nil
                case 10: return field.size == 1 && v != 0 ? v:nil
                case 11: return field.size == 2 && v != 0 ? v:nil
                case 12: return field.size == 4 && v != 0 ? v:nil
                default: return nil
                }
            }
            var header = 0, segments = 0, messages = 0
            while header < bytes.count {
                segments += 1
                guard segments <= 10_000,bytes.count-header >= 14 else { throw malformed }
                let length = Int(bytes[header]), major = bytes[header+1] >> 4
                guard (length == 12 || (14...64).contains(length)),major == 1 || major == 2,
                      word(header+8) == 0x462e, word(header+10) == 0x5449 else {
                    throw ImportIssue("This isn’t a supported FIT file. Choose an original FIT activity or wellness export.")
                }
                let start = header+length
                let stop = start + dword(header+4)
                guard stop+2 <= bytes.count else { throw malformed }
                if length >= 14 {
                    let check = word(start-2)
                    if check != 0, try crc(header..<(start-2)) != check { throw damaged }
                }
                guard try crc(header..<stop) == word(stop) else { throw damaged }
                var layouts = Array<Layout?>(repeating:nil,count:16)
                var pos = start
                var latest:Int?
                begin()
                while pos < stop {
                    messages += 1
                    if messages & 0x3ff == 0 { try Task.checkCancellation() }
                    guard messages <= 6_000_000 else { throw ImportIssue.limit }
                    let code = Int(bytes[pos])
                    pos += 1
                    let compressed = (code & 0x80) != 0
                    let local = compressed ? ((code >> 5) & 3) : (code & 15)
                    if !compressed && (code & 0x40) != 0 {
                        guard pos+5 <= stop,bytes[pos+1] <= 1 else { throw malformed }
                        let big = bytes[pos+1] == 1
                        let global = word(pos+2,big:big)
                        let count = Int(bytes[pos+4])
                        pos += 5
                        guard pos+count*3 <= stop else { throw malformed }
                        var fields = [Field](), seen = Set<Int>()
                        var total = 0
                        for _ in 0..<count {
                            let n = Int(bytes[pos]), size = Int(bytes[pos+1]), type = Int(bytes[pos+2]) & 31
                            guard size > 0,seen.insert(n).inserted else { throw malformed }
                            if wanted(global,n) {
                                fields.append(Field(number:n,offset:total,type:type,size:size))
                            }
                            total += size
                            pos += 3
                        }
                        if code & 0x20 != 0 {
                            guard pos < stop else { throw malformed }
                            let developerCount = Int(bytes[pos])
                            pos += 1
                            guard pos+developerCount*3 <= stop else { throw malformed }
                            for _ in 0..<developerCount { total += Int(bytes[pos+1]); pos += 3 }
                        }
                        layouts[local] = Layout(message:global,bigEndian:big,size:total,fields:fields)
                    } else {
                        guard let layout = layouts[local], pos+layout.size <= stop else { throw malformed }
                        var values = [Int:Int]()
                        for field in layout.fields {
                            if let v = scalar(field,at:pos,big:layout.bigEndian) { values[field.number] = v }
                        }
                        pos += layout.size
                        if compressed {
                            guard let last = latest,values[253] == nil else { throw malformed }
                            values[253] = last + ((code - last) & 31)
                        }
                        if let full = values[253] {
                            latest = (minimumTimestamp...maximumTimestamp).contains(full) ? full : nil
                        }
                        try message(layout.message,values)
                    }
                }
                try end()
                header = stop+2
            }
        }
    }
}
