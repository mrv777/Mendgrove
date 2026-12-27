import Foundation
import PDFKit
import XCTest
@testable import MendgroveCore

final class LabLimitTests: XCTestCase {
    func testStrictAndInclusiveLimitsSurviveDraftAndLibrary() throws {
        let person = Person("Avery")
        let strict = Reading(4,"g/L",low:1, high:4,lowerExclusive:true,upperExclusive:true)
        XCTAssertEqual(strict.rangeText,">1 to <4")
        XCTAssertEqual(strict.status,.above)
        XCTAssertEqual(Reading(4,"g/L",low:1,high:4).status,.inside)
        XCTAssertEqual(Reading(1,"g/L",low:1,high:4,lowerExclusive:true).status,.below)
        XCTAssertEqual(Reading(1,"g/L",low:1,high:4,qualifier:">",lowerExclusive:true).status,.qualified)
        var draft = ReadingDraft(strict)
        XCTAssertEqual(draft.low,">1")
        XCTAssertEqual(draft.high,"<4")
        XCTAssertEqual(try draft.result(),strict)
        draft.high = "≤1"
        XCTAssertThrowsError(try draft.result())
        draft.low = "≥ 1"
        XCTAssertEqual(try draft.result().status,.above)
        draft.high = "> 3"
        XCTAssertThrowsError(try draft.result())
        var lab = Record(.measurement,"Marker",person:person.id,reading:strict)
        lab.lab = LabInfo("Test panel",printedName:"Marker, printed",calculated:true,method:"Method 1")
        var text = Record(.labText,"Appearance",person:person.id,detail:"None seen")
        text.lab = LabInfo("Screen",referenceText:"Negative")
        let encoded = try LibraryCodec.encode(Library(people:[person],records:[lab,text]))
        let roundTrip = try LibraryCodec.decode(encoded)
        XCTAssertEqual(roundTrip.records.map(\.lab),[lab.lab,text.lab])
        XCTAssertEqual(roundTrip.records.first?.reading, strict)
        XCTAssertEqual(roundTrip.records.last?.detail, "None seen")
    }
    func testStrictScannedHeaderSurvivesPDFJSONAndMeasurementCSV() throws {
        let person = Person("Avery")
        let found = ScanReader.tableCandidates([["Test","Value","Unit","Reference interval"],
                                                ["Glucose","92","mg/dL","< 100"]],page:1)
        let suggestion = SuggestedReading(candidate:try XCTUnwrap(found.first))
        var doc = Record(.document,"Example panel",person:person.id,detail:"Lab report")
        doc.document = Document(filename:"Sample.pdf",data:Data([0,1,2]))
        var row = try suggestion.record(for:doc)
        XCTAssertEqual(row.reading?.rangeText,"< 100")
        XCTAssertEqual(row.lab?.panel, "Example panel")
        row.lab?.calculated = true
        row.lab?.method = "Source method"
        var text = Record(.labText,"Sample finding",person:person.id,detail:"None seen")
        text.lab = LabInfo("Panel",referenceText:"Not present")
        let brief = Brief(person:person,records:[row,text])
        let pdfText = try XCTUnwrap(PDFDocument(data:brief.pdf())?.string)
        for s in ["< 100","None seen","Not present","Calculated"] { XCTAssertTrue(pdfText.contains(s),s) }
        let json = String(decoding:try brief.json(),as:UTF8.self)
        for s in ["upperExclusive","Not present","Source method","None seen"] { XCTAssertTrue(json.contains(s)) }
        let back = try StructuredImport.parseCSV(String(decoding:brief.csv(),as:UTF8.self))
        XCTAssertTrue(back.warnings.isEmpty)
        XCTAssertEqual(back.items.count,1)
        XCTAssertEqual(back.items.first?.reading,row.reading)
        XCTAssertEqual(back.items.first?.lab,row.lab)
    }
}
