import Darwin
import Foundation
import zlib

/// A deliberately narrow ZIP profile for locally selected DICOM instances.
/// The only paths emitted are DICOM/<original basename>. Reading an archive
/// never opens a path from the archive or extracts anything to disk.
public struct StudyArchive: Sendable {
    public static let maximumEntries = 20_000
    public static let maximumFileBytes = 128 << 20
    public static let maximumBytes = 512 << 20

    public struct Entry: Sendable {
        /// The original basename, without the common DICOM/ prefix.
        public let name: String
        public let size: Int
        public let index: Int
        fileprivate let offset: Int
        fileprivate let checksum: UInt32
    }
    public let entries: [Entry]
    private let bytes: Data

    public static func pack(_ files: [URL]) throws -> Data {
        try Plan(files).pack()
    }

    /// Validate every structural byte. Payload checks are lazy so opening a
    /// single image does not scan hundreds of megabytes of unrelated images.
    public init(_ data: Data) throws {
        try Task.checkCancellation()
        guard data.count <= Self.maximumBytes else { throw Issue.tooLarge }
        guard data.count >= ZIP.footer else { throw Issue.invalid }
        self.bytes = data
        entries = try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> [Entry] in
            func short(_ position: Int) -> Int {
                Int(UInt16(littleEndian: raw.loadUnaligned(fromByteOffset: position, as: UInt16.self)))
            }
            func word(_ position: Int) -> UInt32 {
                UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: position, as: UInt32.self))
            }

            let end = raw.count - ZIP.footer
            let count = short(end + 10)
            let directory = Int(word(end + 16))
            guard (1...Self.maximumEntries).contains(count),
                  directory >= count * ZIP.local, directory <= end - count * ZIP.central,
                  raw[end...].elementsEqual(ZIP.end(count, directory, end - directory)) else {
                throw Issue.invalid
            }
            var entries: [Entry] = []
            entries.reserveCapacity(count)
            var seen = Set<String>()
            var local = 0, central = directory
            for index in 0..<count {
                try Task.checkCancellation()
                guard local <= directory - ZIP.local, central <= end - ZIP.central else { throw Issue.invalid }
                let length = short(local + 26)
                let size = Int(word(local + 22))
                let checksum = word(local + 14)
                let offset = local + ZIP.local + length
                let next = central + ZIP.central + length
                guard (1...Self.maximumFileBytes).contains(size),
                      length <= ZIP.folder.count + 255, offset <= directory - size, next <= end else {
                    throw Issue.invalid
                }
                let path = Array(raw[(local + ZIP.local)..<offset])
                guard path.starts(with: ZIP.folder),
                      let name = String(bytes: path.dropFirst(ZIP.folder.count), encoding: .utf8) else {
                    throw Issue.invalid
                }
                try ZIP.accept(name, seen: &seen)
                // Require the exact generated headers in both places, including
                // flags, attributes, order, checksums, sizes, paths and offsets.
                guard raw[local..<offset].elementsEqual(ZIP.header(path, size, checksum)),
                      raw[central..<next].elementsEqual(ZIP.header(path, size, checksum, local: local)) else {
                    throw Issue.invalid
                }
                entries.append(Entry(name: name, size: size, index: index, offset: offset, checksum: checksum))
                local = offset + size
                central = next
            }
            guard local == directory, central == end else { throw Issue.invalid }
            return entries
        }
    }

    public func data(at index: Int) throws -> Data {
        guard entries.indices.contains(index) else { throw Issue.index }
        let entry = entries[index]
        return try bytes.withUnsafeBytes { raw in
            try Self.check(entry, in: raw)
            return Data(bytes: raw.baseAddress!.advanced(by: entry.offset), count: entry.size)
        }
    }

    public func verify() throws {
        try bytes.withUnsafeBytes { raw in
            for entry in entries { try Self.check(entry, in: raw) }
        }
    }

    private static func check(_ entry: Entry, in raw: UnsafeRawBufferPointer) throws {
        var checksum = crc32(0, nil, 0)
        let start = raw.baseAddress!.advanced(by: entry.offset).assumingMemoryBound(to: UInt8.self)
        for position in stride(from: 0, to: entry.size, by: ZIP.chunk) {
            try Task.checkCancellation()
            let amount = min(ZIP.chunk, entry.size - position)
            checksum = crc32(checksum, start.advanced(by: position), uInt(amount))
        }
        guard checksum == entry.checksum else { throw Issue.checksum }
    }

    /// Preflight the complete output size before allocating the sole payload
    /// buffer. Keep only a snapshot of each input's identity and file metadata.
    struct Plan {
        private let sources: [Source]
        private let directory: Int
        private let length: Int

        init(_ files: [URL]) throws {
            try Task.checkCancellation()
            guard (1...StudyArchive.maximumEntries).contains(files.count) else { throw Issue.count }
            var sources: [Source] = []
            sources.reserveCapacity(files.count)
            var seen = Set<String>()
            var local = 0, central = 0
            for url in files {
                try Task.checkCancellation()
                let input = try autoreleasepool { try Source(url, seen: &seen) }
                local += ZIP.local + input.name.count + input.stamp.size
                central += ZIP.central + input.name.count
                guard local + central + ZIP.footer <= StudyArchive.maximumBytes else { throw Issue.tooLarge }
                sources.append(input)
            }
            self.sources = sources
            directory = local
            length = local + central + ZIP.footer
        }

        func pack() throws -> Data {
            try Task.checkCancellation()
            var result = Data(count: length)
            try result.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
                func put(_ header: [UInt8], at start: Int) {
                    let destination = UnsafeMutableRawBufferPointer(rebasing: raw[start..<(start + header.count)])
                    destination.copyBytes(from: header)
                }
                var local = 0, central = directory
                for input in sources {
                    try Task.checkCancellation()
                    let offset = local + ZIP.local + input.name.count
                    let size = input.stamp.size
                    let buffer = UnsafeMutableRawBufferPointer(rebasing: raw[offset..<(offset + size)])
                    let checksum = try input.read(into: buffer)
                    put(ZIP.header(input.name, size, checksum), at: local)
                    put(ZIP.header(input.name, size, checksum, local: local), at: central)
                    local = offset + size
                    central += ZIP.central + input.name.count
                }
                put(ZIP.end(sources.count, directory, central - directory), at: central)
            }
            // A previously read file may have been replaced while a later one
            // was being copied. Recheck each path as well as the open handles.
            for input in sources {
                try Task.checkCancellation()
                try input.recheck()
            }
            return result
        }
    }

    private struct Stamp: Equatable {
        let device: dev_t
        let inode: ino_t
        let size: Int
        let modified, modifiedNS, changed, changedNS: Int
        init(_ fd: Int32) throws {
            var info = stat()
            guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
                  info.st_nlink == 1, info.st_size > 0 else { throw Issue.input }
            guard info.st_size <= StudyArchive.maximumFileBytes else { throw Issue.fileSize }
            device = info.st_dev
            inode = info.st_ino
            size = Int(info.st_size)
            modified = info.st_mtimespec.tv_sec
            modifiedNS = info.st_mtimespec.tv_nsec
            changed = info.st_ctimespec.tv_sec
            changedNS = info.st_ctimespec.tv_nsec
        }
    }

    private struct Source {
        let path: String
        let name: [UInt8]
        let stamp: Stamp

        init(_ url: URL, seen: inout Set<String>) throws {
            guard url.isFileURL, [nil, "", "localhost"].contains(url.host), !url.hasDirectoryPath,
                  url.query == nil, url.fragment == nil, url.user == nil, url.password == nil, url.port == nil,
                  !url.path(percentEncoded: true).lowercased().contains("%2f") else { throw Issue.input }
            let original = url.path(percentEncoded: false)
            let parts = original.split(separator: "/", omittingEmptySubsequences: false)
            guard original.hasPrefix("/"), !original.utf8.contains(0), let end = parts.last,
                  parts.dropFirst().allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { throw Issue.input }
            let leaf = String(end)
            try ZIP.accept(leaf, seen: &seen)
            name = ZIP.folder + leaf.utf8
            // macOS exposes these two system directories via fixed root aliases.
            // Never resolve arbitrary user paths through symlinks.
            let path = original.hasPrefix("/tmp/") || original.hasPrefix("/var/") ? "/private" + original : original
            self.path = path
            stamp = try Self.withFile(path) { fd in
                let stamp = try Stamp(fd)
                let fresh = URL(fileURLWithPath: path, isDirectory: false)
                guard let flags = try? fresh.resourceValues(forKeys: [.isAliasFileKey, .volumeIsLocalKey]),
                      flags.isAliasFile != true, flags.volumeIsLocal == true else { throw Issue.input }
                return stamp
            }
        }

        private static func withFile<T>(_ path: String, _ work: (Int32) throws -> T) throws -> T {
            let fd = Darwin.open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOCTTY | O_NOFOLLOW_ANY)
            guard fd >= 0 else { throw Issue.input }
            defer { _ = Darwin.close(fd) }
            return try work(fd)
        }

        func recheck() throws {
            try Self.withFile(path) { fd in
                guard try Stamp(fd) == stamp else { throw Issue.changed }
            }
        }

        func read(into buffer: UnsafeMutableRawBufferPointer) throws -> UInt32 {
            try Self.withFile(path) { fd in
                guard try Stamp(fd) == stamp else { throw Issue.changed }
                var offset = 0, checksum = crc32(0, nil, 0)
                while offset < buffer.count {
                    try Task.checkCancellation()
                    let address = buffer.baseAddress!.advanced(by: offset)
                    let amount = Darwin.read(fd, address, min(ZIP.chunk, buffer.count - offset))
                    if amount < 0 && errno == EINTR { continue }
                    guard amount > 0 else { throw Issue.changed }
                    checksum = crc32(checksum, address.assumingMemoryBound(to: UInt8.self), uInt(amount))
                    offset += amount
                }
                guard try Stamp(fd) == stamp else { throw Issue.changed }
                return UInt32(checksum)
            }
        }
    }

    private enum ZIP {
        static let local = 30, central = 46, footer = 22
        static let folder = Array("DICOM/".utf8)
        static let chunk = 1 << 20
        private static let forbidden = CharacterSet.controlCharacters
            .union(CharacterSet(charactersIn: "/\\:*?\"<>|\u{2028}\u{2029}"))
        private static let devices: Set<String> = ["con", "prn", "aux", "nul", "clock$",
            "com1", "com2", "com3", "com4", "com5", "com6", "com7", "com8", "com9",
            "lpt1", "lpt2", "lpt3", "lpt4", "lpt5", "lpt6", "lpt7", "lpt8", "lpt9"]

        static func accept(_ name: String, seen: inout Set<String>) throws {
            let normalized = name.precomposedStringWithCompatibilityMapping.lowercased()
            guard (1...255).contains(name.utf8.count), normalized.first?.isWhitespace == false,
                  !normalized.hasPrefix("."), normalized.rangeOfCharacter(from: forbidden) == nil,
                  !normalized.contains("%2f"), !normalized.contains("%5c"), !normalized.contains("%00"),
                  let ext = name.lastIndex(of: "."), name.startIndex != ext,
                  ["dcm", "dic", "dicom"].contains(name[name.index(after: ext)...].lowercased()),
                  let base = normalized.split(separator: ".").first,
                  !devices.contains(base.trimmingCharacters(in: .whitespaces)) else { throw Issue.name }
            guard seen.insert(normalized).inserted else { throw Issue.duplicate }
        }

        /// Stored UTF-8, fixed DOS epoch, no comments, extras, descriptors or
        /// source timestamps. The central file mode is a regular owner-only file.
        static func header(_ path: [UInt8], _ size: Int, _ checksum: UInt32, local: Int? = nil) -> [UInt8] {
            var bytes = [UInt8]()
            bytes.reserveCapacity((local == nil ? Self.local : central) + path.count)
            bytes.study32(local == nil ? 0x04034b50 : 0x02014b50)
            if local != nil { bytes.study16(0x0314) }
            bytes.study16(20)
            bytes.study16(0x0800)
            bytes.study16(0)
            bytes.study16(0)
            bytes.study16(0x0021)
            bytes.study32(Int(checksum))
            bytes.study32(size)
            bytes.study32(size)
            bytes.study16(path.count)
            bytes.study16(0)
            if let local {
                bytes.study16(0)
                bytes.study16(0)
                bytes.study16(0)
                bytes.study32(0o100600 << 16)
                bytes.study32(local)
            }
            bytes.append(contentsOf: path)
            return bytes
        }

        static func end(_ count: Int, _ offset: Int, _ size: Int) -> [UInt8] {
            var bytes = [UInt8]()
            bytes.reserveCapacity(footer)
            bytes.study32(0x06054b50)
            bytes.study16(0)
            bytes.study16(0)
            bytes.study16(count)
            bytes.study16(count)
            bytes.study32(size)
            bytes.study32(offset)
            bytes.study16(0)
            return bytes
        }
    }

    private enum Issue: LocalizedError {
        case count, input, name, duplicate, changed, fileSize, tooLarge, invalid, index, checksum
        var errorDescription: String? {
            switch self {
            case .count: "Choose between 1 and 20,000 DICOM files for one study."
            case .input: "Choose nonempty, regular DICOM files on a local drive. Aliases and links are unsupported."
            case .name: "Use a safe filename ending in .dcm, .dic or .dicom."
            case .duplicate: "Two images have the same filename. Choose files with distinct names."
            case .changed: "A study file changed while it was being read. Select the files again."
            case .fileSize: "Each study image must be at most 128 MiB."
            case .tooLarge: "The complete study ZIP must fit within 512 MiB. Choose fewer images."
            case .invalid: "This file is incomplete or isn’t a supported Mendgrove study archive."
            case .index: "That study image is unavailable."
            case .checksum: "An image in this study failed its checksum."
            }
        }
    }
}

private extension Array where Element == UInt8 {
    mutating func study16(_ value: Int) {
        append(UInt8(truncatingIfNeeded: value))
        append(UInt8(truncatingIfNeeded: value >> 8))
    }
    mutating func study32(_ value: Int) {
        study16(value)
        study16(value >> 16)
    }
}
