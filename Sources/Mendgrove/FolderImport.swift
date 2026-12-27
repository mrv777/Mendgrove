import SwiftUI
import MendgroveCore

private typealias Listing = FolderImport

@MainActor @Observable
private final class FolderFlow {
    var listing: Listing?
    var selected = Listing.Selection() {
        didSet { if selectedOnly { sortedSelection = selected.offsets.sorted() } }
    }
    private var sortedSelection = [Int]()
    var batches = [Listing.Batch]()
    var page = 0
    var query = ""
    var category: Listing.Category?
    var nested = false
    var selectedOnly = false {
        didSet { sortedSelection = selectedOnly ? selected.offsets.sorted() : [] }
    }
    var visited = 0
    private enum Phase {
        case idle, scanning, ready, filtering, validating, failed(String)
    }
    private var phase = Phase.idle
    var scanning: Bool { if case .scanning = phase { true } else { false } }
    var filtering: Bool { if case .filtering = phase { true } else { false } }
    var checking: Bool { if case .validating = phase { true } else { false } }
    var error: String? { if case .failed(let issue) = phase { issue } else { nil } }
    var change: String?
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var profile: UUID?
    @ObservationIgnored private var revision: UUID?

    var batch: Listing.Batch? { batches.indices.contains(page) ? batches[page] : nil }
    var offsets: [Int] { selectedOnly ? sortedSelection : batch?.offsets ?? [] }
    var outside: Int { selectedOnly ? 0 : selected.offsets.subtracting(batch?.offsets ?? []).count }
    var singleDataFile: Bool { selected.offsets.count == 1 && selected.structured == 1 }
    var studyFiles: Bool {
        guard selected.offsets.count > 1, let listing else { return false }
        return selected.offsets.allSatisfy { i in listing.files.indices.contains(i) && StudyImport.isSlice(listing.files[i].url) }
    }
    var watchFiles: Bool {
        guard selected.offsets.count > 1, let listing else { return false }
        return selected.offsets.allSatisfy { i in
            listing.files.indices.contains(i) && ["fit","tcx"].contains(listing.files[i].ext)
        }
    }
    var singleArchive: Bool {
        guard singleDataFile, let i = selected.offsets.first, let listing, listing.files.indices.contains(i) else { return false }
        return listing.files[i].ext == "zip"
    }
    var canContinue: Bool {
        guard case .ready = phase else { return false }
        return !selected.offsets.isEmpty
    }

    func cancel() {
        generation = UUID()
        work?.cancel()
        work = nil
        phase = listing == nil ? .idle : .ready
    }

    func reload(_ urls: [URL], app: Session) {
        cancel()
        listing = nil
        page = 0
        selected = .init()
        selectedOnly = false
        batches = []
        visited = 0
        change = nil
        phase = .scanning
        profile = app.person.id
        revision = app.index.id
        let protected = [app.repo.directory] + [app.state.url].compactMap { $0 }
        let nested = nested, token = generation, query = query, category = category
        let progress: @Sendable (Int) -> Void = { [weak self] count in
            Task { @MainActor in
                guard let self, self.generation == token, self.scanning else { return }
                self.visited = max(self.visited, count)
            }
        }
        work = Task {
            do {
                let (files, pages) = try await Self.worker {
                    let listing = try Listing.scan(urls, includeSubfolders: nested, excluding: protected, progress: progress)
                    return (listing, try listing.batches(query: query, category: category))
                }
                try Task.checkCancellation()
                guard generation == token else { return }
                listing = files
                batches = pages
                phase = .ready
            } catch {
                guard generation == token, !Task.isCancelled else { return }
                phase = .failed(error.localizedDescription)
            }
        }
    }

    func filter(immediate: Bool = false) {
        guard let listing, !scanning, !checking else { return }
        cancel()
        let query = query, category = category, token = generation
        phase = .filtering
        work = Task {
            do {
                if !immediate && !query.isEmpty { try await Task.sleep(for: .milliseconds(140)) }
                let pages = try await Self.worker { try listing.batches(query: query, category: category) }
                try Task.checkCancellation()
                guard generation == token else { return }
                page = 0
                batches = pages
                phase = .ready
            } catch {
                guard generation == token, !Task.isCancelled else { return }
                phase = .failed(error.localizedDescription)
            }
        }
    }

