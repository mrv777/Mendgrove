import Foundation
import XCTest
@testable import MendgroveCore

final class PassageScaleTests: XCTestCase {
    /// Run with MENDGROVE_BENCH_PASSAGES=1 and a release test build to repeat
    /// the larger benchmark. Uses generated data only and never requests assets.
    func testFindsLateEvidenceInAnUnsortedSensorHistory() async throws {
        let benchmark = ProcessInfo.processInfo.environment["MENDGROVE_BENCH_PASSAGES"] == "1"
        let count = benchmark ? 100_000 : 1000
        let person = UUID(), origin = Date(timeIntervalSince1970: 1_700_000_000)
        var rows = [Record]()
        rows.reserveCapacity(count + 2)
        for i in 0..<count {
            rows.append(Record(.measurement,"Heart rate",person:person,date:origin.addingTimeInterval(Double(i)),
                               source:"Sample watch",notes:"Imported from Apple Health",reading:Reading(Double(68+i%6),"bpm")))
        }
        let marked = Record(.measurement,"Heart rate",person:person,notes:"Palpitations during a walk.",reading:Reading(101,"bpm"))
        rows.append(marked)
        let scan = Record(.visit,"Screening",person:person,notes:"Repeat colonoscopy recommended in five years.")
        rows.append(scan)
        let start = ContinuousClock.now
        let appointments = try await PassageSearch.find("What was my colonoscopy follow-up?",in:rows,person:person)
        let second = ContinuousClock.now
        let recent = try await PassageSearch.find("Latest heart rate?",in:rows,person:person)
        let third = ContinuousClock.now
        let symptoms = try await PassageSearch.find("Did I report palpitations?",in:rows,person:person)
        XCTAssertEqual(appointments.first?.recordID,scan.id)
        XCTAssertTrue(recent.contains { $0.recordID == rows[count-1].id })
        XCTAssertEqual(symptoms.first?.recordID,marked.id)
        if benchmark {
            print("PASSAGE \(count) sensor rows. Follow-up \(start.duration(to:second)), reading \(second.duration(to:third)), notes \(third.duration(to:.now))")
        }
    }

    func testDenseReportAcrossPagesWithRepeatedFooters() async throws {
        let repeated = "No new symptoms were recorded. Screening history unchanged.\n"
        let value = String(repeating:repeated,count:170)
        var pages = Array(repeating:value,count:12)
        pages[10] += "\n### Imaging recommendations\nRepeat chest CT in 12 months for the left lung nodule.\n"
        let person = UUID()
        var doc = Record(.document,"Imaging review",person:person)
        doc.document = Document(filename:"Example.pdf",data:Data([35]),pageCount:pages.count,pages:pages)
        let start = ContinuousClock.now
        let hits = try await PassageSearch.find("What follow-up did they recommend for the lung nodule?",in:[doc],person:person)
        XCTAssertEqual(hits.first?.page,11)
        XCTAssertTrue(hits.first?.excerpt.contains("Repeat chest CT in 12 months") == true)
        if ProcessInfo.processInfo.environment["MENDGROVE_BENCH_PASSAGES"] == "1" {
            print("PASSAGE \(pages.joined().utf8.count) byte text. Focused lookup \(start.duration(to:.now))")
        }
    }
}
