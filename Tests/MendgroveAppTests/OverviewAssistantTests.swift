import Foundation
import XCTest
@testable import MendgroveCore
@testable import Mendgrove

@MainActor final class OverviewAssistantTests:XCTestCase {
    private let now = Day.date("2026-06-15")!
    private let a = Person("Jordan Dale")
    private let b = Person("Emery Dale",relationship:"Child")

    private actor Writer {
        private(set) var calls = [UUID]()
        var gate:CheckedContinuation<Void,Never>?
        func write(_ input:OverviewSummary, suspend:Bool = false, failing:Bool = false) async throws -> OverviewSummary.Result {
            calls.append(input.owner)
            if suspend { await withCheckedContinuation { gate = $0 } }
            if failing { throw WriterIssue("The on-device model is still getting ready.") }
            return input.compose([.init(number:1,detailed:true)],narrative:nil)
        }
        func release() { gate?.resume(); gate = nil }
    }

    private func supplied(_ person:Person) -> Library {
        let rows = [Record(.visit,person.firstName + " visit",person:person.id,date:now,detail:"Test Clinic"),
                    Record(.reminder,"File form",person:person.id,date:now.addingTimeInterval(172800))]
        return Library(people:[a,b],records:rows)
    }
    private func input(_ person:Person, edited:Bool = false, offset:Int = 0) -> OverviewSummary {
        var library = supplied(person)
        if edited { library.records[0].title = "Edited appointment" }
        let index = RecordsIndex(library,person:person)
        return OverviewSummary(index:index,digest:OverviewDigest(index:index,pins:index.pins),owner:person.id,now:now.addingTimeInterval(Double(offset)*86400))
    }
    private func settle(_ ready:() async -> Bool) async throws {
        for _ in 0..<200 {
            if await ready() { return }
            try await Task.sleep(for:.milliseconds(10))
        }
        XCTFail("Overview task did not settle.")
    }
    private func preferences() throws -> UserDefaults {
        let key = "Mendgrove-tests-" + UUID().uuidString
        let isolated = try XCTUnwrap(UserDefaults(suiteName:key))
        addTeardownBlock { isolated.removePersistentDomain(forName:key) }
        return isolated
    }

    func testAgendaMovesOnAtAppointmentTimeAndLeavesOverdueTasksVisible() throws {
        let start = try XCTUnwrap(Day.date("2025-10-16"))
        let late = Record(.reminder,"Return form",person:a.id,date:start.addingTimeInterval(-60))
        let visit = Record(.appointment,"First",person:a.id,date:start)
        let tomorrow = Record(.appointment,"Second",person:a.id,date:start.addingTimeInterval(86400))
        let list = [late,visit,tomorrow]
        let before = OverviewAgenda(list,now:start)
        XCTAssertEqual(before.firstTimed,visit.id)
        XCTAssertEqual(before.next.map(\.id),[visit.id,tomorrow.id])
        XCTAssertEqual(before.weekCount,2)
        let after = OverviewAgenda(list,now:start.addingTimeInterval(60))
        XCTAssertEqual(after.firstTimed,tomorrow.id)
        XCTAssertEqual(after.next.map(\.id),[tomorrow.id])
        XCTAssertEqual(after.weekCount,1)
        XCTAssertEqual(after.overdue,1)
    }

    func testSwitchDuringGenerationIgnoresALateFirstProfileAndStaleDisappear() async throws {
        let writer = Writer()
        let first = input(a), second = input(b)
        let view = UUID(), next = UUID()
        let desk = OverviewAssistant(preferences:nil,delay:.zero) { seed in
            try await writer.write(seed,suspend:seed.owner == first.owner)
        }
        desk.appear(first,view:view)
        try await settle { await writer.calls.count == 1 }
        XCTAssertEqual(desk.result(for:first),first.immediate)
        desk.appear(second,view:next)
        desk.leave(view)
        try await settle { desk.running == nil }
        XCTAssertTrue(desk.result(for:second).usedAI)
        await writer.release()
        try await Task.sleep(for:.milliseconds(60))
        XCTAssertEqual(desk.result(for:first),first.immediate)
        XCTAssertTrue(desk.result(for:second).usedAI)
        XCTAssertNil(desk.message(for:second))
        XCTAssertFalse(desk.result(for:second).text.contains("Jordan"))
    }