    func choose(_ value: Bool, file: Listing.File) {
        selected.set(value, file: file)
        if selected.offsets.isEmpty { selectedOnly = false }
    }

    func review(_ app: Session, originalOnly: Bool = false) {
        guard canContinue, let listing, !app.saving, !app.changingProfile else { return }
        let ids = selected.offsets, parse = (singleDataFile || watchFiles) && !originalOnly
        let study = studyFiles && !originalOnly
        cancel()
        let token = generation
        let panel = app.panels.last?.id
        phase = .validating
        work = Task {
            defer { if generation == token { phase = .ready } }
            do {
                let files = try await Self.worker { try listing.validatedURLs(ids) }
                try Task.checkCancellation()
                guard generation == token, panel == app.panels.last?.id else { return }
                guard profile == app.person.id, revision == app.index.id, ids == selected.offsets, !app.saving, !app.changingProfile else {
                    throw LibraryError.stale
                }
                if app.isSample { app.present(study ? .startStudy(files) : .start(files)) }
                else if study || (parse && files.count == 1 && StudyImport.looksLikeExport(files[0])) { app.present(.studyFiles(files)) }
                else if parse, files.count > 1 { app.present(.watchFiles(files)) }
                else if parse, let url = files.first { app.present(.structured(url)) }
                else { app.present(.files(files)) }
            } catch {
                if !Task.isCancelled { change = error.localizedDescription }
            }
        }
    }

    private static func worker<T: Sendable>(_ run: @escaping @Sendable () throws -> T) async throws -> T {
        let worker = Task.detached(priority: .userInitiated, operation: run)
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
    }
}

@MainActor struct FolderImportPanel: View {
    let urls: [URL]
    @Environment(Session.self) private var app
    @State private var flow = FolderFlow()
    @State private var showSkipped = false
    @State private var started = false
    @FocusState private var finding: Bool
    @FocusState private var choosingBatch: Bool

    private var width: CGFloat { min(860, sheetWidth) }
    private var compact: Bool { width < 760 || sheetHeight < 540 }
    private var title: String {
        urls.count == 1 ? urls[0].lastPathComponent : "\(urls.count.formatted()) selections"
    }

    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(title: "Choose files to review", context: "Destination · \(app.person.name)   ·   \(title)", person: app.person)
            Group {
                if flow.scanning { loading }
                else if let error = flow.error {
                    EmptyMessage("folder.badge.questionmark", "Couldn’t list the files", error) {
                        if flow.nested {
                            Button("List top level only") { flow.nested = false; flow.reload(urls, app: app) }
                        }
                        Button("Try again") { flow.reload(urls, app: app) }
                    }
                } else if let listing = flow.listing {
                    content(listing)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .disabled(flow.checking)
            footer
        }
        .frame(width: width, height: min(635, sheetHeight))
        .background(Palette.canvas)
        .onAppear {
            guard !started else { return }
            started = true
            flow.reload(urls, app: app)
        }
        .onDisappear { flow.cancel() }
        .onChange(of: flow.query) { flow.filter() }
        .onChange(of: flow.category) { flow.filter(immediate: true) }
        .alert("Review the file list again", isPresented: Binding(get: { flow.change != nil },
               set: { if !$0 { flow.change = nil } })) {
            Button("Refresh list") { flow.reload(urls, app: app) }
            Button("Cancel", role: .cancel) {}
        } message: { Text(flow.change ?? "") }
    }

    private var loading: some View {
        VStack(spacing: 14) {
            ProgressView()
            Text("Listing files…").font(.rounded(17, .semibold))
            Text(flow.visited == 0 ? "Checking names, types and sizes on this Mac." :
                    "\(flow.visited.formatted()) items checked on this Mac.").smallLabel()
        }.padding(20)
    }

    private func content(_ listing: Listing) -> some View {
        VStack(alignment: .leading, spacing: compact ? 8 : 12) {
            tools(listing)
            actions(listing)
            fileList(listing)
            if flow.batches.count > 1 && !flow.selectedOnly { navigation }
            selectionInfo
        }.padding(.horizontal, compact ? 16 : 22).padding(.vertical, compact ? 10 : 16)
    }

