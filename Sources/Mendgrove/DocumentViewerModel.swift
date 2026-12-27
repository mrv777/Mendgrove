import AppKit
import Darwin
import Foundation
import ImageIO
import MendgroveCore
import Observation
import PDFKit
import UniformTypeIdentifiers

enum ViewerTab: String, Hashable { case preview = "Preview", text = "Text", tables = "Tables" }

struct ViewerPage: Hashable, Sendable {
    let number: Int
    var turns = 0
    var enhanced = false
    var higherDetail = false
    var perspective: ScanPerspective?
    var adjusted: Bool { turns != 0 || enhanced || perspective != nil }
}

private struct ViewerSource: Sendable {
    let bytes: Data
    let pdf: Bool
    let imagePages: Int
    var dicom = false
    var still: CGImage?

    static func read(_ doc: Document, in library: LoadedLibrary) async throws -> Self {
        let bytes = try await library.original(doc)
        try Task.checkCancellation()
        if ScanDICOM.isFile(bytes, fileExtension: doc.fileExtension) {
            return Self(bytes: bytes, pdf: false, imagePages: 0,
                        dicom: true, still: ScanDICOM.preview(bytes))
        }
        let pdf = doc.fileExtension == "pdf" || bytes.prefix(1024).range(of: Data("%PDF-".utf8)) != nil
        var imagePages = 0
        if !pdf, let images = CGImageSourceCreateWithData(bytes as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
           let type = CGImageSourceGetType(images) as String?, type != UTType.svg.identifier,
           type != UTType.pdf.identifier, type != "org.nema.dicom", CGImageSourceGetCount(images) > 0 {
            imagePages = type == UTType.tiff.identifier ? CGImageSourceGetCount(images) : 1
        }
        try Task.checkCancellation()
        return Self(bytes: bytes, pdf: pdf, imagePages: imagePages)
    }

    static func readings(in doc: Document) async -> [ScanCandidate] { ScanReader.candidates(in: doc.pages) }
}

/// A single render queue per viewer bounds the transient memory used while paging quickly.
private actor ViewerRenderer {
    func render(_ bytes: Data, page: ViewerPage, pixels: Int) throws -> CGImage {
        try Task.checkCancellation()
        let result: CGImage? = autoreleasepool {
            ScanEffects.preview(bytes, page: page.number, maxPixels: pixels,
                                enhance: page.enhanced, turns: page.turns, perspective: page.perspective)
        }
        try Task.checkCancellation()
        guard let result else { throw LibraryError.invalid("This page couldn’t be rendered. You can still export the original.") }
        return result
    }

    func straighten(_ bytes: Data, filename: String, page: ViewerPage) throws -> (ViewerPage, CGImage)? {
        let perspective = try autoreleasepool {
            try ScanPerspective.detect(bytes, filename: filename, page: page.number)
        }
        guard let perspective else { return nil }
        var next = page
        next.perspective = perspective
        let image = try render(bytes, page: next, pixels: next.higherDetail ? 4600 : 2800)
        return (next, image)
    }

    func recognize(_ bytes: Data, page: ViewerPage, pdf: Bool) throws -> ScanResult {
        try Task.checkCancellation()
        if !page.adjusted && pdf {
            var crop = CGRect(x: 0, y: 0, width: 1, height: 1)
            guard let image = ScanReader.recognitionImage(bytes, filename: "source.pdf", page: page.number,
                                                           didCrop: { crop = $0 }) else {
                throw LibraryError.invalid("This page couldn’t be prepared for recognition.")
            }
            return try ScanReader.recognizeRenderedPage(image, crop: crop)
        }
        let image = try render(bytes, page: page, pixels: pdf ? ScanReader.maxPDFSide : ScanReader.maxPhotoSide)
        return try ScanReader.recognizeRenderedPage(image)
    }

    func positions(_ bytes: Data, page: ViewerPage, pdf: Bool, useOCR: Bool, text: String) throws -> [ScanTextRegion] {
        var native: [ScanTextRegion] = []
        if pdf {
            native = try ScanReader.pdfRegions(bytes, page: page.number, matching: text)
            // A sparse PDF may have a selectable heading and an image containing
            // the actual results. A matching heading alone isn't enough.
            if !native.isEmpty, native.count == text.split(separator: "\n", maxSplits: 4096).count { return native }
        }
        guard useOCR else { return native }
        let scan = try recognize(bytes, page: page, pdf: pdf)
        guard let found = scan.pages.first else { return native }
        return ScanReader.verifiedRegions(scan.regions, actual: found, expected: text) + native
    }

    @available(macOS 26, *)
    func tables(_ bytes: Data, page: ViewerPage, pdf: Bool, filename: String) async throws -> ScanTableResult {
        guard page.adjusted else {
            return try await ScanReader.recognizeTables(bytes, filename: pdf ? "source.pdf" : filename, page: page.number)
        }
        let image = try render(bytes, page: page, pixels: pdf ? ScanReader.maxPDFSide : ScanReader.maxPhotoSide)
        return try await ScanReader.recognizeTables(on: image, page: page.number)
    }
}

@MainActor @Observable
final class DocumentReader {
    enum Source { case loading, pdf, image, text, dicom, locked, unavailable }
    struct Request: Identifiable {
        enum Kind {
            case text, tables, locate(NSRange), straighten
            var title: String {
                switch self {
                case .text: "Reading text on this Mac…"
                case .tables: "Finding tables on this Mac…"
                case .locate: "Locating the source row…"
                case .straighten: "Finding the page edges…"
                }
            }
        }
        let id = UUID()
        let kind: Kind
        let page: ViewerPage
    }

