import XCTest
@testable import MendgroveCore

final class ActivityFeedTests:XCTestCase {
    func testGroupingPreservesUnderlyingRecordsAndOrder() throws {
        let app = Samples.family(now:Day.date("2026-07-17")!)
        let index = app.index
        let labs = LabReportIndex(index:index).reports
        let source = try XCTUnwrap(labs.first)
        XCTAssertGreaterThan(source.records.count,8)
        for ordered in [index.history,Array(index.history.reversed())] {
            let feed = try ActivityFeed(ordered,index:index,group:true,includeReadings:true)
            XCTAssertEqual(feed.total,ordered.count)
            let ids = Set(feed.records.map(\.id))
            XCTAssertEqual(feed.records,ordered.filter { ids.contains($0.id) })
            XCTAssertLessThan(feed.records.count,ordered.count)
            let anchor = try XCTUnwrap(source.records.first)
            guard case let .lab(id,_,results,panels,outside)? = feed.groups[anchor.id] else {
                return XCTFail("Expected a single lab collection")
            }
            XCTAssertEqual(id,source.id)
            XCTAssertEqual(results,source.records.count)
            XCTAssertEqual(panels,source.panelCount)
            XCTAssertEqual(outside,source.outsideCount)
            XCTAssertTrue(feed.groups.values.contains { if case let .watch(count) = $0 { count > 1 } else { false } })
            XCTAssertEqual(Set(source.records.map(\.id)).intersection(ids),[anchor.id])
            for doc in source.documents { XCTAssertFalse(ids.contains(doc.id)) }
            for row in source.records { XCTAssertEqual(index.byID[row.id],row) }
            let raw = try ActivityFeed(ordered,index:index,group:false,includeReadings:true)
            XCTAssertEqual(raw.records,ordered)
            XCTAssertTrue(raw.groups.isEmpty)
        }
        let matched = index.search("LDL cholesterol",kind:.measurement,limit:50,excerpts:false).map(\.record)
        XCTAssertGreaterThan(matched.count,1)
        let filtered = try ActivityFeed(matched,index:index,group:false,includeReadings:true)
        XCTAssertEqual(filtered.records,matched)
        let subset = try ActivityFeed(Array(source.records.prefix(2)),index:index,group:true,includeReadings:true)
        XCTAssertTrue(subset.groups.isEmpty)
        XCTAssertEqual(subset.records,Array(source.records.prefix(2)))
    }

    func testReportOnlyOverviewAndPins() throws {
        var person = Person("Taylor")
        let date = Day.date("2026-06-01")!
        let rows = ["A","B","C","D","E"].map { label in
            var record = Record(.measurement,label,person:person.id,date:date,source:"Example",reading:Reading(1,"units"))
            record.lab = LabInfo("Panel")
            return record
        }
        func digest() -> OverviewDigest {
            let index = RecordsIndex(Library(people:[person],records:rows),person:person)
            return OverviewDigest(index:index,pins:person.pins)
        }
        let first = digest()
        XCTAssertTrue(first.showLabsFirst)
        XCTAssertTrue(first.readings.isEmpty)
        XCTAssertEqual(first.recentLabs.first?.records.count,5)
        person.pins = [try XCTUnwrap(rows.last?.metric),try XCTUnwrap(rows.first?.metric)]
        let pinned = digest()
        XCTAssertEqual(pinned.readings.map(\.id),person.pins)
        XCTAssertFalse(pinned.showLabsFirst)
    }

    func testHistoricalRecordPrecisionRoundTrip() throws {
        let owner = Person("Fictional")
        for kind in [Kind.note,.symptom,.visit] {
            let original = Record(kind,"Historical",person:owner.id)
            XCTAssertTrue(original.displaysTime)
            let data = try JSONEncoder().encode(original)
            XCTAssertFalse(String(decoding:data,as:UTF8.self).contains("dateOnly"))
            var row = try JSONDecoder().decode(Record.self,from:data)
            row.dateOnly = true
            XCTAssertFalse(row.displaysTime)
            XCTAssertNotEqual(original,row)
            XCTAssertTrue(original.displaysTime)
            let copy = try JSONDecoder().decode(Record.self,from:JSONEncoder().encode(row))
            XCTAssertEqual(row,copy)
            row.kind = .appointment
            XCTAssertTrue(row.displaysTime)
        }
    }
}
