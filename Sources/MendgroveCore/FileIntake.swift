import Foundation

/// A user-chosen file or the exact representation provided by a Mac pasteboard.
/// Captures are held in memory until review completes. No intermediate files.
public enum DocumentInput: Sendable {
    case file(URL)
    case capture(name:String, data:Data)

    public var name:String {
        switch self {
        case .file(let url): return url.lastPathComponent
        case .capture(let name,_): return name
        }
    }
    public var fileExtension:String { (name as NSString).pathExtension.lowercased() }
    public var url:URL? { if case .file(let url) = self { return url }; return nil }

    /// Check metadata before spending time on OCR. Structured single files
    /// have a separate streaming path and may exceed this attachment limit.
    public static func needsBatchSelection(_ inputs: [Self]) -> Bool {
        guard inputs.count > 1, inputs.allSatisfy({ $0.url != nil }) else { return false }
        if inputs.count > 300 { return true }
        var remaining = VaultStore.maximumAttachmentBytes
        for input in inputs {
            if Task.isCancelled { return false }
            guard let url = input.url, let size = try? url.resourceValues(forKeys:[.fileSizeKey]).fileSize,
                  size > 0 else { continue }
            if size > remaining { return true }
            remaining -= size
        }
        return false
    }

    public func bytes() throws -> Data {
        try Task.checkCancellation()
        switch self {
        case .file(let url): return try FileDraft.load(url)
        case .capture(let name,let data):
            guard name == (name as NSString).lastPathComponent, !["",".",".."].contains(name),
                  !data.isEmpty else { throw LibraryError.invalid("Choose a valid image or scan.") }
            guard data.count <= VaultStore.maximumAttachmentBytes else { throw LibraryError.tooLarge }
            return data
        }
    }
}

public struct FileDraft: Sendable, Identifiable {
    public var id: UUID { record.id }
    public let input: DocumentInput
    public var record: Record
    public var suggestions: [SuggestedReading]
    public var selected: Bool
    public var problem: String?
    public private(set) var inRecentlyDeleted = false
    public var inferredDate: Bool
    public var dateSuggestions: [ScanDateSuggestion]
    public var dateReviewed = false

    public init(input: DocumentInput, record: Record, suggestions: [SuggestedReading] = [], selected: Bool = true, problem: String? = nil, inferredDate: Bool = false, dateSuggestions: [ScanDateSuggestion] = []) {
        self.input = input; self.record = record; self.suggestions = suggestions
        self.selected = selected; self.problem = problem; self.inferredDate = inferredDate
        self.dateSuggestions = dateSuggestions
    }

    /// Several older copies may be restorable, each with its own notes and links.
    /// Keep one title for guidance without changing or merging any saved record.
    public static func recentlyDeleted(in records: [Record], for person: UUID) -> [String: String] {
        var titles = [String: String]()
        for row in records where row.personID == person && row.deleted != nil {
            if let digest = row.document?.digest, titles[digest] == nil { titles[digest] = row.title }
        }
        return titles
    }

    private static func restoreMessage(_ title: String) -> String {
        let prefix = title.prefix(90)
        let label = String(prefix) + (prefix.endIndex != title.endIndex ? "…" : "")
        return "This file is saved as “\(label)” in this person’s Recently deleted. Choose Restore there to keep its notes and links."
    }

    public static func inspect(_ url: URL, person: UUID, existing: Set<String>, recentlyDeleted: [String: String] = [:],
                               progress: @Sendable (Int, Int) -> Void = { _,_ in }) throws -> FileDraft {
        try inspect(.file(url),person:person,existing:existing,recentlyDeleted:recentlyDeleted,progress:progress)
    }

    public static func inspect(_ input: DocumentInput, person: UUID, existing: Set<String>, recentlyDeleted: [String: String] = [:],
                               progress: @Sendable (Int, Int) -> Void = { _,_ in }) throws -> FileDraft {
        let name = input.name
        let title = (name as NSString).deletingPathExtension.trim.or(name)
        let date = input.url == nil ? nil : fromName(title)
        var row = Record(.document, title, person:person, date:date ?? .now)
        do {
            let bytes = try input.bytes()
            try Task.checkCancellation()
            let digest = Document.hash(bytes)
            guard !existing.contains(digest) else { throw LibraryError.duplicate }
            if let saved = recentlyDeleted[digest] {
                var draft = FileDraft(input: input, record: row, selected: false, problem: restoreMessage(saved))
                draft.inRecentlyDeleted = true
                return draft
            }
            let scan = try ScanReader.scan(bytes,filename:name,progress:progress)
            let thumb = ScanReader.thumbnail(bytes,filename:name,maxPixels:320)
            row.document = Document(filename:name,digest:digest,size:bytes.count,pageCount:scan.pageCount,pages:scan.pages,usedOCR:scan.usedOCR,thumbnail:thumb,warnings:scan.warnings)
            let suggestions = scan.candidates.map { SuggestedReading(candidate:$0) }
            if !suggestions.isEmpty { row.detail = "Lab report" }
            return FileDraft(input:input,record:row,suggestions:suggestions,inferredDate:date != nil,
                             dateSuggestions: ScanDate.suggestions(in: scan.pages))
        } catch is CancellationError { throw CancellationError() }
        catch { return FileDraft(input:input,record:row,selected:false,problem:error.localizedDescription) }
    }