    var source = Source.loading
    var tab = ViewerTab.preview
    var original: Data?
    var pdf: PDFDocument?
    var error: String?
    var page = ViewerPage(number: 1)
    var pageCount = 1
    var bitmap: CGImage?
    var bitmapPage: ViewerPage?
    var renderingError: String?
    var request: Request?
    var result: ScanTableResult?
    var tableRow: IndexPath?
    var editedText: (page: ViewerPage, text: String, candidates: [ScanCandidate], regions: [ScanTextRegion])?
    var textRevision = UUID()
    var search = ScanSearch()
    var highlight: (bounds: CGRect, label: String, from: ViewerTab)?
    @ObservationIgnored private var positions: (page: Int, regions: [ScanTextRegion])?
    var indexedReadings: [ScanCandidate] = []
    var unlockError = false
    var recognitionError: String?
    let links = ViewerLinks()
    @ObservationIgnored private let renderer = ViewerRenderer()
    let zoom = ViewerZoom()

    var canRecognize: Bool {
        source == .image || (source == .pdf && pdf?.allowsCopying == true && pdf?.isEncrypted == false && pdf?.isLocked == false)
    }
    var canUseText: Bool { canRecognize || source == .text }
    var canPreview: Bool { source == .image || source == .pdf }
    var canLinkReading: Bool { source != .loading && source != .dicom }
    var rasterPage: ViewerPage? {
        guard tab == .preview, source == .image || (source == .pdf && (page.adjusted || highlight != nil)) else { return nil }
        return page
    }
    var selectedTextIsTemporary: Bool { editedText?.page.number == page.number }
    var canLoadDetail: Bool {
        guard rasterPage != nil, let bitmap else { return false }
        return page.higherDetail || page.perspective != nil || max(bitmap.width, bitmap.height) >= 2800
    }

    func text(_ doc: Document, on number: Int) -> String {
        if let editedText, editedText.page.number == number { return editedText.text }
        guard doc.pages.indices.contains(number - 1) else { return "" }
        return doc.pages[number - 1]
    }

    func load(_ doc: Document, library: LoadedLibrary, initial: Int) async {
        pageCount = max(1, doc.pageCount, doc.pages.count)
        page = ViewerPage(number: max(1, min(initial, pageCount)))
        do {
            let data = try await ViewerSource.read(doc, in: library)
            try Task.checkCancellation()
            original = data.bytes
            if data.dicom {
                source = .dicom
                pageCount = 1
                bitmap = data.still
            } else if data.pdf {
                guard let document = PDFDocument(data: data.bytes) else {
                    throw LibraryError.invalid("This PDF couldn’t be opened.")
                }
                pdf = document
                if document.isLocked { source = .locked; return }
                guard document.pageCount > 0 else { throw LibraryError.invalid("This PDF has no readable pages.") }
                pageCount = document.pageCount
                source = .pdf
            } else if data.imagePages > 0 {
                pageCount = data.imagePages
                source = .image
            } else if doc.pages.contains(where: { !$0.isEmpty }) || doc.correctedPages?.isEmpty == false {
                // A person may deliberately clear bad OCR and enter new text later.
                source = .text
                tab = doc.isMarkdown && doc.pageCount <= 1 ? .preview : .text
            } else {
                source = .unavailable
            }
            page = ViewerPage(number: min(max(1, initial), pageCount))
            if canUseText {
                let revision = textRevision
                let suggestions = await ViewerSource.readings(in: doc)
                guard !Task.isCancelled, revision == textRevision else { return }
                indexedReadings = suggestions
            }
        } catch is CancellationError {
            return
        } catch {
            source = .unavailable
            self.error = error.localizedDescription
        }
    }

