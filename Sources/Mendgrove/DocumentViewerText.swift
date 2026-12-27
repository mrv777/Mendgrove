import AppKit
import MendgroveCore
import SwiftUI

struct DocumentTextPanel: View {
    let doc: Document
    let reader: DocumentReader
    @Binding var query: String
    let focusToken: UUID
    var edit: () -> Void
    @FocusState private var focused: Bool
    @State private var finding = false
    private var page: Int { reader.page.number }
    private var count: Int { reader.search.count }
    private var active: ScanSearch.Match? { reader.search.active }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                Image(systemName: "magnifyingglass").foregroundStyle(Palette.text)
                TextField("Find in all indexed pages", text: $query)
                    .textFieldStyle(.plain).focused($focused)
                    .onSubmit { step(NSEvent.modifierFlags.contains(.shift) ? -1 : 1) }
                if !query.isEmpty {
                    if finding {
                        ProgressView().controlSize(.small)
                    } else {
                        let current = active?.page == page ? String(reader.search.selected + 1) : "–"
                        Text(count == 0 ? "No matches" : "\(current) of \(count)\(reader.search.limited ? "+" : "")")
                            .font(.callout.monospacedDigit()).foregroundStyle(Palette.text)
                            .help(reader.search.limited ? "Showing the first 10,000 matches. Refine the search for more." : "Matches in indexed text")
                    }
                    Button { query = ""; focused = true } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }.buttonStyle(.plain).accessibilityLabel("Clear search")
                }
                ControlGroup {
                    Button { step(-1) } label: { Image(systemName: "chevron.up") }
                        .help("Previous match").accessibilityLabel("Previous match")
                        .keyboardShortcut("g", modifiers: [.shift, .command])
                    Button { step(1) } label: { Image(systemName: "chevron.down") }
                        .help("Next match").accessibilityLabel("Next match")
                        .keyboardShortcut("g", modifiers: .command)
                }.controlSize(.small).disabled(count == 0 || finding)
            }.padding(.horizontal, 16).frame(height: 42).background(Palette.panel)
            Divider()
            if reader.canUseText { transcriptStatus }
            let text = reader.text(doc, on: page)
            if text.isEmpty {
                Spacer(minLength: 0)
                EmptyMessage("text.viewfinder", "No indexed text on this page",
                             reader.canRecognize ? "Try reading the page with on-device text recognition." : "Choose Edit search text to add a transcript.")
                Spacer(minLength: 0)
            } else {
                ViewerTranscript(text: text, page: page, revision: reader.textRevision,
                                 ranges: reader.search.highlights(on: page),
                                 selected: active?.page == page ? active?.range : nil)
            }
        }
        .background(Palette.panel)
        .onAppear { focused = true }
        .onChange(of: focusToken) { _, _ in focused = true }
        .onChange(of: page) { _, number in reader.search.synchronize(with: number) }
        .task(id: query + reader.textRevision.uuidString) {
            let term = query.trim
            if reader.search.term == term, reader.search.revision == reader.textRevision {
                reader.search.synchronize(with: page)
                finding = false
                return
            }
            let preservePage = reader.search.term == term && reader.search.revision != reader.textRevision
            reader.search = ScanSearch()
            finding = !term.isEmpty
            guard !term.isEmpty else { return }
            do { try await Task.sleep(for: .milliseconds(140)) } catch { return }
            let replacement = reader.editedText.map { ($0.page.number, $0.text) }
            let results = await ScanSearch.find(term, in: doc.pages, replacement: replacement,
                                                revision: reader.textRevision, page: page)
            guard !Task.isCancelled else { return }
            reader.search = results
            finding = false
            if !preservePage, let active { reader.move(to: active.page) }
        }
    }

    private var transcriptStatus: some View {
        let temporary = reader.selectedTextIsTemporary
        let corrected = doc.correctedPages?.contains(page) == true
        return HStack(spacing: 8) {
            if temporary {
                Label(reader.editedText?.page.perspective == nil ? "Unsaved scan" : "Straightened scan · Unsaved",
                      systemImage: "text.viewfinder")
                TextAction("Show saved text") { reader.restoreText() }
            } else if corrected {
                Label("Edited search text", systemImage: "pencil.line").foregroundStyle(Palette.mint)
            } else {
                Label("Search text", systemImage: "text.alignleft")
            }
            Spacer(minLength: 3)
            if page > ScanCorrection.pageLimit {
                Text("Only the first 200 pages can be saved.").smallLabel()
            } else {
                Button(temporary ? "Review and save…" : "Edit search text…", action: edit)
                    .controlSize(.small)
                    .help("Correct the text for this page without changing the original file")
            }
        }
        .font(.callout).foregroundStyle(Palette.text)
        .padding(.horizontal, 16).frame(minHeight: 35)
        .background((temporary ? Palette.orange : Palette.mint).opacity(0.065))
    }

    private func step(_ offset: Int) {
        guard count > 0, !finding else { return }
        if let next = reader.search.step(forward: offset > 0, from: page) {
            reader.move(to: next.page)
        }
    }
}

