import Foundation
import XCTest
@testable import MendgroveCore

/// These exercise the app's real parsers and per-profile search. Timing is a
/// diagnostic rather than a fragile speed assertion. Use an optimized build.
final class PerformanceTests: XCTestCase {
    private var large: Bool { ProcessInfo.processInfo.environment["MENDGROVE_BENCHMARK_LIBRARY"] == "1" }

    private func ms(since start: ContinuousClock.Instant) -> String {
        let interval = start.duration(to: .now).components
        return String(format:"%.1f",Double(interval.seconds) * 1000 + Double(interval.attoseconds) / 1e15)
    }

    func testFilteredSearchAndCorrections() throws {
        let person = Person("Example"), other = Person("Other")
        var library = Library(people:[person,other])
        let count = large ? 1_000 : 32
        let filler = String(repeating:"Office visit • yearly summary • peso • análisis. Follow up in two weeks. ",count:16)
        for i in 0..<count {
            var record = Record(.document,"Report \(i)",person:person.id,date:Date(timeIntervalSince1970:Double(1_700_000_000+i)))
            var pages = (1...5).map { "Document \(i) on page \($0) " + filler }
            if i == 0 { pages[3] += " Cardíologie • Lübeck • 检查结果" }
            record.document = Document(filename:"report.txt",data:Data("Report \(i)".utf8),pageCount:5,pages:pages,usedOCR:true)
            library.records.append(record)
        }
        var hidden = library.records[0]
        hidden.id = UUID()
        hidden.personID = other.id
        hidden.document = Document(filename:"another.txt",data:Data("other".utf8),pages:["Cardiologie Lübeck 检查结果"])
        library.records.append(hidden)
        let clock = ContinuousClock.now
        let index = RecordsIndex(library,person:person)
        let indexMS = ms(since:clock)
        var times = [String]()
        for _ in 0..<(large ? 4 : 2) {
            let start = ContinuousClock.now
            let results = index.search("report lubeck 检查结果", kind:.document)
            times.append(ms(since:start))
            XCTAssertEqual(results.map(\.id),[library.records[0].id])
            XCTAssertEqual(results.first?.page,4)
            XCTAssertTrue(results.first?.excerpt.contains("Lübeck") == true)
        }
        if large { print("Synthetic search documents=\(count) pages=\(count*5) indexMs=\(indexMS) coldWarmMs=\(times.joined(separator:","))") }
        var revised = library
        revised.records[0].document = try ScanCorrection.replacing("Échographie de suivi",on:4,
             in:XCTUnwrap(revised.records[0].document),original: Data("Report 0".utf8))
        let updated = RecordsIndex(revised, person:person, previous:index)
        XCTAssertTrue(updated.search("Lubeck").isEmpty)
        XCTAssertEqual(updated.search("echographie").first?.page,4)
        XCTAssertEqual(index.search("cardiologie").first?.page,4, "An earlier snapshot must stay usable")
        XCTAssertTrue(updated.search("cardiologie").isEmpty)
        XCTAssertEqual(RecordsIndex(revised,person:other).search("lubeck").map(\.id),[hidden.id])
    }

    private typealias F = FITFixture
    private func wellness(count:Int, reversed:Bool) -> Data {
        let base = (F.start + FITStream.epoch) / 86400 * 86400 - FITStream.epoch
        var stream = F.identity(28)
        stream.reserveCapacity(8*count+100)
        stream += F.definition(103,fields:[(253,4,0x86),(0,4,0x86)])
        stream += [0] + F.bytes(base,4) + F.bytes(base,4)
        stream += F.definition(55,fields:[(253,4,0x86),(27,1,2)])
        stream += F.definition(297,local:1,fields:[(253,4,0x86),(0,2,0x84)])
        for position in 0..<count {
            let i = reversed ? count-position-1 : position
            let breathe = i%8 == 1
            let stamp = base+i
            stream.append(breathe ? 1:0)
            for shift in [0,8,16,24] { stream.append(UInt8(truncatingIfNeeded:stamp >> shift)) }
            if breathe {
                let raw = 1_500+i%37
                stream.append(UInt8(truncatingIfNeeded:raw));stream.append(UInt8(raw >> 8))
            } else { stream.append(UInt8(60+i%20)) }
        }
        return F.packet(stream)
    }

    func testWatchSamplingIsStableAcrossReorderedUploads() throws {
        let count = large ? 1_000_000 : 4_000
        func read(_ input:Data) throws -> StructuredResult {
            let storage = ImportDrafts(), reader = WearableImport(storage)
            let start = ContinuousClock.now
            try reader.readFIT(input)
            try reader.finish()
            let result = try storage.result()
            if large { print("Synthetic wellness records=\(count) bytes=\(input.count) parseAndSummarizeMs=\(ms(since:start)) output=\(result.items.count)") }
            return result
        }
        let forward = try read(wellness(count:count,reversed:false))
        let backward = try read(wellness(count:count,reversed:true))
        XCTAssertEqual(forward.items.count,2*((count+86_399)/86_400))
        XCTAssertEqual(forward.items.count,backward.items.count)
        for item in forward.items {
            let duplicate = try XCTUnwrap(backward.items.first(where:{ $0.date == item.date && $0.title == item.title }))
            XCTAssertEqual(duplicate.value,item.value)
            XCTAssertEqual(duplicate.source,item.source)
            XCTAssertEqual(duplicate.notes,item.notes)
        }
    }
}