    private func tools(_ listing: Listing) -> some View {
        @Bindable var flow = flow
        return HStack(spacing: 12) {
            HStack(spacing: 7) {
                Button { finding = true } label: { Image(systemName: "magnifyingglass").foregroundStyle(.secondary) }
                    .buttonStyle(.plain).keyboardShortcut("f").controlHelp("Search files")
                TextField("Search name, folder or type", text: $flow.query)
                    .textFieldStyle(.plain).focused($finding).onSubmit { finding = false }
                if !flow.query.isEmpty {
                    Button { flow.query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                        .buttonStyle(.plain).controlHelp("Clear search")
                }
            }
            .padding(.horizontal, 11).frame(height: 33)
            .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(finding ? Palette.mint : .clear, lineWidth: 1.8))
            .disabled(flow.selectedOnly)
            Picker("File type", selection: $flow.category) {
                Text("All types").tag(Listing.Category?.none)
                ForEach(Listing.Category.allCases) { type in
                    Text(type.rawValue).tag(Optional(type))
                }
            }.labelsHidden().frame(width: compact ? 120 : 146).disabled(flow.selectedOnly)
            if listing.hasFolders {
                Toggle("Include subfolders", isOn: Binding(get: { flow.nested }, set: { value in
                    flow.nested = value
                    flow.reload(urls, app: app)
                })).toggleStyle(.checkbox).help("Refresh the listing and clear the current selection.")
            }
            Button { flow.reload(urls, app: app) } label: { Image(systemName: "arrow.clockwise") }
                .buttonStyle(.borderless).keyboardShortcut("r")
                .accessibilityLabel("Refresh files").help("Refresh files and clear the selection")
        }
    }

    private var listTitle: String {
        if flow.selectedOnly { return "Selected files" }
        guard let batch = flow.batch, let total = flow.batches.last?.positions.upperBound else { return "0 files" }
        if flow.batches.count == 1 { return total == 1 ? "1 file" : "\(total.formatted()) files" }
        let first = batch.positions.lowerBound.formatted(), last = batch.positions.upperBound.formatted()
        if first == last { return "File \(first) of \(total.formatted())" }
        return "Files \(first)–\(last) of \(total.formatted())"
    }

