import Foundation

/// Match old blocks by the first record's stable ID. Only the changed block and
/// occasionally a short tail need rewriting on append, edit, or deletion.
struct SegmentPlan: Sendable {
    enum Block: Sendable {
        case reuse(SegmentReference)
        case write(Int)
    }

    let blocks: [Block]
    let changed: [Range<Int>]

    init(records: [Record], previous: SegmentLayout) throws {
        let capacity = SegmentDirectory.capacity
        let target = 2 * 1024 * 1024
        var starts: [UUID: (offset: Int, ref: SegmentReference)] = [:]
        var offset = 0
        for ref in previous.blocks {
            guard offset + ref.count <= previous.records.count else { throw LibraryError.corrupt }
            starts[previous.records[offset].id] = (offset, ref)
            offset += ref.count
        }

        var blocks = [Block]()
        var writes = [Range<Int>]()
        var first = 0
        while first < records.count {
            try Task.checkCancellation()
            if let old = starts[records[first].id] {
                let end = first + old.ref.count
                let oldEnd = old.offset + old.ref.count
                // Fill an incomplete final block on append, so one-by-one additions
                // don't leave a long chain of single-record blocks.
                let growing = oldEnd == previous.records.count && end < records.count
                    && old.ref.count < capacity && old.ref.bytes < target
                if !growing, end <= records.count,
                   records[first..<end] == previous.records[old.offset..<oldEnd] {
                    blocks.append(.reuse(old.ref))
                    first = end
                    continue
                }
            }

            var end = first
            var textBytes = 0
            while end < records.count, end - first < capacity {
                let row = records[end]
                // Retain the boundary of the next substantial saved block after a
                // purge, while letting small fragments coalesce on later updates.
                if end > first, let old = starts[row.id], old.ref.count >= capacity / 2 || old.ref.bytes >= target {
                    break
                }
                var cost = row.notes?.utf8.count ?? 0
                if let document = row.document {
                    cost += document.thumbnail?.count ?? 0
                    cost += document.pages.reduce(0) { $0 + $1.utf8.count }
                }
                if end > first, textBytes + cost > target { break }
                textBytes += cost
                end += 1
            }
            blocks.append(.write(writes.count))
            writes.append(first..<end)
            first = end
        }
        self.blocks = blocks
        self.changed = writes
    }
}
