import Darwin
import Foundation
import XCTest
@testable import MendgroveCore

final class StudyArchiveTests: XCTestCase {
    private var root: URL!
    private let bytes = Data([0x44, 0x49, 0x43, 0x4d, 0x00, 0xff, 0x50, 0x4b, 5, 6, 0x80])

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("Synthetic-Study-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        if let root { try FileManager.default.removeItem(at: root) }
    }

    private func file(_ path: String, contents: Data? = nil) throws -> URL {
        let url = root.appendingPathComponent(path, isDirectory: false)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (contents ?? bytes).write(to: url, options: .withoutOverwriting)
        return url
    }

    private func word(_ data: Data, _ position: Int) -> Int {
        Int(UInt32(littleEndian: data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: position, as: UInt32.self) }))
    }

    func testRoundTripPreservesInputOrderUnicodeAndOnlyBasenames() throws {
        var image = Data(repeating: 0, count: 128)
        image.append(contentsOf: "DICM".utf8)
        image.append(Data(repeating: 0xc8, count: (2 << 20) + 11))
        let a = try file("Synthetic secret folder/Second image.DCM", contents: image)
        let b = try file("Series 2/手首 01.dic")
        let c = try file("Series 3/Café 7.dicom", contents: Data([0x11]))
        let urls = [a, b, c]
        let packed = try StudyArchive.pack(urls)
        XCTAssertEqual(packed, try StudyArchive.pack(urls))
        XCTAssertNil(packed.range(of: Data("Synthetic secret folder".utf8)))
        XCTAssertNil(packed.range(of: Data(root.path.utf8)))
        XCTAssertNotNil(packed.range(of: Data("DICOM/手首 01.dic".utf8)))
        let framed = Data([99, 88]) + packed + Data([77])
        let archive = try StudyArchive(framed.dropFirst(2).dropLast())
        XCTAssertEqual(archive.entries.map(\.name), urls.map(\.lastPathComponent))
        XCTAssertEqual(archive.entries.map(\.size), [image.count, bytes.count, 1])
        XCTAssertEqual(archive.entries.map(\.index), [0, 1, 2])
        XCTAssertEqual(try archive.data(at: 2), Data([0x11]))
        XCTAssertEqual(try archive.data(at: 0), image)
        XCTAssertEqual(try archive.data(at: 1), bytes)
        XCTAssertThrowsError(try archive.data(at: -1))
        XCTAssertThrowsError(try archive.data(at: Int.max))
        try archive.verify()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path).count, 3)
    }

    func testStandardUnzipChecksEveryEntryAndReturnsExactBytes() throws {
        let urls = [try file("source/image01.dcm"), try file("source/image 02.DICOM", contents: Data("123456789".utf8))]
        let archive = try StudyArchive.pack(urls)
        let url = try file("Study.zip", contents: archive)
        guard let executable = ["/usr/bin/unzip", "/bin/unzip"].first(where: FileManager.default.isExecutableFile(atPath:)) else {
            throw XCTSkip("Install standard Info-ZIP unzip to check interoperability.")
        }
        func unzip(_ arguments: [String]) throws -> Data {
            let command = Process(), pipe = Pipe()
            command.executableURL = URL(fileURLWithPath: executable)
            command.arguments = arguments
            command.environment = ["LC_ALL":"C", "TZ":"UTC"]
            command.standardOutput = pipe
            command.standardError = FileHandle.nullDevice
            try command.run()
            let output = pipe.fileHandleForReading.readDataToEndOfFile()
            command.waitUntilExit()
            XCTAssertEqual(command.terminationStatus, 0)
            return output
        }
        XCTAssertTrue(try unzip(["-tqq", url.path]).isEmpty)
        let names = try unzip(["-Z1", url.path])
        XCTAssertEqual(String(decoding: names, as: UTF8.self), "DICOM/image01.dcm\nDICOM/image 02.DICOM\n")
        XCTAssertEqual(try unzip(["-p", url.path, "DICOM/image01.dcm"]), bytes)
        XCTAssertEqual(try unzip(["-p", url.path, "DICOM/image 02.DICOM"]), Data("123456789".utf8))
    }

    func testCRCIsCheckedOnIndividualAccessAndFullVerification() throws {
        let known = Data("123456789".utf8)
        let a = try file("1.dcm", contents: known), b = try file("2.dcm")
        var packed = try StudyArchive.pack([a,b])
        XCTAssertEqual(word(packed, 14), 0xcbf43926)
        let offset = try XCTUnwrap(packed.range(of: known)?.lowerBound)
        packed[offset + 3] ^= 0x80
        let archive = try StudyArchive(packed)
        XCTAssertThrowsError(try archive.data(at: 0))
        XCTAssertEqual(try archive.data(at: 1), bytes)
        XCTAssertThrowsError(try archive.verify())
    }

    func testEveryHeaderByteAndTruncatedPrefixIsValidated() throws {
        let packed = try StudyArchive.pack([file("0001.dcm")])
        let contents = try XCTUnwrap(packed.range(of: bytes))
        for index in packed.indices {
            XCTAssertThrowsError(try StudyArchive(packed.prefix(index)), "Truncated at \(index)")
            if contents.contains(index) { continue }
            var changed = packed
            changed[index] ^= 1
            XCTAssertThrowsError(try StudyArchive(changed), "Changed header offset \(index)")
        }
        XCTAssertThrowsError(try StudyArchive(Data([1]) + packed))
        XCTAssertThrowsError(try StudyArchive(packed + Data([1])))
        var overflow = packed
        overflow.replaceSubrange((packed.count - 6)..<(packed.count - 2), with: [255,255,255,255])
        XCTAssertThrowsError(try StudyArchive(overflow))
    }

    func testMatchingButUnsafeHeadersAreRejected() throws {
        let packed = try StudyArchive.pack([file("scan.dcm")])
        let central = word(packed, packed.count - 6)
        let original = Array("DICOM/scan.dcm".utf8)
        func rejected(_ replacement: [UInt8]) {
            XCTAssertEqual(replacement.count, original.count)
            var altered = packed
            for start in [30, central + 46] {
                altered.replaceSubrange(start..<(start + original.count), with: replacement)
            }
            XCTAssertThrowsError(try StudyArchive(altered))
        }
        for name in ["DICOM/../a.dcm", "DICOM/a\\bc.dcm", "DICOM/.abc.dcm", "DICOM/a:bc.dcm",
                     "DICOM/scan.txt", "WRONG/scan.dcm", "DICOM/a\u{0}bc.dcm", "DICOM/a/bc.dcm"] {
            rejected(Array(name.utf8))
        }
        var invalid = original
        invalid[7] = 255
        rejected(invalid)
        for (local, directory) in [(6,8), (8,10), (10,12), (12,14), (28,30)] {
            var altered = packed
            altered[local] ^= 1
            altered[central+directory] ^= 1
            XCTAssertThrowsError(try StudyArchive(altered))
        }
        var link = packed
        link[central + 41] = 0xa1
        XCTAssertThrowsError(try StudyArchive(link))
    }

    func testReaderAndWriterRejectCaseOrNormalizationCollisions() throws {
        let a = try file("A/AB.dcm")
        let b = try file("B/ab.DCM")
        XCTAssertThrowsError(try StudyArchive.pack([a,b]))
        XCTAssertThrowsError(try StudyArchive.pack([a,a]))
        let accent1 = try file("A/café.dcm")
        let accent2 = try file("B/cafe\u{301}.dcm")
        XCTAssertThrowsError(try StudyArchive.pack([accent1,accent2]))
        var packed = try StudyArchive.pack([a, file("B/XY.dcm")])
        let old = Data("DICOM/XY.dcm".utf8)
        while let range = packed.range(of: old) { packed.replaceSubrange(range, with: Data("DICOM/ab.DCM".utf8)) }
        XCTAssertThrowsError(try StudyArchive(packed))
    }

    func testRejectsLinksAliasesFoldersHiddenNamesAndNonlocalURLs() throws {
        let real = try file("folder/real.dcm")
        let link = root.appendingPathComponent("link.dcm")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let parent = root.appendingPathComponent("link-folder")
        try FileManager.default.createSymbolicLink(at: parent, withDestinationURL: real.deletingLastPathComponent())
        let alias = root.appendingPathComponent("alias.dcm")
        let bookmark = try real.bookmarkData(options: .suitableForBookmarkFile, includingResourceValuesForKeys: nil, relativeTo: nil)
        try URL.writeBookmarkData(bookmark, to: alias)
        let directory = root.appendingPathComponent("folder.dcm")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let pipe = root.appendingPathComponent("pipe.dcm", isDirectory: false)
        XCTAssertEqual(mkfifo(pipe.path, 0o600), 0)
        let traversal = URL(string: root.absoluteString + "folder/../folder/real.dcm")!
        let escaped = URL(string: root.absoluteString + "folder%2Freal.dcm")!
        let unsafe = [link, parent.appendingPathComponent("real.dcm"), alias, directory, pipe, traversal, escaped,
                      URL(string: "https://example.invalid/test.dcm")!, URL(string: "file://remote.invalid/test.dcm")!,
                      try file("file.zip"), try file("._resource.dcm"), try file("A\\B.dcm"),
                      try file("A／B.dcm"), try file("A%5CB.dcm"), try file("A\u{202e}B.dcm"),
                      try file("CON.dcm"), try file("1\n2.dcm"), try file("empty.dcm", contents: Data())]
        for file in unsafe { XCTAssertThrowsError(try StudyArchive.pack([file]), file.lastPathComponent) }
        let hard = root.appendingPathComponent("hard.dcm")
        try FileManager.default.linkItem(at: real, to: hard)
        XCTAssertThrowsError(try StudyArchive.pack([hard]))
    }

    func testPreflightRejectsOversizedFilesAndAccountsForHeadersBeforeReading() throws {
        XCTAssertThrowsError(try StudyArchive.pack([]))
        XCTAssertThrowsError(try StudyArchive.pack(Array(repeating: root!, count: StudyArchive.maximumEntries + 1)))
        func sparse(_ name: String, _ size: Int) throws -> URL {
            let url = try file(name)
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.truncate(atOffset: UInt64(size))
            return url
        }
        let excessive = try sparse("oversized.dcm", (128 << 20) + 1)
        XCTAssertThrowsError(try StudyArchive.Plan([excessive]))
        let atLimit = try (0..<4).map { try sparse("image\($0).dcm", 128 << 20) }
        XCTAssertNoThrow(try StudyArchive.Plan(Array(atLimit.prefix(3))))
        XCTAssertThrowsError(try StudyArchive.Plan(atLimit))
        let overhead = 22 + 4 * (30 + 46 + 2 * "DICOM/image0.dcm".utf8.count)
        let last = try FileHandle(forWritingTo: atLimit[3])
        defer { try? last.close() }
        try last.truncate(atOffset: UInt64((128 << 20) - overhead + 1))
        XCTAssertThrowsError(try StudyArchive.Plan(atLimit))
        try last.truncate(atOffset: UInt64((128 << 20) - overhead))
        XCTAssertNoThrow(try StudyArchive.Plan(atLimit))
    }

    func testFilesCannotBeReplacedOrEditedBetweenInspectionAndRead() throws {
        let url = try file("changing.dcm")
        let plan = try StudyArchive.Plan([url])
        try Data(repeating: 2, count: bytes.count).write(to: url, options: .atomic)
        XCTAssertThrowsError(try plan.pack())
        let fresh = try StudyArchive.Plan([url])
        try Data([7,8,9]).write(to: url)
        XCTAssertThrowsError(try fresh.pack())
        let deleted = try StudyArchive.Plan([url])
        try FileManager.default.removeItem(at: url)
        XCTAssertThrowsError(try deleted.pack())
    }

    func testCancellationIsObservedBeforePackingOpeningReadingAndVerifying() async throws {
        let url = try file("cancel.dcm")
        let packed = try StudyArchive.pack([url])
        let archive = try StudyArchive(packed)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            XCTAssertThrowsError(try StudyArchive.pack([url])) { XCTAssertTrue($0 is CancellationError) }
            XCTAssertThrowsError(try StudyArchive(packed)) { XCTAssertTrue($0 is CancellationError) }
            XCTAssertThrowsError(try archive.data(at: 0)) { XCTAssertTrue($0 is CancellationError) }
            XCTAssertThrowsError(try archive.verify()) { XCTAssertTrue($0 is CancellationError) }
        }
        try await task.value
    }

    func testManySyntheticImagesAreIndexedInOrder() throws {
        let full = ProcessInfo.processInfo.environment["MENDGROVE_BENCHMARK_STUDY"] == "1"
        let count = full ? StudyArchive.maximumEntries : 64
        let payload = Data(repeating: 0x5a, count: 1024)
        var files: [URL] = []
        for i in 0..<count {
            try autoreleasepool {
                let path = root.appendingPathComponent("Image-\(i).dcm", isDirectory: false)
                try payload.write(to: path, options: .withoutOverwriting)
                files.append(path)
            }
        }
        let start = ContinuousClock.now
        let packed = try StudyArchive.pack(files)
        let packedAt = ContinuousClock.now
        let archive = try StudyArchive(packed)
        let indexedAt = ContinuousClock.now
        XCTAssertEqual(archive.entries.count, count)
        XCTAssertEqual(archive.entries.last?.name, "Image-\(count - 1).dcm")
        XCTAssertEqual(try archive.data(at: count/2), payload)
        try archive.verify()
        if full {
            print("STUDY files=\(count) bytes=\(packed.count) pack=\(start.duration(to: packedAt)) index=\(packedAt.duration(to: indexedAt)) verify=\(indexedAt.duration(to: .now))")
        }
    }
}