    private func actions(_ listing: Listing) -> some View {
        return HStack(spacing: 12) {
            Text(listTitle)
                .font(.rounded(14, .semibold)).foregroundStyle(Palette.ink)
            if !listing.skipped.isEmpty {
                Button { showSkipped = true } label: {
                    Badge("\(listing.skippedCount.formatted()) skipped", tint: Palette.orange, symbol: "info.circle")
                }.buttonStyle(.plain).popover(isPresented: $showSkipped) { skipped(listing) }
            }
            Spacer(minLength: 3)
            if !flow.selectedOnly, let batch = flow.batch {
                let label = flow.outside > 0 ? "Use this batch" : flow.batches.count > 1 ? "Select batch" : "Select all"
                Button(label) { flow.selected.use(batch, in: listing) }
                    .keyboardShortcut(finding || choosingBatch ? nil : KeyboardShortcut("a")).disabled(flow.filtering)
                    .help("Replace the selection with the files in this batch.")
            }
            Button("Clear") { flow.selected = .init(); flow.selectedOnly = false }
                .disabled(flow.selected.offsets.isEmpty)
        }
        .buttonStyle(.plain).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Palette.mint)
    }

    private func skipped(_ listing: Listing) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            Text("Skipped items").font(.rounded(17, .semibold))
            Text("A skipped folder counts once. Files inside it are left out.").smallLabel().wrapText()
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 11) {
                    ForEach(listing.skipped) { group in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(group.reason.rawValue).fontWeight(.medium)
                                Spacer()
                                Text(group.count.formatted()).monospacedDigit()
                            }
                            ForEach(group.examples.indices, id: \.self) { i in
                                Text(group.examples[i]).smallLabel().lineLimit(1).truncationMode(.middle)
                                    .help(group.examples[i])
                            }
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxHeight: 265)
            Text("Select individual files directly for an unusual file type or a specific image from a study.")
                .smallLabel().wrapText()
        }.padding(17).frame(width: 370)
    }

    private func fileList(_ listing: Listing) -> some View {
        let ids = flow.offsets
        return Group {
            if ids.isEmpty {
                ScrollView {
                    VStack(spacing: 7) {
                        Image(systemName: listing.files.isEmpty ? "folder" : "magnifyingglass")
                            .font(.title).foregroundStyle(Palette.mint)
                        Text(listing.files.isEmpty ? "No files to review" : "No matching files")
                            .font(.rounded(16, .semibold))
                        if !listing.files.isEmpty {
                            TextAction("Clear search and type") { flow.query = ""; flow.category = nil }
                        } else if !flow.nested && listing.skipped.contains(where: { $0.reason == .subfolder }) {
                            TextAction("Include subfolders") { flow.nested = true; flow.reload(urls, app: app) }
                        } else {
                            Text(listing.skipped.isEmpty ? "Choose a folder with documents, images or health exports." :
                                    "Check the skipped items or select individual files.").smallLabel().wrapText()
                        }
                    }.frame(maxWidth: .infinity).padding(16)
                }
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(ids, id: \.self) { i in
                            let file = listing.files[i]
                            FolderFileRow(file: file, checked: flow.selected.offsets.contains(i),
                                          enabled: flow.selected.canSelect(file), compact: compact) {
                                flow.choose($0, file: file)
                            }
                        }
                    }
                }.id(flow.page).id(flow.selectedOnly)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.panel, in: RoundedRectangle(cornerRadius: 13))
        .clipShape(RoundedRectangle(cornerRadius: 13))
        .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(Palette.line))
        .overlay {
            if flow.filtering { ProgressView().padding(8).background(.regularMaterial, in: Circle()) }
        }.disabled(flow.filtering)
    }

    private var navigation: some View {
        HStack(spacing: 9) {
            Text("Batch").smallLabel()
            TextField("Batch", value: Binding(get: { flow.page + 1 }, set: { value in
                flow.page = min(max(value, 1), max(1, flow.batches.count)) - 1
            }), format: .number.grouping(.never)).frame(width: 50)
                .focused($choosingBatch).onSubmit { choosingBatch = false }
                .multilineTextAlignment(.center).accessibilityLabel("Batch number")
            Text("of \(flow.batches.count.formatted())").smallLabel()
            if let batch = flow.batch {
                Text("· \(folderSize(batch.bytes))").smallLabel()
            }
            Spacer()
            Button { flow.page -= 1 } label: { Image(systemName: "chevron.left") }
                .keyboardShortcut("[").disabled(flow.page == 0).controlHelp("Previous batch")
            Button { flow.page += 1 } label: { Image(systemName: "chevron.right") }
                .keyboardShortcut("]").disabled(flow.page + 1 >= flow.batches.count).controlHelp("Next batch")
        }.controlSize(.small).disabled(flow.filtering || flow.batches.isEmpty)
    }

    private var selectionInfo: some View {
        let count = flow.selected.offsets.count
        let others = flow.outside
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("\(count) of 300 selected").fontWeight(.semibold)
                Text("·  \(folderSize(flow.selected.bytes)) of 512 MiB").smallLabel()
                if others > 0 {
                    Text("·  \(others) outside this batch").foregroundStyle(Palette.orange).font(.caption)
                }
                Spacer(minLength: 0)
                if count > 0 {
                    TextAction(flow.selectedOnly ? "Back to list" : "View selection") { flow.selectedOnly.toggle() }
                }
            }.lineLimit(1)
            if app.isSample {
                Label("Create a personal library before reviewing these files.", systemImage: "lock.fill").smallLabel()
            } else if flow.studyFiles {
                Label("Review the selected files as one CT series or import them separately.",systemImage:"square.3.layers.3d").smallLabel().wrapText()
            } else if flow.watchFiles {
                Label("Review watch readings for one person, or store just the original files.",systemImage:"applewatch").smallLabel().wrapText()
            } else if count > 1 && flow.selected.structured > 0 {
                Label("This batch keeps data files as originals. Select one alone to import its entries.",
                      systemImage: "tablecells").smallLabel().wrapText()
            } else if flow.singleArchive {
                Label("Review entries or keep the entire ZIP, including unrelated files.", systemImage: "archivebox").smallLabel().wrapText()
            } else if flow.singleDataFile {
                Label("Review individual entries or keep only the original file.", systemImage: "tablecells").smallLabel()
            } else {
                Label("Only names and sizes are listed. Selected files are read in the next step.",
                      systemImage: "lock.fill").smallLabel().wrapText()
            }
        }
    }

    private var footer: some View {
        PanelFooter {
            if flow.checking {
                ProgressView().controlSize(.small)
                Text("Checking selected files…").smallLabel()
            } else if flow.listing != nil {
                if (flow.singleDataFile || flow.watchFiles || flow.studyFiles) && !app.isSample {
                    Button(flow.studyFiles ? "Separate files" : flow.watchFiles ? "Originals only" : flow.singleArchive ? "Entire ZIP only" : "Original only") {
                        flow.review(app, originalOnly: true)
                    }.disabled(!flow.canContinue)
                }
                let count = flow.selected.offsets.count
                let label = app.isSample ? "Create my library…" : flow.studyFiles ? "Review CT study" : flow.watchFiles ? "Review watch data" : flow.singleDataFile ? "Review entries" :
                    count == 0 ? "Review files" : count == 1 ? "Review file" : "Review \(count) files"
                Button(label) { flow.review(app) }
                    .keyboardShortcut(finding || choosingBatch ? nil : .defaultAction).buttonStyle(ActionButtonStyle())
                    .disabled(!flow.canContinue || app.saving || app.changingProfile)
            }
        }
    }
}

