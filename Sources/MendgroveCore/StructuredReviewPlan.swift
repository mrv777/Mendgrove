import Foundation
import CryptoKit

/// Immutable preparation for a single destination. All offsets are meaningful only
/// within this plan. The plan never writes to disk or selects a person by name.
public struct StructuredReviewPlan: Sendable {
    public enum Input: Sendable { case file(URL), csv(String), watchFiles([URL]) }

    public struct Group: Identifiable, Sendable {
        public let id: Int
        public let patient: String
        public var label: String {
            if let qualifier { return "\(patient) · \(qualifier)" }
            guard patient.isEmpty else { return patient }
            return unnamedIndex.map { "No name · Entry \($0 + 1)" } ?? "No name in file"
        }
        public let offsets: [Int]
        fileprivate let unnamedIndex: Int?
        fileprivate let qualifier: String?
    }

    public enum Duplicate: String, Sendable {
        case saved = "In library"
        case repeated = "Repeated"
        case trash = "In trash"
    }

    public enum Original: Sendable {
        case available(Int), existing(UUID), unavailable(String)
        public var canInclude: Bool {
            switch self {
            case .available, .existing: true
            case .unavailable: false
            }
        }
    }

    public enum Filter: Hashable, Sendable {
        case all, new, duplicates, overlaps, undated, ongoing, category(Kind)
    }

    public enum Overlap: Sendable {
        case daily(Reading), individual(Int), incoming(Reading), workout(Reading, sameFile: Bool)
        public var detail: String {
            switch self {
            case .daily(let reading):
                "This source already has a daily summary of \(reading.formatted) for this day."
            case .individual(let count):
                "This source already has \(count.formatted()) individual glucose reading\(count == 1 ? "" : "s") for this day."
            case .incoming(let reading):
                "This export contains another summary of \(reading.formatted) from this source for the same day."
            case .workout(let reading, let sameFile):
                "\(sameFile ? "This export" : "Your library") has another result of \(reading.formatted) for this workout at the same start time."
            }
        }
    }

    public struct Batch: Sendable {
        fileprivate let planID: UUID
        public let id = UUID()
        public let group: Group
        public let correctedDate: Date?
        public let duplicates: [Int: Duplicate]
        public let overlaps: [Int: Overlap]
        public let eligible: Set<Int>
        public let undated: Set<Int>
        public let ongoing: Set<Int>
        public let categories: [Kind]
        public let needsIdentityCheck: Bool
    }

    /// Keep row toggles constant-time, even for a large Health export.
    public struct Selection: Sendable {
        public private(set) var included = Set<Int>()
        public private(set) var undated = 0
        public private(set) var ongoing = 0
        public private(set) var overlaps = 0
        public init() {}
        public init(_ batch: Batch, keeping previous: Set<Int>? = nil) {
            included = previous?.intersection(batch.eligible) ?? batch.eligible.subtracting(batch.overlaps.keys)
            undated = included.intersection(batch.undated).count
            ongoing = included.intersection(batch.ongoing).count
            overlaps = batch.overlaps.keys.lazy.filter(included.contains).count
        }
        public mutating func set(_ yes: Bool, at offset: Int, in batch: Batch) {
            guard batch.eligible.contains(offset), included.contains(offset) != yes else { return }
            if yes { included.insert(offset) } else { included.remove(offset) }
            if batch.undated.contains(offset) { undated += yes ? 1 : -1 }
            if batch.ongoing.contains(offset) { ongoing += yes ? 1 : -1 }
            if batch.overlaps[offset] != nil { overlaps += yes ? 1 : -1 }
        }
        public mutating func setAll<S: Sequence>(_ yes: Bool, offsets: S, in batch: Batch) where S.Element == Int {
            if yes { included.formUnion(batch.eligible.intersection(offsets).subtracting(batch.overlaps.keys)) }
            else { included.subtract(offsets) }
            undated = included.intersection(batch.undated).count
            ongoing = included.intersection(batch.ongoing).count
            overlaps = batch.overlaps.keys.lazy.filter(included.contains).count
        }
    }

    public struct Prepared: Sendable {
        public var library: Library
        public var originals: [UUID: Data]
        public let count: Int
    }

