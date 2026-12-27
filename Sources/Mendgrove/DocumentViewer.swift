import AppKit
import MendgroveCore
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

struct DocumentViewer: View {
    @Environment(Session.self) private var app
    let record: Record
    let initialPage: Int
    @State private var reader = DocumentReader()
    @State private var showInfo = true
    @State private var popover = false
    @State private var confirmTrash = false
    @State private var correction: ViewerCorrection?
    @State private var query = ""
    @State private var focusSearch = UUID()
    @State private var password = ""
    @State private var exporting = false
    @State private var exported = false

    private var sheetSize: CGSize {
        let size = NSScreen.main?.visibleFrame.size ?? CGSize(width: 1280, height: 800)
        return CGSize(width: min(976, max(600, size.width - 70)),
                      height: min(682, max(430, size.height - 96)))
    }

    private var wide: Bool { sheetSize.width >= 845 }
    private var assistantAvailable: Bool {
        reader.source != .dicom && reader.source != .loading && reader.source != .locked &&
            (reader.source != .pdf || reader.canRecognize) &&
            (record.document?.pages.contains { !$0.isEmpty } == true || record.notes?.trim.isEmpty == false)
    }

    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(title: record.title, context: "\(app.person.name)  ·  \(record.date.fullDay)", person: app.person)
            if let doc = record.document {
                documentBody(doc)
            } else {
                EmptyMessage("doc.badge.ellipsis", "No file attached", "Open the associated record to check its details.")
                    .frame(maxHeight: .infinity)
            }
        }
        .frame(width: sheetSize.width, height: sheetSize.height)
        .background(Palette.panel)
        .onExitCommand {
            if reader.request != nil { reader.request = nil }
            else if let mark = reader.highlight { reader.tab = mark.from; reader.highlight = nil }
            else if reader.tab == .text && !query.isEmpty { query = "" }
            else { app.back() }
        }
        .confirmationDialog("Move “\(record.title)” to Recently Deleted?", isPresented: $confirmTrash, titleVisibility: .visible) {
            Button("Move to Recently Deleted", role: .destructive) { app.trash(record) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Linked measurements stay in \(app.person.firstName)’s records. You can restore this document from Recently Deleted.")
        }
        .interactiveDismissDisabled(exporting)
    }

    private func documentBody(_ doc: Document) -> some View {
        VStack(spacing: 0) {
            toolbar(doc)
            Divider()
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    if reader.tab == .preview, let mark = reader.highlight {
                        HStack(spacing: 8) {
                            Image(systemName: "scope").foregroundStyle(Palette.mint)
                            Text("\(mark.label)  ·  Page \(reader.page.number)").font(.callout.weight(.medium))
                            Spacer(minLength: 3)
                            TextAction(mark.from == .tables ? "Back to table" : "Back to text") {
                                reader.tab = mark.from
                            }
                            ViewerIcon("Clear source highlight", "xmark") { reader.highlight = nil }
                        }.padding(.horizontal, 13).padding(.vertical, 4).background(Palette.mint.opacity(0.08))
                    } else if reader.tab == .preview, reader.page.perspective != nil {
                        HStack(spacing: 8) {
                            Image(systemName: "viewfinder").foregroundStyle(Palette.mint)
                            Text("Straightened preview · Check the edges").font(.callout.weight(.medium))
                            Spacer(minLength: 2)
                            Button("Read page", systemImage: "text.viewfinder") { reader.start(.text) }
                                .controlSize(.small).disabled(reader.request != nil)
                                .help("Recognize text on this straightened preview for review")
                        }.padding(.horizontal, 13).frame(minHeight: 38).background(Palette.mint.opacity(0.08))
                    }
                    if let warning = reader.recognitionError {
                        HStack(spacing: 9) {
                            Image(systemName: "exclamationmark.circle").foregroundStyle(Palette.orange)
                            Text(warning).smallLabel().wrapText()
                            Spacer(minLength: 4)
                            ViewerIcon("Dismiss", "xmark") { reader.recognitionError = nil }
                        }.padding(.horizontal, 13).padding(.vertical, 5).background(Palette.orange.opacity(0.08))
                    }
                    canvas(doc).frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Palette.recessed).clipped()
                    if reader.canPreview || (reader.source == .text && reader.tab == .text) || (reader.source == .dicom && reader.bitmap != nil) {
                        Divider()
                        controls
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
                if wide && showInfo {
                    Divider()
                    inspector(doc).frame(width: min(287, sheetSize.width * 0.31))
                }
            }
        }
        .task(id: doc.id) { await reader.load(doc, library: app.state, initial: initialPage) }
        .sheet(item: $correction) { request in
            ViewerCorrectionSheet(request: request, reader: reader)
        }
        .onChange(of: reader.tab) { _, tab in if tab != .preview { reader.highlight = nil } }
        .task(id: app.state.index.id) { await reader.links.load(app.state.index, source: record.id) }
        .task(id: reader.reviewKey) { await reader.links.check(reader.reviewItems) }
        .task(id: reader.rasterPage) { await reader.displayImage() }
        .task(id: reader.request?.id) { await reader.recognize(doc) }
        .task(id: exported) {
            if exported {
                do { try await Task.sleep(for: .seconds(3)); exported = false } catch {}
            }
        }
    }

    private func toolbar(_ doc: Document) -> some View {
        @Bindable var reader = reader
        return HStack(spacing: 8) {
            if reader.canRecognize {
                Picker("Document view", selection: $reader.tab) {
                    Text("Preview").tag(ViewerTab.preview)
                    Text("Text").tag(ViewerTab.text)
                    if #available(macOS 26, *), reader.canRecognize { Text("Tables").tag(ViewerTab.tables) }
                }.labelsHidden().pickerStyle(.segmented).frame(width: reader.canRecognize ? 247 : 172)
                    .disabled(reader.request != nil)
            } else if reader.source == .text && doc.isMarkdown && doc.pageCount <= 1 {
                Picker("Document view", selection: $reader.tab) {
                    Text("Read").tag(ViewerTab.preview)
                    Text("Text").tag(ViewerTab.text)
                }.labelsHidden().pickerStyle(.segmented).frame(width: 166)
            } else if reader.source == .pdf || reader.source == .locked {
                Label("Protected PDF", systemImage: "lock.doc").font(.headline).foregroundStyle(Palette.text)
            } else if reader.source == .dicom {
                Label("DICOM", systemImage: "photo").font(.headline).foregroundStyle(Palette.text)
                if reader.bitmap != nil { Badge("Identification only", tint: Palette.orange) }
            } else {
                Label(reader.source == .text ? "Document text" : "Original file", systemImage: "doc.text")
                    .font(.headline).foregroundStyle(Palette.text)
            }
            Spacer(minLength: 2)
            if reader.canUseText {
                ViewerIcon("Find text", "magnifyingglass") {
                    reader.tab = .text
                    focusSearch = UUID()
                }.keyboardShortcut("f", modifiers: .command).disabled(reader.request != nil)
            }
            Button { export(doc) } label: {
                HStack(spacing: 6) {
                    if exporting { ProgressView().controlSize(.small) }
                    else { Image(systemName: exported ? "checkmark.circle.fill" : "square.and.arrow.up") }
                    Text(exported ? "Exported" : "Export original")
                        .font(.system(size: 12.5, weight: .medium))
                }
                .foregroundStyle(exported ? Palette.mint : Palette.ink)
                .padding(.horizontal, 7).frame(height: 30)
            }
            .clickable().help("Save an unchanged copy of the original file")
            .disabled(reader.original == nil || exporting).opacity(reader.original == nil ? 0.4 : 1)
            Menu {
                Button("Edit Details…", systemImage: "pencil") { edit() }
                if reader.canUseText, reader.page.number <= ScanCorrection.pageLimit {
                    Button("Edit Search Text…", systemImage: "square.and.pencil") { editText(doc) }
                        .disabled(reader.request != nil)
                }
                if app.library.active.count > 1 {
                    Button("Transfer to Another Profile…", systemImage: "person.2.badge.gearshape") {
                        rememberPage()
                        app.push(.transfer(record.id))
                    }
                }
                if reader.canLinkReading {
                    Button("Add Measurement…", systemImage: "plus") { add() }
                }
                if !reader.indexedReadings.isEmpty {
                    Button("Review Saved Text for Readings…", systemImage: "text.badge.checkmark") { review(reader.indexedReadings) }
                }
                if reader.source != .dicom {
                    Button("Ask About This File",systemImage:"sparkles") { ask() }.disabled(!assistantAvailable)
                    Button("Summarize This File",systemImage:"text.alignleft") {
                        app.ask("Summarize this file in plain English.",records:[record.id],submit:true)
                    }.disabled(!assistantAvailable)
                    if (record.document?.pageCount ?? 0) > 1 {
                        Button("Ask About This Page",systemImage:"doc.text") {
                            app.ask(records:[record.id],page:reader.page.number)
                        }.disabled(!assistantAvailable)
                    }
                }
                if reader.canRecognize {
                    Divider()
                    if reader.source == .image {
                        Button(reader.page.perspective == nil ? "Straighten Page" : "Undo Straighten",
                               systemImage: "viewfinder") { reader.togglePerspective() }
                            .disabled(reader.request != nil)
                    }
                    Button("Recognize Text on This Page", systemImage: "text.viewfinder") { reader.start(.text) }
                        .disabled(reader.request != nil)
                    if #available(macOS 26, *) {
                        Button("Read Tables on This Page", systemImage: "tablecells") {
                            reader.tab = .tables
                            reader.start(.tables)
                        }.disabled(reader.request != nil)
                    }
                }
                Divider()
                Button("Move to Recently Deleted…", systemImage: "trash", role: .destructive) { confirmTrash = true }
            } label: {
                Image(systemName: "ellipsis.circle").font(.system(size: 16)).frame(width: 26, height: 28)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("Document actions").help("Document actions")
            Divider().frame(height: 18).padding(.horizontal, 3)
            ViewerIcon("Document details", "sidebar.right", selected: wide ? showInfo : popover) {
                if wide { showInfo.toggle() } else { popover.toggle() }
            }
            .popover(isPresented: $popover, arrowEdge: .bottom) {
                inspector(doc).frame(width: 290, height: min(490, sheetSize.height - 70))
            }
        }.padding(.horizontal, 16).frame(height: 48)
    }

    @ViewBuilder private func canvas(_ doc: Document) -> some View {
        ZStack {
            if reader.tab == .text {
                DocumentTextPanel(doc: doc, reader: reader, query: $query, focusToken: focusSearch) { editText(doc) }
                    .disabled(reader.request != nil)
            } else if reader.tab == .tables {
                DocumentTablesPanel(reader: reader, review: review)
                    .disabled(reader.request != nil)
            } else if reader.source == .text && doc.isMarkdown {
                MarkdownViewer(text: reader.text(doc,on:1))
            } else {
                preview(doc)
            }
            if let work = reader.request {
                VStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text(work.kind.title)
                        .font(.headline)
                    Button("Cancel") { reader.request = nil }.controlSize(.small)
                }.padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
                    .shadow(color: .black.opacity(0.09), radius: 12, y: 5)
            }
        }
    }

    @ViewBuilder private func preview(_ doc: Document) -> some View {
        switch reader.source {
        case .loading:
            ProgressView("Opening original…").controlSize(.small)
        case .locked:
            VStack(spacing: 14) {
                SymbolTile(name: "lock.doc.fill", tint: Palette.mint, size: 48)
                Text("This PDF is password protected").font(.rounded(17, .semibold))
                SecureField("PDF password", text: $password).fieldStyle()
                    .onSubmit(unlock).frame(width: 250)
                if reader.unlockError { Text("That password didn’t unlock this file.").foregroundStyle(Palette.orange) }
                Button("Unlock for viewing", action: unlock).buttonStyle(ActionButtonStyle()).disabled(password.isEmpty)
                Text("Mendgrove won’t save the password.").smallLabel()
            }
        case .pdf where !reader.page.adjusted && reader.highlight == nil:
            if let pdf = reader.pdf { DocumentPDFCanvas(reader: reader, pdf: pdf, page: reader.page.number) }
        case .pdf, .image:
            if let error = reader.renderingError {
                EmptyMessage("photo.badge.exclamationmark", "Preview unavailable", error) {
                    if reader.page.adjusted { Button("Reset preview") { reader.reset() } }
                }
            } else if let image = reader.bitmap, reader.bitmapPage?.number == reader.page.number {
                DocumentPhotoCanvas(image: image, zoom: reader.zoom, highlight: reader.highlight?.bounds)
                    .id(reader.page.perspective)
                    .overlay(alignment: .topTrailing) {
                        if reader.bitmapPage != reader.page {
                            ProgressView().controlSize(.small).padding(12)
                                .background(.regularMaterial, in: Circle()).padding(10)
                        }
                    }
            } else {
                ProgressView().controlSize(.small)
            }
        case .dicom:
            DocumentDICOMCanvas(reader: reader, exporting: exporting) { export(doc) }
        case .text, .unavailable:
            EmptyMessage("doc", reader.error == nil ? "No preview for this file" : "Couldn’t open this file",
                         reader.error ?? "You can export the original and open it in a compatible app.") {
                if reader.original != nil { Button("Export original…") { export(doc) }.disabled(exporting) }
            }
        }
    }

    private var controls: some View {
        HStack(spacing: 6) {
            if reader.source == .dicom {
                Text("Single image").smallLabel()
            } else if reader.pageCount > 1 {
                ViewerPageControl(reader: reader)
            } else if reader.tab != .preview || !reader.canRecognize {
                Text("Page 1 of 1").smallLabel()
            }
            Spacer(minLength: 2)
            if reader.tab == .preview {
                zoomControls
                if reader.canRecognize {
                    Divider().frame(height: 18).padding(.horizontal, 2)
                    if reader.source == .image {
                        Button(reader.page.perspective == nil ? "Straighten" : "Undo straighten", systemImage: "viewfinder") {
                            reader.togglePerspective()
                        }.controlSize(.small)
                            .help("Correct the angle of a photographed page without changing the original file")
                    }
                    ViewerIcon("Rotate clockwise", "rotate.right") { reader.rotate() }
                    ViewerIcon("Sharpen in black and white", "wand.and.stars", selected: reader.page.enhanced) {
                        reader.enhance()
                    }
                    if reader.page.adjusted {
                        ViewerIcon("Restore original preview", "arrow.counterclockwise") { reader.reset() }
                    }
                }
            } else if reader.tab == .text && reader.canRecognize {
                if let match = reader.search.active, match.page == reader.page.number {
                    Button { reader.start(.locate(match.range)) } label: {
                        Label("Show on page", systemImage: "scope")
                    }.controlSize(.small)
                    .help("Locate this row on the page. Scans may need another local text recognition pass.")
                }
                Button { reader.start(.text) } label: {
                    Label(reader.page.adjusted ? "Read adjusted page" : "Recognize page", systemImage: "text.viewfinder")
                }.controlSize(.small).help("Recognize the current page on this Mac without changing saved text")
            } else if reader.tab == .tables, reader.result != nil {
                Button("Read tables again") { reader.start(.tables) }.controlSize(.small)
            }
        }
        .disabled(reader.request != nil)
        .padding(.horizontal, 12).frame(height: 46)
    }

    private var zoomControls: some View {
        HStack(spacing: 1) {
            ViewerIcon("Zoom out", "minus.magnifyingglass") { reader.zoom.change(.smaller) }
                .keyboardShortcut("-", modifiers: .command)
            Menu {
                Button("Fit Page") { reader.zoom.change(.fit) }.keyboardShortcut("0", modifiers: .command)
                Button("Fit Width") { reader.zoom.change(.width) }
                Button("Actual Size") { reader.zoom.change(.actual) }
                if reader.canLoadDetail {
                    Divider()
                    Toggle("Higher Detail", isOn: Binding(get: { reader.page.higherDetail }, set: { reader.page.higherDetail = $0 }))
                        .help("Load up to 4,600 pixels on the longest edge for small print")
                }
            } label: {
                Text("\(reader.zoom.percent)%").font(.system(size: 12, weight: .medium).monospacedDigit())
            }.menuStyle(.borderlessButton).fixedSize().frame(minWidth: 60)
                .accessibilityLabel("Zoom \(reader.zoom.percent) percent")
            ViewerIcon("Zoom in", "plus.magnifyingglass") { reader.zoom.change(.larger) }
                .keyboardShortcut("=", modifiers: .command)
        }
    }

    private func inspector(_ doc: Document) -> some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView { inspectorDetails(doc) }
                    .onChange(of: reader.links.page) { _, _ in proxy.scrollTo("links", anchor: .top) }
            }
            Divider()
            reviewActions
        }.background(Palette.panel)
    }

    private func inspectorDetails(_ doc: Document) -> some View {
        LazyVStack(alignment: .leading, spacing: 15) {
            HStack(spacing: 10) {
                SymbolTile(name: reader.source == .image || reader.source == .dicom ? "photo.fill" : "doc.text.fill", tint: Palette.blue, size: 35)
                VStack(alignment: .leading, spacing: 4) {
                    Text(doc.filename).font(.system(size: 13, weight: .semibold))
                        .lineLimit(3).truncationMode(.middle).textSelection(.enabled)
                    Text(doc.summary).font(.system(size: 11.5)).foregroundStyle(Palette.text).wrapText()
                }
            }
            Divider()
            HStack {
                Text("Details").font(.rounded(15, .semibold))
                Spacer()
                TextAction("Edit", action: edit)
            }
            Grid(alignment: .leading, horizontalSpacing: 13, verticalSpacing: 9) {
                detail("Date", record.date.fullDay)
                detail("Type", record.detail?.trim.or("Document") ?? "Document")
                if reader.canUseText, let edits = doc.correctedPages, !edits.isEmpty {
                    detail("Search text", edits.count == 1 ? "1 edited page" : "\(edits.count) edited pages")
                }
                if let source = record.source, !source.trim.isEmpty { detail("Source", source) }
                if let tags = record.tags, !tags.isEmpty { detail("Tags", tags.joined(separator: ", ")) }
            }
            if let notes = record.notes, !notes.trim.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Notes").smallLabel()
                    Text(notes).font(.system(size: 13)).lineSpacing(2).wrapText().textSelection(.enabled)
                }
            }
            if !doc.warnings.isEmpty && reader.source != .dicom {
                Text(doc.warnings.joined(separator: "\n")).font(.system(size: 12)).wrapText()
                    .foregroundStyle(Palette.orange).padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Palette.orange.opacity(0.075), in: RoundedRectangle(cornerRadius: 10))
            }
            if reader.canLinkReading || reader.links.count > 0 {
                Divider()
                linkedSection
            }
        }.padding(18)
    }

    private var reviewActions: some View {
        VStack(spacing: 10) {
            let readings = reader.reviewItems
            let pending = reader.pendingReview
            let saved = readings.count - (pending?.count ?? readings.count)
            if saved > 0 && reader.tab != .tables {
                HStack(spacing: 5) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Palette.green)
                    Text("\(saved) already linked").smallLabel()
                    Spacer(minLength: 2)
                    TextAction("Review all") { review(readings) }
                }
            }
            if reader.links.ready && reader.links.hasLabResults {
                Button {
                    app.dismiss()
                    app.openLabs(record.id)
                } label: {
                    Label("View lab results",systemImage:SectionPage.labs.symbol).frame(maxWidth:.infinity)
                }.buttonStyle(ActionButtonStyle(filled:false))
            }
            if let source = record.sourceID, let parent = app.index.byID[source],parent.document?.study != nil {
                Button {
                    if app.panels.dropLast().contains(where:{ if case .detail(let id,_) = $0.value { return id == source };return false }) {
                        while let last = app.panels.last {
                            if case .detail(let id,_) = last.value,id == source { break }
                            app.back()
                        }
                    } else {
                        rememberPage()
                        app.push(.detail(source,record.sourcePage ?? parent.startingPage))
                    }
                } label: {
                    Label("Open CT study",systemImage:"square.3.layers.3d").frame(maxWidth:.infinity)
                }.buttonStyle(ActionButtonStyle(filled:false))
            }
            if reader.source == .dicom {
                Label("Keep this file private. Original DICOM data may include patient identifiers.",
                      systemImage: "lock.fill").smallLabel().wrapText()
            } else if pending == nil && reader.tab != .tables {
                ProgressView("Checking linked readings…").controlSize(.small)
            } else if let pending, !pending.isEmpty && reader.tab != .tables {
                Button { review(pending) } label: {
                    Label("Review \(pending.count) \(pending.count == 1 ? "reading" : "readings")",
                          systemImage: "text.badge.checkmark")
                        .frame(maxWidth: .infinity)
                }.buttonStyle(ActionButtonStyle())
            } else if reader.canLinkReading {
                Button(action: add) {
                    Label("Add measurement", systemImage: "plus").frame(maxWidth: .infinity)
                }.buttonStyle(ActionButtonStyle())
            }
            if assistantAvailable {
                Button(action: ask) {
                    Label("Ask about this file", systemImage: "sparkles")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Palette.indigo).frame(maxWidth: .infinity).frame(height: 28)
                }.clickable().help("Open Ask Mendgrove with just this file selected")
            }
        }.padding(.horizontal, 17).padding(.vertical, 13)
    }

    private func detail(_ field: String, _ value: String) -> some View {
        GridRow(alignment: .firstTextBaseline) {
            Text(field).smallLabel()
            Text(value).font(.system(size: 13)).wrapText().textSelection(.enabled)
        }
    }

    @ViewBuilder private var linkedSection: some View {
        @Bindable var links = reader.links
        HStack {
            Text("Linked records").font(.rounded(15, .semibold))
            if links.ready, links.count > 0 { Text("\(links.count)").smallLabel() }
            Spacer()
            if reader.canLinkReading { ViewerIcon("Add a linked measurement", "plus.circle", action: add) }
        }.id("links")
        if !links.ready {
            ProgressView().controlSize(.small)
        } else if links.count == 0 {
            Text("Add a measurement to keep a link back to this page.").smallLabel().wrapText()
        } else {
            if links.count > links.pageSize {
                SearchBox(label: "Filter by name or unit", query: $links.query)
                    .task(id: links.query) { await links.filter() }
                if links.filtering {
                    ProgressView("Filtering records…").controlSize(.small)
                } else if links.total == 0 {
                    Text("No linked records match.").smallLabel()
                } else {
                    if links.total != links.count { Text("\(links.total) matching").smallLabel() }
                    if links.pageCount > 1 { LinkedPageControl(links: links) }
                }
            }
            if !links.filtering {
                ForEach(links.visible) { row in linkedRecord(row) }
                if links.pageCount > 1 { LinkedPageControl(links: links) }
            }
        }
    }

    private func linkedRecord(_ row: Record) -> some View {
        Button {
            rememberPage()
            app.push(.detail(row.id, 1))
        } label: {
            HStack(spacing: 9) {
                SymbolTile(name: row.kind.symbol, tint: row.kind.tint, size: 29)
                VStack(alignment: .leading, spacing: 3) {
                    Text(row.title).font(.system(size: 12.5, weight: .semibold)).lineLimit(2)
                    let pageLabel = row.sourcePage.map { "  ·  p. \($0)" } ?? ""
                    Text((row.reading?.formatted ?? row.date.fullDay) + pageLabel)
                        .font(.system(size: 12).monospacedDigit()).foregroundStyle(Palette.text).lineLimit(2)
                    if row.reading != nil, reader.links.count > reader.links.pageSize {
                        Text(row.date.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 2)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            }.padding(.vertical, 4).padding(.horizontal, 4)
        }.clickable().padding(.vertical, -5).padding(.horizontal, -4)
            .contextMenu {
                if reader.canPreview || reader.source == .text,
                   let number = row.sourcePage, number > 0, number <= reader.pageCount {
                    Button("Go to Page \(number)") {
                        reader.move(to: number)
                        reader.tab = reader.canPreview ? .preview : .text
                    }
                }
                if let key = row.metric {
                    Button("Show Trend") { app.dismiss(); app.navigate(.trends, metric: key) }
                }
            }
    }

    private func rememberPage() {
        popover = false
        guard let index = app.panels.indices.last,
              case .detail(let id, let number) = app.panels[index].value,
              id == record.id, number != reader.page.number else { return }
        app.panels[index] = PresentedPanel(value: .detail(id, reader.page.number))
    }

    private func add() {
        guard reader.canLinkReading else { return }
        rememberPage()
        app.new(.measurement, date: record.date, source: record, page: reader.page.number)
    }
    private func edit() { rememberPage(); app.push(.edit(record)) }
    private func editText(_ doc: Document) {
        guard reader.request == nil, reader.canUseText, let original = reader.original,
              let space = ScanCorrection.availableBytes(in: doc, page: reader.page.number) else {
            reader.recognitionError = "Search text can be edited for the first 200 pages, up to 2 MB per file."
            return
        }
        let temporary = reader.selectedTextIsTemporary
        let page = temporary ? reader.editedText?.page ?? reader.page : reader.page
        let saved = doc.pages.indices.contains(page.number - 1) ? doc.pages[page.number - 1] : ""
        correction = ViewerCorrection(recordID: record.id, revision: app.index.id, page: page, bytes: original,
                                      saved: saved, initial: reader.text(doc, on: page.number), capacity: space,
                                      temporary: temporary, compare: reader.canRecognize)
    }
    private func ask() { app.ask(records:[record.id]) }
    private func review(_ candidates: [ScanCandidate]) {
        guard !candidates.isEmpty else { return }
        rememberPage()
        app.push(.selectReadings(record.id, candidates))
    }
    private func unlock() {
        reader.unlock(password, initial: initialPage)
        password = ""
    }
    private func export(_ doc: Document) {
        guard !exporting, let bytes = reader.original else { return }
        let panel = NSSavePanel()
        panel.title = "Export original"
        panel.prompt = "Export"
        panel.message = "This copy includes the original file and its metadata. Save it somewhere private."
        panel.nameFieldStringValue = (doc.filename as NSString).lastPathComponent
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        if let type = UTType(filenameExtension: doc.fileExtension) { panel.allowedContentTypes = [type] }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        exporting = true
        let libraries = app.repo.directory
        let active = app.state.url
        Task {
            defer { exporting = false }
            do {
                try await OriginalExport.write(bytes, to: url, libraries: libraries, active: active)
                exported = true
            } catch { app.fail(error) }
        }
    }
}

private struct LinkedPageControl: View {
    let links: ViewerLinks
    @State private var number = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            ViewerIcon("Previous linked records", "chevron.left") { links.move(to: links.page - 1) }
                .disabled(links.page == 0)
            Spacer(minLength: 0)
            TextField("Page", text: $number)
                .textFieldStyle(.roundedBorder).frame(width: 55).multilineTextAlignment(.center)
                .font(.system(size: 12).monospacedDigit()).accessibilityLabel("Linked records page")
                .focused($focused)
                .onSubmit {
                    if let page = Int(number.trim), page > 0 { links.move(to: page - 1) }
                    number = String(links.page + 1)
                    focused = false
                }
                .onChange(of: links.page, initial: true) { _, page in number = String(page + 1) }
                .onChange(of: focused) { _, active in if !active { number = String(links.page + 1) } }
            Text("of \(links.pageCount)").smallLabel().monospacedDigit().lineLimit(1)
            Spacer(minLength: 0)
            ViewerIcon("Next linked records", "chevron.right") { links.move(to: links.page + 1) }
                .disabled(links.page + 1 == links.pageCount)
        }
    }
}

