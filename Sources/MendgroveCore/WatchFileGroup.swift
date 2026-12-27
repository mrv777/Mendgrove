import Foundation
import Darwin

/// A drag of loose FIT/TCX files is one review. The parser sees one file at a
/// time so that it can de-duplicate overlapping samples and combine partial
/// days. We retain fingerprints and origin offsets, never a temporary archive.
struct WatchFileGroup:Sendable {
    struct Part:Sendable {
        let url:URL
        let size:Int
        let digest:String
        let format:String
        let rows:Range<Int>
    }
    let parts:[Part]
    let summarySources:[Int:Int]
    let totalBytes:Int

    static func review(_ urls:[URL]) throws -> (WatchFileGroup,StructuredResult) {
        try Task.checkCancellation()
        guard (2...300).contains(urls.count) else { throw ImportIssue("Choose 2 to 300 FIT or TCX files for one person.") }
        let drafts = ImportDrafts()
        let parser = WearableImport(drafts)
        var bytes = 0
        var seen = Set<String>()
        var parts = [Part]()
        for url in urls {
            try Task.checkCancellation()
            guard let type = StructuredWearableSource(fileExtension:url.pathExtension.lowercased()) else {
                throw ImportIssue("Choose only FIT or TCX files together.")
            }
            do {
                let data = try read(url,remaining:(512 << 20)-bytes)
                bytes += data.count
                let digest = Document.hash(data)
                if !seen.insert(digest).inserted {
                    drafts.count("Skipped identical copies of smartwatch files")
                    continue
                }
                let start = drafts.items.count
                parser.inputIndex = parts.count
                try type.read(data,into:parser)
                parts.append(Part(url:url,size:data.count,digest:digest,format:type.label,rows:start..<drafts.items.count))
            } catch is CancellationError { throw CancellationError() }
            catch {
                throw ImportIssue("\(url.lastPathComponent)\n\(error.localizedDescription)\nNo files were imported. Remove this file or choose a smaller group and try again.")
            }
        }
        try parser.finish()
        let formats = Set(parts.map(\.format))
        if formats.count > 1 {
            drafts.warn("Check for workouts exported in both FIT and TCX. The two formats can show separate sessions for the same activity.")
        }
        if parser.combinedSummaryCount > 0 {
            drafts.warn("\(parser.combinedSummaryCount) daily summaries use more than one file. These summaries have no single original to link.")
        }
        var result = try drafts.result()
        result.sourceFormat = formats.sorted().joined(separator:" + ")
        let group = WatchFileGroup(parts:parts,summarySources:parser.summarySources,totalBytes:parts.reduce(0) { $0+$1.size })
        return (group,result)
    }

    private static func read(_ url:URL,remaining:Int) throws -> Data {
        guard url.isFileURL,(url.host ?? "").isEmpty || url.host == "localhost" else { throw ImportIssue("Choose local files.") }
        let fd = open(url.path,O_RDONLY|O_CLOEXEC|O_NOFOLLOW|O_NONBLOCK)
        guard fd >= 0 else { throw ImportIssue("Choose an accessible, regular file.") }
        let file = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd,&info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_size > 0 else {
            throw ImportIssue("Choose a nonempty regular file.")
        }
        guard info.st_size <= StructuredWearableSource.memberLimit else { throw StructuredWearableSource.tooLarge }
        guard info.st_size <= remaining else { throw ImportIssue("Keep the selected files within 512 MiB together.") }
        let size = Int(info.st_size)
        var data = Data()
        data.reserveCapacity(size)
        while let block = try file.read(upToCount:256 << 10), !block.isEmpty {
            try Task.checkCancellation()
            guard data.count+block.count <= size else { throw LibraryError.stale }
            data.append(block)
        }
        guard data.count == size else { throw LibraryError.stale }
        return data
    }

    func availability(person:UUID,library:Library) -> StructuredReviewPlan.Original {
        let fingerprints = Set(parts.map(\.digest))
        for row in library.records where row.personID == person && row.deleted != nil {
            if let hash = row.document?.digest, fingerprints.contains(hash) {
                return .unavailable("Restore watch files from Recently deleted to attach this group.")
            }
        }
        return .available(totalBytes)
    }

    /// One transaction for all retained files and selected readings. Reuse the
    /// current person's documents and verify changed files before publishing.
    func attach(to library:inout Library,person:UUID,blobs:inout [UUID:Data]) throws -> [Int:UUID] {
        var existing = [String:UUID]()
        for row in library.records where row.personID == person {
            guard let doc = row.document,row.deleted == nil else { continue }
            existing[doc.digest] = row.id
        }
        var links = [Int:UUID]()
        var sources = [UUID]()
        for part in parts {
            try Task.checkCancellation()
            let source:UUID
            if let available = existing[part.digest] {
                source = available
            } else {
                let data = try Self.read(part.url,remaining:part.size)
                let doc = Document(filename:part.url.lastPathComponent,data:data,pageCount:0,
                                   warnings:["Complete \(part.format) file. Export the original to access its contents."])
                guard doc.digest == part.digest else {
                    throw ImportIssue("A watch file changed after review. Choose the files again before attaching them.")
                }
                var record = Record(.document,part.url.deletingPathExtension().lastPathComponent.or(part.url.lastPathComponent),
                                    person:person,source:part.format,notes:"Original watch export")
                record.document = doc
                record.tags = ["Imported",part.format]
                blobs[doc.id] = data
                library.records.append(record)
                source = record.id
            }
            for offset in part.rows { links[offset] = source }
            sources.append(source)
        }
        for (offset,i) in summarySources where sources.indices.contains(i) { links[offset] = sources[i] }
        return links
    }
}
