import XCTest
import Foundation
@testable import MendgroveCore

final class MarkdownDocumentTests: XCTestCase {
    func testHeadingNavigationAndInertStyledText() throws {
        let doc = try MarkdownDocument("""
        \u{feff}# **Visit** notes
        Body with *emphasis*, **strong** and `a_b`.

        ## Follow-up ##
        [Open report](https://example.invalid) and ![local chart](file:///synthetic)
        ## Follow-up
        #not-a-heading
        """.replacingOccurrences(of: "\n", with: "\r\n"))
        XCTAssertEqual(doc.headings.map(\.title.plain), ["Visit notes", "Follow-up", "Follow-up"])
        XCTAssertEqual(doc.headings.map(\.level), [1,2,2])
        XCTAssertEqual(doc.headings.map(\.id), [0,2,4])
        guard case let .paragraph(body) = doc.blocks[1].kind,
              case let .paragraph(links) = doc.blocks[3].kind else { return XCTFail("Expected prose") }
        XCTAssertEqual(body.plain, "Body with emphasis, strong and a_b.")
        XCTAssertEqual(body.spans.first(where: \.code)?.value, "a_b")
        XCTAssertEqual(body.spans.first(where: \.strong)?.value, "strong")
        XCTAssertEqual(body.spans.first(where: \.emphasis)?.value, "emphasis")
        XCTAssertTrue(links.plain.contains("Open report"))
        XCTAssertFalse(links.plain.contains("https://"))
        XCTAssertFalse(links.spans.contains { $0.value.contains("file:///") })
    }

    func testRulesQuotesListsAndFences() throws {
        let doc = try MarkdownDocument("""
        Report
        ======

        > [!NOTE]
        > Keep this **section**.
        > Second line.

        ---
        1. Initial
          - [x] Done
          - [ ] Later
        ~~~text
          # Source only
        | Hidden | Table |
        | --- | --- |
        ~~~
        Tail
        ----
        """)
        XCTAssertEqual(doc.headings.map(\.title.plain), ["Report","Tail"])
        guard case let .quote(title,line) = doc.blocks[1].kind,
              case .rule = doc.blocks[2].kind,
              case let .list(marker, _, _) = doc.blocks[3].kind,
              case let .list(checked, depth, _) = doc.blocks[4].kind,
              case let .list(unchecked, _, _) = doc.blocks[5].kind,
              case let .code(code) = doc.blocks[6].kind else { return XCTFail("Missing structure") }
        XCTAssertEqual(title, "Note")
        XCTAssertEqual(line.plain, "Keep this section.\nSecond line.")
        XCTAssertEqual(marker, "1.")
        XCTAssertEqual(depth, 1)
        XCTAssertNotEqual(checked, unchecked)
        XCTAssertTrue(code.hasPrefix("  # Source only"))
        XCTAssertTrue(code.contains("| Hidden | Table |"))
    }

    func testCellBoundariesAlignmentAndNoSilentLossOfSurplusValues() throws {
        let doc = try MarkdownDocument("""
        Test | Result | Notes
        :--- | ---: | :---:
        Vit A\\|B | **1.2** | `alpha|beta`
        Name | — |
        X | <0.2 | Part 1<br/>Part 2 | Extra
        # End
        """)
        guard case let .table(table) = doc.blocks.first?.kind else { return XCTFail("Missing table") }
        XCTAssertEqual(table.alignments, [.leading,.trailing,.center])
        XCTAssertEqual(table.rows.count, 4)
        XCTAssertEqual(table.rows[1].map(\.plain), ["Vit A|B","1.2","alpha|beta"])
        XCTAssertEqual(table.rows[2].map(\.plain), ["Name","—",""])
        XCTAssertEqual(table.rows[3].map(\.plain), ["X","<0.2","Part 1\nPart 2 | Extra"])
        XCTAssertTrue(table.rows[1][1].spans.first?.strong == true)
        XCTAssertEqual(doc.headings.first?.title.plain,"End")
        let invalid = try MarkdownDocument("a | b\n--- | --- | ---\ntext | value")
        XCTAssertFalse(invalid.blocks.contains { if case .table = $0.kind { true } else { false } })
    }

    func testLongReportConstrainedAndWideTables() throws {
        let report = """
        ## Synthetic report
        | Result | Value | Note |
        | --- | ---: | --- |
        | Latency | 121 | A considerably longer explanation that should wrap across multiple lines. |
        | **Example** | 3.5 | 測定値 |

        """
        let text = Array(repeating: report, count: 640).joined(separator: "\n")
        XCTAssertGreaterThan(text.utf8.count, 100_000)
        let doc = try MarkdownDocument(text)
        XCTAssertEqual(doc.headings.count, 640)
        XCTAssertEqual(doc.headings.last?.id, 1278)
        guard case let .table(table) = doc.blocks.last?.kind else { return XCTFail("Missing final table") }
        for width in [340.0, 572.0, 760.0] {
            let columns = table.widths(available: width, fontSize: 13.5)
            XCTAssertEqual(columns.reduce(0, +), width, accuracy: 0.01)
            XCTAssertGreaterThan(columns[2], columns[1])
            XCTAssertTrue(columns.allSatisfy { $0 > 50 })
        }
        XCTAssertGreaterThan(table.widths(available: 160, fontSize: 19).reduce(0, +),160)
    }

    func testCancellationBoundsAndPlainTextPreservation() async throws {
        XCTAssertTrue(try MarkdownDocument("\n  \r\n\t").blocks.isEmpty)
        XCTAssertThrowsError(try MarkdownDocument(String(repeating: "\n", count: 100_001)))
        let raw = try MarkdownDocument("A | B\n12 < 19\n-2.5 units")
        guard case let .paragraph(line) = raw.blocks.first?.kind else { return XCTFail("Missing text") }
        XCTAssertEqual(line.plain,"A | B\n12 < 19\n-2.5 units")
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            XCTAssertThrowsError(try MarkdownDocument("# Sample")) { XCTAssertTrue($0 is CancellationError) }
        }
        try await task.value
    }
}