    public let id = UUID()
    public let destination: Person
    public let filename: String
    public let format: String
    public let groups: [Group]
    public let items: [StructuredItem]
    public let warnings: [String]
    public let original: Original
    public let isMixed: Bool
    public let isAccountArchive: Bool
    private var watchGroup: WatchFileGroup?
    public var watchFileCount:Int { watchGroup?.parts.count ?? 0 }
    public var isArchive: Bool { url?.pathExtension.lowercased() == "zip" }
    public static let watchFormats: Set<String> = [
        "Apple Health", "FIT", "TCX", "FIT + TCX", "Garmin Connect", "Garmin Connect CSV",
        "Fitbit", "Fitbit CSV", "Oura CSV", "WHOOP CSV"
    ]
    public var isWearable: Bool { format != "Apple Health" && Self.watchFormats.contains(format) }
    private static let provenance = Set(watchFormats.union(["CSV", "TSV", "Blood pressure CSV", "C-CDA", "FHIR"])
        .map { "Imported from " + $0 })
    private let url: URL?
    private let digest: String?
    private let existing: [Signature: Duplicate]
    private let deviceHistory: [DeviceDay: PreviousReadings]
    private let workoutHistory: [WorkoutMetric: Reading]
    private let watchSummaries: Bool
    private let sharedName: Bool

    private struct Membership: Hashable {
        let label: String
        let key: String?
        let unnamedIndex: Int?
    }

    /// A snapshot of one source's civil day. Re-exporting a partial day may
    /// produce a changed sum or mean. Never add those together automatically.
    private struct DeviceDay: Hashable, Sendable {
        let type, unit, source, day: String
        let watch: Bool

        init?(title: String, unit: String, source: String, date: Date?, notes: String, watch: Bool) {
            guard let date else { return nil }
            self.watch = watch
            if watch {
                guard notes.hasPrefix("Watch summary · ") else { return nil }
            } else {
                guard title == "Blood glucose" || notes.hasPrefix("Apple Health · SleepAnalysis.Asleep") ||
                        title.hasSuffix(" · daily total") ||
                        title.hasSuffix(" · daily mean") || title.hasSuffix(" · daily maximum"),
                      notes.hasPrefix("Apple Health · ") else { return nil }
            }
            let lines = notes.split(separator: "\n", maxSplits: 2)
            guard let first = lines.first else { return nil }
            type = watch ? title : String(first.dropFirst("Apple Health · ".count))
            self.unit = unit
            self.source = source
            if lines.count > 1, let prefix = ["Recorded day ", "Recorded time "].first(where: { lines[1].hasPrefix($0) }) {
                day = String(lines[1].dropFirst(prefix.count).prefix(10))
            } else {
                // Older imports did not keep the recorded day.
                day = Day.key(date)
            }
        }
    }

    private struct PreviousReadings: Sendable {
        var summary: Reading?
        var samples = 0
    }

    /// A workout's source includes its sport. The watch session table shows
    /// one value per metric. Flag a changed value or unit for manual review
    /// and leave the earlier session intact.
    private struct WorkoutMetric: Hashable, Sendable {
        let source, title: String
        let start: Date
        init?(_ signature: Signature) {
            guard let date = signature.date, signature.kind == .measurement,
                  signature.title.hasPrefix("workout ") else { return nil }
            source = signature.source.keyForm
            title = signature.title
            start = date
        }
    }

    /// Keep ordinary watch and home-reading signatures compact. Only a lab
    /// needs the extra fields. Panel and method follow MetricKey comparison,
    /// while printed names and reference text can contain case-sensitive units.
    private enum LabIdentity: Hashable, Sendable {
        case absent
        indirect case details(panel: String, method: String, calculated: Bool,
                              printedName: String, referenceText: String)

        init(_ lab: LabInfo?) {
            guard let lab else { self = .absent; return }
            self = .details(panel: lab.panel.keyForm, method: lab.method?.keyForm ?? "",
                            calculated: lab.calculated, printedName: lab.printedName?.trim ?? "",
                            referenceText: lab.referenceText?.trim ?? "")
        }
    }