    func testCacheIsPerProfileAndMustMatchTheDayAndSavedInput() async throws {
        let writer = Writer()
        let desk = OverviewAssistant(preferences:nil,delay:.zero) { try await writer.write($0) }
        let first = input(a), second = input(b)
        var library = supplied(a)
        func current(_ day:Date) -> OverviewSummary {
            let index = RecordsIndex(library,person:a)
            return OverviewSummary(index:index,digest:OverviewDigest(index:index,pins:index.pins),owner:a.id,now:day)
        }
        let fresh = current(now)
        let view = UUID()
        for seed in [first,second,first,second] {
            desk.appear(seed,view:view)
            try await settle { desk.running == nil }
            XCTAssertTrue(desk.result(for:seed).usedAI)
            desk.leave(view)
        }
        let calls = await writer.calls
        XCTAssertEqual(calls,[a.id,b.id])
        desk.appear(fresh,view:view)
        try await settle { desk.running == nil }
        XCTAssertFalse(desk.result(for:first).usedAI)
        XCTAssertTrue(desk.result(for:current(now)).usedAI)
        XCTAssertFalse(desk.result(for:current(now.addingTimeInterval(86400))).usedAI)
        library.records[0].title = "New title on the same visit"
        let edited = current(now)
        XCTAssertFalse(desk.result(for:edited).usedAI)
        desk.appear(edited,view:view)
        try await settle { desk.running == nil }
        XCTAssertTrue(desk.result(for:edited).usedAI)
        XCTAssertFalse(desk.result(for:fresh).usedAI)
        desk.clear()
        XCTAssertFalse(desk.result(for:edited).usedAI)
        XCTAssertFalse(desk.result(for:second).usedAI)
    }

    func testOptOutPersistsAndAllowsOneManualRequest() async throws {
        let prefs = try preferences()
        prefs.set(true,forKey:"askMatchesOnly")
        let writer = Writer()
        let desk = OverviewAssistant(preferences:prefs,delay:.zero) { try await writer.write($0) }
        XCTAssertFalse(desk.automatic)
        let seed = input(a), view = UUID()
        desk.appear(seed,view:view)
        XCTAssertNil(desk.running)
        desk.refresh(input(b))
        XCTAssertNil(desk.running)
        desk.refresh(seed)
        try await settle { desk.running == nil }
        XCTAssertTrue(desk.result(for:seed).usedAI)
        XCTAssertFalse(desk.automatic)
        desk.setAutomatic(true)
        XCTAssertTrue(OverviewAssistant(preferences:prefs).automatic)
        desk.setAutomatic(false)
        XCTAssertFalse(desk.result(for:seed).usedAI)
        prefs.set(false,forKey:"askMatchesOnly")
        XCTAssertFalse(OverviewAssistant(preferences:prefs).automatic)
        let calls = await writer.calls
        XCTAssertEqual(calls,[a.id])
    }

    func testCancellationAndFailedRefreshPreserveReadableContent() async throws {
        let writer = Writer()
        let desk = OverviewAssistant(preferences:nil,delay:.seconds(15)) { input in
            let retry = await writer.calls.count > 0
            return try await writer.write(input,failing:retry)
        }
        let seed = input(a)
        desk.appear(seed,view:UUID())
        XCTAssertNotNil(desk.running)
        desk.stop()
        XCTAssertEqual(desk.result(for:seed),seed.immediate)
        desk.refresh(seed)
        try await settle { desk.running == nil }
        XCTAssertTrue(desk.result(for:seed).usedAI)
        desk.refresh(seed)
        try await settle { desk.running == nil }
        XCTAssertTrue(desk.result(for:seed).usedAI)
        XCTAssertTrue(desk.message(for:seed)?.contains("getting ready") == true)
        XCTAssertNil(desk.message(for:input(b)))
        desk.clear()
        XCTAssertNil(desk.message(for:seed))
        XCTAssertNil(desk.running)
    }

    func testUnavailableModelAndUntrustedSourcesFallBackToSavedFacts() async throws {
        let seed = input(a), other = input(b)
        let desk = OverviewAssistant(preferences:nil,delay:.zero) { _ in
            other.compose([.init(number:1,detailed:true)],narrative:nil)
        }
        desk.appear(seed,view:UUID())
        try await settle { desk.running == nil }
        XCTAssertEqual(desk.result(for:seed),seed.immediate)
        XCTAssertNotNil(desk.message(for:seed))
        let offline = OverviewAssistant(preferences:nil,delay:.zero) { _ in throw WriterIssue("Unavailable") }
        offline.appear(seed,view:UUID())
        try await settle { offline.running == nil }
        XCTAssertEqual(offline.result(for:seed),seed.immediate)
        XCTAssertEqual(offline.message(for:seed),"Unavailable")
    }

