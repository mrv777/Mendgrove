import Compression
import Foundation

/// LND2 lives inside the authenticated vault manifest. The vault maps these logical
/// block IDs to independent sealed objects, just as it does for original files.
struct SegmentReference: Codable, Sendable, Equatable {
    let id: UUID
    let count: Int
    let bytes: Int
    let compressedBytes: Int
}

struct SegmentDirectory: Codable, Sendable {
    static let magic = Data("LND2".utf8)
    static let capacity = 512
    let schema: Int
    let people: [Person]
    let blocks: [SegmentReference]

    @discardableResult
    func validate(manifestBytes: Int) throws -> MetadataUsage {
        guard schema == 1 else { throw LibraryError.unsupported }
        guard !people.isEmpty, blocks.count <= VaultCatalog.maximumEntries else { throw LibraryError.corrupt }
        var plain = LibraryCodec.limit - manifestBytes
        var packed = VaultStore.maximumMetadataBytes - manifestBytes
        var seen = Set<UUID>()
        // Check the entire declared footprint before allocating any decompression buffers.
        // Even the two required UUID strings alone take 72 bytes per record.
        for ref in blocks {
            guard seen.insert(ref.id).inserted, (1...Self.capacity).contains(ref.count),
                  ref.bytes >= 72 * ref.count, ref.compressedBytes > 0 else { throw LibraryError.corrupt }
            guard ref.bytes <= plain, ref.compressedBytes <= packed else { throw LibraryError.tooLarge }
            plain -= ref.bytes
            packed -= ref.compressedBytes
        }
        guard packed >= 0, plain >= 0 else { throw LibraryError.tooLarge }
        return MetadataUsage(plainBytes: LibraryCodec.limit - plain,
                             packedBytes: VaultStore.maximumMetadataBytes - packed)
    }

    func encode() throws -> Data { try encodeWithUsage().manifest }

    func encodeWithUsage() throws -> (manifest: Data, usage: MetadataUsage) {
        var data = Self.magic
        data.append(try JSONEncoder().encode(self))
        return (data, try validate(manifestBytes: data.count))
    }
}

/// Original bytes are immutable. Renaming a file or correcting its OCR can keep
/// its ID, while replacing the bytes requires a new ID and a matching payload.
struct SegmentOriginal: Equatable, Sendable {
    let size: Int
    let digest: String

    init(_ document: Document) {
        size = document.size
        digest = document.digest
    }

    static func inventory(_ library: Library) -> [UUID: SegmentOriginal] {
        var files = [UUID: SegmentOriginal]()
        for row in library.records where row.kind == .document {
            if let document = row.document { files[document.id] = SegmentOriginal(document) }
        }
        return files
    }
}

/// The saved array shares its immutable buffer with the loaded Library. Its value
/// stays intact even if the caller edits a copy before calling replacing(_:).
struct SegmentLayout: Sendable {
    let records: [Record]
    let blocks: [SegmentReference]
    let originals: [UUID: SegmentOriginal]
    var usage: MetadataUsage? = nil
}

struct SegmentUpdate: Sendable {
    let manifest: Data
    let adding: [UUID: Data]
    let removing: Set<UUID>
    let layout: SegmentLayout
}

enum SegmentCodec {
    private enum Header: Sendable {
        case legacy(Data)
        case directory(SegmentDirectory, MetadataUsage)
    }