    /// Link exact measurements by timestamp, source, title, value, qualifiers,
    /// unit, limits and lab context. Free-text records also need the same content.
    private struct Signature: Hashable, Sendable {
        let kind: Kind
        let title: String
        let date: Date?
        let source: String
        let reading: Reading?
        let lab: LabIdentity
        var note: String
        let day: DeviceDay?

        init(_ row: Record, device: DeviceDay?, healthImport: Bool) {
            var actualKind = row.kind
            let imported = row.tags?.contains("Imported") == true
            let health = device?.watch == true || (healthImport && imported && row.tags?.contains("Apple Health") == true)
            if imported && row.kind == .note {
                for k in [Kind.medication, .condition, .allergy] where row.tags?.contains(k.label + " history") == true {
                    actualKind = k
                }
            }
            kind = actualKind
            title = row.title.keyForm
            day = healthImport && row.title == "Blood glucose" ? nil : device
            date = day == nil ? row.date : nil
            source = health ? row.source ?? "" : row.source?.keyForm ?? ""
            reading = row.reading
            lab = LabIdentity(row.lab)
            if actualKind == .measurement && health {
                note = day == nil ? "" : Self.summaryDetail(row.notes ?? "")
            } else if actualKind == .measurement {
                note = Self.clinicalNotes(row.notes ?? "", imported: imported)
            } else { note = row.notes?.trim ?? "" }
        }

        init(_ item: StructuredItem, correctedDate: Date?, device: DeviceDay?, isHealth: Bool) {
            kind = item.recordKind
            title = item.title.keyForm
            day = isHealth && item.title == "Blood glucose" ? nil : device
            date = day == nil ? item.date ?? correctedDate : nil
            source = isHealth || device?.watch == true ? item.source : item.source.keyForm
            reading = item.reading
            lab = LabIdentity(item.lab)
            if (isHealth || device?.watch == true) && kind == .measurement {
                note = day == nil ? "" : Self.summaryDetail(item.notes)
            } else if kind == .measurement {
                note = Self.clinicalNotes(item.notes, imported: false)
            } else { note = item.notes.trim }
        }

        var ignoringNotes: Signature {
            var copy = self
            copy.note = ""
            return copy
        }

        private static func summaryDetail(_ notes: String) -> String {
            // Equal means may cover different samples. Compare the count and
            // extremes that were actually retained, excluding file provenance.
            let lines = notes.split(separator: "\n", maxSplits: 3)
            let index = lines.count > 1 && lines[1].hasPrefix("Recorded day ") ? 2 : 1
            guard lines.indices.contains(index), !lines[index].hasPrefix("Imported from ") else { return "" }
            return String(lines[index])
        }

        private static func clinicalNotes(_ raw: String, imported: Bool) -> String {
            guard !raw.isEmpty else { return "" }
            let last = raw.lastIndex(of: "\n").map { raw.index(after: $0) } ?? raw.startIndex
            let line = raw[last...].replacingOccurrences(of: " · Date added during review", with: "")
            let ext = (line as NSString).pathExtension.lowercased()
            let generic = StructuredReviewPlan.provenance.contains(line)
            if generic || (imported && ["csv","tsv","json","xml","ccda","cda","zip","fit","tcx"].contains(ext)) {
                return String(raw[..<last]).trim
            }
            return raw.trim
        }
    }

    private struct FileInfo: Equatable {
        let size: Int
        let modified: Date?
        let inode: UInt64?
        init(_ url: URL) throws {
            guard url.isFileURL, (url.host ?? "").isEmpty || url.host == "localhost" else {
                throw LibraryError.invalid("Choose a local file.")
            }
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular,
                  let bytes = attributes[.size] as? NSNumber else {
                throw LibraryError.invalid("Choose a regular file.")
            }
            size = bytes.intValue
            modified = attributes[.modificationDate] as? Date
            inode = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value
        }
    }

    private static let changed = LibraryError.invalid("The source file changed. Review it again before importing.")

    private static func read(_ url: URL, size: Int, consume: (Data) -> Void) throws {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var bytes = 0
        while let data = try handle.read(upToCount: 1 << 20), !data.isEmpty {
            try Task.checkCancellation()
            bytes += data.count
            guard bytes <= size else { throw changed }
            consume(data)
        }
        guard bytes == size else { throw changed }
    }

