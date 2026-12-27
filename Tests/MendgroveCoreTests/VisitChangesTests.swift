import Foundation
import XCTest
@testable import MendgroveCore

final class VisitChangesTests: XCTestCase {
    private let person = Person("Fictional profile")
    private let other = Person("Other fictional profile")
    private let zone = TimeZone(identifier:"America/Chicago")!
    private var calendar: Calendar {
        var value = Calendar(identifier:.gregorian)
        value.timeZone = zone
        return value
    }
    private func time(_ day:Int, _ hour:Int = 0, _ minute:Int = 0) -> Date {
        calendar.date(from:DateComponents(year:2026,month:3,day:day,hour:hour,minute:minute))!
    }
    private func index(_ rows:[Record]) -> RecordsIndex {
        RecordsIndex(Library(people:[person,other],records:rows),person:person)
    }
    private func report(_ rows:[Record],boundary:VisitChanges.Boundary? = nil) throws -> VisitChanges {
        try VisitChanges(index:index(rows),personID:person.id,boundary:boundary,now:time(8,20),calendar:calendar)
    }
    private func reading(_ date:Date,_ value:Double,_ sign:String = "",title:String = "Test",unit:String = "mg",source:String = "Office") -> Record {
        Record(.measurement,title,person:person.id,date:date,source:source,reading:Reading(value,unit,qualifier:sign))
    }

    func testDraftsNeverBecomeVisitAnchorsEventsOrComparisonReadings() throws {
        let visit = Record(.visit,"Saved visit",person:person.id,date:time(5))
        let old = reading(time(2),70)
        let recent = reading(time(7),72)
        var baselineDraft = reading(time(3),888)
        baselineDraft.tags = ["AI-generated draft"]
        var newDraft = reading(time(8),900)
        newDraft.tags = ["AI draft"]
        var onlyDraft = reading(time(7),1,title:"Unsaved")
        onlyDraft.tags = ["AI generated draft"]
        var provisional = Record(.visit,"Draft",person:person.id,date:time(6))
        provisional.tags = ["Assistant draft"]
        let note = Record(.note,"Assistant draft · Visit summary",person:person.id,date:time(6))
        let rows = [old,baselineDraft,visit,provisional,note,recent,newDraft,onlyDraft]
        let result = try report(rows)
        XCTAssertEqual(result.visits.map(\.id),[visit.id])
        XCTAssertTrue(result.rows.events.isEmpty)
        XCTAssertThrowsError(try report(rows,boundary:.visit(provisional.id)))
        XCTAssertEqual(result.rows.comparisons.count,1)
        XCTAssertEqual(result.rows.comparisons.first?.ids,[old.id,recent.id])
        XCTAssertEqual(result.rows.comparisons.first?.count,1)
        XCTAssertEqual(result.counts[.measurement],1)
    }

    func testPriorVisitsAndCompletedAppointmentsOnlyForActiveProfile() throws {
        let first = Record(.visit,"First",person:person.id,date:time(2))
        let last = Record(.visit,"Last",person:person.id,date:time(7,14))
        var appointment = Record(.appointment,"Attended",person:person.id,date:time(6,9))
        appointment.completed = time(7,17)
        var open = Record(.appointment,"Not attended",person:person.id,date:time(8))
        var deleted = Record(.visit,"Trash",person:person.id,date:time(8))
        deleted.deleted = time(8)
        let same = Record(.note,"Exact boundary",person:person.id,date:last.date)
        let later = Record(.symptom,"Same day",person:person.id,date:time(7,14,1))
        let otherVisit = Record(.visit,"Unrelated",person:other.id,date:time(8))
        let rows = [first,last,appointment,open,deleted,same,later,otherVisit,
                    Record(.visit,"Future",person:person.id,date:time(8,21)),
                    Record(.note,"Other profile",person:other.id,date:time(7,17)),
                    Record(.reminder,"Upcoming",person:person.id,date:time(7,17))]
        let review = try report(rows)
        XCTAssertEqual(review.visits.map(\.id),[last.id,appointment.id,first.id])
        XCTAssertEqual(review.anchor?.id,last.id)
        XCTAssertEqual(review.rows.events.map(\.id),[later.id])
        let earlier = try report(rows,boundary:.visit(appointment.id))
        XCTAssertEqual(Set(earlier.rows.events.map(\.id)),[same.id,last.id,later.id])
        for invalid in [open,deleted,otherVisit,later] {
            XCTAssertThrowsError(try report(rows,boundary:.visit(invalid.id)))
        }
        open.completed = time(9)
        XCTAssertTrue(try report([open]).visits.isEmpty)
        XCTAssertThrowsError(try VisitChanges(index:index(rows),personID:other.id))
    }

