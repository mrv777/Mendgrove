import Foundation
import PDFKit
import XCTest
@testable import MendgroveCore

final class MeasurementReportTests: XCTestCase {
    private let origin = Date(timeIntervalSince1970:1_775_228_400)
    private var person: Person = {
        var p = Person("Jordan Lee")
        p.notes = "confidential1"
        p.doctor = "confidential2"
        p.bloodType = "confidential3"
        return p
    }()
    private func rows(_ title: String, unit: String = "mg/dL", count: Int = 13,
                      base: Double = 100, limits:Bool = true) -> [Record] {
        (0..<count).map { i in
            let value = base + (sin(Double(i)*1.2)*8).rounded()+Double(count-i)
            let time = origin.addingTimeInterval(7*86_400*Double(i))
            return Record(.measurement,title,person:person.id,date:time,source:limits ? "North Valley Lab":"Home monitor",
                          notes:"confidential4",reading:Reading(value,unit,low:limits ? 95:nil,high:limits ? 113:nil))
        }
    }

    func testLinkedComparisonKeepsSourcesDistinctWithoutPrintingIdentifiers() throws {
        var first = rows("Glucose",count:1)[0], second = rows("Glucose",count:1)[0]
        let a = UUID(), b = UUID()
        first.sourceID = a
        second.sourceID = b
        first.source = nil
        second.source = nil
        let report = MeasurementReport(person:person,rows:[first],comparison:[second])
        let text = try XCTUnwrap(try save("Linked",report.pdf()).string)
        XCTAssertTrue(text.contains("Linked document A"))
        XCTAssertTrue(text.contains("Linked document B"))
        XCTAssertFalse(text.contains(a.uuidString))
        XCTAssertFalse(text.contains(b.uuidString))
    }

    private func save(_ name:String, _ pdf:Data) throws -> PDFDocument {
        if let path = ProcessInfo.processInfo.environment["MENDGROVE_TEST_RENDER"] {
            let directory = URL(fileURLWithPath:path,isDirectory:true)
            try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
            try pdf.write(to:directory.appendingPathComponent(name+".pdf"))
        }
        let document = try XCTUnwrap(PDFDocument(data:pdf))
        XCTAssertGreaterThan(document.pageCount,0)
        for i in 0..<document.pageCount {
            let page = try XCTUnwrap(document.page(at:i))
            let content = try XCTUnwrap(page.string)
            XCTAssertTrue(content.contains(person.name))
            XCTAssertFalse(content.contains("confidential"))
            XCTAssertTrue(content.contains("\(i+1) of \(document.pageCount)"))
            let pageSize = page.bounds(for:.mediaBox)
            XCTAssertEqual(pageSize,CGRect(x:0,y:0,width:612,height:792))
            for index in 0..<page.numberOfCharacters {
                let bounds = page.characterBounds(at:index)
                if bounds.isNull || bounds.isEmpty { continue }
                XCTAssertGreaterThan(bounds.minX, 18)
                XCTAssertLessThan(bounds.maxX, 595)
                XCTAssertGreaterThan(bounds.minY, 16)
                XCTAssertLessThan(bounds.maxY, 772)
            }
        }
        return document
    }

    func testSelectionIsScopedAndQualifiedReadingsStayInTable() throws {
        var results = rows("LDL cholesterol")
        results[12].reading = Reading(91,"mg/dL",qualifier:"<")
        var trash = results[1]
        trash.id = UUID();trash.deleted = origin;trash.title = "confidential5"
        var other = results[0]
        other.id = UUID();other.personID = UUID();other.title = "confidential6"
        let source = results+[results[0],trash,other,Record(.note,"confidential7",person:person.id)]
        let report = MeasurementReport(person:person,rows:source,sample:true,generated:origin)
        let doc = try save("Lab",report.pdf())
        XCTAssertEqual(doc.pageCount,1)
        let text = try XCTUnwrap(doc.string)
        XCTAssertTrue(text.contains("FICTIONAL SAMPLE"))
        XCTAssertTrue(text.contains("OF 13 READINGS"))
        XCTAssertTrue(text.contains("1 qualified"))
        XCTAssertTrue(text.contains("Qualified value"))
        XCTAssertTrue(text.contains("<91 mg/dL"))
        XCTAssertTrue(text.contains("North Valley Lab"))
        XCTAssertTrue(text.contains("Dashed limits"))
        XCTAssertEqual(try save("LabTable",report.pdf(allReadings:true)).pageCount,2)
        XCTAssertThrowsError(try MeasurementReport(person:person,rows:[other,trash]).pdf())
    }