    private static func fromName(_ name: String) -> Date? {
        guard let range = name.range(of: #"(?<![0-9])(?:19|20)\d{2}[-_.]\d{2}[-_.]\d{2}(?![0-9])"#, options:.regularExpression) else { return nil }
        let matched = name[range].replacingOccurrences(of:"_",with:"-").replacingOccurrences(of:".",with:"-")
        return Day.date(matched)
    }

    public static func load(_ url: URL) throws -> Data {
        guard url.isFileURL && (url.host ?? "").isEmpty else { throw LibraryError.invalid("Choose a local file.") }
        let info = try url.resourceValues(forKeys:[.fileSizeKey,.isRegularFileKey])
        guard info.isRegularFile == true, let size = info.fileSize, size > 0 else { throw LibraryError.invalid("Choose a nonempty file, not a folder.") }
        guard size <= VaultStore.maximumAttachmentBytes else { throw LibraryError.invalid("Each document can be up to 512 MiB.") }
        let input = try FileHandle(forReadingFrom:url)
        defer { try? input.close() }
        var result = Data(capacity:size)
        while try autoreleasepool(invoking: { () throws -> Bool in
            try Task.checkCancellation()
            guard let data = try input.read(upToCount:1_048_576), !data.isEmpty else { return false }
            guard result.count + data.count <= VaultStore.maximumAttachmentBytes else { throw LibraryError.tooLarge }
            result.append(data)
            return true
        }) { }
        guard result.count == size else { throw LibraryError.invalid("This file changed. Select it again.") }
        return result
    }
    /// Bulk edits apply only to checked, valid drafts. A shared tag never
    /// replaces tags already chosen for an individual report.
    public static func apply(_ fields:DocumentFields, to drafts:inout [FileDraft]) {
        let source = fields.source.trim
        let category = fields.category.trim
        let tags = fields.tags.components(separatedBy:",").map(\.trim).filter { !$0.isEmpty }
        for i in drafts.indices where drafts[i].selected && drafts[i].problem == nil {
            if !source.isEmpty && (fields.replace || drafts[i].record.source?.trim.isEmpty != false) {
                drafts[i].record.source = source
            }
            if !category.isEmpty && (fields.replace || drafts[i].record.detail?.trim.isEmpty != false) {
                drafts[i].record.detail = category
            }
            if !tags.isEmpty {
                var current = drafts[i].record.tags ?? []
                var existing = Set(current.map(\.keyForm))
                current.append(contentsOf:tags.filter { existing.insert($0.keyForm).inserted })
                drafts[i].record.tags = current
            }
        }
    }
    public static func prepare(_ files: [FileDraft], for person: UUID, in library: Library) throws -> FileBatch {
        guard library.person(person)?.archived == false else { throw LibraryError.stale }
        var batch = FileBatch()
        var hashes = Set(library.records.compactMap { $0.personID == person && $0.deleted == nil ? $0.document?.digest : nil })
        let removed = recentlyDeleted(in: library.records, for: person)
        var total = 0
        for file in files where file.selected && file.problem == nil {
            try Task.checkCancellation()
            guard let document = file.record.document, file.record.personID == person else { throw LibraryError.stale }
            guard hashes.insert(document.digest).inserted else { throw LibraryError.duplicate }
            if let title = removed[document.digest] { throw LibraryError.invalid(restoreMessage(title)) }
            guard document.size > 0, document.size <= VaultStore.maximumAttachmentBytes else { throw LibraryError.tooLarge }
            total += document.size
            guard total <= VaultStore.maximumAttachmentBytes else { throw LibraryError.invalid("Choose up to 512 MiB of originals at a time.") }
            let bytes = try file.input.bytes()
            guard Document.hash(bytes) == document.digest else { throw LibraryError.invalid("“\(document.filename)” changed during review. Select it again.") }
            var row = file.record
            row.title = row.title.trim
            if let source = row.source { row.source = source.trim.isEmpty ? nil : source.trim }
            if let notes = row.notes { row.notes = notes.trim.isEmpty ? nil : notes.trim }
            if let tags = row.tags {
                var seen = Set<String>()
                let list = tags.map(\.trim).filter { !$0.isEmpty && seen.insert($0.keyForm).inserted }
                row.tags = list.isEmpty ? nil : list
            }
            try batch.add(row,bytes:bytes,readings:file.suggestions)
        }
        return batch
    }
}

public struct DocumentFields: Sendable {
    public var source: String
    public var category: String
    public var tags: String
    public var replace: Bool

    public init(source:String = "", category:String = "", tags:String = "", replace:Bool = false) {
        self.source = source
        self.category = category
        self.tags = tags
        self.replace = replace
    }
    public var isEmpty:Bool { source.trim.isEmpty && category.trim.isEmpty && tags.split(separator:",").allSatisfy { String($0).trim.isEmpty } }
}
