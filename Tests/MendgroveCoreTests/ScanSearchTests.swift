import Foundation
import XCTest
@testable import MendgroveCore

final class ScanSearchTests: XCTestCase {
    func testMultipleMatchesWrapAndKeepCurrentPosition() async {
        let pages = ["Glucose", "", "Glucose and glucose", "GLUCOSE"]
        let key = UUID()
        var find = await ScanSearch.find("Glucose", in: pages, replacement: nil, revision: key, page: 2)
        XCTAssertEqual(find.count, 4)
        XCTAssertEqual(find.revision, key)
        XCTAssertEqual(find.active?.page, 3)
        XCTAssertEqual(find.selected, 1)
        XCTAssertEqual(find.step(forward: true, from: 3)?.range.location, 12)
        find.synchronize(with: 3)
        XCTAssertEqual(find.selected, 2)
        XCTAssertEqual(find.step(forward: true, from: 3)?.page, 4)
        XCTAssertEqual(find.step(forward: true, from: 4)?.page, 1)
        XCTAssertEqual(find.step(forward: false, from: 1)?.page, 4)
        XCTAssertEqual(find.step(forward: false, from: 2)?.page, 1)
        XCTAssertEqual(find.step(forward: true, from: 2)?.page, 3)
    }

    func testUTF16AndTemporaryReplacement() async throws {
        let page = "🩺 café and CAFE"
        let result = await ScanSearch.find("cafe", in: ["cafe", ""], replacement: (1, page), revision: UUID(), page: 1)
        XCTAssertEqual(result.count, 2)
        XCTAssertEqual(result.highlights(on: 1).map { (page as NSString).substring(with: $0) }, ["café", "CAFE"])
        let extra = await ScanSearch.find("note", in: ["abc"], replacement: (45, "NOTE"), revision: UUID(), page: 1)
        XCTAssertEqual(extra.active?.page, 45)
        XCTAssertEqual(extra.count, 1)
    }

    func testDenseResultsStayNavigableAndStylingIsBounded() async {
        var dense = await ScanSearch.find("a", in: [String(repeating: "a", count: 28_000)],
                                          replacement: nil, revision: UUID(), page: 1)
        XCTAssertTrue(dense.limited)
        XCTAssertEqual(dense.count, 10_000)
        XCTAssertEqual(dense.step(forward: false, from: 1)?.range.location, 9999)
        XCTAssertLessThanOrEqual(dense.highlights(on: 1).count, 350)
        XCTAssertEqual(dense.highlights(on: 1).last, dense.active?.range)
        XCTAssertEqual(dense.step(forward: true, from: 1)?.range.location, 0)
        var empty = await ScanSearch.find("", in: ["abc"], replacement: nil, revision: UUID(), page: 1)
        XCTAssertNil(empty.step(forward: true, from: 1))
    }
}
