import Foundation
import Darwin

/// A metadata-only list of user-selected files and folders. It never opens a
/// candidate for reading, asks a provider to download it, or expands an archive.
public struct FolderImport: Sendable {
    public static let maxFiles = 300
    public static let maxBytes = VaultStore.maximumAttachmentBytes
    public static let maxEntries = 20_000
    public static let maxDepth = 12

    public enum Category: String, CaseIterable, Sendable, Identifiable {
        case pdf = "PDFs", photo = "Photos", data = "Health data", text = "Documents"
        case imaging = "DICOM", other = "Other"
        public var id: Self { self }

        fileprivate init?(ext: String, explicit: Bool) {
            switch ext {
            case "pdf": self = .pdf
            case "jpg", "jpeg", "png", "tif", "tiff", "heic", "heif", "avif", "bmp", "gif",
                 "webp", "jxl", "jp2", "dng": self = .photo
            case "csv", "tsv", "json", "xml", "cda", "ccda", "zip", "fit", "tcx": self = .data
            case "txt", "text", "md", "markdown", "mdown", "mdx", "rtf", "rtfd", "doc", "docx", "odt", "xls", "xlsx", "ods": self = .text
            case "dcm", "dicom", "dic": self = .imaging
            default:
                guard explicit else { return nil }
                self = .other
            }
        }
    }

    public enum Reason: String, CaseIterable, Identifiable, Sendable {
        case hidden = "Hidden items"
        case subfolder = "Subfolders left out"
        case link = "Links and Finder aliases"
        case package = "Apps and file packages"
        case protected = "Libraries, backups and database files"
        case project = "Source code and build folders"
        case study = "Imaging study folders"
        case unknown = "Unrecognized file types"
        case empty = "Empty files"
        case large = "Files over 512 MiB"
        case special = "Non-regular files or volumes"
        case unavailable = "Unavailable items"
        case repeated = "Already listed"
        case deep = "Folders deeper than 12 levels"
        public var id: Self { self }
    }

    public struct Skipped: Identifiable, Sendable {
        public let reason: Reason
        public let count: Int
        public let examples: [String]
        public var id: Reason { reason }
    }

    public struct File: Identifiable, Sendable {
        public let id: Int
        public let url: URL
        public let path: String
        public let category: Category
        public let bytes: Int
        public var name: String { url.lastPathComponent }
        public var ext: String { url.pathExtension.lowercased() }
        public var structured: Bool { category == .data }
        fileprivate let search: String
        fileprivate let metadata: FolderMetadata
        fileprivate let parents: [FolderAncestor]
    }

    public struct Batch: Sendable, Identifiable {
        public let id: Int
        /// One-based, contiguous positions among matches, independent of the file IDs.
        public let positions: ClosedRange<Int>
        public let offsets: [Int]
        public let bytes: Int
    }

    /// Select individual files across filters. A bulk selection replaces the
    /// current selection with exactly one numbered batch.
    public struct Selection: Sendable {
        public private(set) var offsets = Set<Int>()
        public private(set) var bytes = 0
        public private(set) var structured = 0
        public init() {}
        public func canSelect(_ file: File) -> Bool {
            offsets.contains(file.id) || (offsets.count < FolderImport.maxFiles && bytes + file.bytes <= FolderImport.maxBytes)
        }
        public mutating func set(_ selected: Bool, file: File) {
            guard selected != offsets.contains(file.id), canSelect(file) else { return }
            if selected { offsets.insert(file.id) }
            else { offsets.remove(file.id) }
            bytes += selected ? file.bytes : -file.bytes
            if file.structured { structured += selected ? 1 : -1 }
        }
        public mutating func use(_ batch: Batch, in listing: FolderImport) {
            var replacement = Self()
            for i in batch.offsets where listing.files.indices.contains(i) {
                replacement.set(true, file: listing.files[i])
            }
            self = replacement
        }
    }

    public let files: [File]
    public let skipped: [Skipped]
    public let visited: Int
    public let hasFolders: Bool
    public var skippedCount: Int { skipped.reduce(0) { $0 + $1.count } }

    /// Blocking filesystem work. Pass only explicit user selections. The
    /// excluded URLs are compared by path and are never enumerated separately.
    public static func scan(_ urls: [URL], includeSubfolders: Bool = false, excluding: [URL] = [],
                            progress: @escaping @Sendable (Int) -> Void = { _ in }) throws -> FolderImport {
        try Task.checkCancellation()
        guard !urls.isEmpty, urls.count <= maxEntries else {
            throw LibraryError.invalid("Choose between 1 and 20,000 files or folders to list.")
        }
        let scanner = FolderScanner(nested: includeSubfolders, excluding: excluding, progress: progress)
        return try scanner.scan(urls)
    }

