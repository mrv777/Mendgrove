import Foundation
import CryptoKit
import zlib

/// A verified directory can distinguish an ordinary unsupported ZIP from an
/// account archive. Before that point, never offer the ZIP as a fallback.
public struct StructuredArchiveIssue: LocalizedError, Sendable {
    public let errorDescription: String?
    public let canOfferOriginal: Bool
}

/// A classic ZIP subset for Apple Health and wearable exports. Member names are
/// compared in memory only, never used as filesystem paths or saved in notes.
enum StructuredHealthZIP {
    private static let unsupported = ImportIssue("Choose a single unencrypted ZIP with regular files. ZIP64, split archives and links aren’t supported.")
    private static let ambiguous = ImportIssue("Choose an Apple Health ZIP containing exactly one export.xml at the top level or in apple_health_export.")
    private static let tooLarge = ImportIssue("This ZIP exceeds the size or compression limits. Choose a smaller export or an individual file.")
    fileprivate static let damaged = ImportIssue("This ZIP is incomplete or damaged. Transfer it again or choose an individual file.")
    private static let metadataLimit = 16 * 1024 * 1024
    private static let xmlPaths = ["export.xml", "apple_health_export/export.xml"].map { Data($0.utf8) }

    static func read(_ url: URL, size: Int) throws -> StructuredResult {
        guard size < 1 << 32 else { throw tooLarge }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let selection = try locate(in: file, size: size)
        do {
            if selection.takeout {
                guard selection.apple.isEmpty, selection.watches.isEmpty, !selection.garminAccount else {
                    throw ImportIssue("This ZIP mixes Takeout with Apple Health, Garmin or activity files. Choose a separate Fitbit export.")
                }
                guard !selection.fitbit.isEmpty else {
                    throw ImportIssue("No supported Fitbit data found. Choose a Fitbit or Google Health Takeout ZIP with dated steps, heart rate or sleep files.")
                }
                return try readFitbit(selection.fitbit, file: file)
            }
            guard selection.apple.isEmpty || (selection.watches.isEmpty && !selection.garminAccount) else {
                throw ImportIssue("This ZIP contains both Apple Health and smartwatch records. Choose separate exports to avoid mixing sources.")
            }
            if !selection.watches.isEmpty { return try readWearables(selection, file: file) }
            if selection.activityArchives {
                throw ImportIssue("Choose an activity ZIP inside DI_CONNECT → DI-Connect-Fitness-Uploaded-Files. Nested ZIPs stay closed.")
            }
            guard !selection.apple.isEmpty else {
                throw ImportIssue("No Apple Health export.xml, FIT, TCX, Garmin Connect or Fitbit Takeout data found. If activities are in a second ZIP, choose that archive directly.")
            }
            guard selection.apple.count == 1, let xml = selection.apple.first else { throw ambiguous }
            return try readApple(xml, file: file)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw StructuredArchiveIssue(errorDescription: error.localizedDescription,
                canOfferOriginal: !selection.takeout && !selection.garminAccount && size <= VaultStore.maximumAttachmentBytes)
        }
    }

    private static func readApple(_ entry: Located, file: FileHandle) throws -> StructuredResult {
        try entry.checkRatio()
        try file.seek(toOffset: UInt64(entry.offset))
        let input = try HealthMemberStream(file: file, member: entry.member)
        try input.skipProlog()
        let result: StructuredResult
        do { result = try StructuredXML.parse(input, healthOnly: true) }
        catch { throw input.streamError ?? error }
        // XMLParser may report success even when the last read returned -1.
        if let error = input.streamError { throw error }
        guard input.verified else { throw damaged }
        return result
    }

    private struct Located {
        let member: Member
        let offset: Int
        func checkRatio() throws {
            guard member.plain > 0, member.packed > 0 else {
                throw ImportIssue("An export inside the ZIP is empty. Choose the individual nonempty files.")
            }
            guard member.plain <= member.packed * 250 + (1 << 20) else { throw tooLarge }
        }
    }

    private struct WearableEntry {
        let located: Located
        let kind: StructuredWearableSource
    }

    private struct FitbitEntry {
        let located: Located
        let series: FitbitImport.Series
        let csv: Bool
    }