    func testSummaryLinksOpenTheMatchingReportChartAndRecordForTheSelectedPersonOnly() async throws {
        let session = Session(preferences:nil)
        var lab = Record(.measurement,"Example",person:a.id,date:now,reading:Reading(4,"U/L",high:3))
        lab.lab = LabInfo("Fictional panel")
        let visit = Record(.visit,"Visit",person:a.id,date:now)
        let prior = Record(.measurement,"Steps",person:a.id,date:now.addingTimeInterval(-86400),reading:Reading(1300,"steps"))
        let current = Record(.measurement,"Steps",person:a.id,date:now,reading:Reading(1400,"steps"))
        let library = Library(people:[a,b],records:[lab,prior,current,visit])
        session.state = LoadedLibrary(library:library,selectedID:a.id)
        let index = session.index
        let seed = OverviewSummary(index:index,digest:OverviewDigest(index:index,pins:[]),owner:a.id,now:now)
        let report = try XCTUnwrap(seed.sources.first { $0.destination == .report })
        let series = try XCTUnwrap(seed.sources.first { $0.destination == .series })
        let entry = try XCTUnwrap(seed.sources.first { $0.destination == .record })
        session.openSummarySource(report,record:lab)
        XCTAssertEqual(session.selectedPage,.labs)
        XCTAssertEqual(session.firstReport,lab.id)
        session.openSummarySource(series,record:current)
        XCTAssertEqual(session.selectedPage,.trends)
        XCTAssertEqual(session.focusMetric,current.metric)
        session.openSummarySource(entry,record:visit)
        XCTAssertTrue(session.showSheet)
        session.dismiss()
        var changed = visit
        changed.title = "Changed visit"
        session.openSummarySource(entry,record:changed)
        XCTAssertFalse(session.showSheet)
        session.state = LoadedLibrary(library:library,selectedID:b.id)
        session.navigate(.home)
        session.openSummarySource(report,record:lab)
        session.openSummarySource(series,record:current)
        session.openSummarySource(entry,record:visit)
        XCTAssertFalse(session.showSheet)
        XCTAssertEqual(session.person.id,b.id)
        XCTAssertEqual(session.selectedPage,.home)
    }

    func testTypographyProtectsDatesAndQuantitiesWithoutEditingSurroundingWords() async {
        let input = "On Jun 15, 2026 the value was 100 mg/dL (≤ 100 mg/dL). It was 120 mm Hg at 9:30 AM."
        let display = SummaryTypography.grouped(input)
        for phrase in ["Jun 15, 2026","100 mg/dL","≤ 100 mg/dL","120 mm Hg","9:30 AM"] {
            XCTAssertTrue(display.contains(phrase.replacingOccurrences(of:" ",with:"\u{00a0}")))
        }
        XCTAssertEqual(display.replacingOccurrences(of:"\u{00a0}",with:" "),input)
        XCTAssertTrue(display.contains("was 100"))
    }

    func testProjectAndThirdPartyNoticesStaySeparate() async throws {
        let root = URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let license = try String(contentsOf:root.appendingPathComponent("LICENSE"),encoding:.utf8)
        XCTAssertTrue(license.hasPrefix("MIT License\n\nCopyright (c) 2026 Mendgrove contributors"))
        XCTAssertTrue(license.contains("THE SOFTWARE IS PROVIDED \"AS IS\""))
        let items = CreditsPanel.Notice.allCases
        XCTAssertEqual(Set(items.map(\.path)).count,4)
        XCTAssertEqual(CreditsPanel.Notice.project.path,"LICENSE")
        #if DEBUG
        XCTAssertEqual(CreditsPanel.Notice.project.text,license)
        #endif
        for item in items where item != .project {
            XCTAssertTrue(item.path.hasPrefix("JPEG/"))
            let file = root.appendingPathComponent("Design").appendingPathComponent(item.path)
            XCTAssertTrue(FileManager.default.fileExists(atPath:file.path))
        }
    }
}