    /// Pages are also the proposed import batches. Never split a file, truncate
    /// a selection or forget the first item that exceeds a batch's byte budget.
    public func batches(query: String = "", category: Category? = nil) throws -> [Batch] {
        try Task.checkCancellation()
        let terms = query.keyForm.split(whereSeparator: \.isWhitespace).map(String.init)
        var result = [Batch](), offsets = [Int](), bytes = 0
        func flush() {
            guard !offsets.isEmpty else { return }
            let prior = result.last?.positions.upperBound ?? 0
            result.append(Batch(id: result.count, positions: (prior + 1)...(prior + offsets.count),
                                offsets: offsets, bytes: bytes))
            offsets = []
            bytes = 0
        }
        for file in files {
            if file.id & 127 == 0 { try Task.checkCancellation() }
            guard category == nil || category == file.category, terms.allSatisfy(file.search.contains) else { continue }
            if offsets.count == Self.maxFiles || bytes + file.bytes > Self.maxBytes { flush() }
            offsets.append(file.id)
            bytes += file.bytes
        }
        flush()
        return result
    }

    /// Recheck each selected file and its original folder chain before opening
    /// the next review sheet. A replaced folder must not redirect a whole batch.
    public func validatedURLs(_ offsets: Set<Int>) throws -> [URL] {
        try Task.checkCancellation()
        guard !offsets.isEmpty, offsets.count <= Self.maxFiles else {
            throw LibraryError.invalid("Select 1 to 300 files for review.")
        }
        let changed = LibraryError.invalid("A file or folder changed after listing. Refresh the list and choose the files again.")
        var bytes = 0
        var checked = Set<URL>()
        var result = [URL]()
        for id in offsets.sorted() {
            try Task.checkCancellation()
            guard files.indices.contains(id) else { throw changed }
            let file = files[id]
            for parent in file.parents where checked.insert(parent.url).inserted {
                guard let metadata = try? FolderMetadata.read(parent.url),
                      metadata.directory, metadata.identity == parent.identity else { throw changed }
            }
            guard let metadata = try? FolderMetadata.read(file.url), metadata == file.metadata else { throw changed }
            bytes += metadata.bytes
            guard bytes <= Self.maxBytes else { throw LibraryError.invalid("Select up to 512 MiB per batch.") }
            var url = file.url
            url.removeAllCachedResourceValues()
            result.append(url)
        }
        return result
    }
}

private struct FolderIdentity: Hashable, Sendable {
    let device: dev_t
    let inode: ino_t
}

private struct FolderAncestor: Sendable {
    let url: URL
    let identity: FolderIdentity
}

private enum FolderSkip: Error {
    case reason(FolderImport.Reason)
}

private struct FolderMetadata: Equatable, Sendable {
    let identity: FolderIdentity
    let directory: Bool
    let bytes, seconds, nanoseconds: Int

    static func read(_ url: URL) throws -> FolderMetadata {
        // Do not reuse URL resource values cached during an earlier listing.
        let fresh = URL(fileURLWithPath: url.path, isDirectory: false)
        var info = stat()
        guard fresh.withUnsafeFileSystemRepresentation({ path in path.map { lstat($0, &info) } }) == 0 else {
            throw FolderSkip.reason(.unavailable)
        }
        let mode = info.st_mode & S_IFMT
        guard mode != S_IFLNK else { throw FolderSkip.reason(.link) }
        guard mode == S_IFDIR || mode == S_IFREG else { throw FolderSkip.reason(.special) }
        let flags = try fresh.resourceValues(forKeys: [.isHiddenKey, .isAliasFileKey, .isPackageKey, .isReadableKey])
        guard flags.isHidden != true else { throw FolderSkip.reason(.hidden) }
        guard flags.isAliasFile != true else { throw FolderSkip.reason(.link) }
        guard flags.isPackage != true else { throw FolderSkip.reason(.package) }
        guard flags.isReadable != false else { throw FolderSkip.reason(.unavailable) }
        let directory = mode == S_IFDIR
        guard directory || info.st_size > 0 else { throw FolderSkip.reason(.empty) }
        guard directory || info.st_size <= FolderImport.maxBytes else { throw FolderSkip.reason(.large) }
        return .init(identity: .init(device: info.st_dev, inode: info.st_ino), directory: directory,
                     bytes: directory ? 0 : Int(info.st_size),
                     seconds: info.st_mtimespec.tv_sec, nanoseconds: info.st_mtimespec.tv_nsec)
    }
}