    private struct Selection {
        var apple = [Located]()
        var watches = [WearableEntry]()
        var fitbit = [FitbitEntry]()
        var takeout = false
        var garminAccount = false
        var activityArchives = false
        private static let products: Set<String> = ["fitbit", "google health"]
        private static let jsonFolders: Set<String> = ["global export data", "physical activity", "heart rate", "sleep"]
        private static let csvFolders: Set<String> = ["physical activity_googledata", "health fitness data_googledata"]
        private var productRoot: String?
        private var takeoutRoot: String?

        mutating func add(_ entry: Located) throws {
            if xmlPaths.contains(entry.member.path) { apple.append(entry); return }
            let path = String(decoding: entry.member.path, as: UTF8.self)
            let parts = path.split(separator: "/")
            guard let leaf = parts.last, !parts.contains(where: { $0.hasPrefix(".") || $0.lowercased() == "__macosx" }) else { return }
            if let root = parts.firstIndex(where: { $0.lowercased() == "di_connect" }) {
                garminAccount = true
                if parts.indices.contains(root + 1),
                   parts[root + 1].lowercased() == "di-connect-fitness-uploaded-files",
                   leaf.lowercased().hasSuffix(".zip") { activityArchives = true }
            }
            let product: Int
            if let marker = parts.firstIndex(where: { $0.lowercased() == "takeout" }) {
                takeout = true
                // A single wrapper may contain the Takeout folder. Never treat
                // a copy inside Drive, Photos or another service as a source.
                guard marker <= 1 else { throw multipleAccounts }
                let root = parts[...marker].joined(separator: "/")
                guard takeoutRoot == nil || takeoutRoot == root else { throw multipleAccounts }
                takeoutRoot = root
                product = marker + 1
            } else {
                // Two product folders copied under different names must not
                // turn into a partial import or a prompt to attach both.
                if let nested = parts.dropFirst().firstIndex(where: { Self.products.contains($0.lowercased()) }),
                   parts.indices.contains(nested + 1) {
                    let category = parts[nested + 1].lowercased()
                    if Self.jsonFolders.contains(category) || Self.csvFolders.contains(category) {
                        throw multipleAccounts
                    }
                }
                product = 0
            }
            guard parts.indices.contains(product) else { return }
            let folder = parts.indices.contains(product + 1) ? parts[product + 1].lowercased() : ""
            let jsonFolder = Self.jsonFolders.contains(folder), csvFolder = Self.csvFolders.contains(folder)
            if Self.products.contains(parts[product].lowercased()), product > 0 || jsonFolder || csvFolder || folder == "profile" {
                takeout = true
                let root = parts[...product].joined(separator: "/")
                guard productRoot == nil || productRoot == root else { throw multipleAccounts }
                productRoot = root
                if !path.hasSuffix("/"), jsonFolder, parts.count == product + 3,
                   let series = FitbitImport.Series(filename: String(leaf)),
                   folder != "sleep" || series == .sleep, folder != "heart rate" || series == .pulse {
                    fitbit.append(FitbitEntry(located: entry, series: series, csv: false))
                    return
                }
                if !path.hasSuffix("/"), csvFolder, (product + 3...product + 4).contains(parts.count),
                   let series = FitbitImport.Series(googleCSV: String(leaf)),
                   series.acceptsGoogleFolder(folder, subfolder: parts.count == product + 4 ? parts[product + 2].lowercased() : nil) {
                    fitbit.append(FitbitEntry(located: entry, series: series, csv: true))
                    return
                }
            }
            if let kind = wearableSource(entry.member.path) {
                watches.append(WearableEntry(located: entry, kind: kind))
            }
        }

        private var multipleAccounts: ImportIssue {
            ImportIssue("This ZIP has multiple or nested Takeout account folders. Choose one person’s Fitbit export at a time.")
        }
    }

    private static func checkWatchFiles<S: Collection>(_ entries: S, fitbit: Bool) throws where S.Element == Located {
        let megabytes = fitbit ? 32 : 64
        let limit = ImportIssue("Choose a smaller smartwatch export. A ZIP can contain up to 10,000 selected files, \(megabytes) MiB each and 512 MiB uncompressed in total.")
        guard entries.count <= 10_000 else { throw limit }
        var total = 0, paths = Set<String>()
        for entry in entries {
            try Task.checkCancellation()
            total += entry.member.plain
            guard total <= 512 << 20, entry.member.plain <= megabytes << 20 else { throw limit }
            try entry.checkRatio()
            let path = String(decoding: entry.member.path, as: UTF8.self).lowercased()
            guard paths.insert(path).inserted else {
                throw ImportIssue("Duplicate smartwatch file paths in this ZIP. Choose a single export or individual files.")
            }
        }
    }

