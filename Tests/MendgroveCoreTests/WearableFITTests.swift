import XCTest
@testable import MendgroveCore

final class WearableFITTests:XCTestCase {
    private typealias F = FITFixture
    private func read(_ file:Data) throws -> StructuredResult {
        let drafts = ImportDrafts(), reader = WearableImport(drafts)
        try reader.readFIT(file)
        try reader.finish()
        return try drafts.result()
    }

    func testCRCExampleAndActualActivityFixture() throws {
        XCTAssertEqual(F.crc(Array("123456789".utf8)),0xbb3d)
        let result = try read(F.activity())
        XCTAssertEqual(result.items.map(\.value),[30,5,130])
        XCTAssertEqual(result.items.map(\.unit),["min","km","bpm"])
        XCTAssertTrue(result.items.allSatisfy { $0.source == "Garmin FIT · model 777 · Running" })
        XCTAssertEqual(result.items[0].date,Date(timeIntervalSince1970:1_767_366_000))
    }

    func testBigEndianDeviceFieldsExtensionsAndChaining() throws {
        var payload = F.identity(4,manufacturer:294,product:0)
        payload += F.definition(18,local:12,fields:[(2,4,0x86),(5,1,0),(3,4,0x85),(11,2,0x84),(17,1,2),(16,1,2),(22,2,0x84)],big:true,dev:true)
        payload += [12]
        payload += F.bytes(F.start,4,big:true)
        payload += [2,0,0,0,1,1,5,145,255,255,255,55,66,77]
        let a = F.packet(payload,header:12), b = F.packet(payload,header:14,checksum:false)
        let result = try read(a + b + F.activity())
        XCTAssertEqual(result.items.count,7)
        XCTAssertEqual(result.items.prefix(4).map(\.value),[261,145,261,145])
        XCTAssertEqual(result.items[0].source,"COROS FIT · Cycling")
        XCTAssertEqual(result.items[4].source,"Garmin FIT · model 777 · Running")
        XCTAssertFalse(result.items.contains { $0.title.contains("position") })
    }

    func testCompressedAndPartialClocksKeepLocalDayAndAvoidDuplicatePulse() throws {
        let utc = try XCTUnwrap(ImportField.date("2026-02-02T23:45:00Z"))
        let base = Int(utc.timeIntervalSince1970) - FITStream.epoch
        var stream = F.identity(28)
        stream += F.definition(103,fields:[(253,4,0x86),(0,4,0x86)])
        stream += [0]
        stream += F.bytes(base,4)
        stream += F.bytes(base+3600,4)
        stream += F.definition(55,local:1,fields:[(27,1,2)])
        stream += [0xa0 | UInt8((base+12)&31),64]
        stream += [0xa0 | UInt8((base+31)&31),68]
        stream += F.definition(55,local:5,fields:[(26,2,0x84),(27,1,2)])
        for add in [95,95,180] {
            stream += [5]
            stream += F.bytes(base+add,2)
            stream += [add == 95 ? 72:255]
        }
        let parsed = try read(F.packet(stream))
        XCTAssertEqual(parsed.items.count,1)
        let item = try XCTUnwrap(parsed.items.first)
        XCTAssertEqual(item.value,68)
        XCTAssertTrue(item.notes.contains("3 samples"))
        XCTAssertEqual(item.date,Day.date("2026-02-03"))
        XCTAssertTrue(parsed.warnings.contains { $0.contains("identical watch samples") })
    }

    func testMonitoringStepCountersNeverSummedAndSleepNotInvented() throws {
        var stream = F.identity(15)
        stream += F.definition(55,local:0,fields:[(253,4,0x86),(3,4,0x86),(5,1,0)])
        for (offset,pair) in [(6,50),(6,100),(1,90),(6,150),(2,80),(4,80)].enumerated() {
            stream += [0]
            stream += F.bytes(F.start+offset,4)
            stream += F.bytes(pair.1,4)
            stream += [UInt8(pair.0)]
        }
        stream += F.definition(275,fields:[(253,4,0x86),(0,1,0)])
        stream += [0]
        stream += F.bytes(F.start,4)
        stream += [2]
        let result = try read(F.packet(stream))
        XCTAssertEqual(result.items.map(\.value),[150,90])
        XCTAssertTrue(result.items.allSatisfy { $0.unit == "steps" && $0.title.contains("maximum") })
        XCTAssertTrue(result.warnings.contains { $0.contains("sleepData") })
    }

    func testPackedActivityCountersAndOffsetOnShortTimestamp() throws {
        let utc = try XCTUnwrap(ImportField.date("2026-02-02T23:45:00Z"))
        let base = Int(utc.timeIntervalSince1970) - FITStream.epoch
        var stream = F.identity(28)
        stream += F.definition(103,fields:[(253,4,0x86)])
        stream += [0] + F.bytes(base,4)
        stream += F.definition(55,fields:[(26,2,0x84),(11,4,0x86),(24,1,13),(3,4,0x86)])
        for (i,pair) in [(6,75),(6,90),(1,29),(2,150),(255,170)].enumerated() {
            stream += [0] + F.bytes(base+i,2)
            stream += F.bytes(base+i+2*3600,4)
            stream += [UInt8(pair.0) | 0b1010_0000] + F.bytes(pair.1,4)
        }
        stream += F.definition(55,fields:[(253,4,0x86),(5,1,0),(24,1,13),(3,4,0x86)])
        stream += [0] + F.bytes(base+99,4)
        stream += [6,1] + F.bytes(1000,4)
        let parsed = try read(F.packet(stream))
        XCTAssertEqual(parsed.items.map(\.value),[90,29])
        XCTAssertTrue(parsed.items.allSatisfy { $0.date == Day.date("2026-02-03") })
        XCTAssertTrue(parsed.warnings.contains { $0.contains("conflicting activity") })
        XCTAssertFalse(parsed.warnings.contains { $0.contains("time zone") })
    }