private final class FolderScanner {
    typealias Reason = FolderImport.Reason
    typealias File = FolderImport.File
    private struct Pending {
        let url: URL
        let path: String
        let parents: [FolderAncestor]
    }
    private let nested: Bool
    private let excluded: [String]
    private let progress: @Sendable (Int) -> Void
    private var visited = 0, checked = 0, textBytes = 0
    private var seen = Set<FolderIdentity>()
    private var files = [File]()
    private var folders = [Pending]()
    private var counts = [Reason: Int]()
    private var examples = [Reason: [String]]()
    private let tooMany = LibraryError.invalid("This selection is too large to list safely. Choose a smaller folder or leave out subfolders.")

    init(nested: Bool, excluding: [URL], progress: @escaping @Sendable (Int) -> Void) {
        self.nested = nested
        self.excluded = excluding.filter(\.isFileURL).map { Self.comparisonPath($0.standardizedFileURL) }
        self.progress = progress
    }

    private static func comparisonPath(_ url: URL) -> String {
        // Darwin spells these system-level aliases both ways. Compare without
        // resolving user-supplied symlinks or following a Finder alias.
        let path = url.path.lowercased()
        if path.hasPrefix("/private/var/") || path.hasPrefix("/private/tmp/") {
            return String(path.dropFirst("/private".count))
        }
        return path
    }

    private func visit() throws {
        try Task.checkCancellation()
        visited += 1
        guard visited <= FolderImport.maxEntries else { throw tooMany }
    }

    private func skip(_ reason: Reason, _ path: String) {
        counts[reason, default: 0] += 1
        if ![.hidden, .protected, .link].contains(reason), examples[reason, default: []].count < 2 {
            examples[reason, default: []].append(path)
        }
    }

    func scan(_ urls: [URL]) throws -> FolderImport {
        // Register directly selected files before discovering copies in a folder.
        var labels = [String: Int]()
        for url in urls {
            try visit()
            guard url.isFileURL, (url.host ?? "").isEmpty, url.pathComponents.count > 1 else {
                skip(.unavailable, "Unavailable selection")
                continue
            }
            let name = url.lastPathComponent
            labels[name, default: 0] += 1
            let n = labels[name, default: 0]
            let label = n == 1 ? name : "Selection \(n)/\(name)"
            try autoreleasepool {
                try consider(url.standardizedFileURL, path: label, parents: [])
            }
        }
        var index = 0
        while index < folders.count {
            try Task.checkCancellation()
            let folder = folders[index]
            index += 1
            try list(folder)
        }
        try files.sort {
            if Task.isCancelled { throw CancellationError() }
            let order = $0.path.localizedStandardCompare($1.path)
            return order == .orderedSame ? $0.url.path < $1.url.path : order == .orderedAscending
        }
        let sorted = files.enumerated().map { i, f in
            File(id: i, url: f.url, path: f.path, category: f.category, bytes: f.bytes,
                 search: f.search, metadata: f.metadata, parents: f.parents)
        }
        let skipped = Reason.allCases.compactMap { reason -> FolderImport.Skipped? in
            guard let count = counts[reason] else { return nil }
            return .init(reason: reason, count: count, examples: examples[reason] ?? [])
        }
        try Task.checkCancellation()
        return FolderImport(files: sorted, skipped: skipped, visited: visited, hasFolders: !folders.isEmpty)
    }