    func unlock(_ password: String, initial: Int) {
        guard let pdf, pdf.unlock(withPassword: password), !pdf.isLocked else { unlockError = true; return }
        unlockError = false
        pageCount = max(1, pdf.pageCount)
        page = ViewerPage(number: min(max(1, initial), pageCount))
        source = .pdf
    }

    func move(to number: Int) {
        let next = min(max(1, number), pageCount)
        guard next != page.number else { return }
        changePage(ViewerPage(number: next))
    }

    func rotate() {
        guard canRecognize else { return }
        var next = page
        next.turns = (next.turns + 1) % 4
        changePage(next)
    }

    func enhance() {
        guard canRecognize else { return }
        var next = page
        next.enhanced.toggle()
        changePage(next)
    }

    func reset() { changePage(ViewerPage(number: page.number)) }

    func togglePerspective() {
        guard source == .image, request == nil else { return }
        if page.perspective != nil {
            var next = page
            next.perspective = nil
            changePage(next)
            tab = .preview
        } else { start(.straighten) }
    }

    private func changePage(_ next: ViewerPage) {
        request = nil
        highlight = nil
        recognitionError = nil
        result = nil
        tableRow = nil
        renderingError = nil
        bitmap = nil
        bitmapPage = nil
        page = next
    }

    func displayImage() async {
        guard let key = rasterPage, let original, key != bitmapPage else { return }
        renderingError = nil
        do {
            let image = try await renderer.render(original, page: key, pixels: key.higherDetail ? 4600 : 2800)
            guard !Task.isCancelled, key == rasterPage else { return }
            bitmap = image
            bitmapPage = key
        } catch {
            guard !Task.isCancelled, key == rasterPage else { return }
            if let previous = bitmapPage, bitmap != nil {
                page = previous
                recognitionError = "The larger preview couldn’t be loaded. The previous image is still available."
            } else { renderingError = error.localizedDescription }
        }
    }

    func start(_ kind: Request.Kind) {
        guard request == nil, canRecognize else { return }
        if case .straighten = kind, source != .image || page.perspective != nil { return }
        recognitionError = nil
        request = Request(kind: kind, page: page)
    }

    func recognize(_ doc: Document) async {
        guard let work = request, let original, canRecognize else { return }
        defer { if request?.id == work.id { request = nil } }
        do {
            switch work.kind {
            case .straighten:
                let preview = try await renderer.straighten(original, filename: doc.filename, page: work.page)
                guard !Task.isCancelled, request?.id == work.id else { return }
                guard let (next, image) = preview else {
                    recognitionError = "No clear tilted page found. Use a photo of one sheet with all four corners visible."
                    return
                }
                changePage(next)
                bitmapPage = next
                bitmap = image
                tab = .preview
            case .text:
                let scan = try await renderer.recognize(original, page: work.page, pdf: source == .pdf)
                guard !Task.isCancelled, request?.id == work.id else { return }
                guard let text = scan.pages.first, !text.isEmpty else {
                    recognitionError = scan.warnings.first ?? "No text was recognized on this page."
                    return
                }
                let suggestions = scan.candidates.map { reading in
                    var reading = reading
                    reading.page = work.page.number
                    return reading
                }
                editedText = (work.page, text, suggestions, scan.regions)
                textRevision = UUID()
                tab = .text
            case .tables:
                if #available(macOS 26, *) {
                    let tables = try await renderer.tables(original, page: work.page, pdf: source == .pdf, filename: doc.filename)
                    guard !Task.isCancelled, request?.id == work.id else { return }
                    result = tables
                    tableRow = nil
                    tab = .tables
                }
            case .locate(let match):
                let rows: [ScanTextRegion]
                var turns = 0
                var perspective: ScanPerspective?
                if let editedText, selectedTextIsTemporary {
                    rows = editedText.regions
                    turns = editedText.page.turns
                    perspective = editedText.page.perspective
                } else if let positions, positions.page == page.number {
                    rows = positions.regions
                } else {
                    rows = try await renderer.positions(original, page: ViewerPage(number: work.page.number),
                                                        pdf: source == .pdf, useOCR: doc.usedOCR,
                                                        text: text(doc, on: work.page.number))
                    guard !Task.isCancelled, request?.id == work.id else { return }
                    positions = (page.number, rows)
                }
                guard let row = rows.first(where: { NSIntersectionRange($0.range, match).length == match.length }) else {
                    recognitionError = "The exact row couldn’t be located. Check page \(page.number) in Preview."
                    return
                }
                // Recreate the crop that produced these positions. A position in
                // the camera frame must never be overlaid on a rectified page.
                let switched = page.perspective != perspective
                if switched {
                    var next = page
                    next.perspective = perspective
                    changePage(next)
                }
                var box = row.bounds
                // A user may have rotated a page since its text was recognized.
                for _ in 0..<((page.turns - turns + 4) % 4) {
                    box = CGRect(x: box.minY, y: 1 - box.maxX, width: box.height, height: box.width)
                }
                let label = perspective != nil ? "Matching row · Straightened" : switched ? "Matching row · Full photo" : "Matching row"
                reveal(box, label: label, from: .text)
            }
        } catch {
            guard !Task.isCancelled, request?.id == work.id else { return }
            if case .straighten = work.kind {
                recognitionError = "This photo couldn’t be straightened. The preview is unchanged."
            } else {
                recognitionError = "This page couldn’t be read. Try rotating the page or changing the black and white setting."
            }
        }
    }

