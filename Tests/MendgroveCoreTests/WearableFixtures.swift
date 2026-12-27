import Foundation

/// Fabricated wire records. Uses a bit-at-a-time CRC check independent of the
/// production table. No workout coordinates or device files are involved.
enum FITFixture {
    static let start = 1_767_366_000 - 631_065_600
    static func bytes(_ n:Int,_ count:Int,big:Bool = false) -> [UInt8] {
        var result = (0..<count).map { UInt8(truncatingIfNeeded:n >> (8 * $0)) }
        if big { result.reverse() }
        return result
    }
    static func crc(_ bytes:[UInt8]) -> UInt16 {
        var crc:UInt16 = 0
        for byte in bytes {
            var incoming = byte
            for _ in 0..<8 {
                let bit = (crc ^ UInt16(incoming)) & 1
                crc >>= 1; incoming >>= 1
                if bit != 0 { crc ^= 0xa001 }
            }
        }
        return crc
    }
    static func packet(_ payload:[UInt8],header:Int = 14,checksum:Bool = true) -> Data {
        var result:[UInt8] = [UInt8(header),0x20,0x34,0x08]
        result += bytes(payload.count,4)
        result += Array(".FIT".utf8)
        if header == 14 { result += bytes(checksum ? Int(crc(result)):0,2) }
        result += payload
        result += bytes(Int(crc(result)),2)
        return Data(result)
    }
    static func definition(_ message:Int,local:Int = 0,fields:[(Int,Int,Int)],big:Bool = false,dev:Bool = false) -> [UInt8] {
        var result:[UInt8] = [UInt8(local | (dev ? 0x60:0x40)),0,big ? 1:0]
        result += bytes(message,2,big:big)
        result += [UInt8(fields.count)]
        for f in fields { result += [UInt8(f.0),UInt8(f.1),UInt8(f.2)] }
        if dev { result += [1,8,3,0] }
        return result
    }
    static func identity(_ file:Int,manufacturer:Int = 1,product:Int = 777) -> [UInt8] {
        var result = definition(0,fields:[(0,1,0),(1,2,0x84),(2,2,0x84)])
        result += [0,UInt8(file)]
        result += bytes(manufacturer,2)
        result += bytes(product,2)
        return result
    }
    static func activity() -> Data {
        var stream = identity(4)
        stream += definition(18,fields:[(2,4,0x86),(5,1,0),(8,4,0x86),(9,4,0x86),(16,1,2)])
        stream += [0]
        stream += bytes(start,4)
        stream += [1]
        stream += bytes(1_800_000,4)
        stream += bytes(500_000,4)
        stream += [130]
        return packet(stream)
    }
}