    private func consider(_ url: URL, path: String, parents: [FolderAncestor]) throws {
        try Task.checkCancellation()
        // Listing a directory's names can be much faster than checking their
        // metadata. Report progress during the latter pass, including direct drops.
        checked += 1
        if checked & 63 == 0 { progress(checked) }
        let name = url.lastPathComponent.lowercased()
        let ext = url.pathExtension.lowercased()
        guard !name.hasPrefix(".") && name != "__macosx" else { skip(.hidden, path); return }
        guard !Self.isBackup(name) else { skip(.protected, path); return }
        let fullPath = Self.comparisonPath(url)
        guard !excluded.contains(where: { $0 == fullPath || fullPath.hasPrefix($0 + "/") }) else {
            skip(.protected, path)
            return
        }
        let metadata: FolderMetadata
        do { metadata = try FolderMetadata.read(url) }
        catch FolderSkip.reason(let reason) { skip(reason, path); return }
        catch { skip(.unavailable, path); return }
        if let parent = parents.last, metadata.identity.device != parent.identity.device {
            skip(.special, path)
            return
        }
        if metadata.directory {
            if let reason = Self.blockedFolder(name) { skip(reason, path); return }
            if !parents.isEmpty && !nested { skip(.subfolder, path); return }
            if parents.count > FolderImport.maxDepth { skip(.deep, path); return }
            guard seen.insert(metadata.identity).inserted else { skip(.repeated, path); return }
            guard folders.count < 2_000 else { throw tooMany }
            folders.append(Pending(url: url, path: path, parents: parents + [.init(url: url, identity: metadata.identity)]))
        } else {
            guard let category = FolderImport.Category(ext: ext, explicit: parents.isEmpty) else {
                skip(.unknown, path)
                return
            }
            guard seen.insert(metadata.identity).inserted else { skip(.repeated, path); return }
            textBytes += path.utf8.count
            guard textBytes <= 12 * 1024 * 1024 else { throw tooMany }
            files.append(File(id: files.count, url: url, path: path, category: category, bytes: metadata.bytes,
                              search: (path + " " + category.rawValue).keyForm, metadata: metadata, parents: parents))
        }
    }

    private func list(_ folder: Pending) throws {
        for parent in folder.parents {
            guard let metadata = try? FolderMetadata.read(parent.url), metadata.directory,
                  metadata.identity == parent.identity else { skip(.unavailable, folder.path); return }
        }
        // Enumerate one level at a time. A project marker or DICOMDIR can appear
        // last, so classify the folder before considering any of its children.
        var failed = false
        guard let contents = FileManager.default.enumerator(at: folder.url, includingPropertiesForKeys: [],
                options: [.skipsSubdirectoryDescendants, .skipsPackageDescendants], errorHandler: { _,_ in
                    failed = true
                    return false
                }) else { skip(.unavailable, folder.path); return }
        var children = [URL]()
        for case let child as URL in contents {
            try visit()
            let name = child.lastPathComponent.lowercased()
            if let reason = Self.marker(name) { skip(reason, folder.path); return }
            // Foundation may canonicalize /var to /private/var. Keep the
            // spelling of the selected root so protected subpaths still match.
            children.append(folder.url.appendingPathComponent(child.lastPathComponent, isDirectory: child.hasDirectoryPath))
        }
        guard !failed, let current = try? FolderMetadata.read(folder.url),
              current.directory, current.identity == folder.parents.last?.identity else {
            skip(.unavailable, folder.path)
            return
        }
        for child in children {
            try autoreleasepool {
                try consider(child, path: folder.path + "/" + child.lastPathComponent, parents: folder.parents)
            }
        }
    }

    private static func isBackup(_ name: String) -> Bool {
        name == "current" || name.hasSuffix(".linden") || name.contains(".linden-") || name.contains(".linden.") ||
        name.hasSuffix(".mendgrove") || name.contains(".mendgrove-") || name.contains(".mendgrove.") ||
        [".sqlite", ".sqlite3", ".db", "-journal", "-wal", "-shm", ".bak", ".backup", ".lock"].contains { name.hasSuffix($0) }
    }

    private static func marker(_ name: String) -> Reason? {
        if ["dicomdir", "dicomdir.", "dicom.dir"].contains(name) { return .study }
        if [".git", ".svn", ".hg", "package.swift", "package.json", "cargo.toml", "pyproject.toml",
            "go.mod", "cmakelists.txt", "podfile"].contains(name) || name.hasSuffix(".xcodeproj") { return .project }
        return nil
    }

    private static func blockedFolder(_ name: String) -> Reason? {
        if ["app", "appex", "bundle", "pkg", "photoslibrary", "xcodeproj", "xcworkspace",
            "framework", "playground", "pages", "numbers", "rtfd", "plugin", "dsym"].contains((name as NSString).pathExtension) {
            return .package
        }
        if ["node_modules", "vendor", "__pycache__", "src", "source", "sources", "deriveddata",
            "build", "dist", "venv", "pods"].contains(name) { return .project }
        if ["dicom", "dicomdata", "dicomfiles", "dicomdir", "study", "series"].contains(name) ||
            name.range(of: #"^(study|series)[ _-]*[0-9]+$"#, options: .regularExpression) != nil { return .study }
        return nil
    }
}
