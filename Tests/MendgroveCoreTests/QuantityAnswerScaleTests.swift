import XCTest
@testable import MendgroveCore

extension QuantityAnswerTests {
    func testLargeSignalAverageCoversEveryReadingButLimitsEvidence() throws {
        let full = ProcessInfo.processInfo.environment["MENDGROVE_BENCHMARK_LIBRARY"] == "1"
        let count = full ? 100_000 : 1_000
        let date = dates[0]
        var rows = [Record]()
        rows.reserveCapacity(count)
        for i in 0..<count {
            var row = Record(.measurement,"Heart rate",person:person,date:date.addingTimeInterval(Double(-i*180)),
                             source:"Home monitor",reading:Reading(60 + Double(i%20),"bpm"))
            row.tags = ["Imported","FHIR"]
            rows.append(row)
        }
        let start = ProcessInfo.processInfo.systemUptime
        let result = try ask("What was my average heart rate?",rows)
        let elapsed = ProcessInfo.processInfo.systemUptime-start
        let answer = try XCTUnwrap(result.first)
        XCTAssertTrue(answer.text.contains("69.5 bpm"),answer.text)
        XCTAssertTrue(answer.text.contains("\(count) readings"),answer.text)
        XCTAssertEqual(answer.metric,rows.first?.metric)
        XCTAssertEqual(answer.sources.count,8)
        XCTAssertTrue(answer.sources.contains { $0.recordID == rows.first?.id })
        XCTAssertTrue(answer.sources.contains { $0.recordID == rows.last?.id })
        if full { print("QA_PROBE average over \(count) readings, \(elapsed) s") }
    }

    func testCancellationIsDistinctFromNoAnswer() async throws {
        let owner = person, row = point("Weight",64,"kg")
        let work = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return try QuantityAnswer.facts("My weight",in:[row],person:owner)
        }
        do {
            _ = try await work.value
            XCTFail("Cancelled answer was returned")
        } catch is CancellationError { }
    }
}