    public init(_ input: Input, destination: Person, library: Library) throws {
        try Task.checkCancellation()
        self.destination = destination
        sharedName = library.active.contains { $0.id != destination.id && $0.name.keyForm == destination.name.keyForm }
        let result: StructuredResult
        let file: FileInfo?
        switch input {
        case .file(let u):
            url = u
            file = try FileInfo(u)
            filename = u.lastPathComponent
            result = try StructuredImport.parse(url: u)
            if let recognized = result.sourceFormat {
                format = recognized
            } else {
                switch u.pathExtension.lowercased() {
                case "zip": format = "Apple Health"
                case "xml" where result.items.first?.notes.hasPrefix("Apple Health") == true: format = "Apple Health"
                case "xml", "ccda", "cda": format = "C-CDA"
                case "json": format = "FHIR"
                case "tsv": format = "TSV"
                default: format = "CSV"
                }
            }
        case .watchFiles(let files):
            file = nil
            url = nil
            let (group,records) = try WatchFileGroup.review(files)
            watchGroup = group
            filename = "\(files.count) watch files"
            result = records
            format = result.sourceFormat ?? "FIT"
        case .csv(let text):
            file = nil
            url = nil
            filename = "Pasted CSV"
            result = try StructuredImport.parseCSV(text)
            format = result.sourceFormat ?? "CSV"
        }
        items = result.items
        warnings = result.warnings
        isAccountArchive = url?.pathExtension.lowercased() == "zip" &&
            (format == "Fitbit" || format == "Garmin Connect" ||
             (result.excludeOriginal && Self.watchFormats.contains(format)))
        var people = [Membership: [Int]]()
        var order = [Membership]()
        var labels = [String: Int]()
        for (i, item) in result.items.enumerated() {
            if i & 1023 == 0 { try Task.checkCancellation() }
            let isolate = result.patientConflict && item.patient.isEmpty
            let member = Membership(label: item.patient, key: item.patientKey,
                                    unnamedIndex: isolate ? item.anonymousGroup ?? i : nil)
            if people[member] == nil {
                order.append(member)
                if !member.label.isEmpty { labels[member.label, default: 0] += 1 }
            }
            people[member, default: []].append(i)
        }
        groups = order.enumerated().map { i, member in
            let ambiguous = labels[member.label, default: 0] > 1
            let qualifier = member.key?.isEmpty == false ? "ID " + (member.key ?? "") : "Name only"
            return Group(id: i, patient: member.label, offsets: people[member] ?? [],
                         unnamedIndex: member.unnamedIndex, qualifier: ambiguous ? qualifier : nil)
        }
        // A second patient may have no supported entries. The full original is
        // still unsafe to attach to the first person's profile.
        isMixed = groups.count > 1 || result.patientConflict

        var known = [Signature: Duplicate]()
        var history = [DeviceDay: PreviousReadings]()
        var workouts = [WorkoutMetric: Reading]()
        let sessions = Self.watchFormats.contains(format) && items.contains { $0.title.hasPrefix("Workout ") }
        let apple = format == "Apple Health"
        watchSummaries = !apple && items.contains { $0.notes.hasPrefix("Watch summary · ") }
        let spreadsheet = ["CSV", "TSV"].contains(format) || format.hasSuffix(" CSV")
        let mayOmitNotes = spreadsheet && items.contains { $0.notes.isEmpty }
        for (i, row) in library.records.enumerated() where row.personID == destination.id && row.document == nil {
            if i & 255 == 0 { try Task.checkCancellation() }
            var device: DeviceDay?
            if (apple || watchSummaries), let reading = row.reading,
               row.tags?.contains(apple ? "Apple Health" : "Imported") == true {
                device = DeviceDay(title: row.title, unit: reading.unit, source: row.source ?? "",
                                   date: row.date, notes: row.notes ?? "", watch: watchSummaries)
                if let device, row.deleted == nil {
                    if apple && row.title == "Blood glucose" { history[device, default: .init()].samples += 1 }
                    else { history[device, default: .init()].summary = reading }
                }
            }
            let key = Signature(row, device: device, healthImport: apple)
            if row.deleted == nil || known[key] == nil { known[key] = row.deleted == nil ? .saved : .trash }
            if sessions, row.deleted == nil, let reading = row.reading, let metric = WorkoutMetric(key),
               row.tags?.contains(where: Self.watchFormats.contains) == true {
                workouts[metric] = reading
            }
            // A brief or spreadsheet may deliberately omit notes. When the
            // incoming row contains none, richer saved notes still count.
            if mayOmitNotes, row.reading != nil, !key.note.isEmpty {
                let bare = key.ignoringNotes
                if row.deleted == nil || known[bare] == nil { known[bare] = row.deleted == nil ? .saved : .trash }
            }
        }
        existing = known
        deviceHistory = history
        workoutHistory = workouts

        var hash: String?
        let skippedCSV = spreadsheet && result.warnings.contains(where: { $0.hasPrefix("Skipped") })
        if isAccountArchive {
            // Account archives can contain orders, routes or unrelated files.
            // Avoid reading the rest of a large ZIP just to compute a digest.
            original = .unavailable(format == "Fitbit"
                ? "Takeout ZIP excluded to protect unrelated account data."
                : "Only selected records are saved. Keep the Garmin account ZIP separately.")
        } else if isMixed || result.excludeOriginal {
            original = .unavailable("Original excluded to keep different people’s records separate.")
        } else if let watchGroup {
            original = watchGroup.availability(person:destination.id,library:library)
        } else if skippedCSV && url != nil {
            original = .unavailable("Original excluded because skipped rows may refer to someone else.")
        } else if let url, let file, !result.items.isEmpty {
            if file.size > VaultStore.maximumAttachmentBytes {
                original = .unavailable("Original exceeds the file limit. Keep a separate copy.")
            } else {
                var hasher = SHA256()
                try Self.read(url, size: file.size) { hasher.update(data: $0) }
                let value = hasher.finalize().map { String(format: "%02x", $0) }.joined()
                hash = value
                let matches = library.records.filter { $0.personID == destination.id && $0.document?.digest == value }
                if let existingFile = matches.first(where: { $0.deleted == nil }) {
                    original = .existing(existingFile.id)
                } else if !matches.isEmpty {
                    original = .unavailable("Restore the original from Recently deleted to link it.")
                } else {
                    original = .available(file.size)
                }
            }
        } else { original = .unavailable("") }
        digest = hash
        if let url, let file, try FileInfo(url) != file { throw Self.changed }
    }