private struct ViewerPageControl: View {
    let reader: DocumentReader
    @State private var number = ""
    @FocusState private var focused: Bool
    var body: some View {
        HStack(spacing: 5) {
            ViewerIcon("Previous page", "chevron.left") { reader.move(to: reader.page.number - 1) }
                .disabled(reader.page.number == 1).keyboardShortcut(.leftArrow, modifiers: .command)
            TextField("Page", text: $number)
                .textFieldStyle(.roundedBorder).frame(width: 48).multilineTextAlignment(.center)
                .font(.system(size: 12).monospacedDigit()).accessibilityLabel("Go to page").focused($focused)
                .onSubmit {
                    if let page = Int(number.trim) { reader.move(to: page) }
                    number = String(reader.page.number)
                    focused = false
                }
                .onChange(of: reader.page.number, initial: true) { _, page in number = String(page) }
                .onChange(of: focused) { _, active in if !active { number = String(reader.page.number) } }
            Text("of \(reader.pageCount)").smallLabel().monospacedDigit().lineLimit(1)
            ViewerIcon("Next page", "chevron.right") { reader.move(to: reader.page.number + 1) }
                .disabled(reader.page.number == reader.pageCount).keyboardShortcut(.rightArrow, modifiers: .command)
        }
    }
}

private struct ViewerIcon: View {
    @Environment(\.isEnabled) private var enabled
    let label: String
    let symbol: String
    var selected: Bool
    let action: () -> Void

    init(_ label: String, _ symbol: String, selected: Bool = false, action: @escaping () -> Void) {
        self.label = label; self.symbol = symbol; self.selected = selected; self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 14, weight: .medium))
                .foregroundStyle(selected ? Palette.mint : Palette.ink)
                .frame(width: 30, height: 30)
                .background(selected ? Palette.mint.opacity(0.11) : .clear, in: RoundedRectangle(cornerRadius: 8))
        }
        .clickable().opacity(enabled ? 1 : 0.34)
        .help(label).accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
