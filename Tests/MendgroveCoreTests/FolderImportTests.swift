import Foundation
import MendgroveCore
import XCTest

/// Metadata-only synthetic fixtures. No records from a user library are opened.
final class FolderImportTests: XCTestCase {
    private let fm = FileManager.default
    private func sandbox() throws -> URL {
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    private func directory(_ root: URL, _ relative: String) throws -> URL {
        let folder = root.appendingPathComponent(relative, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    @discardableResult private func fake(_ root: URL, _ name: String, size: Int = 9) throws -> URL {
        let url = root.appendingPathComponent(name, isDirectory: false)
        try Data(repeating: 88, count: min(size, 9)).write(to: url)
        if size > 9 {
            let file = try FileHandle(forWritingTo: url)
            defer { try? file.close() }
            try file.truncate(atOffset: UInt64(size))
        }
        return url
    }

    func testShallowDefaultNestedOptInAndFiltering() throws {
        let root = try sandbox(), folder = try directory(root, "Family")
        let lab = try directory(folder, "2024/Láb")
        try fake(folder, "Scan 10.PDF")
        try fake(folder, "Scan 2.PDF")
        try fake(folder, "Export.ZIP")
        try fake(folder, "photo.HEIC")
        try fake(lab, "Results.CSV")
        try fake(lab, "Sample.dcm")
        try fake(lab, "Wellness.FIT")
        try fake(lab, "Run.TcX")
        try fake(root, "Outside.pdf")
        let shallow = try FolderImport.scan([folder])
        XCTAssertEqual(shallow.files.map(\.name), ["Export.ZIP","photo.HEIC","Scan 2.PDF","Scan 10.PDF"])
        XCTAssertTrue(shallow.skipped.contains { $0.reason == .subfolder })
        let nested = try FolderImport.scan([folder], includeSubfolders: true)
        XCTAssertEqual(nested.files.count, 8)
        XCTAssertTrue(nested.files.allSatisfy { $0.path.hasPrefix("Family/") })
        let result = try nested.batches(query: "lab 2024 csv", category: .data)
        let index = try XCTUnwrap(result.first?.offsets.first)
        XCTAssertEqual(nested.files[index].name, "Results.CSV")
        XCTAssertEqual(try nested.batches(category: .imaging).first?.offsets.count, 1)
        XCTAssertEqual(try nested.batches(category: .data).first?.offsets.count, 4)
        XCTAssertTrue(nested.files.filter { $0.ext == "tcx" || $0.ext == "fit" }.allSatisfy(\.structured))
        XCTAssertTrue(try nested.batches(query: "Outside").isEmpty)
    }

    func testSkipsLinksAliasesHiddenPackagesBackupsAndProtectedLibraries() throws {
        let root = try sandbox(), folder = try directory(root, "Records")
        let privateFiles = try directory(root, "Other")
        let library = try directory(folder, "Libraries")
        try fake(library, "Never.pdf")
        let outside = try fake(privateFiles, "Hidden.pdf")
        try fm.createSymbolicLink(at: folder.appendingPathComponent("Directory"), withDestinationURL: privateFiles)
        try fm.createSymbolicLink(at: folder.appendingPathComponent("Link.pdf"), withDestinationURL: outside)
        let alias = folder.appendingPathComponent("Alias.pdf")
        let bookmark = try outside.bookmarkData(options: .suitableForBookmarkFile, includingResourceValuesForKeys: nil, relativeTo: nil)
        try URL.writeBookmarkData(bookmark, to: alias)
        try fake(folder, ".secret.jpg")
        try fake(folder, "._report.pdf")
        try fake(try directory(folder, "Example.app"), "Never.png")
        try fake(try directory(folder, ".private"), "Never.pdf")
        let protected = try ["Family.mendgrove", "Family.mendgrove-shm", "Family.mendgrove-wal", "Family.mendgrove-journal",
                             "Family.mendgrove.lock", "Current", "Other.sqlite3"].map { try fake(folder, $0) }
        let good = try fake(folder, "Visible.txt")
        let listing = try FolderImport.scan([folder] + protected + [alias], includeSubfolders: true, excluding: [library])
        XCTAssertEqual(listing.files.map(\.url), [good])
        XCTAssertGreaterThanOrEqual(listing.skipped.first { $0.reason == .link }?.count ?? 0, 4)
        XCTAssertTrue(listing.skipped.contains { $0.reason == .hidden && $0.examples.isEmpty })
        XCTAssertTrue(listing.skipped.contains { $0.reason == .package })
        XCTAssertTrue(listing.skipped.contains { $0.reason == .protected && $0.examples.isEmpty })
        let canonical = try FolderImport.scan([folder.resolvingSymlinksInPath()], includeSubfolders: true, excluding: [library])
        XCTAssertEqual(canonical.files.map(\.name), ["Visible.txt"])
    }

    func testProjectAndStudyMarkersPruneBeforeFilesAreAdded() throws {
        let root = try sandbox(), folder = try directory(root, "Selected")
        for (name,marker) in [("App","Package.swift"), ("Code",".git"), ("Web","package.json"), ("Exam","DICOMDIR")] {
            let path = try directory(folder, name)
            try fake(path, "First.pdf")
            try fake(path, marker)
            try fake(try directory(path, "Deeper"), "Other.json")
        }
        try fake(try directory(folder, "Sources"), "Embedded.pdf")
        try fake(try directory(folder, "Source"), "Embedded.csv")
        try fake(try directory(folder, "Study"), "Embedded.png")
        try fake(try directory(folder, "Series 002"), "One.dcm")
        let one = try fake(folder, "One.png")
        let listing = try FolderImport.scan([folder], includeSubfolders: true)
        XCTAssertEqual(listing.files.map(\.url), [one])
        XCTAssertEqual(listing.skipped.first { $0.reason == .project }?.count, 5)
        XCTAssertEqual(listing.skipped.first { $0.reason == .study }?.count, 3)
    }

    func testFileTypeExceptionOnlyForExplicitRegularSelectionsAndNoDoubleListing() throws {
        let root = try sandbox(), folder = try directory(root, "Records")
        let first = try fake(folder, "Lab.pdf")
        let other = try fake(folder, "Old.resultformat")
        try fm.linkItem(at: first, to: folder.appendingPathComponent("Link copy.pdf"))
        let empty = try fake(folder, "Empty.txt", size: 0)
        let large = try fake(folder, "Too-large.unknown", size: FolderImport.maxBytes + 1)
        let bare = try FolderImport.scan([folder])
        XCTAssertEqual(bare.files.count, 1)
        XCTAssertTrue(bare.skipped.contains { $0.reason == .unknown })
        let listing = try FolderImport.scan([folder, first, other, other, empty, large, URL(string: "https://invalid.example/report.pdf")!])
        XCTAssertEqual(Set(listing.files.map(\.url)), [first,other])
        XCTAssertEqual(listing.files.first { $0.url == other }?.category, .other)
        XCTAssertTrue(listing.skipped.contains { $0.reason == .large })
        XCTAssertTrue(listing.skipped.contains { $0.reason == .empty })
        XCTAssertTrue(listing.skipped.contains { $0.reason == .repeated })
    }

    func testBatchBoundariesStableAndManualOversubscriptionRefused() throws {
        // The folder name is searchable. A random UUID can contain “30”.
        let root = try directory(sandbox(), "Scans")
        for index in 0..<304 { try fake(root, "Scan \(index).jpg") }
        let listing = try FolderImport.scan([root])
        let batches = try listing.batches()
        XCTAssertEqual(batches.map { $0.offsets.count }, [300,4])
        XCTAssertEqual(batches.map(\.positions), [1...300,301...304])
        XCTAssertEqual(try listing.batches(query: "Scan 30").map(\.positions), [1...7])
        var selection = FolderImport.Selection()
        XCTAssertTrue(selection.offsets.isEmpty)
        selection.use(try XCTUnwrap(batches.first), in: listing)
        XCTAssertEqual(selection.bytes, 2_700)
        XCTAssertFalse(selection.canSelect(try XCTUnwrap(listing.files.last)))
        selection.set(true, file: try XCTUnwrap(listing.files.last))
        XCTAssertEqual(selection.offsets.count, 300)
        XCTAssertThrowsError(try listing.validatedURLs(Set(0..<301)))
        XCTAssertThrowsError(try listing.validatedURLs([]))
        selection.use(try XCTUnwrap(batches.last), in: listing)
        let urls = try listing.validatedURLs(selection.offsets)
        XCTAssertEqual(urls.map(\.lastPathComponent), ["Scan 300.jpg","Scan 301.jpg","Scan 302.jpg","Scan 303.jpg"])
        XCTAssertEqual(try FolderImport.scan([root]).files.map(\.name), listing.files.map(\.name))
        let direct = try FolderImport.scan(listing.files.map(\.url).reversed())
        XCTAssertEqual(try direct.batches().map { $0.offsets.count }, [300, 4])
        XCTAssertEqual(direct.files.map(\.name), listing.files.map(\.name))
    }

    func testByteBoundaryAndStructuredSelection() throws {
        let root = try sandbox()
        try fake(root, "1.pdf", size: 300 << 20)
        try fake(root, "2.xml", size: 212 << 20)
        try fake(root, "3.csv", size: 1)
        let listing = try FolderImport.scan([root])
        let batches = try listing.batches()
        XCTAssertEqual(batches.map(\.bytes), [512 << 20, 1])
        XCTAssertEqual(batches.map(\.positions), [1...2,3...3])
        var selected = FolderImport.Selection()
        selected.use(try XCTUnwrap(batches.first), in: listing)
        XCTAssertEqual(selected.structured, 1)
        XCTAssertThrowsError(try listing.validatedURLs([0,1,2]))
        let next = try XCTUnwrap(listing.files.last)
        XCTAssertFalse(selected.canSelect(next))
        selected.set(false,file: try XCTUnwrap(listing.files.first))
        selected.set(true,file: next)
        XCTAssertEqual(selected.structured, 2)
        XCTAssertEqual(selected.bytes, (212 << 20) + 1)
        XCTAssertEqual(try listing.validatedURLs(selected.offsets).count, 2)
        let direct = try FolderImport.scan(listing.files.map(\.url))
        XCTAssertEqual(try direct.batches().map(\.bytes), [512 << 20, 1])
        XCTAssertThrowsError(try direct.validatedURLs([0,1,2]))
    }

    func testReplacingAFileOrParentWithALinkStopsTheEntireBatch() throws {
        let root = try sandbox(), folder = try directory(root, "Records")
        let file = try fake(folder, "Test.pdf")
        let listed = try FolderImport.scan([folder])
        XCTAssertEqual(try listed.validatedURLs([0]), [file])
        let moved = root.appendingPathComponent("Moved", isDirectory: true)
        try fm.moveItem(at: folder, to: moved)
        try fm.createSymbolicLink(at: folder, withDestinationURL: moved)
        XCTAssertThrowsError(try listed.validatedURLs([0]))
        let changed = try FolderImport.scan([moved])
        try fake(moved, "Test.pdf", size: 33)
        XCTAssertThrowsError(try changed.validatedURLs([0]))
        let replaced = try FolderImport.scan([moved])
        try Data(repeating: 89, count: 33).write(to: moved.appendingPathComponent("Test.pdf"), options: .atomic)
        XCTAssertThrowsError(try replaced.validatedURLs([0]))
        XCTAssertTrue(try FolderImport.scan([folder], includeSubfolders: true).files.isEmpty)
    }

    func testDepthRootCountAndMidListingCancellation() async throws {
        let root = try sandbox()
        var current = root
        for _ in 0..<(FolderImport.maxDepth + 1) { current = try directory(current, "Sub") }
        try fake(current, "Too deep.pdf")
        let listed = try FolderImport.scan([root], includeSubfolders: true)
        XCTAssertTrue(listed.files.isEmpty)
        XCTAssertTrue(listed.skipped.contains { $0.reason == .deep })
        XCTAssertThrowsError(try FolderImport.scan(Array(repeating: root, count: FolderImport.maxEntries + 1)))
        let task = Task.detached {
            try FolderImport.scan(Array(repeating: root, count: 150)) { _ in
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        do { _ = try await task.value; XCTFail("The listing ignored cancellation") }
        catch { XCTAssertTrue(error is CancellationError) }
    }
}