/// TextKit retains selection, native copy behavior and efficient layout for long documents.
private struct ViewerTranscript: NSViewRepresentable {
    let text: String
    let page: Int
    let revision: UUID
    let ranges: [NSRange]
    let selected: NSRange?

    final class Coordinator {
        var page = 0
        var revision: UUID?
        var ranges: [NSRange] = []
        var selected: NSRange?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        guard let view = scroll.documentView as? NSTextView else { return scroll }
        view.isEditable = false
        view.isSelectable = true
        view.isRichText = false
        view.isAutomaticDataDetectionEnabled = false
        view.isAutomaticLinkDetectionEnabled = false
        view.usesFindPanel = false
        view.usesFindBar = false
        view.drawsBackground = false
        view.textContainerInset = NSSize(width: 17, height: 18)
        view.textContainer?.widthTracksTextView = true
        view.isHorizontallyResizable = false
        view.setAccessibilityLabel("Document text")
        scroll.drawsBackground = false
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSTextView else { return }
        let old = context.coordinator
        let changed = old.page != page || old.revision != revision
        guard changed || old.ranges != ranges || old.selected != selected else { return }
        if changed {
            let style = NSMutableParagraphStyle()
            style.lineSpacing = 5
            style.tabStops = []
            style.defaultTabInterval = 96
            let value = NSAttributedString(string: text, attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 13, weight: .regular),
                .paragraphStyle: style, .foregroundColor: NSColor.labelColor
            ])
            view.textStorage?.setAttributedString(value)
            view.setSelectedRange(NSRange(location: 0, length: 0))
            view.scrollRangeToVisible(NSRange(location: 0, length: 0))
            old.page = page
            old.revision = revision
        }
        let count = view.textStorage?.length ?? 0
        let layout = view.layoutManager
        layout?.allowsNonContiguousLayout = true
        let background = NSColor.systemYellow.withAlphaComponent(0.3)
        if changed || old.ranges != ranges {
            layout?.removeTemporaryAttribute(.backgroundColor, forCharacterRange: NSRange(location: 0, length: count))
            for range in ranges where NSMaxRange(range) <= count {
                layout?.addTemporaryAttribute(.backgroundColor, value: background, forCharacterRange: range)
            }
        } else if let previous = old.selected, NSMaxRange(previous) <= count {
            layout?.addTemporaryAttribute(.backgroundColor, value: background, forCharacterRange: previous)
        }
        old.ranges = ranges
        old.selected = selected
        if let selected, NSMaxRange(selected) <= count {
            layout?.addTemporaryAttribute(.backgroundColor, value: NSColor.systemOrange.withAlphaComponent(0.6),
                                          forCharacterRange: selected)
            view.scrollRangeToVisible(selected)
        }
    }
}

struct DocumentTablesPanel: View {
    let reader: DocumentReader
    var review: ([ScanCandidate]) -> Void