    func testSharedScaleProfilesAreLocalToEachFITSegment() throws {
        var stream = F.identity(9)
        stream += F.definition(30,fields:[(253,4,0x86),(0,2,0x84),(12,2,0x84)])
        for (i,index) in [0,324,0,65535].enumerated() {
            stream += [0] + F.bytes(F.start+i,4)
            stream += F.bytes(6523+i,2) + F.bytes(index,2)
        }
        let result = try read(F.packet(stream) + F.packet(stream))
        XCTAssertEqual(result.items.map(\.patient),["FIT profile 1","FIT profile 2","FIT profile 1","",
                                                    "FIT profile 3","FIT profile 4","FIT profile 3",""])
        XCTAssertTrue(result.patientConflict)
        XCTAssertFalse(result.warnings.joined().contains("324"))
    }

    func testWellnessScalingStatusesAndConflictingTimestamps() throws {
        var stream = F.identity(32)
        func add(_ m:Int,_ code:Int,_ type:Int,_ size:Int,_ n:Int,_ offset:Int = 0) {
            stream += F.definition(m,fields:[(m == 227 ? 1:253,4,0x86),(code,size,type)])
            stream += [0]
            stream += F.bytes(F.start+offset,4)
            stream += F.bytes(n,size)
        }
        add(297,0,0x83,2,-300)
        add(297,0,0x83,2,1425,10)
        add(269,0,2,1,97)
        add(269,0,2,1,0,5)
        add(227,0,0x83,2,-1)
        add(227,0,0x83,2,23,20)
        add(371,0,0x84,2,6432)
        add(370,1,0x84,2,5120)
        add(211,0,2,1,61)
        add(211,1,2,1,62)
        add(211,1,2,1,65,15)
        add(55,27,2,1,70)
        add(55,27,2,1,71)
        let result = try read(F.packet(stream))
        XCTAssertEqual(result.items.map(\.value),[14.25,97,23,50.25,40,65])
        XCTAssertTrue(result.warnings.contains { $0.contains("conflicting values") })
    }

    func testScalePressureAndErrorStatus() throws {
        var stream = F.identity(9)
        stream += F.definition(30,fields:[(253,4,0x86),(0,2,0x84),(1,2,0x84)])
        stream += [0]
        stream += F.bytes(F.start,4)
        stream += F.bytes(6523,2)
        stream += F.bytes(2234,2)
        var pressure = F.identity(14)
        pressure += F.definition(51,fields:[(253,4,0x86),(0,2,0x84),(1,2,0x84),(6,1,2),(8,1,0)])
        for i in 0..<2 {
            pressure += [0]
            pressure += F.bytes(F.start+i*60,4)
            pressure += [119,0,74,0,62,UInt8(i)]
        }
        let result = try read(F.packet(stream) + F.packet(pressure))
        XCTAssertEqual(result.items.map(\.value),[65.23,22.34,119,74,62])
        XCTAssertEqual(result.items.map(\.unit),["kg","%","mmHg","mmHg","bpm"])
    }

    func testTrackFallbackIgnoresCoursePointsAndDoesNotAddToSession() throws {
        func make(_ type:Int) -> [UInt8] {
            var stream = F.identity(type)
            stream += F.definition(20,fields:[(253,4,0x86),(3,1,2),(5,4,0x86)])
            for i in 0..<3 {
                stream += [0]
                stream += F.bytes(F.start+i*60,4)
                stream += [UInt8(70+i)]
                stream += F.bytes(i*15000,4)
            }
            return stream
        }
        XCTAssertEqual(try read(F.packet(make(4))).items.map(\.value),[0.3,71])
        XCTAssertTrue(try read(F.packet(make(6))).items.isEmpty)
        var activity = make(4)
        activity += F.definition(18,fields:[(2,4,0x86),(9,4,0x86)])
        activity += [0]
        activity += F.bytes(F.start,4)
        activity += F.bytes(35000,4)
        XCTAssertEqual(try read(F.packet(activity)).items.map(\.value),[0.35])
    }

    func testTruncationUnknownLocalsAndChecksumsFailClosed() throws {
        let ok = F.activity()
        for end in 0..<ok.count { XCTAssertThrowsError(try read(ok.prefix(end))) }
        for offset in [10,12,ok.count-3,ok.count-2] {
            var changed = ok
            changed[offset] ^= 1
            XCTAssertThrowsError(try read(changed))
        }
        for invalid:[UInt8] in [[1],[0x40,0,0,0],[0x40,0,2,0,0,0],[0x40,0,0,0,0,99],[0x60,0,0,0,0,0],[0x40,0,0,0,0,0,0x80]] {
            XCTAssertThrowsError(try read(F.packet(invalid)))
        }
        XCTAssertThrowsError(try read(ok+F.packet([0])))
    }
}