    func testMatchingUnitsPairAndDissimilarUnitsRemainSeparate() throws {
        let upper = rows("Systolic blood pressure",unit:"mmHg",base:110,limits:false)
        let lower = rows("Diastolic blood pressure",unit:"mmHg",base:65,limits:false)
        let report = MeasurementReport(person:person,rows:lower,comparison:upper,together:true,sample:true,generated:origin)
        let doc = try save("BP",report.pdf(allReadings:true))
        XCTAssertEqual(doc.pageCount,3)
        let title = try XCTUnwrap(doc.page(at:0)?.string)
        XCTAssertTrue(title.contains("Blood pressure"))
        XCTAssertTrue(title.contains("Systolic blood pressure"))
        XCTAssertTrue(title.contains("Diastolic blood pressure"))
        let different = MeasurementReport(person:person,rows:upper,comparison:rows("Cholesterol"),together:true)
        XCTAssertEqual(try save("Separate",different.pdf()).pageCount,2)
        XCTAssertThrowsError(try MeasurementReport(person:person,rows:upper+lower).pdf())
    }

    func testSingleQualifiedOrTinyResultsAndVariableLimits() throws {
        var one = rows("Fictional marker",count:1)
        one[0].reading = Reading(0.00000014,"mg/dL",qualifier:">")
        let report = MeasurementReport(person:person,rows:one)
        XCTAssertTrue(try save("OnlyLimit",report.pdf()).string?.contains("No exact readings") == true)
        one[0].reading = Reading(0,"mg/dL")
        XCTAssertEqual(try save("Single",MeasurementReport(person:person,rows:one).pdf()).pageCount,1)
        var many = rows("Fictional marker",count:37)
        many[0].reading?.high = 120
        let output = try MeasurementReport(person:person,rows:many).pdf(allReadings:true)
        let table = try save("Multiple",output)
        XCTAssertEqual(table.pageCount,3)
        XCTAssertTrue(table.page(at:0)?.string?.contains("Limits vary") == true)
        XCTAssertTrue(table.page(at:2)?.string?.contains("OF 37") == true)
    }

    func testWrappedTablesPaginateWithoutDroppingRows() throws {
        var readings = rows("Example marker",unit:"examples per milliliter per hour",count:42)
        for i in readings.indices {
            readings[i].reading?.value = Double(100_000+i)
            readings[i].reading?.low = 0.000000142677
            readings[i].reading?.high = 12345.6789012
        }
        let report = MeasurementReport(person:person,rows:readings)
        let table = try save("Wrapped",report.pdf(allReadings:true))
        XCTAssertGreaterThan(table.pageCount, 3)
        for i in readings.indices {
            let expected = String(100_000+i)
            let found = (1..<table.pageCount).filter { table.page(at:$0)?.string?.contains(expected) == true }.count
            XCTAssertEqual(found,1,"\(expected) should occur once in the history")
        }
    }

    func testVeryLongSeriesLimitsOnlyThePrintedTable() throws {
        let many = rows("Watch daily mean",unit:"bpm",count:1_202,limits:false)
        let report = MeasurementReport(person:person,rows:many)
        XCTAssertThrowsError(try report.pdf(allReadings:true))
        let doc = try save("Dense",report.pdf())
        XCTAssertEqual(doc.pageCount,1)
        XCTAssertTrue(doc.string?.contains("local highs") == true)
    }
}