    func testCustomDayUsesLocalMidnightAndStopsBeforeTomorrowAcrossDST() throws {
        // The spring change in Chicago makes this particular day 23 hours long.
        let start = time(8), before = time(7,23,59), last = time(8,23,59), next = time(9)
        XCTAssertEqual(next.timeIntervalSince(start),23 * 3600)
        let events = [start,before,last,next].map { Record(.note,"Note",person:person.id,date:$0) }
        let all = events + [reading(before,0),reading(start,1),reading(last,2),reading(next,3)]
        let review = try report(all,boundary:.day(time(8,14)))
        XCTAssertEqual(review.start,start)
        XCTAssertEqual(review.rows.events.map(\.date),[last,start])
        let pair = try XCTUnwrap(review.rows.comparisons.first)
        XCTAssertEqual(pair.before?.date,before)
        XCTAssertEqual(pair.recent.date,last)
        XCTAssertEqual(pair.count,2)
        XCTAssertThrowsError(try report(all,boundary:.day(next)))
        let fallback = try report([])
        XCTAssertNil(fallback.anchor)
        XCTAssertEqual(calendar.dateComponents([.day],from:fallback.start,to:fallback.today).day,89)
    }

    func testComparisonsRespectSourceCaseSensitiveUnitsQualifiersAndTimestamps() throws {
        let visit = Record(.visit,"Office",person:person.id,date:time(6,9))
        let before = reading(visit.date,0.5,"<",title:" TEST ",unit:" mg ",source:"OFFICE")
        let recent = reading(time(8,9),2,"≥")
        let differentUnit = reading(time(7,10),1,unit:"MG")
        let differentSource = reading(time(7,11),2,source:"Watch")
        var deleted = reading(time(8,10),30)
        deleted.deleted = time(8,11)
        var unrelated = reading(time(8,12),40)
        unrelated.personID = other.id
        let review = try report([visit,before,recent,differentUnit,differentSource,deleted,unrelated,
                                 reading(time(4),1),reading(time(6,10),1.2),reading(time(9),3),
                                 reading(time(5),1,title:"Older only"),reading(time(9),1,title:"Future only")])
        XCTAssertEqual(review.rows.comparisons.map(\.id),[recent.id,differentSource.id,differentUnit.id])
        let pair = try XCTUnwrap(review.rows.comparisons.first)
        XCTAssertEqual(pair.ids,[before.id,recent.id])
        XCTAssertEqual(pair.count,2)
        XCTAssertEqual(pair.before?.reading?.qualifier,"<")
        XCTAssertEqual(pair.recent.reading?.qualifier,"≥")
        XCTAssertTrue(review.rows.comparisons.dropFirst().allSatisfy { $0.before == nil && $0.ids.count == 1 })
        XCTAssertEqual(review.counts[.measurement],3)
    }

    func testFilteringOnlyUsesDisplayedMetadataAndExplicitChoices() throws {
        let note = Record(.note,"Home check",person:person.id,date:time(7),notes:"Unrelated private topic")
        let visit = Record(.visit,"Office",person:person.id,date:time(6))
        let before = reading(time(5),2), latest = reading(time(7),3)
        let review = try report([visit,note,before,latest])
        XCTAssertTrue(try review.filtered(kind:nil,query:"private").isEmpty)
        XCTAssertEqual(try review.filtered(kind:.note,query:"CHECK home").events.map(\.id),[note.id])
        XCTAssertTrue(try review.filtered(kind:.measurement,query:"Home").isEmpty)
        XCTAssertTrue(try review.filtered(kind:.note,query:"",staged:[]).isEmpty)
        let staged = try review.filtered(kind:nil,query:"office mg",staged:[before.id])
        XCTAssertEqual(staged.comparisons.first?.recent.id,latest.id)
        XCTAssertTrue(staged.events.isEmpty)
    }

    func testPairChoiceIsAtomicAndKeepsExistingSelections() {
        let existing = Set((0..<799).map { _ in UUID() })
        let first = UUID(), second = UUID(), previous = existing.first!
        var choices = VisitChanges.Selection(existing:existing)
        XCTAssertFalse(choices.toggle([first,second]))
        XCTAssertTrue(choices.additions.isEmpty)
        XCTAssertTrue(choices.toggle([previous,second]))
        XCTAssertEqual(choices.additions,[second])
        XCTAssertTrue(choices.staged([previous,second]))
        XCTAssertEqual(choices.total,800)
        XCTAssertFalse(choices.toggle([first]))
        XCTAssertTrue(choices.toggle([previous,second]))
        XCTAssertTrue(choices.additions.isEmpty)
        XCTAssertFalse(choices.toggle([previous]))
        XCTAssertTrue(choices.toggle([first]))
        choices.clear()
        XCTAssertEqual(choices.total,799)
        XCTAssertEqual(choices.existing,existing)
    }
}
