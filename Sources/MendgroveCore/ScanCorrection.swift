import Foundation
import PDFKit

/// Explicit edits affect one page of the search transcript, never the original attachment.
public enum ScanCorrection {
    public static let pageLimit = ScanReader.maxPages
    public static let byteLimit = ScanReader.maxTextBytes

    /// Replacing an existing page releases its own space, even for a full transcript.
    public static func availableBytes(in document: Document, page: Int) -> Int? {
        guard (1...pageLimit).contains(page), page <= max(1, document.pageCount),
              document.pages.count <= pageLimit else { return nil }
        var remaining = byteLimit
        for (offset, text) in document.pages.enumerated() where offset != page - 1 {
            remaining -= text.utf8.count
            if remaining < 0 { return nil }
        }
        return remaining
    }

    /// Validate the original independently of any temporary PDF unlock in the viewer.
    /// Hashing and PDF checks belong on a background executor.
    public static func replacing(_ text: String, on page: Int, in document: Document,
                                 original: Data) throws -> Document {
        guard let space = availableBytes(in: document, page: page) else {
            throw LibraryError.invalid("Search text can be saved for the first \(pageLimit) pages of a file.")
        }
        guard text.utf8.count <= space, !text.utf8.contains(0) else {
            throw LibraryError.invalid("Keep this file’s search text within 2 MB and use plain text.")
        }
        guard !original.isEmpty, original.count == document.size, Document.hash(original) == document.digest else {
            throw LibraryError.missing
        }
        guard !ScanDICOM.isFile(original, fileExtension: document.fileExtension) else {
            throw LibraryError.invalid("Search text isn’t available for DICOM files.")
        }
        if document.fileExtension == "pdf" || original.prefix(1024).range(of: Data("%PDF-".utf8)) != nil {
            guard let pdf = PDFDocument(data: original), !pdf.isEncrypted, !pdf.isLocked,
                  pdf.allowsCopying, page <= pdf.pageCount else {
                throw LibraryError.invalid("Search text can’t be saved for a protected or unreadable PDF.")
            }
        }
        var updated = document
        while updated.pages.count < page { updated.pages.append("") }
        updated.pages[page - 1] = text
        updated.correctedPages = Set(document.correctedPages ?? []).union([page]).sorted()
        return updated
    }
}
