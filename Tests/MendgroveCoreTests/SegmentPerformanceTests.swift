import Foundation
import XCTest
@testable import MendgroveCore

/// Always exercise the actual repository and a multi-block edit. The opt-in run
/// measures three passes per workload without imposing machine-dependent time limits.
final class SegmentPerformanceTests: XCTestCase {
    private enum Workload: String, CaseIterable { case family, health, home }

    func testRepositoryAndIndex() async throws {
        let full = ProcessInfo.processInfo.environment["MENDGROVE_BENCHMARK_LIBRARY"] == "1"
        for size in full ? [10_000, 100_000] : [1_200] {
            for mode in Workload.allCases {
                try await run(mode, size: size, passes: full ? 3 : 1)
            }
        }
    }

    private func run(_ mode: Workload, size: Int, passes: Int) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Mendgrove-benchmark-" + UUID().uuidString)
        let repo = Repository(directory: folder)
        defer { try? FileManager.default.removeItem(at: folder) }
        let (library, files) = fixture(mode, size: size)
        let person = library.people[0]
        let blank = try await repo.create(person)
        let initial = try await blank.replacing(library, adding: files)
        let url = try XCTUnwrap(initial.url)
        await initial.store?.close()
        var results = [String: [Double]]()
        func mark(_ key: String, since start: ContinuousClock.Instant) {
            let duration = start.duration(to: .now).components
            results[key, default: []].append(Double(duration.seconds) * 1_000 + Double(duration.attoseconds) / 1e15)
        }

        for pass in 0..<passes {
            var start = ContinuousClock.now
            let state = try await repo.open(url)
            mark("open", since: start)
            let store = try XCTUnwrap(state.store)
            let selection = state.index.records
            let id = selection[selection.count / 2].id
            start = .now
            let broad = state.index.search("measurement")
            mark("first100", since: start)
            XCTAssertEqual(broad.count, 100)
            start = .now
            let absent = state.index.search("missingterm734")
            mark("noMatch", since: start)
            XCTAssertTrue(absent.isEmpty)

            let before = try await store.attachmentIDs()
            start = .now
            var next = state.library
            var row = selection[selection.count / 2]
            row.notes = "Edited \(pass)"
            next.upsert(row)
            let saved = try await state.replacing(next)
            mark("saveOne", since: start)
            XCTAssertEqual(saved.index.byID[id]?.notes, row.notes)
            let after = try await store.attachmentIDs()
            XCTAssertEqual(before.subtracting(after).count, 1)
            XCTAssertEqual(after.subtracting(before).count, 1)
            start = .now
            let snapshot = try await SegmentCodec.read(store)
            mark("fetchDecodeValidate", since: start)
            XCTAssertEqual(snapshot.library.record(id)?.notes, row.notes)
            start = .now
            try snapshot.library.validate()
            mark("validate", since: start)
            start = .now
            let index = RecordsIndex(snapshot.library, person: person)
            mark("index", since: start)
            XCTAssertEqual(index.records.count, selection.count)
            // Model the app's value-type edit against the same immutable snapshot.
            // Independently decoded records don't share their backing storage.
            var draft = snapshot.library
            draft.records[size / 2].notes = "Prepared \(pass)"
            start = .now
            let staged = try await SegmentCodec.prepare(draft, previous: snapshot.layout,
                                                        originals: snapshot.layout.originals, adding: [:])
            mark("encodeOne", since: start)
            XCTAssertEqual(staged.adding.count, 1)
            await store.close()
        }
        if passes > 1 {
            let values = results.keys.sorted().map { key in
                "\(key)=" + String(format: "%.2f", results[key]!.sorted()[passes / 2])
            }
            let bytes = try XCTUnwrap(repo.locations().first?.bytes)
            print("Synthetic \(mode.rawValue) n=\(size) fileBytes=\(bytes) medianMs", values.joined(separator: " "))
        }
    }

    private func fixture(_ mode: Workload, size: Int) -> (Library, [UUID: Data]) {
        let people = (0..<(mode == .family ? 4 : 1)).map { Person("Synthetic \($0)") }
        let base = Date(timeIntervalSinceReferenceDate: 810_000_000)
        var files = [UUID: Data]()
        var rows = [Record]()
        rows.reserveCapacity(size + 1)
        var sourceID: UUID?
        if mode == .health {
            let preview = String(repeating: "<Record sourceName=\"Test watch\" value=\"42\"/>\n", count: 2_900)
            let content = Data(preview.utf8)
            let doc = Document(filename: "export.xml", data: content, pages: [preview])
            var row = Record(.document, "Structured original", person: people[0].id, date: base, source: "Apple Health")
            row.document = doc
            rows.append(row)
            sourceID = row.id
            files[doc.id] = content
        }
        let text = String(repeating: "Synthetic laboratory report • Test clinic. Reference for this measurement.\n", count: 28)
        for i in 0..<size {
            let person = people[i % people.count].id
            let k = i / people.count
            let metric = Measurements.templates[k % Measurements.templates.count]
            let value = Double((k * 1333) % 10891) / 110 + 10
            let date = base.addingTimeInterval(-Double((i * 967) % size) * 3_600)
            var row: Record
            if mode == .health {
                let day = base.addingTimeInterval(-Double((size - i - 1) / 25) * 86_400)
                let name = metric.name + " · daily mean"
                let note = "Apple Health · \(metric.name)\nArithmetic mean of \(100 + i % 97) samples. Minimum \(30 + i % 9).0, maximum \(120 + i % 37).0.\nexport.xml"
                row = Record(.measurement, name, person: person, date: day, source: i % 25 < 15 ? "Test’s Apple Watch" : "Test phone",
                             notes: note, reading: Reading(value, metric.unit))
                row.sourceID = sourceID
                row.tags = ["Imported", "Apple Health"]
            } else if mode == .family && k.isMultiple(of: 100) {
                let data = Data("Synthetic original \(i)".utf8) + Data(repeating: 7, count: 4_075)
                let thumbnail = Data((0..<4096).map { _ in UInt8.random(in: 0...255) })
                let doc = Document(filename: "Report-\(i).pdf", data: data, pageCount: 2,
                                   pages: [text, text], usedOCR: true, thumbnail: thumbnail)
                row = Record(.document, "Laboratory panel", person: person, date: date)
                row.document = doc
                files[doc.id] = data
            } else if k % 100 < 10 {
                row = Record(.visit, "Test visit", person: person, date: date, notes: "Questions for visit \(i)")
            } else {
                row = Record(.measurement, metric.name, person: person, date: date,
                             source: k.isMultiple(of: 2) ? "Home meter" : "Home scale",
                             reading: Reading((value * 10).rounded() / 10, metric.unit, low: 10, high: 99))
            }
            row.updated = base.addingTimeInterval(Double(i) / 10)
            rows.append(row)
        }
        return (Library(people: people, records: rows), files)
    }
}