    public func batch(for groupID: Int, correctedDate: Date? = nil) throws -> Batch {
        guard groups.indices.contains(groupID) else { throw LibraryError.stale }
        let group = groups[groupID]
        let correction = correctedDate.map { Day.time(720, on: $0) }
        var seen = Set<Signature>()
        var duplicates = [Int: Duplicate]()
        var overlaps = [Int: Overlap]()
        var incoming = [DeviceDay: (Int, Reading)]()
        var workouts = [WorkoutMetric: (Int, Reading)]()
        let watch = Self.watchFormats.contains(format)
        var eligible = Set<Int>(), undated = Set<Int>(), ongoing = Set<Int>()
        var kinds = Set<Kind>()
        for (i, offset) in group.offsets.enumerated() {
            if i & 255 == 0 { try Task.checkCancellation() }
            let item = items[offset]
            let device = format == "Apple Health" || watchSummaries ? DeviceDay(title: item.title, unit: item.unit,
                source: item.source, date: item.date, notes: item.notes, watch: watchSummaries) : nil
            let signature = Signature(item, correctedDate: correction, device: device, isHealth: format == "Apple Health")
            kinds.insert(signature.kind)
            if item.date == nil { undated.insert(offset) }
            if signature.kind.isOngoing { ongoing.insert(offset) }
            if let reason = existing[signature] { duplicates[offset] = reason }
            else if !seen.insert(signature).inserted { duplicates[offset] = .repeated }
            else {
                eligible.insert(offset)
                if watch, let metric = WorkoutMetric(signature), let reading = signature.reading {
                    if let saved = workoutHistory[metric] {
                        overlaps[offset] = .workout(saved, sameFile: false)
                    } else if let (other, earlier) = workouts[metric] {
                        overlaps[other] = .workout(reading, sameFile: true)
                        overlaps[offset] = .workout(earlier, sameFile: true)
                    } else {
                        workouts[metric] = (offset, reading)
                    }
                } else if let device, let earlier = deviceHistory[device] {
                    if let summary = earlier.summary { overlaps[offset] = .daily(summary) }
                    else if earlier.samples > 0 && item.title != "Blood glucose" {
                        overlaps[offset] = .individual(earlier.samples)
                    }
                } else if let device, device.watch, let reading = item.reading {
                    if let (other, earlier) = incoming[device] {
                        overlaps[other] = .incoming(reading)
                        overlaps[offset] = .incoming(earlier)
                    } else {
                        incoming[device] = (offset, reading)
                    }
                }
            }
        }
        return Batch(planID: id, group: group, correctedDate: correction,
                     duplicates: duplicates, overlaps: overlaps, eligible: eligible, undated: undated, ongoing: ongoing,
                     categories: Kind.allCases.filter(kinds.contains),
                     needsIdentityCheck: format == "Garmin Connect" || format == "Fitbit" ||
                         format == "FIT" || format == "FIT + TCX" ||
                         isMixed || sharedName || group.patient.isEmpty ||
                         group.patient.caseInsensitiveCompare(destination.name.trim) != .orderedSame)
    }

