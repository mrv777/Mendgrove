import Foundation
import MendgroveCore
import XCTest
import zlib

/// All XML, binary members and ZIP headers in these tests are synthetic.
final class StructuredZIPTests: XCTestCase {
    private static let xml = Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE HealthData [<!ELEMENT HealthData (Me,Record*)>]>
        <HealthData locale="en_US"><Me/>
        <Record type="HKQuantityTypeIdentifierBodyMass" sourceName="Test scale" unit="kg"
                value="65.5" startDate="2024-12-03 09:30:00 -0500"/>
        </HealthData>
        """.utf8)

    private struct Entry {
        var name = "apple_health_export/export.xml"
        var data = StructuredZIPTests.xml
        var method = 8
        var descriptor = 0
        var flags = 0x800
        var attributes = 0o100600 << 16
        var extra = Data()
        var brokenCRC = false
        var wrongSize = 0
        var trailingBytes = Data()
        var truncateDeflate = false
    }

    /// compress2 returns a zlib wrapper around the raw DEFLATE block used in ZIP.
    private func deflate(_ source: Data) throws -> Data {
        var length = compressBound(uLong(source.count))
        var compressed = Data(count: Int(length))
        let code = compressed.withUnsafeMutableBytes { output in
            source.withUnsafeBytes { input in
                compress2(output.bindMemory(to: UInt8.self).baseAddress, &length,
                          input.bindMemory(to: UInt8.self).baseAddress, uLong(input.count), Z_DEFAULT_COMPRESSION)
            }
        }
        guard code == Z_OK, length >= 6 else { throw CocoaError(.fileWriteUnknown) }
        return compressed.subdata(in: 2..<(Int(length) - 4))
    }

    private func archive(_ entries: [Entry], comment: String = "") throws -> Data {
        func word(_ value: Int) -> Data { Data([UInt8(truncatingIfNeeded: value), UInt8(truncatingIfNeeded: value >> 8)]) }
        func long(_ value: Int) -> Data { word(value) + word(value >> 16) }
        var zip = Data(), index = Data()
        for member in entries {
            let offset = zip.count, name = Data(member.name.utf8)
            var bytes = member.method == 8 ? try deflate(member.data) : member.data
            if member.truncateDeflate { bytes.removeLast() }
            bytes += member.trailingBytes
            let crc = member.data.withUnsafeBytes { Int(crc32(0, $0.bindMemory(to: UInt8.self).baseAddress, uInt($0.count))) }
            let flags = member.flags | (member.descriptor == 0 ? 0 : 8)
            let properties = word(20) + word(flags) + word(member.method) + long(0)
            let lengths = long(crc ^ (member.brokenCRC ? 1 : 0)) + long(bytes.count) + long(member.data.count + member.wrongSize)
            let pathLengths = word(name.count) + word(member.extra.count)
            zip += long(0x04034b50) + properties + (member.descriptor == 0 ? lengths : Data(count: 12))
            zip += pathLengths + name + member.extra + bytes
            if member.descriptor == 16 { zip += long(0x08074b50) }
            if member.descriptor != 0 { zip += lengths }
            index += long(0x02014b50) + word(0x0314) + properties + lengths + pathLengths
            index += Data(count: 6) + long(member.attributes) + long(offset) + name + member.extra
        }
        let start = zip.count
        zip += index + long(0x06054b50) + long(0) + word(entries.count) + word(entries.count)
        zip += long(index.count) + long(start) + word(comment.utf8.count) + Data(comment.utf8)
        return zip
    }

    private func fixture(_ data: Data, ext: String = "ZIP") throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + ext)
        try data.write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func parse(_ data: Data) throws -> StructuredResult {
        try StructuredImport.parse(url: fixture(data))
    }

    private static let takeout = "Takeout/Fitbit/Global Export Data/"
    private static let steps = Data(#"[{"dateTime":"03/02/26 00:01:00","value":"7"},{"dateTime":"03/01/26 23:59:00","value":"12"}]"#.utf8)

    func testFitbitZIPMergesAcrossFilesUsingTimestampsAndIgnoresUnrelatedAccountData() throws {
        let root = Self.takeout
        let folder = Entry(name: "Takeout/", data: Data(), method: 0, attributes: 0o040700 << 16)
        let day = Entry(name: root + "steps-2026-03-01.json", data: Self.steps, descriptor: 12)
        let next = Entry(name: root + "steps-2026-03-02.json", data: Data(#"""
            [{"dateTime":"03/02/26 00:01:00","value":7},{"dateTime":"03/02/26 00:00:00","value":"13"},
             {"dateTime":"03/03/26 01:02:00","value":0}]
            """#.utf8), method: 0)
        let duplicate = Entry(name: root + "steps-2026-03-05.json", data: Self.steps)
        let bpm = Entry(name: root + "heart_rate-2026-03-02.json", data: Data(#"""
            [{"dateTime":"03/02/26 00:00:20","value":{"confidence":3,"bpm":70}},
             {"dateTime":"03/02/26 00:00:30","value":{"confidence":1,"bpm":100}}]
            """#.utf8), descriptor: 16)
        let prior = Entry(name: root + "heart_rate-2026-03-01.json", data: Data(#"""
            [{"dateTime":"03/02/26 00:00:10","value":{"confidence":2,"bpm":80}},
             {"dateTime":"03/02/26 00:00:20","value":{"confidence":2,"bpm":70}}]
            """#.utf8))
        // Corrupt *unselected* payloads make accidental content processing visible.
        let ignored = ["Takeout/Drive/Fitbit/Global Export Data/steps-2026-03-01.json",
                       "Takeout/Mail/private.mbox", "Takeout/Fitbit/Profile/profile.json",
                       root + "calories-2026-03-01.json", root + "steps-2026-03-01 (1).json",
                       root + "subfolder/steps-2026-03-01.json", root + "original.zip"]
            .map { Entry(name: $0, data: Data([0]), brokenCRC: true) }
        let entries = [folder, next, bpm, day, prior, duplicate] + ignored
        let result = try parse(archive(entries))
        let reversed = try parse(archive(Array(entries.reversed())))
        XCTAssertEqual(result.items.map(\.notes), reversed.items.map(\.notes))
        XCTAssertEqual(result.items.map(\.value), reversed.items.map(\.value))
        XCTAssertEqual(result.items.map(\.title), ["Steps", "Heart rate · daily mean", "Steps", "Steps"])
        XCTAssertEqual(result.items.map(\.value), [12, 75, 20, 0])
        XCTAssertEqual(result.items.map(\.date), ["2026-03-01","2026-03-02","2026-03-02","2026-03-03"].map(Day.date))
        XCTAssertTrue(result.items.allSatisfy { $0.source == "Fitbit" && $0.patient.isEmpty && !$0.notes.contains(".json") })
        XCTAssertTrue(result.warnings.contains { $0.contains("identical Fitbit timestamps (2)") })
        XCTAssertTrue(result.warnings.contains { $0.contains("identical copies of Fitbit files (1)") })
        XCTAssertFalse(result.warnings.joined().contains("private.mbox"))
    }

    func testFitbitZIPReviewRequiresIdentityBlocksOriginalAndMatchesDirectSubset() throws {
        let root = "Synthetic/Takeout/Google Health/Physical Activity/"
        let file = try fixture(archive([
            Entry(name: root + "steps-2026-03-01.json", data: Self.steps),
            Entry(name: root + "steps-2026-03-02.json", data: Data(#"[{"dateTime":"03/02/26 01:01:00","value":"12"}]"#.utf8))
        ]))
        let person = Person("Sample"), library = Library(people: [person])
        let plan = try StructuredReviewPlan(.file(file), destination: person, library: library)
        XCTAssertEqual(plan.format, "Fitbit")
        XCTAssertTrue(plan.isArchive)
        XCTAssertEqual(plan.groups.count, 1)
        XCTAssertFalse(plan.original.canInclude)
        guard case .unavailable(let reason) = plan.original else { return XCTFail("Offered the account ZIP") }
        XCTAssertTrue(reason.contains("Takeout"))
        let batch = try plan.batch(for: 0)
        XCTAssertTrue(batch.needsIdentityCheck)
        func save(confirm: Bool, attach: Bool) throws -> StructuredReviewPlan.Prepared {
            try plan.prepare(batch, selected: batch.eligible, identityConfirmed: confirm, markActive: false,
                             linkOriginal: attach, in: library)
        }
        XCTAssertThrowsError(try save(confirm: false, attach: false))
        XCTAssertThrowsError(try save(confirm: true, attach: true))
        let saved = try save(confirm: true, attach: false)
        XCTAssertTrue(saved.originals.isEmpty)
        XCTAssertEqual(saved.library.records.count, 2)
        XCTAssertTrue(saved.library.records.allSatisfy { $0.document == nil && $0.sourceID == nil && $0.personID == person.id })
        XCTAssertNoThrow(try saved.library.validate())
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let single = dir.appendingPathComponent("steps-2026-03-01.json")
        try Self.steps.write(to: single)
        let direct = try StructuredReviewPlan(.file(single), destination: person, library: saved.library)
        XCTAssertTrue(direct.original.canInclude)
        let repeated = try direct.batch(for: 0)
        XCTAssertEqual(repeated.duplicates[0], .saved)
        XCTAssertNotNil(repeated.overlaps[1])
        XCTAssertTrue(StructuredReviewPlan.Selection(repeated).included.isEmpty)
    }

    func testFitbitZIPCombinesSleepOnlyOnceAndSkipsConflictingMeasurements() throws {
        let root = "Fitbit/"
        let log = #"{"dateOfSleep":"2026-11-01","logId":175,"minutesAsleep":420,"startTime":"2026-11-01T00:00:00-04:00","endTime":"2026-11-01T06:00:00-05:00"}"#
        let nap = #"{"dateOfSleep":"2026-11-01","logId":176,"minutesAsleep":30,"startTime":"2026-11-01T13:00:00-05:00","endTime":"2026-11-01T13:30:00-05:00"}"#
        let conflict = #"{"dateOfSleep":"2026-11-02","logId":177,"minutesAsleep":430}"#
        let changed = conflict.replacingOccurrences(of: "430", with: "431")
        let entries = [
            Entry(name: root + "Sleep/sleep-2026-10-01.json", data: Data("[\(log),\(conflict)]".utf8)),
            Entry(name: root + "Sleep/sleep-2026-11-01.json", data: Data("[\(nap),\(log),\(changed)]".utf8)),
            Entry(name: root + "Physical Activity/steps-2026-10-31.json", data: Data(#"[{"dateTime":"11/01/26 01:30:00","value":"42"}]"#.utf8)),
            Entry(name: root + "Physical Activity/steps-2026-11-01.json", data: Data(#"[{"dateTime":"11/01/2026 01:30:00","value":41},{"dateTime":"11/02/26 01:30:00","value":2}]"#.utf8)),
            Entry(name: root + "Heart Rate/heart_rate-2026-11-01.json", data: Data(#"[{"dateTime":"11/01/26 01:30:05","value":{"bpm":70,"confidence":3}}]"#.utf8))
        ]
        let result = try parse(archive(entries))
        XCTAssertEqual(result.items.map(\.title), ["Heart rate · daily mean", "Steps", "Sleep"])
        XCTAssertEqual(result.items.map(\.value), [70, 2, 7.5])
        XCTAssertTrue(result.warnings.contains { $0.contains("conflicting values") })
        XCTAssertTrue(result.warnings.contains { $0.contains("conflicting, overlapping") })
        XCTAssertTrue(result.warnings.contains { $0.contains("repeated Fitbit sleep logs") })
        XCTAssertEqual(result.items.map(\.value), try parse(archive(Array(entries.reversed()))).items.map(\.value))
    }

    func testTakeoutRejectsMixedAccountsMixedFormatsAndUnsafeFallbacks() throws {
        let path = Self.takeout + "steps-2026-03-01.json"
        let first = Entry(name: path, data: Self.steps)
        let alternatives = [
            Entry(), Entry(name: "Session.fit"), Entry(name: "Activity.tcx"),
            Entry(name: "DI_CONNECT/DI-Connect-Aggregator/UDSFile_2026.json"),
            Entry(name: "Other/" + path, data: Self.steps), Entry(name: "Takeout/Google Health/Profile/profile.json"),
            Entry(name: "Other/Fitbit/Global Export Data/steps-2026-03-01.json", data: Self.steps),
            Entry(name: "Fitbit/Global Export Data/steps-2026-03-01.json", data: Self.steps),
            Entry(name: Self.takeout + "STEPS-2026-03-01.JSON", data: Self.steps),
            Entry(name: Self.takeout + "steps-2026-03-02.json", data: Self.steps, brokenCRC: true),
            Entry(name: Self.takeout + "steps-2026-03-02.json", data: Data(Self.steps.dropLast())),
            Entry(name: Self.takeout + "steps-2026-03-02.json", data: Self.steps, wrongSize: 32 << 20),
            Entry(name: Self.takeout + "steps-2026-03-02.json", data: Data(#"[{"calendarDate":"2026-03-02","totalSteps":11}]"#.utf8)),
            Entry(name: Self.takeout + "steps-2026-03-02.json", data: Data(#"[{"unrecognized":12}]"#.utf8)),
            Entry(name: Self.takeout + "sleep-2026-03-02.json", data: Data(#"[{"dateOfSleep":"2026-03-02","minutesAsleep":400,"user_id":52}]"#.utf8))
        ]
        for candidate in alternatives {
            XCTAssertThrowsError(try parse(archive([first, candidate])), candidate.name) {
                XCTAssertFalse(($0 as? StructuredArchiveIssue)?.canOfferOriginal == true, candidate.name)
            }
        }
        for path in ["Takeout/Drive/" + path, "Takeout/Mail/Inbox.mbox", "Takeout/Fitbit/Profile/profile.json",
                     "Fitbit/Profile/profile.json", "Other/Google Health/Physical Activity_GoogleData/steps_2026-03-01.csv",
                     "Takeout/Drive/Fitbit/Global Export Data/steps-2026-03-01.json"] {
            XCTAssertThrowsError(try parse(archive([Entry(name: path, data: Self.steps)]))) {
                XCTAssertFalse(($0 as? StructuredArchiveIssue)?.canOfferOriginal == true)
            }
        }
        XCTAssertThrowsError(try parse(archive([Entry(name: "report.pdf")]))) {
            XCTAssertEqual(($0 as? StructuredArchiveIssue)?.canOfferOriginal, true)
        }
    }

    func testGoogleHealthZIPCombinesOnlyMatchingUTCStreamsAndUsesRecordedWakeOffset() throws {
        let root = "Takeout/Google Health/", activity = root + "Physical Activity_GoogleData/"
        let health = root + "Health Fitness Data_GoogleData/"
        let one = Data("timestamp,steps\n2026-03-01T23:59:00Z,2\n2026-03-02T00:01:00Z,3\n".utf8)
        let two = Data("timestamp,steps\n2026-03-02T00:00:00Z,5\n2026-03-02T00:01:00Z,3\n".utf8)
        let heart = Data("timestamp,beats per minute\n2026-03-02T00:00:01Z,70\n2026-03-02T00:00:06Z,88\n".utf8)
        let sleep = Data("""
            sleep_id,sleep_start,sleep_end,minutes_asleep,end_utc_offset
            synthetic-123,2026-03-01 20:00:00+0000,2026-03-02 02:00:00+0000,350,-05:00
            """.utf8)
        let zip = try fixture(archive([
            Entry(name: activity + "Steps/steps_2026-03-02.csv", data: two, descriptor: 16),
            Entry(name: activity + "steps_2026-03-01.csv", data: one),
            Entry(name: activity + "heart_rate_2026-03-02.csv", data: heart),
            Entry(name: health + "UserSleeps_2026-03-01.csv", data: sleep, method: 0),
            Entry(name: root + "Global Export Data/steps-2026-03-01.json", data: Self.steps),
            Entry(name: activity + "gps_location_2026-03-02.csv", data: Data([1]), brokenCRC: true),
            Entry(name: health + "steps_2026-03-01.csv", data: Data([1]), brokenCRC: true)
        ]))
        let person = Person("Sample"), library = Library(people: [person])
        let plan = try StructuredReviewPlan(.file(zip), destination: person, library: library)
        XCTAssertEqual(plan.format, "Fitbit")
        XCTAssertFalse(plan.original.canInclude)
        XCTAssertEqual(plan.items.map(\.value), [2, 79, 8, Double(350) / 60])
        XCTAssertEqual(plan.items.last?.date, Day.date("2026-03-01"))
        XCTAssertTrue(plan.warnings.contains { $0.contains("older Fitbit JSON") })
        XCTAssertTrue(plan.warnings.contains { $0.contains("lack a confidence column") })
        XCTAssertTrue(plan.items.allSatisfy { !$0.notes.contains("synthetic-123") && !$0.notes.contains(".csv") })
        let batch = try plan.batch(for: 0)
        let saved = try plan.prepare(batch, selected: batch.eligible, identityConfirmed: true, markActive: false,
                                     linkOriginal: false, in: library).library
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let direct = dir.appendingPathComponent("heart_rate_2026-03-02.csv")
        try heart.write(to: direct)
        let repeatFile = try StructuredReviewPlan(.file(direct), destination: person, library: saved)
        XCTAssertEqual(repeatFile.format, "Fitbit")
        XCTAssertEqual(try repeatFile.batch(for: 0).duplicates[0], .saved)
        try Data("date,title,value,unit\n2026-03-02,Height,153,cm".utf8).write(to: direct)
        let standard = try StructuredReviewPlan(.file(direct), destination: person, library: saved)
        XCTAssertEqual(standard.format, "CSV")
        XCTAssertEqual(standard.items.first?.title, "Height")
        let bad = Entry(name: activity + "steps_2026-04-01.csv", data: Data("timestamp,calories\nbad,1".utf8))
        XCTAssertThrowsError(try parse(archive([Entry(name: activity + "steps_2026-03-01.csv", data: one), bad]))) {
            XCTAssertFalse(($0 as? StructuredArchiveIssue)?.canOfferOriginal == true)
        }
    }

    func testReadsOnlyExportAndAcceptsBothDescriptorStyles() throws {
        let folder = Entry(name: "apple_health_export/", data: Data(), method: 0, attributes: 0o040700 << 16)
        let route = Entry(name: "apple_health_export/workout-routes/route.gpx", data: Data("synthetic".utf8))
        let cda = Entry(name: "apple_health_export/export_cda.xml", data: Data("<not-parsed>".utf8))
        for descriptor in [0, 12, 16] {
            let export = Entry(descriptor: descriptor, extra: Data([0x55, 0x54, 1, 0, 0]))
            let zip = try archive([folder, cda, export, route], comment: "Synthetic archive PK\u{5}\u{6}")
            let result = try parse(zip)
            XCTAssertEqual(result.items.map(\.title), ["Weight"])
            XCTAssertEqual(result.items.first?.value, 65.5)
            XCTAssertEqual(result.items.first?.source, "Test scale")
            XCTAssertEqual(result.items.first?.patient, "")
        }
        let stored = Entry(name: "export.xml", method: 0, attributes: 0)
        XCTAssertEqual(try parse(archive([stored])).items.first?.value, 65.5)
    }

    func testCrossesInputAndOutputBoundariesAndVerifiesLastByte() throws {
        var xml = "<HealthData><Me/>"
        for i in 1...25_000 {
            xml += #"<Record type="HKQuantityTypeIdentifierStepCount" sourceName="Phone" unit="count" value="1" startDate="2024-12-03 09:30:00 -0500" id="\#(i * 314159)"/>"#
        }
        xml += "</HealthData>"
        let entry = Entry(data: Data(xml.utf8), descriptor: 16)
        let zip = try archive([entry])
        XCTAssertGreaterThan(zip.count, 64 * 1024)
        XCTAssertEqual(try parse(zip).items.first?.value, 25_000)
        var tampered = entry
        tampered.brokenCRC = true
        XCTAssertThrowsError(try parse(archive([tampered])))
        tampered = entry
        tampered.truncateDeflate = true
        XCTAssertThrowsError(try parse(archive([tampered])))
    }

    func testRejectsAmbiguousUnsafeAndUnsupportedMembers() throws {
        let export = Entry()
        let cases: [[Entry]] = [
            [Entry(name: "unrelated.xml")], [export, export], [export, Entry(name: "export.xml")],
            [export, Entry(name: "EXPORT.XML")], [export, Entry(name: "another/export.xml")],
            [export, Entry(name: "../ignored.txt")], [export, Entry(name: "/absolute.txt")],
            [Entry(name: "apple_health_export\\export.xml")], [Entry(name: "export.xml\0.tmp")],
            [Entry(flags: 1)], [Entry(method: 9)], [Entry(method: 0, flags: 2)], [Entry(attributes: 0o120777 << 16)],
            [Entry(attributes: 0x10)], [Entry(attributes: 8)], [Entry(extra: Data([1, 0, 0, 0]))],
            [Entry(extra: Data([0x75, 0x70, 0, 0]))], [Entry(extra: Data([1]))]
        ]
        for entries in cases {
            let zip = try archive(entries)
            XCTAssertThrowsError(try parse(zip))
        }
    }

    func testRejectsIntegrityFailuresAndUnreasonableExpansion() throws {
        let oversized = Data(("<HealthData>" + String(repeating: " ", count: 2 << 20) + "</HealthData>").utf8)
        for entry in [Entry(brokenCRC: true), Entry(method: 0, brokenCRC: true),
                      Entry(wrongSize: -1), Entry(wrongSize: 1), Entry(trailingBytes: Data([1])),
                      Entry(truncateDeflate: true), Entry(data: oversized)] {
            let zip = try archive([entry])
            XCTAssertThrowsError(try parse(zip))
        }
        let zip = try archive([Entry(name: "export.xml", descriptor: 16)])
        let end = zip.count - 22
        let central = end - 46 - "export.xml".utf8.count
        for index in [0, 4, 6, 8, 14, 18, 22, 26, 28, 30, central - 16, central - 1, central, central + 42,
                      end, end + 4, end + 8, end + 12, end + 16, end + 20] {
            var bad = zip
            bad[index] ^= 0x40
            XCTAssertThrowsError(try parse(bad), "Corrupted byte \(index)")
        }
        XCTAssertThrowsError(try parse(Data(zip.dropLast())))
        XCTAssertThrowsError(try parse(zip + Data([0])))
    }

    func testZIPKeepsXMLGuardsAndRejectsUnrelatedRoot() throws {
        for text in ["<ClinicalDocument/>", "<HealthData><Me/><Me/></HealthData>",
                     "<!DOCTYPE HealthData [<!ENTITY a SYSTEM \"https://invalid.example/\">]><HealthData>&a;</HealthData>",
                     "<HealthData><Me/>", String(repeating: " ", count: 131_072) + "<HealthData/>"] {
            let zip = try archive([Entry(data: Data(text.utf8))])
            XCTAssertThrowsError(try parse(zip))
        }
    }

    func testUnambiguousWearableContentsAndNoAutomaticNestedArchives() throws {
        let fit = Entry(name: "Wellness/Day1.FIT")
        let tcx = Entry(name: "Activities/Run.TCX")
        let daily = Entry(name: "DI_CONNECT/DI-Connect-Aggregator/UDSFile_2025.json")
        let sleep = Entry(name: "DI_CONNECT/DI-Connect-Wellness/2025_sleepData.json")
        for entry in [fit, tcx, daily, sleep] {
            XCTAssertThrowsError(try parse(archive([Entry(), entry]))) {
                XCTAssertTrue($0.localizedDescription.contains("both Apple Health and smartwatch"))
            }
        }
        var another = daily
        another.name = "Other/" + daily.name
        XCTAssertThrowsError(try parse(archive([daily, another]))) {
            XCTAssertTrue($0.localizedDescription.contains("multiple Garmin account"))
        }
        var sameName = fit
        sameName.name = "wellness/day1.fit"
        XCTAssertThrowsError(try parse(archive([fit, sameName]))) {
            XCTAssertTrue($0.localizedDescription.contains("Duplicate smartwatch file paths"))
        }
        let ignored = [Entry(name: "accounts.json"), Entry(name: "DI_CONNECT/Other/UDSFile_2025.json"),
                       Entry(name: "DI_CONNECT/DI-Connect-Wellness/profile.json"),
                       Entry(name: "activity.zip", data: try archive([tcx])),
                       Entry(name: "__MACOSX/._export.fit"), Entry(name: ".hidden/Activity.tcx")]
        XCTAssertThrowsError(try parse(archive(ignored))) {
            XCTAssertTrue($0.localizedDescription.contains("choose that archive directly"))
        }
        // Unknown members stay closed. An entire Garmin account mixed with
        // Apple Health can't safely be offered as one linked original.
        XCTAssertEqual(try parse(archive([Entry()] + ignored.filter { !$0.name.hasPrefix("DI_CONNECT/") })).items.count, 1)
        XCTAssertThrowsError(try parse(archive([Entry()] + ignored))) {
            XCTAssertEqual(($0 as? StructuredArchiveIssue)?.canOfferOriginal,false)
        }
    }

    func testWearableArchiveMemberAndAggregateLimitsApplyBeforeDecoding() throws {
        let file = Entry(name: "large.fit", data: Data([8]), wrongSize: 64 << 20)
        XCTAssertThrowsError(try parse(archive([file]))) {
            XCTAssertTrue($0.localizedDescription.contains("64 MiB"))
        }
        let count = 10_001
        let many = (0..<count).map { Entry(name: "\($0).fit", data: Data([5]), method: 0) }
        XCTAssertThrowsError(try parse(archive(many))) {
            XCTAssertTrue($0.localizedDescription.contains("10,000"))
        }
        // Metadata advertises 9 × 64 MiB but payloads stay small. No member may
        // be decoded before all size declarations have been checked.
        var seed: UInt32 = 4073, bytes = Data()
        for _ in 0..<(300 << 10) {
            seed = 1_664_525 &* seed &+ 1_013_904_223
            bytes.append(UInt8(seed >> 24))
        }
        let large = (0..<9).map { Entry(name: "\($0).tcx", data: bytes, wrongSize: (64 << 20) - bytes.count) }
        XCTAssertThrowsError(try parse(archive(large))) {
            XCTAssertTrue($0.localizedDescription.contains("512 MiB"))
        }
        let sparse = try fixture(Data([1]), ext: "FIT")
        let fileHandle = try FileHandle(forWritingTo: sparse)
        try fileHandle.truncate(atOffset: (64 << 20) + 1)
        try fileHandle.close()
        XCTAssertThrowsError(try StructuredImport.parse(url: sparse)) {
            XCTAssertTrue($0.localizedDescription.contains("64 MiB"))
        }
    }

    func testWatchSummaryChangesOverlapByRecordedDateSourceUnitAndTitle() throws {
        let profile = Person("Sample")
        let empty = Library(people: [profile])
        func line(_ n: Int, source: String = "Watch A", date: String = "2025-06-08", detail: String = "") -> String {
            "\(date),Steps,\(n),count,\(source),\"Watch summary · Steps\nRecorded day 2025-06-08\(detail)\""
        }
        func review(_ rows: [String], in library: Library) throws -> StructuredReviewPlan {
            let csv = "date,title,value,unit,source,notes\n" + rows.joined(separator: "\n")
            return try StructuredReviewPlan(.csv(csv), destination: profile, library: library)
        }
        let original = try review([line(500)], in: empty)
        let saved = try original.prepare(original.batch(for: 0), selected: [0], identityConfirmed: true,
            markActive: false, linkOriginal: false, in: empty).library
        let updated = try review([line(500, date: "2025-06-09"), line(1200), line(500, source: "Watch B"),
                                  line(500, detail: "\n5 samples")], in: saved)
        let batch = try updated.batch(for: 0)
        XCTAssertEqual(batch.duplicates[0], .saved)
        XCTAssertEqual(Set(batch.overlaps.keys), [1, 3])
        XCTAssertEqual(StructuredReviewPlan.Selection(batch).included, [2])
        let changed = try review([line(500), line(1200), line(1200)], in: empty)
        let conflicts = try changed.batch(for: 0)
        XCTAssertEqual(Set(conflicts.overlaps.keys), [0, 1])
        XCTAssertEqual(conflicts.duplicates[2], .repeated)
        XCTAssertTrue(StructuredReviewPlan.Selection(conflicts).included.isEmpty)
        XCTAssertThrowsError(try changed.prepare(conflicts, selected: [0,1], identityConfirmed: true,
            markActive: false, linkOriginal: false, in: empty))
    }

    func testDirectFITAndArchivePreserveBinaryOriginalAndShareDuplicateChecks() throws {
        let workout = FITFixture.activity()
        let source = try fixture(workout, ext: "FiT")
        let person = Person("Sample"), library = Library(people: [person])
        let plan = try StructuredReviewPlan(.file(source), destination: person, library: library)
        XCTAssertEqual(plan.format, "FIT")
        XCTAssertFalse(plan.isArchive)
        XCTAssertTrue(plan.isWearable)
        let batch = try plan.batch(for: 0)
        XCTAssertTrue(batch.needsIdentityCheck)
        XCTAssertEqual(Set(plan.items.compactMap(\.value)), [30, 5, 130])
        let bare = try plan.prepare(batch, selected: batch.eligible, identityConfirmed: true, markActive: false,
                                    linkOriginal: false, in: library)
        XCTAssertTrue(bare.originals.isEmpty)
        XCTAssertFalse(bare.library.records.contains { ($0.notes ?? "").contains(source.lastPathComponent) })
        let saved = try plan.prepare(batch, selected: batch.eligible, identityConfirmed: true, markActive: false,
                                     linkOriginal: true, in: library)
        let doc = try XCTUnwrap(saved.library.records.compactMap(\.document).first)
        XCTAssertTrue(doc.pages.isEmpty)
        XCTAssertEqual(saved.originals[doc.id], workout)
        XCTAssertNoThrow(try saved.library.validate())
        let file = try fixture(archive([Entry(name: "Watch/Workout.FIT", data: workout, descriptor: 16),
                                        Entry(name: "Copies/Activity.fit", data: workout, method: 0)]))
        let again = try StructuredReviewPlan(.file(file), destination: person, library: saved.library)
        XCTAssertEqual(again.format, "FIT")
        XCTAssertTrue(again.isArchive)
        XCTAssertEqual(again.items.count, plan.items.count)
        XCTAssertTrue(again.warnings.contains { $0.contains("identical copies") })
        XCTAssertTrue(try again.batch(for: 0).eligible.isEmpty)
        let valid = Entry(name: "1.fit", data: workout)
        let damaged = Entry(name: "2.fit", data: workout, brokenCRC: true)
        XCTAssertThrowsError(try parse(archive([valid, damaged])))
        XCTAssertThrowsError(try parse(archive([valid, Entry(name: "2.fit", data: Data([0]))])))
        XCTAssertThrowsError(try parse(archive([valid, Entry(name: "2.tcx", data: workout)])))
    }

    func testZIPAggregatesMultipleFITMonitoringSegmentsAndFlagsPartialExport() throws {
        func monitoring(_ offset: Int, _ value: UInt8) -> Data {
            let time = FITFixture.bytes(FITFixture.start + offset, 4)
            var bytes = FITFixture.identity(15)
            bytes += FITFixture.definition(55, fields: [(253,4,0x86), (11,4,0x86), (27,1,2)])
            bytes += [0] + time + time + [value]
            return FITFixture.packet(bytes)
        }
        let a = monitoring(0, 80), b = monitoring(120, 100)
        let archiveURL = try fixture(archive([Entry(name: "Morning.fit", data: a, method: 0),
                                             Entry(name: "Wellness/Evening.FIT", data: b, descriptor: 12),
                                             Entry(name: "Third.fit", data: a)]))
        let person = Person("Sample"), library = Library(people: [person])
        let complete = try StructuredReviewPlan(.file(archiveURL), destination: person, library: library)
        XCTAssertEqual(complete.items.compactMap(\.value), [90])
        let saved = try complete.prepare(complete.batch(for: 0), selected: [0], identityConfirmed: true,
                                         markActive: false, linkOriginal: false, in: library)
        let partial = try StructuredReviewPlan(.file(fixture(a, ext: "fit")), destination: person, library: saved.library)
        let batch = try partial.batch(for: 0)
        XCTAssertEqual(batch.overlaps.count, 1)
        XCTAssertTrue(StructuredReviewPlan.Selection(batch).included.isEmpty)
    }

    func testSharedMonitorProfilesRequireSeparateReviewsAndKeepUnassignedPairsTogether() throws {
        typealias F = FITFixture
        var stream = F.identity(14)
        stream += F.definition(51,fields:[(253,4,0x86),(0,2,0x84),(1,2,0x84),(9,2,0x84)])
        for (i,index) in [905,107,65535,905].enumerated() {
            stream += [0] + F.bytes(F.start+i*60,4)
            stream += [UInt8(110+i),0,74,0] + F.bytes(index,2)
        }
        let zip = try fixture(archive([Entry(name:"measurements.fit", data:F.packet(stream))]))
        let person = Person("FIT profile 1"), library = Library(people:[person])
        let plan = try StructuredReviewPlan(.file(zip), destination:person, library:library)
        XCTAssertTrue(plan.isMixed)
        XCTAssertFalse(plan.original.canInclude)
        XCTAssertEqual(plan.groups.map(\.offsets),[[0,1,6,7],[2,3],[4,5]])
        let batch = try plan.batch(for:0)
        XCTAssertTrue(batch.needsIdentityCheck)
        XCTAssertThrowsError(try plan.prepare(batch,selected:batch.eligible,identityConfirmed:false,
                                              markActive:false,linkOriginal:false,in:library))
        let saved = try plan.prepare(batch,selected:batch.eligible,identityConfirmed:true,
                                     markActive:false,linkOriginal:false,in:library).library
        XCTAssertEqual(saved.records.count,4)
        XCTAssertTrue(saved.records.allSatisfy { !($0.notes ?? "").contains("905") })
    }

    func testGarminAccountZIPUsesDailyAndSleepJSONWithoutDoubleCountingActivities() throws {
        let daily = Data(#"[{"calendarDate":"2025-06-07","totalSteps":7214,"userProfileId":419225}]"#.utf8)
        let sleep = Data(#"[{"calendarDate":"2025-06-07","deepSleepSeconds":7200,"lightSleepSeconds":14400,"remSleepSeconds":3600,"userProfileId":419225}]"#.utf8)
        let root = "Account/DI_CONNECT/"
        let day = Entry(name: root + "DI-Connect-Aggregator/UDSFile_2025.json", data: daily, descriptor: 16)
        let night = Entry(name: root + "DI-Connect-Wellness/2025_sleepData.json", data: sleep, method: 0)
        let other = [Entry(name: root + "DI-Connect-Uploaded-Files/1.FIT", data: FITFixture.activity()),
                     Entry(name: root + "DI-Connect-Uploaded-Files/2.tcx", data: Data([0])),
                     Entry(name: root + "DI-Connect-Fitness-Uploaded-Files/play.zip", data: Data([0])),
                     Entry(name: root + "profile.json", data: Data([0]))]
        let file = try fixture(archive(other + [day, night]))
        let person = Person("Sample"), library = Library(people: [person])
        let plan = try StructuredReviewPlan(.file(file), destination: person, library: library)
        XCTAssertEqual(plan.format, "Garmin Connect")
        XCTAssertEqual(plan.items.first(where: { $0.title == "Steps" })?.value, 7214)
        XCTAssertEqual(plan.items.first(where: { $0.title == "Sleep" })?.value, 7)
        XCTAssertFalse(plan.items.contains(where: { $0.title.contains("Workout") }))
        XCTAssertTrue(plan.warnings.contains(where: { $0.contains("activities separately") }))
        XCTAssertTrue(plan.warnings.contains(where: { $0.contains("DI-Connect-Fitness-Uploaded-Files") }))
        XCTAssertTrue(plan.isAccountArchive)
        XCTAssertFalse(plan.original.canInclude)
        XCTAssertEqual(plan.groups.count, 1)
        XCTAssertFalse(plan.groups[0].patient.contains("419225"))
        let batch = try plan.batch(for: 0)
        XCTAssertTrue(batch.needsIdentityCheck)
        XCTAssertThrowsError(try plan.prepare(batch,selected:batch.eligible,identityConfirmed:true,
                                              markActive:false,linkOriginal:true,in:library))
        let saved = try plan.prepare(batch, selected: batch.eligible, identityConfirmed: true, markActive: false,
                                     linkOriginal: false, in: library).library
        let direct = try StructuredReviewPlan(.file(fixture(daily, ext: "json")), destination: person, library: saved)
        XCTAssertEqual(direct.format, "Garmin Connect")
        XCTAssertTrue(try direct.batch(for: 0).eligible.isEmpty)
        let otherID = Data(#"[{"calendarDate":"2025-06-08","totalSteps":500,"userProfileId":941137}]"#.utf8)
        let another = Entry(name: root + "DI-Connect-Aggregator/UDSFile_2026.json", data: otherID)
        let multiple = try StructuredReviewPlan(.file(fixture(archive([day, another]))), destination: person, library: library)
        XCTAssertEqual(multiple.groups.count, 2)
        XCTAssertTrue(multiple.isMixed)
        XCTAssertFalse(multiple.original.canInclude)
        var broken = night
        broken.brokenCRC = true
        XCTAssertThrowsError(try parse(archive([day, broken]))) {
            XCTAssertEqual(($0 as? StructuredArchiveIssue)?.canOfferOriginal,false)
        }
        XCTAssertThrowsError(try parse(archive([other[2]]))) {
            XCTAssertTrue($0.localizedDescription.contains("DI-Connect-Fitness-Uploaded-Files"))
            XCTAssertEqual(($0 as? StructuredArchiveIssue)?.canOfferOriginal,false)
        }
    }

    func testTCXAndMixedFITArchiveRetainNoLocationTextOrDuplicateEntries() throws {
        let time = "2025-06-01T14:37:35Z"
        let route = String(repeating: "<Trackpoint><Time>\(time)</Time><Position><LatitudeDegrees>12.34567</LatitudeDegrees></Position></Trackpoint>", count: 600)
        let tcx = Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <TrainingCenterDatabase xmlns="http://www.garmin.com/xmlschemas/TrainingCenterDatabase/v2">
          <Activities><Activity Sport="Biking"><Id>\(time)</Id><Lap StartTime="\(time)">
            <TotalTimeSeconds>900</TotalTimeSeconds><DistanceMeters>7000</DistanceMeters>
            <Calories>140</Calories><Track>\(route)</Track>
          </Lap><Creator><Name>Polar Sample Device</Name></Creator></Activity></Activities>
        </TrainingCenterDatabase>
        """.utf8)
        XCTAssertGreaterThan(tcx.count, 64 << 10)
        let person = Person("Sample"), library = Library(people: [person])
        let file = try fixture(tcx, ext: "tcx")
        let direct = try StructuredReviewPlan(.file(file), destination: person, library: library)
        XCTAssertEqual(direct.format, "TCX")
        XCTAssertEqual(Set(direct.items.compactMap(\.value)), [15, 7, 140])
        XCTAssertTrue(direct.items.allSatisfy { $0.source.contains("Polar") && !$0.notes.contains("12.34567") })
        let batch = try direct.batch(for: 0)
        let saved = try direct.prepare(batch, selected: batch.eligible, identityConfirmed: true, markActive: false,
                                       linkOriginal: true, in: library)
        let original = try XCTUnwrap(saved.library.records.compactMap(\.document).first)
        XCTAssertTrue(original.pages.isEmpty)
        XCTAssertEqual(saved.originals[original.id], tcx)
        let mixed = try fixture(archive([Entry(name: "Watch/Session.tcx", data: tcx, descriptor: 12),
                                         Entry(name: "Watch/Second.fit", data: FITFixture.activity())]))
        let again = try StructuredReviewPlan(.file(mixed), destination: person, library: saved.library)
        XCTAssertTrue(again.isArchive)
        XCTAssertEqual(again.format, "FIT + TCX")
        let repeated = try again.batch(for: 0)
        XCTAssertEqual(repeated.duplicates.count, 3)
        XCTAssertEqual(repeated.eligible.count, 3)
        let attack = Data("<!DOCTYPE root [<!ENTITY a SYSTEM 'https://invalid.example/'>]><TrainingCenterDatabase/>".utf8)
        XCTAssertThrowsError(try parse(archive([Entry(name: "unsafe.tcx", data: attack)])))
    }

    func testAppleWorkoutZIPAndPlainXMLUseSameSessionAndDuplicateKeys() throws {
        let xml = Data("""
        <HealthData><Me/>
          <Workout sourceName="Demo Watch" workoutActivityType="HKWorkoutActivityTypeRunning"
              startDate="2025-01-01 12:30:00 +0000" duration="25" durationUnit="min">
            <WorkoutStatistics type="HKQuantityTypeIdentifierDistanceWalkingRunning" sum="4.25" unit="km"/>
            <WorkoutRoute><FileReference path="file:///never-open-me.gpx"/></WorkoutRoute>
          </Workout>
          <Workout sourceName="Demo Watch" workoutActivityType="HKWorkoutActivityTypeWalking"
              startDate="2025-01-01 12:30:00 +0000" duration="10" durationUnit="min"/>
          <Record type="HKQuantityTypeIdentifierStepCount" sourceName="Demo Watch"
              startDate="2025-01-01 12:30:00 +0000" value="500" unit="count"/>
        </HealthData>
        """.utf8)
        let owner = Person("Sample"), library = Library(people: [owner])
        let zip = try fixture(archive([Entry(data: xml), Entry(name: "workout-routes/never-open-me.gpx", data: Data([8]))]))
        let plan = try StructuredReviewPlan(.file(zip), destination: owner, library: library)
        XCTAssertEqual(plan.format, "Apple Health")
        let group = try plan.batch(for: 0)
        let saved = try plan.prepare(group, selected: group.eligible, identityConfirmed: true, markActive: false,
                                     linkOriginal: false, in: library).library
        XCTAssertEqual(saved.records.count, 4)
        XCTAssertFalse(saved.records.contains { $0.notes?.contains("never-open-me") == true })
        let index = RecordsIndex(saved, person: owner)
        let report = try WatchReport(index: index, days: 7)
        XCTAssertEqual(report.workouts.count, 2)
        XCTAssertEqual(Set(report.workouts.map(\.sport)), ["Running", "Walking"])
        XCTAssertEqual(report.workouts.first { $0.sport == "Running" }?.rows.count, 2)
        XCTAssertEqual(report.workouts.first { $0.sport == "Walking" }?.rows.count, 1)
        XCTAssertEqual(report.metrics.count, 1)
        let plain = try StructuredReviewPlan(.file(fixture(xml, ext: "xml")), destination: owner, library: saved)
        XCTAssertEqual(plain.format, "Apple Health")
        XCTAssertEqual(try plain.batch(for: 0).duplicates.count, 4)
        let asXML = try StructuredReviewPlan(.file(fixture(xml, ext: "xml")), destination: owner, library: library)
        let linked = try asXML.prepare(asXML.batch(for: 0), selected: [0], identityConfirmed: true, markActive: false,
                                       linkOriginal: true, in: library)
        let original = try XCTUnwrap(linked.library.records.compactMap(\.document).first)
        XCTAssertTrue(original.pages.isEmpty)
        XCTAssertEqual(linked.originals[original.id], xml)
        let revised = String(decoding: xml, as: UTF8.self)
            .replacingOccurrences(of: "duration=\"25\"", with: "duration=\"28\"")
            .replacingOccurrences(of: "4.25\" unit=\"km", with: "2.6\" unit=\"mi")
        let revision = try StructuredReviewPlan(.file(fixture(Data(revised.utf8), ext: "xml")),
                                                destination: owner, library: saved)
        let updates = try revision.batch(for: 0)
        XCTAssertEqual(updates.duplicates.count, 2)
        XCTAssertEqual(updates.overlaps.count, 2)
        XCTAssertTrue(StructuredReviewPlan.Selection(updates).included.isEmpty)
        XCTAssertThrowsError(try revision.prepare(updates, selected: updates.eligible, identityConfirmed: true,
                                                  markActive: false, linkOriginal: false, in: saved))
    }

    func testReviewChecksPersonAndOptionallyLinksBinaryOriginal() throws {
        let person = Person("Sample"), zip = try archive([Entry()])
        let library = Library(people: [person]), file = try fixture(zip)
        let plan = try StructuredReviewPlan(.file(file), destination: person, library: library)
        XCTAssertEqual(plan.format, "Apple Health")
        XCTAssertTrue(plan.isArchive)
        let batch = try plan.batch(for: 0)
        XCTAssertTrue(batch.needsIdentityCheck)
        func save(confirm: Bool, attach: Bool) throws -> StructuredReviewPlan.Prepared {
            try plan.prepare(batch, selected: batch.eligible, identityConfirmed: confirm, markActive: false,
                             linkOriginal: attach, in: library)
        }
        XCTAssertThrowsError(try save(confirm: false, attach: true))
        let alone = try save(confirm: true, attach: false)
        XCTAssertTrue(alone.originals.isEmpty)
        XCTAssertNil(alone.library.records.last?.sourceID)
        let saved = try save(confirm: true, attach: true)
        let original = try XCTUnwrap(saved.library.records.first { $0.document != nil })
        let document = try XCTUnwrap(original.document)
        XCTAssertEqual(document.pageCount, 0)
        XCTAssertTrue(document.pages.isEmpty)
        XCTAssertEqual(saved.originals[document.id], zip)
        XCTAssertEqual(saved.library.records.last?.sourceID, original.id)
        XCTAssertNoThrow(try saved.library.validate())
        let plain = try fixture(Self.xml)
        let xml = plain.deletingPathExtension().appendingPathExtension("xml")
        try FileManager.default.moveItem(at: plain, to: xml)
        defer { try? FileManager.default.removeItem(at: xml) }
        let again = try StructuredReviewPlan(.file(xml), destination: person, library: saved.library)
        XCTAssertTrue(try again.batch(for: 0).eligible.isEmpty)
        try Data(repeating: 0, count: zip.count).write(to: file)
        XCTAssertThrowsError(try save(confirm: true, attach: true))
    }
}