    private static func readFitbit(_ candidates: [FitbitEntry], file: FileHandle) throws -> StructuredResult {
        // JSON wall-clock samples cannot be aligned to UTC spreadsheet
        // instants. Use a single representation of each metric throughout.
        let google = Set(candidates.filter(\.csv).map(\.series))
        let selected = candidates.filter { $0.csv || !google.contains($0.series) }
        try checkWatchFiles(selected.lazy.map(\.located), fitbit: true)
        let reader = FitbitImport.Reader(archive: true)
        if selected.count != candidates.count { reader.warnLegacyOverlap() }
        var seen = [FitbitImport.Series: Set<SHA256.Digest>]()
        for entry in selected {
            try Task.checkCancellation()
            try autoreleasepool {
                try file.seek(toOffset: UInt64(entry.located.offset))
                let stream = try HealthMemberStream(file: file, member: entry.located.member)
                let bytes = try stream.payload()
                guard seen[entry.series, default: []].insert(SHA256.hash(data: bytes)).inserted else {
                    reader.repeatedFile()
                    return
                }
                if entry.csv {
                    guard let text = String(data: bytes, encoding: .utf8), try reader.addCSV(text, series: entry.series) else {
                        throw ImportIssue("Unsupported Google Health spreadsheet in this ZIP. Choose individual files with their original headers.")
                    }
                } else {
                    try reader.add(bytes, series: entry.series)
                }
            }
        }
        return try reader.finish()
    }

    private static func readWearables(_ selection: Selection, file: FileHandle) throws -> StructuredResult {
        let candidates = selection.watches
        let summaries = candidates.contains { $0.kind.summary }
        let selected = candidates.filter { $0.kind.summary == summaries }
        try checkWatchFiles(selected.lazy.map(\.located), fitbit: false)
        if summaries {
            var accountFolder: String?
            for entry in selected {
                try Task.checkCancellation()
                let path = String(decoding: entry.located.member.path, as: UTF8.self)
                // A wrapper directory is common. Two wrappers can be two accounts.
                let root = path.split(separator: "/").dropLast(2).joined(separator: "/")
                guard accountFolder == nil || accountFolder == root else {
                    throw ImportIssue("This ZIP has multiple Garmin account folders. Choose one person’s export at a time.")
                }
                accountFolder = root
            }
        }

        let drafts = ImportDrafts(), reader = WearableImport(drafts)
        if selection.garminAccount { drafts.disallowOriginal() }
        if selection.activityArchives {
            drafts.warn("For workouts, separately choose an activity ZIP from DI_CONNECT → DI-Connect-Fitness-Uploaded-Files. Nested ZIPs stay closed.")
        }
        if candidates.count != selected.count {
            drafts.warn("Using Garmin daily and sleep summaries. Import FIT or TCX activities separately to avoid overlapping data.")
        }
        if selected.count > 1 {
            drafts.warn("This ZIP combines several files. Check that they all belong to the same person.")
        }
        var seen = [StructuredWearableSource: Set<SHA256.Digest>]()
        for entry in selected {
            try Task.checkCancellation()
            try autoreleasepool {
                try file.seek(toOffset: UInt64(entry.located.offset))
                let stream = try HealthMemberStream(file: file, member: entry.located.member)
                let bytes = try stream.payload()
                // A renamed copy must still be valid for its declared format.
                guard seen[entry.kind, default: []].insert(SHA256.hash(data: bytes)).inserted else {
                    drafts.count("Skipped identical copies of smartwatch files")
                    return
                }
                try entry.kind.read(bytes, into: reader)
            }
        }
        try reader.finish()
        var result = try drafts.result()
        result.sourceFormat = Set(selected.map { $0.kind.label }).sorted().joined(separator: " + ")
        return result
    }

    fileprivate struct Member {
        let path: Data
        let version, flags, method, crc, packed, plain, offset: Int
        var descriptor: Bool { flags & 8 != 0 }
    }

