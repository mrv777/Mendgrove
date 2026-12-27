import XCTest
@testable import MendgroveCore

final class ReleaseTests:XCTestCase {
    func testVersionOrderingAndTags() throws {
        let current = try XCTUnwrap(AppRelease(version:"1.9",build:"301"))
        XCTAssertEqual(current.label,"1.9 (301)")
        XCTAssertEqual(AppRelease(version:"v1.10")?.compare(to:current),.orderedDescending)
        XCTAssertEqual(AppRelease(version:"V1.9.0")?.compare(to:current),.orderedSame)
        XCTAssertEqual(AppRelease(version:"1.9.0.0",build:"302")?.compare(to:current),.orderedDescending)
        XCTAssertEqual(AppRelease(version:"1.9.0",build:"3.5")?.compare(to:current),.orderedAscending)
        XCTAssertEqual(AppRelease(version:"1.8",build:"400")?.compare(to:current),.orderedAscending)
        for value in ["", "1.2.", "v", "v1.2-beta", "latest", "1.-1", "1.2.3.4.5", "1.0 3", "1.3\n", "1.٢", "1..1",String(repeating:"1",count:110)] {
            XCTAssertNil(AppRelease(version:value))
        }
        XCTAssertNil(AppRelease(version:"1.2", build:""))
    }

    func testGitHubOnly() throws {
        let repo = try XCTUnwrap(ReleaseRepository("  https://github.com/example-org/project_1.git/ \n"))
        XCTAssertEqual(repo.api.absoluteString,"https://api.github.com/repos/example-org/project_1/releases/latest")
        XCTAssertEqual(repo.releases.absoluteString,"https://github.com/example-org/project_1/releases/latest")
        XCTAssertEqual(repo, ReleaseRepository("example-org/project_1"))
        XCTAssertNotNil(ReleaseRepository("a/b.c"))
        for invalid in ["", "a/b?secret=c", "ø/a", "a/#", "/path", "http://github.com/x/y","https://github.com.evil/x/y","https://other.example/a/b", "a@b/c", "foo.com/bar", "a%2fb/c", "a/b/c", "a/..", "a/.", "a//", "a/../b", "a/r\\x", "a/b\nc", "a-/.git", "a/b/c.git", "-a/b", "a-/b", "owner/"+String(repeating:"x",count:101)] {
            XCTAssertNil(ReleaseRepository(invalid))
        }
    }

    func testResponseOnlyTakesNumericStableTag() throws {
        let stable = Data(#"{"tag_name":"v1.1.3","draft":false,"prerelease":false,"html_url":"https://other.example/a"}"#.utf8)
        XCTAssertEqual(try ReleaseRepository.parse(stable,status:200), AppRelease(version:"1.1.3"))
        for status in [301,307,400,403,404,429,500] {
            XCTAssertThrowsError(try ReleaseRepository.parse(stable,status:status))
        }
        for body in [#"{"tag_name":"v0.3","draft":true,"prerelease":false}"#,
                     #"{"tag_name":"v1.1","draft":false,"prerelease":true}"#,
                     #"{"tag_name":"1.2.3-rc4","draft":false,"prerelease":false}"#,
                     "Invalid","{}",String(repeating:"a",count:2_097_153)] {
            XCTAssertThrowsError(try ReleaseRepository.parse(Data(body.utf8),status:200))
        }
    }

    func testOfflineCopyRequiresBundleIdentity() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".app",isDirectory:true)
        try FileManager.default.createDirectory(at:dir.appendingPathComponent("Contents"),withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:dir) }
        XCTAssertThrowsError(try AppRelease.readCopy(at:dir,bundleID:"example.mendgrove"))
        let info = ["CFBundleIdentifier":"example.mendgrove","CFBundleShortVersionString":"2.3","CFBundleVersion":"12"]
        let bytes = try PropertyListSerialization.data(fromPropertyList:info,format:.binary,options:0)
        try bytes.write(to:dir.appendingPathComponent("Contents/Info.plist"))
        XCTAssertThrowsError(try AppRelease.readCopy(at:dir,bundleID:"example.different"))
        XCTAssertEqual(try AppRelease.readCopy(at:dir,bundleID:"example.mendgrove").label,"2.3 (12)")
    }
}