    static func read(_ store: VaultStore) async throws -> (library: Library, layout: SegmentLayout, revision: UUID) {
        let snapshot = try await store.readSnapshot { data -> (Header, [UUID]) in
            if data.starts(with: LibraryCodec.header) { return (.legacy(data), []) }
            guard data.starts(with: SegmentDirectory.magic) else { throw LibraryError.unsupported }
            let bytes = data.dropFirst(SegmentDirectory.magic.count)
            guard let directory = try? JSONDecoder().decode(SegmentDirectory.self, from: bytes) else {
                throw LibraryError.corrupt
            }
            let usage = try directory.validate(manifestBytes: data.count)
            return (.directory(directory, usage), directory.blocks.map(\.id))
        }
        let library: Library
        let blocks: [SegmentReference]
        let usage: MetadataUsage
        switch snapshot.header {
        case .legacy(let data):
            library = try LibraryCodec.decode(data)
            // decode has already checked the LND1 length field and the expanded payload.
            let length = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self) }
            usage = MetadataUsage(plainBytes: Int(UInt32(littleEndian: length)), packedBytes: data.count)
            blocks = [] // The first successful edit upgrades the whole legacy snapshot.
        case .directory(let directory, let measured):
            usage = measured
            blocks = directory.blocks
            let chunks = try await ordered(count: blocks.count) { i in
                try decode(snapshot.blocks[i], reference: blocks[i])
            }
            var records = [Record]()
            records.reserveCapacity(blocks.reduce(0) { $0 + $1.count })
            for chunk in chunks { records.append(contentsOf: chunk) }
            library = Library(people: directory.people, records: records)
            try library.validate()
        }
        // readSnapshot removed all block IDs. Equality excludes both unreferenced
        // inventory entries and a document masquerading as a metadata block.
        let originals = SegmentOriginal.inventory(library)
        guard originals.count == snapshot.originals.count,
              originals.allSatisfy({ snapshot.originals[$0.key] == $0.value.size }) else { throw LibraryError.missing }
        let layout = SegmentLayout(records: library.records, blocks: blocks, originals: originals, usage: usage)
        return (library, layout, snapshot.revision)
    }

    /// The caller has validated the library and checked the new originals. Preserve
    /// unchanged block identities, even when purging a record shifted subsequent rows.
    static func prepare(_ library: Library, previous: SegmentLayout, originals: [UUID: SegmentOriginal],
                        adding files: [UUID: Data]) async throws -> SegmentUpdate {
        let plan = try SegmentPlan(records: library.records, previous: previous)
        guard plan.blocks.count + originals.count <= VaultCatalog.maximumEntries else { throw LibraryError.tooLarge }
        let encoded = try await ordered(count: plan.changed.count) { i in
            try encode(library.records[plan.changed[i]])
        }
        var adding = files
        var removing = Set(previous.originals.keys).subtracting(originals.keys)
        removing.formUnion(previous.blocks.map(\.id))
        var blocks = [SegmentReference]()
        blocks.reserveCapacity(plan.blocks.count)
        for part in plan.blocks {
            switch part {
            case .reuse(let ref):
                guard removing.remove(ref.id) != nil, originals[ref.id] == nil else { throw LibraryError.corrupt }
                blocks.append(ref)
            case .write(let index):
                let (ref, data) = encoded[index]
                guard originals[ref.id] == nil, adding.updateValue(data, forKey: ref.id) == nil else {
                    throw LibraryError.corrupt
                }
                blocks.append(ref)
            }
        }
        let directory = SegmentDirectory(schema: library.version, people: library.people, blocks: blocks)
        let encodedDirectory = try directory.encodeWithUsage()
        let layout = SegmentLayout(records: library.records, blocks: blocks, originals: originals, usage: encodedDirectory.usage)
        return SegmentUpdate(manifest: encodedDirectory.manifest, adding: adding, removing: removing, layout: layout)
    }

    private static func encode(_ rows: ArraySlice<Record>) throws -> (SegmentReference, Data) {
        // Stable field order improves compression when different threads encode
        // adjacent records. A slash inside a unit or thumbnail needs no escaping.
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let json = try encoder.encode(Array(rows))
        guard json.count <= LibraryCodec.limit else { throw LibraryError.tooLarge }
        let capacity = min(VaultStore.maximumMetadataBytes, json.count + 64 * 1024)
        let packed = try withUnsafeTemporaryAllocation(of: UInt8.self, capacity: capacity) { target in
            let bytes = json.withUnsafeBytes { source in
                compression_encode_buffer(target.baseAddress!, capacity,
                                          source.bindMemory(to: UInt8.self).baseAddress!, source.count,
                                          nil, COMPRESSION_LZFSE)
            }
            guard bytes > 0 else { throw LibraryError.tooLarge }
            return Data(bytes: target.baseAddress!, count: bytes)
        }
        let ref = SegmentReference(id: UUID(), count: rows.count, bytes: json.count, compressedBytes: packed.count)
        return (ref, packed)
    }

    private static func decode(_ data: Data, reference ref: SegmentReference) throws -> [Record] {
        guard data.count == ref.compressedBytes else { throw LibraryError.corrupt }
        // A spare byte ensures a longer stream cannot pass by filling the target exactly.
        var plain = Data(count: ref.bytes + 1)
        let length = plain.withUnsafeMutableBytes { target in data.withUnsafeBytes { source in
            compression_decode_buffer(target.bindMemory(to: UInt8.self).baseAddress!, target.count,
                                      source.bindMemory(to: UInt8.self).baseAddress!, source.count,
                                      nil, COMPRESSION_LZFSE)
        } }
        guard length == ref.bytes else { throw LibraryError.corrupt }
        plain.count = length
        guard let rows = try? JSONDecoder().decode([Record].self, from: plain), rows.count == ref.count else {
            throw LibraryError.corrupt
        }
        return rows
    }

    /// At most four independent JSON coders can be active. Each task receives one
    /// block and writes no shared memory. Results return in original record order.
    private static func ordered<Value: Sendable>(count: Int, work: @escaping @Sendable (Int) throws -> Value) async throws -> [Value] {
        try Task.checkCancellation()
        if count < 2 { return count == 0 ? [] : [try work(0)] }
        let width = min(count, 4, max(1, ProcessInfo.processInfo.activeProcessorCount / 2))
        return try await withThrowingTaskGroup(of: (Int, Value).self) { group in
            var results = [Value?](repeating: nil, count: count)
            func run(_ index: Int) {
                group.addTask {
                    try Task.checkCancellation()
                    return try autoreleasepool { (index, try work(index)) }
                }
            }
            for i in 0..<width { run(i) }
            var next = width
            for try await (i, result) in group {
                results[i] = result
                if next < count { run(next); next += 1 }
            }
            return try results.map {
                guard let value = $0 else { throw LibraryError.corrupt }
                return value
            }
        }
    }
}