    /// Classic ZIP, PKWARE APPNOTE sections 4.3.7–4.3.16. Validate both directories,
    /// including descriptors, before reading any compressed bytes.
    private static func locate(in file: FileHandle, size: Int) throws -> Selection {
        guard size >= 22 else { throw damaged }
        let tailOffset = max(0, size - 22 - 65_535)
        let tail = try file.zipBytes(at: tailOffset, count: size - tailOffset)
        let ends = (0...(tail.count - 22)).filter { index in
            tail[index] == 0x50 && tail.zip32(index) == 0x06054b50 && index + 22 + tail.zip16(index + 20) == tail.count
        }
        guard ends.count == 1, let end = ends.first else { throw damaged }
        let count = tail.zip16(end + 10)
        let length = tail.zip32(end + 12), start = tail.zip32(end + 16)
        guard tail.zip32(end + 4) == 0, count > 0, count < 0xffff, count == tail.zip16(end + 8),
              length != 0xffffffff, start != 0xffffffff else { throw unsupported }
        guard length <= metadataLimit else { throw tooLarge }
        guard start + length == tailOffset + end, count * 46 <= length else { throw damaged }
        let directory = try file.zipBytes(at: start, count: length)
        var entries: [Member] = []
        var cursor = 0
        for _ in 0..<count {
            try Task.checkCancellation()
            let i = cursor
            guard i + 46 <= length, directory.zip32(i) == 0x02014b50 else { throw damaged }
            let nameEnd = i + 46 + directory.zip16(i + 28)
            let extraEnd = nameEnd + directory.zip16(i + 30)
            cursor = extraEnd + directory.zip16(i + 32)
            guard cursor <= length, directory.zip16(i + 28) <= 4096 else { throw damaged }
            try checkExtra(directory, in: nameEnd..<extraEnd)
            let entry = Member(path: directory.subdata(in: (i + 46)..<nameEnd), version: directory.zip16(i + 6),
                               flags: directory.zip16(i + 8), method: directory.zip16(i + 10),
                               crc: directory.zip32(i + 16), packed: directory.zip32(i + 20),
                               plain: directory.zip32(i + 24), offset: directory.zip32(i + 42))
            guard (10...20).contains(entry.version), entry.flags & ~0x080e == 0,
                  entry.method == 8 || (entry.method == 0 && entry.flags & 6 == 0),
                  directory.zip16(i + 34) == 0, entry.offset < start,
                  entry.packed != 0xffffffff, entry.plain != 0xffffffff else { throw unsupported }
            guard entry.method != 0 || entry.packed == entry.plain else { throw damaged }
            try checkPath(entry.path, attributes: directory.zip32(i + 38))
            entries.append(entry)
        }
        guard cursor == length else { throw damaged }
        entries.sort { $0.offset < $1.offset }
        guard entries.first?.offset == 0 else { throw damaged }
        var localBytes = 0, result = Selection()
        for (i, entry) in entries.enumerated() {
            try Task.checkCancellation()
            let end = i + 1 == entries.count ? start : entries[i + 1].offset
            let offset = try checkLocal(entry, file: file, end: end, total: &localBytes)
            try result.add(Located(member: entry, offset: offset))
        }
        return result
    }

    private static func wearableSource(_ path: Data) -> StructuredWearableSource? {
        let name = String(decoding: path, as: UTF8.self).lowercased()
        guard !name.hasSuffix("/") else { return nil }
        let parts = name.split(separator: "/")
        guard let leaf = parts.last, !parts.contains(where: { $0.hasPrefix(".") || $0 == "__macosx" }) else { return nil }
        if leaf.hasSuffix(".fit") { return .fit }
        if leaf.hasSuffix(".tcx") { return .tcx }
        guard parts.count >= 3, parts[parts.count - 3] == "di_connect", leaf.hasSuffix(".json") else { return nil }
        switch parts[parts.count - 2] {
        case "di-connect-aggregator" where leaf.hasPrefix("udsfile_"): return .daily
        case "di-connect-wellness" where leaf.contains("sleepdata"): return .sleep
        default: return nil
        }
    }