private func folderSize(_ bytes: Int) -> String {
    guard bytes >= 1024 else { return bytes == 1 ? "1 byte" : "\(bytes) bytes" }
    let megabytes = bytes >= 1 << 20
    let value = Double(bytes) / (megabytes ? 1_048_576 : 1_024)
    return value.formatted(.number.precision(.fractionLength(0...1))) + (megabytes ? " MiB" : " KiB")
}

private struct FolderFileRow: View {
    let file: Listing.File
    let checked: Bool
    let enabled: Bool
    let compact: Bool
    let choose: (Bool) -> Void

    private var style: (String, Color) {
        switch file.category {
        case .pdf: ("doc.richtext", Palette.coral)
        case .photo: ("photo", Palette.blue)
        case .data:
            (file.ext == "zip" ? "doc.zipper" : ["fit", "tcx"].contains(file.ext) ? "applewatch" : "tablecells", Palette.mint)
        case .text: ("doc.text", Palette.indigo)
        case .imaging: ("viewfinder", Palette.violet)
        case .other: ("doc", Palette.text)
        }
    }
    var body: some View {
        let ext = file.ext.isEmpty ? "File" : file.ext.uppercased()
        let size = folderSize(file.bytes)
        Toggle(isOn: Binding(get: { checked }, set: choose)) {
            HStack(spacing: 10) {
                if !compact { SymbolTile(name: style.0, tint: style.1, size: 30) }
                VStack(alignment: .leading, spacing: 3) {
                    Text(file.name).font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.ink)
                    if let slash = file.path.lastIndex(of: "/") {
                        Text(String(file.path[..<slash])).smallLabel()
                    } else {
                        Text("Selected directly").smallLabel()
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).lineLimit(1).truncationMode(.middle)
                Text(ext).smallLabel().frame(width: 68, alignment: .leading).lineLimit(1)
                Text(size).monospacedDigit().smallLabel().frame(width: 88, alignment: .trailing).lineLimit(1)
            }.padding(.leading, 7).contentShape(Rectangle())
        }
        .toggleStyle(.checkbox).frame(minHeight: compact ? 43 : 50)
        .padding(.horizontal, 13)
        .background { checked ? Palette.mint.opacity(0.052) : Color.clear }
        .overlay(alignment: .bottom) { Divider().padding(.leading, 40).padding(.trailing, 13) }
        .disabled(!enabled)
        .help(enabled ? file.path : "The selection is limited to 300 files and 512 MiB. Clear files to make room.")
        .accessibilityLabel("\(file.path), \(ext), \(size)")
    }
}
