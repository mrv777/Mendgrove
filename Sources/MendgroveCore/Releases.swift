import Foundation

/// Compares numeric stable versions. An app copy can also have a build number.
/// A remote tag contains no build number and can only establish version order.
public struct AppRelease: Equatable, Sendable {
    public let version: String
    public let build: String?
    public var label: String {
        if let build { return "\(version) (\(build))" }
        return version
    }

    public init?(version: String, build: String? = nil) {
        let cleaned = version.first == "v" || version.first == "V" ? String(version.dropFirst()) : version
        guard Self.components(cleaned) != nil else { return nil }
        if let build, Self.components(build) == nil { return nil }
        self.version = cleaned
        self.build = build
    }

    private static func components(_ text: String) -> [Int]? {
        guard !text.isEmpty, text.utf8.count < 40 else { return nil }
        let fields = text.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...4).contains(fields.count) else { return nil }
        var result = [Int](repeating: 0, count: 4)
        for (index,field) in fields.enumerated() {
            guard field.utf8.count < 10, field.utf8.allSatisfy({ (48...57).contains($0) }),
                  let value = Int(field) else { return nil }
            result[index] = value
        }
        return result
    }

    public func compare(to other: Self) -> ComparisonResult {
        func order(_ a:String,_ b:String) -> ComparisonResult {
            let left = Self.components(a) ?? []
            let right = Self.components(b) ?? []
            return left == right ? .orderedSame : left.lexicographicallyPrecedes(right) ? .orderedAscending : .orderedDescending
        }
        let result = order(version,other.version)
        if result == .orderedSame, let build, let otherBuild = other.build { return order(build,otherBuild) }
        return result
    }

    public static func readCopy(at url:URL, bundleID:String) throws -> Self {
        // Read a plist only. Never load or run another bundle.
        let info = url.appendingPathComponent("Contents/Info.plist",isDirectory:false)
        guard url.isFileURL, url.pathExtension.lowercased() == "app",
              let size = try? info.resourceValues(forKeys:[.fileSizeKey]).fileSize,
              (1...1_048_576).contains(size),
              let data = try? Data(contentsOf:info),
              let raw = try? PropertyListSerialization.propertyList(from:data,format:nil) as? [String:Any],
              raw["CFBundleIdentifier"] as? String == bundleID,
              let version = raw["CFBundleShortVersionString"] as? String,
              let build = raw["CFBundleVersion"] as? String,
              let release = Self(version:version,build:build) else { throw ReleaseError.otherApp }
        return release
    }
}

public enum ReleaseError:LocalizedError, Equatable {
    case otherApp, response, network, missing, limit
    public var errorDescription: String? {
        switch self {
        case .otherApp: "Choose a Mendgrove app with a readable version and the same bundle identifier."
        case .response: "The latest release needs a version tag like v1.2.0."
        case .network: "Couldn’t reach GitHub. Check your connection and try again."
        case .missing: "No public stable release found. Check the repository name or try again later."
        case .limit: "GitHub declined this request. Try again later."
        }
    }
}

public struct ReleaseRepository: Equatable, Sendable {
    public let name: String
    public var api: URL { URL(string:"https://api.github.com/repos/\(name)/releases/latest")! }
    public var releases: URL { URL(string:"https://github.com/\(name)/releases/latest")! }

    public init?(_ value: String) {
        var string = value.trimmingCharacters(in:.whitespacesAndNewlines)
        let base = "https://github.com/"
        if string.lowercased().hasPrefix(base) { string.removeFirst(base.count) }
        if string.hasSuffix("/") { string.removeLast() }
        if string.hasSuffix(".git") { string.removeLast(4) }
        let components = string.split(separator:"/",omittingEmptySubsequences:false)
        guard components.count == 2 else { return nil }
        let (owner, repo) = (components[0],components[1])
        func valid(_ ascii:UInt8) -> Bool {
            (65...90).contains(ascii) || (97...122).contains(ascii) || (48...57).contains(ascii) || ascii == 45
        }
        guard (1...39).contains(owner.utf8.count), owner.first != "-", owner.last != "-",
              owner.utf8.allSatisfy(valid), (1...100).contains(repo.utf8.count),
              repo != ".", repo != "..", repo.utf8.allSatisfy({ valid($0) || $0 == 95 || $0 == 46 })
        else { return nil }
        name = string
    }

    public static func parse(_ data: Data, status:Int) throws -> AppRelease {
        switch status {
        case 200: break
        case 404: throw ReleaseError.missing
        case 403,429: throw ReleaseError.limit
        default: throw ReleaseError.network
        }
        struct Tag:Decodable {
            var tag_name:String
            var draft:Bool
            var prerelease:Bool
        }
        guard data.count <= maximumSize, let record = try? JSONDecoder().decode(Tag.self,from:data) else {
            throw ReleaseError.response
        }
        guard !record.draft && !record.prerelease else { throw ReleaseError.missing }
        guard let release = AppRelease(version:record.tag_name) else { throw ReleaseError.response }
        return release
    }

    private static let maximumSize = 2 * 1024 * 1024
    /// Only called from a user-initiated check. The record library is never an input.
    public func latest() async throws -> AppRelease {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 12
        configuration.timeoutIntervalForResource = 25
        let session = URLSession(configuration:configuration,delegate:NoRedirects(),delegateQueue:nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url:api)
        request.setValue("Mendgrove-release-check",forHTTPHeaderField:"User-Agent")
        request.setValue("application/vnd.github+json",forHTTPHeaderField:"Accept")
        do {
            let (bytes,response) = try await session.bytes(for:request)
            guard let http = response as? HTTPURLResponse else { throw ReleaseError.network }
            guard http.statusCode == 200 else { return try Self.parse(Data(),status:http.statusCode) }
            guard response.expectedContentLength <= Self.maximumSize else { throw ReleaseError.response }
            var data = Data()
            for try await byte in bytes {
                if data.count & 4095 == 0 { try Task.checkCancellation() }
                guard data.count < Self.maximumSize else { throw ReleaseError.response }
                data.append(byte)
            }
            return try Self.parse(data,status:200)
        } catch let error as ReleaseError { throw error }
        catch { try Task.checkCancellation(); throw ReleaseError.network }
    }
}

private final class NoRedirects:NSObject, URLSessionTaskDelegate {
    func urlSession(_ session:URLSession, task:URLSessionTask,
                    willPerformHTTPRedirection response:HTTPURLResponse, newRequest request:URLRequest,
                    completionHandler:@escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