    private static func checkPath(_ path: Data, attributes: Int) throws {
        guard var name = String(data: path, encoding: .utf8), !name.isEmpty, !name.contains("\0"),
              !name.contains("\\"), !name.contains(":") else { throw unsupported }
        let directory = name.hasSuffix("/")
        let type = (attributes >> 16) & 0o170000
        guard attributes & 0x08 == 0, type == 0 || type == (directory ? 0o040000 : 0o100000),
              directory || attributes & 0x10 == 0 else { throw unsupported }
        if directory { name.removeLast() }
        let parts = name.split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { throw unsupported }
        if parts.last?.lowercased() == "export.xml", !xmlPaths.contains(path) { throw ambiguous }
    }

    private static func checkExtra(_ data: Data, in range: Range<Int>) throws {
        var i = range.lowerBound
        while i < range.upperBound {
            guard i + 4 <= range.upperBound else { throw damaged }
            // Reject ZIP64, Unix link metadata, Unicode path overrides and AES.
            guard ![0x0001, 0x000d, 0x756e, 0x7075, 0x9901].contains(data.zip16(i)) else { throw unsupported }
            i += 4 + data.zip16(i + 2)
            guard i <= range.upperBound else { throw damaged }
        }
    }

    private static func checkLocal(_ entry: Member, file: FileHandle, end: Int, total: inout Int) throws -> Int {
        guard entry.offset + 30 <= end else { throw damaged }
        let local = try file.zipBytes(at: entry.offset, count: 30)
        guard local.zip32(0) == 0x04034b50, local.zip16(4) == entry.version, local.zip16(6) == entry.flags,
              local.zip16(8) == entry.method, local.zip16(26) == entry.path.count else { throw damaged }
        let fields = [entry.crc, entry.packed, entry.plain]
        for (i, expected) in fields.enumerated() {
            let value = local.zip32(14 + i * 4)
            guard value == expected || (entry.descriptor && value == 0) else { throw damaged }
        }
        let variable = entry.path.count + local.zip16(28)
        let dataStart = entry.offset + 30 + variable
        let dataEnd = dataStart + entry.packed
        let gap = end - dataEnd
        total += 30 + variable
        guard total <= metadataLimit else { throw tooLarge }
        guard entry.descriptor ? (gap == 12 || gap == 16) : gap == 0 else { throw damaged }
        let header = try file.zipBytes(at: entry.offset + 30, count: variable)
        guard header.starts(with: entry.path) else { throw damaged }
        try checkExtra(header, in: entry.path.count..<variable)
        if entry.descriptor {
            let descriptor = try file.zipBytes(at: dataEnd, count: gap)
            guard gap == 12 || descriptor.zip32(0) == 0x08074b50 else { throw damaged }
            for (i, expected) in fields.enumerated() {
                guard descriptor.zip32(gap - 12 + i * 4) == expected else { throw damaged }
            }
        }
        return dataStart
    }
}

private extension FileHandle {
    func zipBytes(at offset: Int, count: Int) throws -> Data {
        try seek(toOffset: UInt64(offset))
        guard let data = try read(upToCount: count), data.count == count else { throw StructuredHealthZIP.damaged }
        return data
    }
}

private extension Data {
    // Called only for a validated, complete fixed-size header or extra field.
    func zip16(_ i: Int) -> Int { Int(self[i]) | Int(self[i + 1]) << 8 }
    func zip32(_ i: Int) -> Int { zip16(i) | zip16(i + 2) << 16 }
}

/// One pass per selected member. XML streams to Foundation's SAX parser. Other
/// readers receive one size-checked, checksum-verified file at a time.
private final class HealthMemberStream: InputStream {
    private let file: FileHandle
    private let member: StructuredHealthZIP.Member
    private let decoder = UnsafeMutablePointer<z_stream>.allocate(capacity: 1)
    private var decoding = false
    private var prefix = Data(), input = Data()
    private var prefixIndex = 0, inputIndex = 0
    private var compressedLeft: Int
    private var produced = 0
    private var checksum = crc32(0, nil, 0)
    private var status: Stream.Status = .notOpen
    private var failure: Error?
    private(set) var verified = false
    private let error = StructuredHealthZIP.damaged
    private let chunkSize = 64 * 1024