    func restoreText() {
        editedText = nil
        textRevision = UUID()
    }

    func comparisonImage(for page: ViewerPage) async -> CGImage? {
        guard canRecognize, let original else { return nil }
        if bitmapPage == page, let bitmap { return bitmap }
        return try? await renderer.render(original, page: page, pixels: 2400)
    }

    func savedText(page number: Int, readings: [ScanCandidate]) {
        move(to: number)
        if editedText?.page.number == number { editedText = nil }
        positions = nil
        indexedReadings = readings
        recognitionError = nil
        textRevision = UUID()
        tab = .text
    }

    func reveal(_ box: CGRect, label: String, from tab: ViewerTab) {
        guard canPreview, !box.isEmpty, box.minX.isFinite, box.minY.isFinite else { return }
        highlight = (box, label, tab)
        self.tab = .preview
    }

    var reviewItems: [ScanCandidate] {
        if tab == .tables { return result?.candidates ?? [] }
        if let editedText, selectedTextIsTemporary { return editedText.candidates }
        return indexedReadings
    }

    var reviewKey: ViewerLinks.Review? { links.review(for: reviewItems) }
    var pendingReview: [ScanCandidate]? { links.pending(for: reviewItems) }
}

/// Avoid writing a plaintext export into a live library, a database sidecar or a backup.
enum OriginalExport {
    static func write(_ bytes: Data, to url: URL, libraries: URL, active: URL?) async throws {
        let target = url.standardizedFileURL.resolvingSymlinksInPath()
        let root = libraries.standardizedFileURL.resolvingSymlinksInPath()
        // A save panel can return a new URL that doesn't exist yet. Resolve its existing
        // parent separately so aliases such as /private/tmp and /tmp compare consistently.
        let parent = url.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath()
        let directory = root.path.lowercased()
        let paths = [target.path.lowercased(), parent.path.lowercased()]
        let forbidden = LibraryError.invalid("Choose a destination outside Mendgrove’s library folder and use the original file extension.")
        guard url.isFileURL, paths.allSatisfy({ $0 != directory && !$0.hasPrefix(directory + "/") }),
              ![target,url].contains(where:{ LibraryFiles.isBackup($0) }) else { throw forbidden }
        if let active {
            let live = active.standardizedFileURL.resolvingSymlinksInPath()
            guard live.path.caseInsensitiveCompare(target.path) != .orderedSame else { throw forbidden }
            if let existing = try? target.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier,
               let current = try? live.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier,
               existing.isEqual(current) { throw forbidden }
        }
        try Task.checkCancellation()
        // Create the temporary file with owner-only permissions before writing any
        // plaintext. Replace only the exact destination chosen in the save panel.
        let staging = url.deletingLastPathComponent().appendingPathComponent(".mendgrove-export-\(UUID().uuidString)")
        let fd = open(staging.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC | O_NOFOLLOW, mode_t(0o600))
        guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try file.write(contentsOf: bytes)
            try file.synchronize()
            try file.close()
            try Task.checkCancellation()
            guard rename(staging.path, url.path) == 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
        } catch {
            try? file.close()
            try? FileManager.default.removeItem(at: staging)
            throw error
        }
    }
}