    public func matching(_ batch: Batch, query: String, filter: Filter) throws -> [Int] {
        guard batch.planID == id else { throw LibraryError.stale }
        let terms = query.keyForm.split(whereSeparator: \.isWhitespace).map(String.init)
        if terms.isEmpty && filter == .all { return batch.group.offsets }
        var results = [Int]()
        for (i, offset) in batch.group.offsets.enumerated() {
            if i & 127 == 0 { try Task.checkCancellation() }
            let item = items[offset]
            switch filter {
            case .all: break
            case .new: if !batch.eligible.contains(offset) || batch.overlaps[offset] != nil { continue }
            case .duplicates: if batch.duplicates[offset] == nil { continue }
            case .overlaps: if batch.overlaps[offset] == nil { continue }
            case .undated: if !batch.undated.contains(offset) { continue }
            case .ongoing: if !batch.ongoing.contains(offset) { continue }
            case .category(let kind): if item.recordKind != kind { continue }
            }
            if !terms.isEmpty {
                var fields = [item.title, item.source, item.unit, item.recordKind.label,
                              item.value.map { String($0) } ?? "", item.notes]
                if let lab = item.lab {
                    fields += [item.labLabel ?? "", lab.printedName ?? "", lab.referenceText ?? ""]
                }
                let key = fields.joined(separator: " ").keyForm
                if !terms.allSatisfy(key.contains) { continue }
            }
            results.append(offset)
        }
        return results
    }