    var body: some View {
        if let result = reader.result, !result.tables.isEmpty {
            VStack(spacing: 0) {
                HStack(spacing: 9) {
                    let pending = reader.pendingReview
                    let existing = result.candidates.count - (pending?.count ?? result.candidates.count)
                    Text(existing > 0 ? "\(existing) already linked. Select a row number to check the source." :
                         "Select a row number to compare it with the source page.").smallLabel().wrapText()
                    Spacer(minLength: 0)
                    if pending == nil {
                        ProgressView().controlSize(.small).accessibilityLabel("Checking linked readings")
                    } else if let pending, !pending.isEmpty {
                        Button("Review \(pending.count)") { review(pending) }
                            .buttonStyle(ActionButtonStyle(compact: true))
                    } else if existing > 0 {
                        TextAction("Review all") { review(result.candidates) }
                    }
                }.padding(.horizontal, 16).padding(.vertical, 11).background(Palette.panel)
                Divider()
                ScrollViewReader { proxy in
                    ScrollView([.horizontal, .vertical]) {
                        LazyVStack(alignment: .leading, spacing: 16) {
                            ForEach(result.tables.indices, id: \.self) { index in
                                ViewerTable(rows: result.tables[index], index: index, page: result.page,
                                            selected: reader.tableRow,
                                            bounds: result.rowBounds.indices.contains(index) ? result.rowBounds[index] : []) { row, box in
                                    reader.tableRow = IndexPath(indexes: [index, row])
                                    reader.reveal(box, label: "Table \(index + 1) · Row \(row + 1)", from: .tables)
                                }
                            }
                            ForEach(result.warnings.indices, id: \.self) { index in
                                Text(result.warnings[index]).smallLabel()
                            }
                        }.padding(17)
                    }.onAppear {
                        if let selected = reader.tableRow {
                            proxy.scrollTo(selected, anchor: UnitPoint(x: 0, y: 0.5))
                        }
                    }
                }
            }
        } else if reader.request != nil {
            Color.clear
        } else {
            let empty = reader.result != nil
            let explanation = reader.result?.warnings.first ?? (empty ?
                "Check the original or try a different rotation or contrast setting." :
                "Mendgrove uses Vision on this Mac to find rows and columns. You can review the results before adding measurements.")
            EmptyMessage("tablecells", empty ? "No table found" : "Read tables on page \(reader.page.number)", explanation) {
                Button(empty ? "Try again" : "Read tables") { reader.start(.tables) }
                    .buttonStyle(ActionButtonStyle())
            }
        }
    }
}

private struct ViewerTable: View {
    let rows: [[String]]
    let index: Int
    let page: Int
    let selected: IndexPath?
    let bounds: [CGRect]
    let reveal: (Int, CGRect) -> Void
    let widths: [CGFloat]

    init(rows: [[String]], index: Int, page: Int, selected: IndexPath?, bounds: [CGRect], reveal: @escaping (Int, CGRect) -> Void) {
        self.rows = rows
        self.index = index
        self.page = page
        self.selected = selected
        self.bounds = bounds
        self.reveal = reveal
        let count = rows.map(\.count).max() ?? 0
        self.widths = (0..<count).map { column in
            let sample = rows.prefix(40).compactMap { row -> Int? in
                guard column < row.count else { return nil }
                return row[column].prefix(34).count
            }.max() ?? 0
            return max(column == 0 ? 134 : 80, CGFloat(sample) * 7.6 + 26)
        }
    }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("Table \(index + 1)").font(.rounded(15, .semibold))
                Text("Page \(page)").smallLabel()
            }.padding(.bottom, 9)
            ForEach(rows.indices, id: \.self) { row in
                let key = IndexPath(indexes: [index, row])
                HStack(alignment: .top, spacing: 0) {
                    let box = bounds.indices.contains(row) ? bounds[row] : .null
                    Button { reveal(row, box) } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "scope")
                            Text(String(row + 1)).monospacedDigit()
                        }
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(box.isEmpty ? Palette.text : Palette.mint)
                        .frame(width: 58, height: 31).contentShape(Rectangle())
                    }.buttonStyle(.plain).disabled(box.isEmpty).overlay(alignment: .trailing) { Divider() }
                    .accessibilityLabel("Show row \(row + 1) on page \(page)")
                    .help(box.isEmpty ? "No reliable row position" : "Show row \(row + 1) on page \(page)")
                    ForEach(widths.indices, id: \.self) { column in
                        Text(verbatim: column < rows[row].count ? rows[row][column] : "")
                            .font(.system(size: 12, weight: row == 0 ? .semibold : .regular).monospacedDigit())
                            .textSelection(.enabled).wrapText()
                            .padding(.horizontal, 9).padding(.vertical, 8)
                            .frame(width: widths[column], alignment: .leading)
                            .overlay(alignment: .trailing) { Divider() }
                    }
                }
                .background(key == selected ? Palette.orange.opacity(0.13) :
                    row == 0 ? Palette.mint.opacity(0.1) : row.isMultiple(of: 2) ? Palette.panel : Palette.canvas)
                .overlay(alignment: .bottom) { Divider() }
                .id(key)
            }
        }.frame(width: widths.reduce(58, +), alignment: .leading)
    }
}