    init(file: FileHandle, member: StructuredHealthZIP.Member) throws {
        self.file = file
        self.member = member
        compressedLeft = member.packed
        // zlib holds the address of z_stream across calls. Keep its storage stable.
        decoder.initialize(to: z_stream())
        super.init(data: Data())
        if member.method == 8 {
            guard inflateInit2_(decoder, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
                throw error
            }
            decoding = true
        }
    }

    deinit {
        if decoding { inflateEnd(decoder) }
        decoder.deinitialize(count: 1)
        decoder.deallocate()
    }

    func payload() throws -> Data {
        guard member.plain <= StructuredWearableSource.memberLimit else { throw StructuredHealthZIP.damaged }
        var result = Data()
        result.reserveCapacity(member.plain)
        var scratch = [UInt8](repeating: 0, count: chunkSize)
        while !verified {
            let count = try next(&scratch, capacity: chunkSize)
            result.append(scratch, count: count)
        }
        return result
    }

    func skipProlog() throws {
        var bytes = Data(count: StructuredXML.prologLimit)
        let read = try bytes.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) -> Int in
            guard let start = buffer.bindMemory(to: UInt8.self).baseAddress else { throw error }
            var offset = 0
            while !verified && offset < buffer.count {
                offset += try next(start + offset, capacity: buffer.count - offset)
            }
            return offset
        }
        bytes.count = read
        prefixIndex = try StructuredXML.rootOffset(bytes)
        prefix = bytes
    }

    override var streamStatus: Stream.Status { status }
    override var streamError: Error? { failure }
    override var hasBytesAvailable: Bool { status == .open && (prefixIndex < prefix.count || !verified) }
    override func open() { status = .open }
    override func close() { status = .closed }
    override func getBuffer(_ buffer: UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>,
                            length len: UnsafeMutablePointer<Int>) -> Bool { false }

    override func read(_ buffer: UnsafeMutablePointer<UInt8>, maxLength len: Int) -> Int {
        guard len > 0 else { return 0 }
        if failure != nil { return -1 }
        do {
            try Task.checkCancellation()
            if prefixIndex < prefix.count {
                let n = min(len, prefix.count - prefixIndex)
                prefix.copyBytes(to: buffer, from: prefixIndex..<(prefixIndex + n))
                prefixIndex += n
                return n
            }
            let count = verified ? 0 : try next(buffer, capacity: len)
            if count == 0 { status = .atEnd }
            return count
        } catch {
            failure = error
            status = .error
            return -1
        }
    }

    private func next(_ output: UnsafeMutablePointer<UInt8>, capacity: Int) throws -> Int {
        let limit = min(chunkSize, capacity)
        var written = 0
        var finished = false
        repeat {
            try Task.checkCancellation()
            if inputIndex == input.count && compressedLeft > 0 {
                guard let bytes = try file.read(upToCount: min(compressedLeft, chunkSize)), !bytes.isEmpty else { throw error }
                input = bytes
                inputIndex = 0
                compressedLeft -= bytes.count
            }
            let available = input.count - inputIndex
            if decoding {
                let code = input.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> Int32 in
                    decoder.pointee.next_in = UnsafeMutablePointer(mutating: bytes.bindMemory(to: Bytef.self).baseAddress?.advanced(by: inputIndex))
                    decoder.pointee.avail_in = uInt(available)
                    decoder.pointee.next_out = output
                    decoder.pointee.avail_out = uInt(limit)
                    defer { decoder.pointee.next_in = nil; decoder.pointee.next_out = nil }
                    return inflate(decoder, Z_NO_FLUSH)
                }
                finished = code == Z_STREAM_END
                written = limit - Int(decoder.pointee.avail_out)
                let used = available - Int(decoder.pointee.avail_in)
                guard finished || (code == Z_OK && (written > 0 || used > 0)) else { throw error }
                inputIndex += used
            } else {
                written = min(available, limit)
                input.copyBytes(to: output, from: inputIndex..<(inputIndex + written))
                inputIndex += written
                finished = compressedLeft == 0 && inputIndex == input.count
            }
        } while written == 0 && !finished

        produced += written
        guard produced <= member.plain else { throw error }
        checksum = crc32(checksum, output, uInt(written))
        if finished {
            guard compressedLeft == 0, inputIndex == input.count,
                  produced == member.plain, checksum == member.crc else { throw error }
            verified = true
        }
        return written
    }
}