    /// Prepare one atomic update. The caller must still check the original
    /// library revision immediately before committing to its session.
    public func prepare(_ batch: Batch, selected: Set<Int>, identityConfirmed: Bool,
                        markActive: Bool, linkOriginal: Bool, allowOverlaps: Bool = false,
                        in library: Library) throws -> Prepared {
        try Task.checkCancellation()
        guard batch.planID == id, let person = library.person(destination.id),
              !person.archived, person.name == destination.name else { throw LibraryError.stale }
        guard !selected.isEmpty, selected.isSubset(of: batch.eligible) else {
            throw LibraryError.invalid("Choose new entries from one person.")
        }
        guard !batch.needsIdentityCheck || identityConfirmed else {
            throw LibraryError.invalid("Confirm who the selected records belong to.")
        }
        guard allowOverlaps || selected.isDisjoint(with: batch.overlaps.keys) else {
            throw LibraryError.invalid("Review overlapping device readings before including them.")
        }
        guard batch.correctedDate != nil || selected.isDisjoint(with: batch.undated) else {
            throw LibraryError.invalid("Set a date or exclude the undated entries.")
        }
        var next = library
        var blobs = [UUID: Data]()
        var sourceID: UUID?
        var fileLinks = [Int:UUID]()
        if linkOriginal, let watchGroup {
            guard original.canInclude,watchGroup.availability(person:destination.id,library:library).canInclude else {
                throw LibraryError.stale
            }
            fileLinks = try watchGroup.attach(to:&next,person:destination.id,blobs:&blobs)
        } else if linkOriginal {
            switch original {
            case .unavailable: throw LibraryError.invalid("This file cannot be attached to the selected person.")
            case .existing(let id):
                guard let saved = library.record(id), saved.personID == destination.id, saved.deleted == nil,
                      saved.document?.digest == digest else { throw LibraryError.stale }
                sourceID = id
            case .available(let size):
                guard let url, let digest, try FileInfo(url).size == size else { throw Self.changed }
                var data = Data()
                data.reserveCapacity(size)
                try Self.read(url, size: size) { data.append($0) }
                let doc: Document
                if isArchive || Self.watchFormats.contains(format) {
                    // Never index binary bytes or route coordinates from wearable originals.
                    let label = isArchive ? "\(format) archive" : "\(format) file"
                    doc = Document(filename: filename, data: data, pageCount: 0,
                                   warnings: ["Entire \(label). Export the original to access its contents."])
                } else {
                    let previewLimit = 128 * 1024
                    let preview = String(decoding: data.prefix(previewLimit), as: UTF8.self)
                    let warnings = data.count > previewLimit ? ["Text preview limited to 128 KiB. Export the original to read the full file."] : []
                    doc = Document(filename: filename, data: data, pages: [preview], warnings: warnings)
                }
                guard doc.digest == digest else { throw Self.changed }
                guard !library.records.contains(where: { $0.personID == destination.id && $0.document?.digest == digest }) else {
                    throw LibraryError.duplicate
                }
                var original = Record(.document, url.deletingPathExtension().lastPathComponent.or(filename),
                                      person: destination.id, source: format, notes: "Original structured export")
                original.tags = ["Imported", format]
                original.document = doc
                blobs[doc.id] = data
                sourceID = original.id
                next.records.append(original)
            }
        }
        next.records.reserveCapacity(next.records.count + selected.count)
        for (i, offset) in batch.group.offsets.enumerated() {
            if i & 255 == 0 { try Task.checkCancellation() }
            guard selected.contains(offset) else { continue }
            let item = items[offset]
            guard item.patient == batch.group.patient, let date = item.date ?? batch.correctedDate else {
                throw LibraryError.stale
            }
            let kind = item.recordKind
            let asNote = kind.isOngoing && !markActive
            let provenance = "Imported from " + format + (item.date == nil ? " · Date added during review" : "")
            var row = Record(asNote ? .note : kind, item.title, person: destination.id, date: date,
                             source: item.source.trim.isEmpty ? nil : item.source,
                             notes: item.notes.trim.isEmpty ? nil : item.notes, reading: item.reading)
            row.tags = ["Imported", format] + (asNote ? [kind.label + " history"] : [])
            row.sourceID = fileLinks[offset] ?? sourceID
            if kind == .measurement {
                row.lab = item.lab
                row.notes = ImportField.joined([item.notes, provenance])
            } else {
                row.detail = asNote ? "\(kind.label) history · " + provenance : provenance
            }
            next.records.append(row)
        }
        return Prepared(library: next, originals: blobs, count: selected.count)
    }
}

public extension StructuredItem {
    var recordKind: Kind { Kind(rawValue: kind) ?? .note }
    /// Lead with the method so two otherwise identical values can be told
    /// apart even when the source label is truncated in a narrow review pane.
    var labLabel: String? {
        guard let lab else { return nil }
        let method = lab.method?.trim ?? ""
        let calculated = lab.calculated && method.keyForm != "calculated" ? "Calculated" : ""
        return [calculated, method, lab.panel].filter { !$0.isEmpty }.joined(separator: " · ")
    }
    var reading: Reading? {
        guard recordKind == .measurement, let value else { return nil }
        return Reading(value,unit,low:low,high:high,qualifier:qualifier,lowerExclusive:lowerExclusive,upperExclusive:upperExclusive)
    }
}
