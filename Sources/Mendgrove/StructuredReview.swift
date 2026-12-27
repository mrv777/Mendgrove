import SwiftUI
import UniformTypeIdentifiers
import MendgroveCore

private typealias Plan = StructuredReviewPlan

/// An unstructured worker needs an explicit cancellation bridge when the sheet
/// closes. Its closure receives immutable copies, never a live Session.
private func reviewWorker<T: Sendable>(_ job: @escaping @Sendable () throws -> T) async throws -> T {
    let task = Task.detached(priority: .userInitiated, operation: job)
    return try await withTaskCancellationHandler {
        try await task.value
    } onCancel: {
        task.cancel()
    }
}

@MainActor @Observable private final class ReviewFlow {
    enum Phase { case input, reading, review, problem }
    static let headings = "date,title,value,unit,low,high,qualifier,source,notes,patient\n"

    var phase = Phase.input
    var csv = ""
    var file: URL?
    var collection = [URL]()
    var inputs:[URL] { collection.isEmpty ? file.map { [$0] } ?? [] : collection }
    var filename:String? { collection.isEmpty ? file?.lastPathComponent : "\(collection.count) watch files" }
    var plan: Plan?
    var batch: Plan.Batch?
    var selection = Plan.Selection()
    var visible = [Int]()
    var page = 0
    let pageSize = 250
    var pageCount: Int { max(1, (visible.count + pageSize - 1) / pageSize) }
    var pageOffsets: ArraySlice<Int> { visible.dropFirst(page * pageSize).prefix(pageSize) }
    var selectedOutsideFilter = 0
    var query = ""
    var filter = Plan.Filter.all
    var identityConfirmed = false
    var useDate = false
    var correction = Date.now
    var markActive = false
    var linkOriginal = false
    var canOfferArchiveOriginal = false
    var keepOverlaps = false
    var problem = ""
    var saveProblem: String?
    private enum ReviewStep { case choosing, regrouping, filtering, preparing }
    private var step = ReviewStep.choosing
    var filtering: Bool { step == .filtering }
    var regrouping: Bool { step == .regrouping }
    var preparing: Bool { step == .preparing }
    @ObservationIgnored private var revision: UUID?
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var search: Task<Void, Never>?

    var canSave: Bool {
        guard phase == .review, step == .choosing, let batch, !selection.included.isEmpty else { return false }
        return (!batch.needsIdentityCheck || identityConfirmed) && (selection.undated == 0 || batch.correctedDate != nil)
            && (selection.overlaps == 0 || keepOverlaps)
    }

    func cancel() {
        work?.cancel()
        search?.cancel()
    }

    func reset() {
        cancel()
        file = nil
        collection = []
        phase = .input
        plan = nil
        batch = nil
        selection = .init()
        visible = []
        page = 0
        selectedOutsideFilter = 0
        query = ""
        filter = .all
        useDate = false
        correction = .now
        markActive = false
        linkOriginal = false
        canOfferArchiveOriginal = false
        keepOverlaps = false
        identityConfirmed = false
        step = .choosing
        saveProblem = nil
    }

    @discardableResult
    func begin(files:[URL],app:Session) -> Bool {
        guard !files.isEmpty,files.allSatisfy(\.isFileURL) else { return false }
        if files.count == 1 { begin(files[0],app:app);return true }
        guard files.count <= 300,files.allSatisfy({ ["fit","tcx"].contains($0.pathExtension.lowercased()) }) else {
            saveProblem = "Choose one export or up to 300 FIT or TCX files belonging to one person."
            return false
        }
        begin(nil,app:app,collection:files)
        return true
    }

    func begin(_ url: URL?, app: Session,collection:[URL] = []) {
        reset()
        self.collection = collection
        file = url
        phase = .reading
        let input:Plan.Input = collection.isEmpty ? url.map(Plan.Input.file) ?? .csv(csv) : .watchFiles(collection)
        let destination = app.person, history = app.library
        revision = app.state.revision
        work = Task {
            do {
                let (review, group) = try await reviewWorker {
                    let review = try Plan(input, destination: destination, library: history)
                    return (review, review.groups.isEmpty ? nil : try review.batch(for: 0))
                }
                try Task.checkCancellation()
                canOfferArchiveOriginal = review.isArchive && !review.isAccountArchive && !review.isMixed
                guard let group else {
                    problem = review.warnings.joined(separator: "\n")
                    phase = .problem
                    return
                }
                plan = review
                batch = group
                selection = .init(group)
                visible = group.group.offsets
                if case .existing = review.original { linkOriginal = true }
                phase = .review
            } catch {
                guard !Task.isCancelled else { return }
                canOfferArchiveOriginal = (error as? StructuredArchiveIssue)?.canOfferOriginal == true
                problem = error.localizedDescription
                phase = .problem
            }
        }
    }

    func choosePerson(_ id: Int) {
        guard id != batch?.group.id else { return }
        identityConfirmed = false
        markActive = false
        useDate = false
        correction = .now
        query = ""
        filter = .all
        rebuild(id, keeping: nil)
    }

    func correct(_ enabled: Bool, to date: Date) {
        guard let batch else { return }
        useDate = enabled
        correction = date
        rebuild(batch.group.id, keeping: selection.included)
    }

    private func rebuild(_ group: Int, keeping kept: Set<Int>?) {
        guard phase == .review, !preparing, let plan else { return }
        cancel()
        step = .regrouping
        let fixed = useDate ? correction : nil
        work = Task {
            do {
                let (next, selected) = try await reviewWorker {
                    let next = try plan.batch(for: group, correctedDate: fixed)
                    return (next, Plan.Selection(next, keeping: kept))
                }
                try Task.checkCancellation()
                batch = next
                selection = selected
                markActive = false
                keepOverlaps = false
                if filter == .duplicates && next.duplicates.isEmpty { filter = .all }
                if filter == .overlaps && next.overlaps.isEmpty { filter = .all }
                step = .choosing
                updateFilter(immediate: true)
            } catch {
                guard !Task.isCancelled else { return }
                problem = error.localizedDescription
                phase = .problem
                step = .choosing
            }
        }
    }

    func updateFilter(immediate: Bool = false) {
        search?.cancel()
        guard phase == .review, let plan, let batch, !regrouping, !preparing else { return }
        let text = query.trim, mode = filter
        if text.isEmpty && mode == .all {
            visible = batch.group.offsets
            page = 0
            selectedOutsideFilter = 0
            step = .choosing
            return
        }
        step = .filtering
        search = Task {
            do {
                if !immediate && !text.isEmpty { try await Task.sleep(for: .milliseconds(160)) }
                let offsets = try await reviewWorker { try plan.matching(batch, query: text, filter: mode) }
                try Task.checkCancellation()
                visible = offsets
                page = 0
                refreshHiddenCount()
                step = .choosing
            } catch {
                guard !Task.isCancelled else { return }
                step = .choosing
                saveProblem = error.localizedDescription
            }
        }
    }

    private func refreshHiddenCount() {
        if visible.count == batch?.group.offsets.count { selectedOutsideFilter = 0 }
        else {
            let included = selection.included
            selectedOutsideFilter = included.count - visible.lazy.filter(included.contains).count
        }
    }

    func include(_ yes: Bool, at index: Int) {
        guard let batch else { return }
        selection.set(yes, at: index, in: batch)
        if batch.ongoing.contains(index) { markActive = false }
        if batch.overlaps[index] != nil { keepOverlaps = false }
    }

    func includeShown(_ yes: Bool) {
        guard let batch else { return }
        if visible.count == batch.group.offsets.count && (!yes || batch.overlaps.isEmpty) {
            selection = yes ? .init(batch) : .init()
        } else { selection.setAll(yes, offsets: visible, in: batch) }
        markActive = false
        keepOverlaps = false
    }

    func includeOnlyShown() {
        guard let batch else { return }
        selection = .init(batch, keeping: Set(visible).subtracting(batch.overlaps.keys))
        markActive = false
        keepOverlaps = false
        selectedOutsideFilter = 0
    }

    func excludeUndated() {
        guard let batch else { return }
        selection.setAll(false, offsets: batch.undated, in: batch)
        refreshHiddenCount()
        markActive = false
    }

    func save(_ app: Session) {
        guard canSave, !app.saving, !app.isSample, let plan, let batch else { return }
        let selected = selection.included, confirmed = identityConfirmed
        let active = markActive, includeFile = linkOriginal, library = app.library
        let allowOverlaps = keepOverlaps
        let indexID = app.index.id, panelID = app.panels.last?.id
        step = .preparing
        work = Task {
            defer { if !Task.isCancelled { step = .choosing } }
            do {
                let prepared = try await reviewWorker {
                    try plan.prepare(batch, selected: selected, identityConfirmed: confirmed,
                                     markActive: active, linkOriginal: includeFile, allowOverlaps: allowOverlaps, in: library)
                }
                try Task.checkCancellation()
                guard app.panels.last?.id == panelID, !app.isSample, app.person.id == plan.destination.id,
                      app.state.revision == revision, !app.changingProfile else { throw LibraryError.stale }
                let count = prepared.count
                let toast = (count == 1 ? "1 record" : "\(count.formatted()) records") + " added for \(plan.destination.name)"
                if await app.commit(prepared.library, adding: prepared.originals, toast: toast, expected:indexID) {
                    app.dismiss()
                    app.navigate(Plan.watchFormats.contains(plan.format) ? .watch : .timeline)
                }
            } catch {
                if !Task.isCancelled { saveProblem = error.localizedDescription }
            }
        }
    }
}

@MainActor struct StructuredReview: View {
    let url: URL?
    var watchFiles = [URL]()
    @Environment(Session.self) private var app
    @State private var flow = ReviewFlow()
    @State private var started = false
    @State private var dropHover = false
    @State private var showWarnings = false
    @State private var showGroups = false

    private var sheetSize: CGSize {
        let size = NSScreen.main?.visibleFrame.size ?? CGSize(width: 1024, height: 720)
        return CGSize(width: min(840, max(640, size.width - 66)),
                      height: min(610, max(470, size.height - 94)))
    }

    var body: some View {
        let destination = flow.plan?.destination ?? app.person
        let file = flow.plan?.filename ?? flow.filename
        let repeatedName = app.library.active.contains { $0.id != destination.id && $0.name.keyForm == destination.name.keyForm }
        let profileName = repeatedName ? "\(destination.name) (\(destination.relationship))" : destination.name
        VStack(spacing: 0) {
            PanelHeader(title: flow.phase == .review ? "Review import" : "Import health records",
                        context: "Destination · \(profileName)" + (file.map { "   ·   " + $0 } ?? ""),
                        person: destination)
                .disabled(app.saving || flow.preparing)
            Group {
                switch flow.phase {
                case .input: inputPage
                case .reading:
                    VStack(spacing: 15) {
                        ProgressView()
                        Text(flow.filename ?? "Pasted measurements")
                            .font(.rounded(17, .semibold)).lineLimit(2).truncationMode(.middle)
                        Text("Reading records and checking for duplicates on this Mac.").foregroundStyle(Palette.text)
                    }.padding(24)
                case .problem: problemPage
                case .review:
                    if let plan = flow.plan, let batch = flow.batch { review(plan, batch) }
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
                .disabled(app.saving || flow.preparing)
            footer
        }
        .frame(width: sheetSize.width, height: sheetSize.height)
        .background(Palette.canvas)
        .interactiveDismissDisabled(app.saving || flow.preparing)
        .onAppear {
            guard !started else { return }
            started = true
            if !watchFiles.isEmpty { flow.begin(files:watchFiles,app:app) }
            else if let url { flow.begin(url, app: app) }
        }
        .onDisappear { flow.cancel() }
        .onChange(of: flow.query) { flow.updateFilter() }
        .onChange(of: flow.filter) { flow.updateFilter(immediate: true) }
        .alert("Couldn’t complete the import", isPresented: Binding(get: { flow.saveProblem != nil },
              set: { if !$0 { flow.saveProblem = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(flow.saveProblem ?? "") }
    }

    private var footer: some View {
        let noNewRecords = flow.phase == .review && flow.batch?.eligible.isEmpty == true && !app.isSample
        return PanelFooter(cancel: flow.preparing || app.saving || noNewRecords ? "" : "Cancel") {
            if flow.preparing || app.saving {
                if !app.saving { ProgressView().controlSize(.small) }
                Text(app.saving ? "Saving records…" : "Preparing import…").foregroundStyle(Palette.text)
                if !app.saving { Button("Stop") { flow.cancel() } }
            } else {
                switch flow.phase {
                case .input:
                    Button("Review CSV") { flow.begin(nil, app: app) }
                        .buttonStyle(ActionButtonStyle()).disabled(flow.csv.trim.isEmpty)
                case .reading: EmptyView()
                case .problem:
                    if !flow.collection.isEmpty && !app.isSample {
                        Button("Store originals only") { app.present(.files(flow.collection)) }
                    } else if let file = flow.file, !app.isSample,
                       file.pathExtension.lowercased() != "zip" || flow.canOfferArchiveOriginal {
                        Button(file.pathExtension.lowercased() == "zip" ? "Store entire ZIP" : "Store original only") {
                            app.present(.files([file]))
                        }
                    }
                    Button(flow.inputs.isEmpty ? "Edit CSV" : "Choose another file") {
                        if flow.inputs.isEmpty { flow.reset() } else { chooseFile() }
                    }.buttonStyle(ActionButtonStyle())
                case .review:
                    Button("Change source") { flow.reset() }
                    if app.isSample {
                        Button("Create my library…") { app.present(.start(flow.inputs)) }
                            .buttonStyle(ActionButtonStyle())
                    } else if noNewRecords {
                        Button("Done") { app.dismiss() }.buttonStyle(ActionButtonStyle())
                    } else {
                        let count = flow.selection.included.count
                        let label = count == 0 ? "Import records" : count == 1 ? "Import 1 record" : "Import \(count.formatted()) records"
                        Button(label) { flow.save(app) }
                            .buttonStyle(ActionButtonStyle()).disabled(!flow.canSave)
                    }
                }
            }
        }
    }

    private func chooseFile() {
        let types = ["csv", "tsv", "xml", "zip", "ccda", "cda", "json", "fit", "tcx"].compactMap { UTType(filenameExtension: $0) }
        flow.begin(files:Panels.open("Choose an export or watch files", multiple:true,types:types), app:app)
    }

    private var inputPage: some View {
        @Bindable var flow = flow
        return VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 16) {
                SymbolTile(name: "doc.badge.arrow.up", tint: Palette.mint, size: 48)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Choose an export or drop watch files").font(.rounded(17, .semibold))
                    Text("Apple Health, Garmin Connect, Fitbit or another watch.\nZIP, FIT, TCX, XML, JSON, FHIR, C-CDA, CSV or TSV.")
                        .foregroundStyle(Palette.text).wrapText()
                }
                Spacer()
                Button("Choose files…") { chooseFile() }.buttonStyle(ActionButtonStyle())
            }
            .surface(18)
            .overlay(RoundedRectangle(cornerRadius: Palette.radius)
                .strokeBorder(dropHover ? Palette.mint : .clear, style: StrokeStyle(lineWidth: 2, dash: [6])))
            .dropDestination(for: URL.self) { files, _ in
                return flow.begin(files:files,app:app)
            } isTargeted: { dropHover = $0 }

            VStack(alignment: .leading, spacing: 10) {
                GroupTitle("Or paste measurements") {
                    if flow.csv.isEmpty {
                        TextAction("Insert headings") { flow.csv = ReviewFlow.headings }
                    }
                    TextAction("Save template…", symbol: "arrow.down.to.line") {
                        Panels.export(Data(ReviewFlow.headings.utf8), name: "Mendgrove measurements.csv",
                                      type: .commaSeparatedText, app: app)
                    }
                }
                Text("Include a header row with title and value. Use YYYY-MM-DD for dates.")
                    .foregroundStyle(Palette.text)
                TextEditor(text: $flow.csv)
                    .font(.system(size: 13, design: .monospaced))
                    .scrollContentBackground(.hidden).disableAutocorrection(true)
                    .padding(9).frame(minHeight: 60, maxHeight: .infinity)
                    .background(Palette.canvas, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(alignment: .topLeading) {
                        if flow.csv.isEmpty {
                            Text("date,title,value,unit,source\n2025-03-18,Weight,64,kg,Clinic")
                                .font(.system(size: 13, design: .monospaced)).foregroundStyle(.tertiary)
                                .padding(.vertical, 10).padding(.horizontal, 14).allowsHitTesting(false)
                        }
                    }
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.line))
                    .accessibilityLabel("Measurement CSV")
            }.surface(18)
            Label(app.isSample ? "Preview only. Create a personal library before saving records." :
                    "Processed on this Mac. Your original file stays unchanged.",
                  systemImage: "lock.fill").smallLabel().wrapText()
        }.padding(.horizontal, 22).padding(.vertical, 17)
    }

    private var problemPage: some View {
        ScrollView {
            EmptyMessage("doc.badge.ellipsis", "No records imported", flow.problem) {
                if !flow.inputs.isEmpty {
                    TextAction("Back to import") { flow.reset() }
                }
            }.padding(.top, 50)
        }
    }

    private func review(_ plan: Plan, _ batch: Plan.Batch) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            identity(plan, batch)
            controls(plan, batch)
            records(plan, batch)
            if flow.pageCount > 1 || flow.selectedOutsideFilter > 0 { pageControls }
            options(plan, batch)
        }
        .padding(.horizontal, 21).padding(.vertical, 14)
        .disabled(flow.regrouping)
        .overlay {
            if flow.regrouping {
                ProgressView("Checking duplicates…").padding(18).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            }
        }
    }

    private var pageControls: some View {
        HStack(spacing: 9) {
            if flow.selectedOutsideFilter > 0 {
                Label("\(flow.selectedOutsideFilter.formatted()) selected outside this filter", systemImage: "line.3.horizontal.decrease.circle")
                    .foregroundStyle(Palette.orange)
            } else if flow.pageCount > 1 {
                Text("Selection applies across all pages.").foregroundStyle(Palette.text)
            }
            Spacer()
            if flow.pageCount > 1 {
                let from = flow.page * flow.pageSize + 1
                let to = min((flow.page + 1) * flow.pageSize, flow.visible.count)
                Text("\(from.formatted())–\(to.formatted()) of \(flow.visible.count.formatted())")
                    .monospacedDigit().foregroundStyle(Palette.text)
                Button { flow.page = max(0, flow.page - 1) } label: {
                    Image(systemName: "chevron.left")
                }.disabled(flow.page == 0).controlHelp("Previous page")
                Button { flow.page = min(flow.pageCount - 1, flow.page + 1) } label: {
                    Image(systemName: "chevron.right")
                }.disabled(flow.page + 1 >= flow.pageCount).controlHelp("Next page")
            }
        }.font(.system(size: 12, weight: .medium)).controlSize(.small).disabled(flow.filtering)
    }

    private func identity(_ plan: Plan, _ batch: Plan.Batch) -> some View {
        @Bindable var flow = flow
        return HStack(spacing: 11) {
            Label("Source person", systemImage: "person.text.rectangle").smallLabel()
            if plan.groups.count > 1 {
                Button { showGroups = true } label: {
                    HStack(spacing: 5) {
                        Text(batch.group.label).lineLimit(1).truncationMode(.middle)
                        Image(systemName: "chevron.up.chevron.down").font(.caption2)
                    }.fontWeight(.medium).foregroundStyle(Palette.mint)
                }.buttonStyle(.plain).help("Choose one person from the file")
                    .popover(isPresented: $showGroups) {
                        ReviewGroupPicker(groups: plan.groups, current: batch.group.id) { id in
                            showGroups = false
                            flow.choosePerson(id)
                        }
                    }
            } else {
                Text(batch.group.label).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                    .help(batch.group.label)
            }
            Spacer(minLength: 0)
            if batch.eligible.isEmpty && !app.isSample {
                Label("No new records", systemImage: "checkmark.circle").smallLabel()
            } else if batch.needsIdentityCheck && app.isSample {
                Label("Confirm in your library", systemImage: "person.crop.circle.badge.checkmark").smallLabel()
            } else if batch.needsIdentityCheck {
                Toggle("These records belong to \(plan.destination.name)", isOn: $flow.identityConfirmed)
                    .toggleStyle(.checkbox).lineLimit(2)
                    .foregroundStyle(flow.identityConfirmed ? Palette.ink : Palette.orange)
                    .help("Check the person in the source and the destination profile.")
            } else {
                Label("Name matches", systemImage: "checkmark.circle.fill").smallLabel()
            }
            if !plan.warnings.isEmpty || !batch.duplicates.isEmpty || !batch.overlaps.isEmpty {
                Button { showWarnings = true } label: {
                    Badge("Review notes", tint: Palette.orange, symbol: "info.circle")
                }.buttonStyle(.plain).popover(isPresented: $showWarnings) {
                    ReviewNotes(plan: plan, batch: batch)
                }
            }
        }.frame(minHeight: 25)
    }

    private func controls(_ plan: Plan, _ batch: Plan.Batch) -> some View {
        @Bindable var flow = flow
        let filtered = !flow.query.trim.isEmpty || flow.filter != .all
        return HStack(spacing: 12) {
            SearchBox(label: "Search records, sources or notes", query: $flow.query)
            Picker("Show", selection: $flow.filter) {
                Text("All (\(batch.group.offsets.count.formatted()))").tag(Plan.Filter.all)
                Text("New (\((batch.eligible.count - batch.overlaps.count).formatted()))").tag(Plan.Filter.new)
                if !batch.duplicates.isEmpty {
                    Text("Duplicates (\(batch.duplicates.count.formatted()))").tag(Plan.Filter.duplicates)
                }
                if !batch.overlaps.isEmpty {
                    Text("Overlaps (\(batch.overlaps.count.formatted()))").tag(Plan.Filter.overlaps)
                }
                if !batch.undated.isEmpty {
                    Text("Undated (\(batch.undated.count.formatted()))").tag(Plan.Filter.undated)
                }
                if !batch.ongoing.isEmpty { Text("Ongoing (\(batch.ongoing.count.formatted()))").tag(Plan.Filter.ongoing) }
                if batch.categories.count > 1 {
                    Divider()
                    ForEach(batch.categories) { k in Text(k.plural).tag(Plan.Filter.category(k)) }
                }
            }.labelsHidden().frame(width: 155)
            if !batch.eligible.isEmpty {
                HStack(spacing: 10) {
                    if filtered && flow.filter != .overlaps {
                        Button("Only matches") { flow.includeOnlyShown() }
                            .help("Select new records matching this filter across all pages. Other rows are excluded.")
                        Divider().frame(height: 13)
                    }
                    if flow.filter != .overlaps {
                        Button(!batch.overlaps.isEmpty ? "Include new" : filtered ? "Include matches" : "Include all") {
                            flow.includeShown(true)
                        }.help("Include new results across all matching pages. Overlaps require individual selection.")
                        Divider().frame(height: 13)
                    }
                    Button(filtered ? "Exclude matches" : "Exclude all") { flow.includeShown(false) }
                }.buttonStyle(.plain).font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(flow.filtering || flow.visible.isEmpty || flow.filter == .duplicates ? Palette.text : Palette.mint)
                    .disabled(flow.filtering || flow.visible.isEmpty || flow.filter == .duplicates)
            }
        }
    }

    private func records(_ plan: Plan, _ batch: Plan.Batch) -> some View {
        let narrow = sheetSize.width < 750
        return ScrollView {
            LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
                Section {
                    if flow.visible.isEmpty {
                        VStack(spacing: 8) {
                            Text("No matching records").font(.rounded(15, .medium))
                            TextAction("Clear filters") { flow.query = ""; flow.filter = .all }
                        }.padding(.vertical, 24)
                    } else {
                        ForEach(flow.pageOffsets, id: \.self) { i in
                            ReviewRow(item: plan.items[i], duplicate: batch.duplicates[i], overlap: batch.overlaps[i],
                                      corrected: batch.correctedDate, active: flow.markActive,
                                      compact: narrow, checked: flow.selection.included.contains(i)) {
                                flow.include($0, at: i)
                            }
                        }
                    }
                } header: {
                    HStack(spacing: 10) {
                        Text("Record").padding(.leading, 26).frame(maxWidth: .infinity, alignment: .leading)
                        Text("Result or type").frame(width: narrow ? 106 : 140, alignment: .leading)
                        Text("Date").frame(width: 105, alignment: .leading)
                        Text("Status").frame(width: 90, alignment: .leading)
                        Color.clear.frame(width: 21, height: 1)
                    }
                    .font(.system(size: 11.5, weight: .medium)).foregroundStyle(Palette.text)
                    .padding(.horizontal, 13).frame(height: 29).background(Palette.recessed)
                    .overlay(alignment: .bottom) { Divider() }
                }
            }
        }
        .id(flow.page).id(batch.id)
        .disabled(flow.filtering)
        .overlay {
            if flow.filtering { ProgressView().padding(9).background(.regularMaterial, in: Circle()) }
        }
        .frame(minHeight: 72, maxHeight: .infinity)
        .background(alignment: .top) { Palette.recessed.frame(height: 29) }
        .background(Palette.panel, in: RoundedRectangle(cornerRadius: 13))
        .clipShape(RoundedRectangle(cornerRadius: 13))
        .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(Palette.line))
    }

    private func options(_ plan: Plan, _ batch: Plan.Batch) -> some View {
        @Bindable var flow = flow
        return VStack(alignment: .leading, spacing: 7) {
            if !batch.overlaps.isEmpty {
                HStack {
                    if flow.selection.overlaps > 0 {
                        Toggle("Keep \(flow.selection.overlaps.formatted()) overlapping \(flow.selection.overlaps == 1 ? "entry" : "entries") alongside existing records",
                               isOn: $flow.keepOverlaps).toggleStyle(.checkbox)
                            .foregroundStyle(flow.keepOverlaps ? Palette.ink : Palette.orange)
                    } else {
                        Label("\(batch.overlaps.count.formatted()) overlapping \(batch.overlaps.count == 1 ? "entry" : "entries") excluded",
                              systemImage: "square.on.square").foregroundStyle(Palette.orange)
                    }
                    Spacer()
                    if flow.filter == .overlaps { TextAction("Show all") { flow.query = ""; flow.filter = .all } }
                    else { TextAction("Review overlaps") { flow.query = ""; flow.filter = .overlaps } }
                }
            }
            if flow.selection.undated > 0 || flow.useDate {
                HStack(spacing: 12) {
                    Toggle("Set date for undated entries", isOn: Binding(get: { flow.useDate }, set: {
                        flow.correct($0, to: flow.correction)
                    })).toggleStyle(.checkbox)
                        .foregroundStyle(flow.useDate ? Palette.ink : Palette.orange)
                    DatePicker("Date for undated entries", selection: Binding(get: { flow.correction }, set: { flow.correct(true, to: $0) }),
                               displayedComponents: .date).labelsHidden()
                    Spacer()
                    if flow.selection.undated > 0 {
                        TextAction("Exclude \(flow.selection.undated.formatted()) undated") { flow.excludeUndated() }
                    }
                }
            }
            if flow.selection.ongoing > 0 {
                HStack {
                    Toggle("Mark \(flow.selection.ongoing.formatted()) ongoing \(flow.selection.ongoing == 1 ? "record" : "records") active",
                           isOn: $flow.markActive).toggleStyle(.checkbox)
                    Text("Otherwise saved as notes.").smallLabel()
                    Spacer()
                    TextAction("Review ongoing") { flow.query = ""; flow.filter = .ongoing }
                }
            }

            HStack(spacing: 9) {
                let excluded = batch.duplicates.count == 1 ? "1 duplicate excluded" :
                    "\(batch.duplicates.count.formatted()) duplicates excluded"
                Text(batch.eligible.isEmpty ? excluded : "\(flow.selection.included.count.formatted()) selected")
                    .fontWeight(.semibold).foregroundStyle(Palette.ink)
                    .layoutPriority(1)
                if flow.visible.count != batch.group.offsets.count {
                    Text("· \(flow.visible.count.formatted()) matched").smallLabel()
                }
                if !batch.eligible.isEmpty && !batch.duplicates.isEmpty { Text("· " + excluded).smallLabel() }
                Spacer(minLength: 2)
                switch plan.original {
                case _ where batch.eligible.isEmpty: EmptyView()
                case .available(let bytes):
                    let size = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
                    let title = plan.watchFileCount > 0 ? "Attach originals (\(size))" : "Attach entire \(plan.isArchive ? "ZIP" : "file") (\(size))"
                    Toggle(title, isOn: $flow.linkOriginal).toggleStyle(.checkbox)
                        .help("Includes unselected rows. Check that the whole file belongs to this person.")
                case .existing:
                    Toggle("Link existing document", isOn: $flow.linkOriginal).toggleStyle(.checkbox)
                case .unavailable(let reason):
                    if !reason.isEmpty {
                        Label(reason, systemImage: "info.circle").smallLabel().lineLimit(2).help(reason)
                    }
                }
            }.lineLimit(1)
            if plan.isArchive && plan.format == "Garmin Connect" {
                Label("Reviewing Garmin summaries. Import FIT or TCX workouts separately.",
                      systemImage: "figure.run").smallLabel().wrapText()
            }
            if (plan.isArchive || Plan.watchFormats.contains(plan.format)) && flow.linkOriginal && !batch.eligible.isEmpty {
                Label(plan.watchFileCount > 0 ? "Keeps every distinct original, including routes and unselected workouts. Existing copies are reused." :
                    "The original may contain workout routes, device identifiers and records outside this selection.",
                      systemImage: "info.circle").smallLabel().wrapText()
            }
            if app.isSample {
                Text(flow.inputs.isEmpty ? "Preview only. Paste the CSV again after creating your library." :
                    "Preview only. Create your library to review this file for your own profile.").smallLabel()
            }
        }
    }
}

private struct ReviewRow: View {
    let item: StructuredItem
    let duplicate: Plan.Duplicate?
    let overlap: Plan.Overlap?
    let corrected: Date?
    let active: Bool
    let compact: Bool
    let checked: Bool
    let select: (Bool) -> Void
    @State private var showDetails = false

    private var subtitle: String {
        guard let lab = item.labLabel else { return item.source.or(item.recordKind.label) }
        return item.source.isEmpty ? lab : lab + " · " + item.source
    }

    var body: some View {
        let kind = item.recordKind
        let date = item.date ?? corrected
        let style = MetricStyle(item.title)
        HStack(spacing: 10) {
            Toggle("", isOn: Binding(get: { checked }, set: select))
                .toggleStyle(.checkbox).labelsHidden().frame(width: 16).disabled(duplicate != nil)
                .accessibilityLabel("\(item.title), \(item.reading?.label(for:item.title) ?? kind.label), \(date?.fullDay ?? "No date"), \(subtitle), \(duplicate?.rawValue ?? overlap?.detail ?? "")")
            Button { select(!checked) } label: {
                HStack(spacing: 10) {
                    HStack(spacing: 9) {
                        if !compact {
                            SymbolTile(name: kind == .measurement ? style.icon : kind.symbol,
                                       tint: kind == .measurement ? style.color : kind.tint, size: 31)
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.title).font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.ink)
                            Text(subtitle).smallLabel().help(subtitle)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.reading?.label(for:item.title) ?? kind.label).monospacedDigit().foregroundStyle(Palette.ink)
                        if let limits = item.reading?.rangeText { Text("Ref. \(limits)").smallLabel() }
                    }.frame(width: compact ? 106 : 140, alignment: .leading)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(date?.fullDay ?? "—").foregroundStyle(date == nil ? Palette.text : Palette.ink)
                        if item.date == nil, date != nil { Text("Added").smallLabel() }
                        else if let date = item.date, date != Day.time(720, on: date) || item.notes.contains("Recorded time ") {
                            Text(date.formatted(date: .omitted, time: .standard)).smallLabel().monospacedDigit()
                        }
                    }.frame(width: 105, alignment: .leading)
                    status.frame(width: 90, alignment: .leading)
                }.lineLimit(1).frame(minHeight: 49).contentShape(Rectangle())
            }.buttonStyle(.plain).allowsHitTesting(duplicate == nil).accessibilityHidden(true).focusable(false)
            Button { showDetails.toggle() } label: {
                Image(systemName: "info.circle").font(.system(size: 14)).foregroundStyle(Palette.text)
                    .frame(width: 21, height: 30).contentShape(Rectangle())
            }.buttonStyle(.plain).help("Review details").accessibilityLabel("Details for \(item.title)")
                .popover(isPresented: $showDetails) { detail }
        }.frame(minHeight: 50).padding(.horizontal, 13)
            .overlay(alignment: .bottom) { Divider().padding(.leading, 39).padding(.trailing, 13) }
    }

    @ViewBuilder private var status: some View {
        if let duplicate {
            Text(duplicate.rawValue).font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.text)
        } else if let overlap {
            Text("Overlap").font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.orange)
                .help(overlap.detail + " Select this row only to keep both.")
        } else if !checked {
            Text("Excluded").smallLabel()
        } else if item.date == nil && corrected == nil {
            Text("Needs date").font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.orange)
        } else if item.recordKind.isOngoing {
            Badge(active ? "Active" : "As note", tint: active ? Palette.mint : Palette.indigo)
        } else {
            Text("New").font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.mint)
        }
    }

    private var detail: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text(item.title).font(.rounded(17, .semibold)).lineLimit(3)
            if let reading = item.reading {
                HStack {
                    Text(reading.formatted).font(.rounded(16, .semibold)).monospacedDigit()
                    if let range = reading.rangeText { Text("Reference \(range)").smallLabel() }
                }
            }
            if let duplicate {
                Label(duplicate == .repeated ? "An earlier row has the same details." :
                        duplicate == .trash ? "A matching record is in Recently deleted." :
                        "A matching record is already in this profile.", systemImage: "square.on.square")
                    .smallLabel().wrapText()
            }
            if let overlap {
                Label(overlap.detail + " Selecting this row keeps both versions. The previous record stays unchanged.",
                      systemImage: "square.on.square").foregroundStyle(Palette.orange).wrapText()
            }
            ViewThatFits(in: .vertical) {
                details.fixedSize(horizontal: false, vertical: true)
                ScrollView { details }
            }.frame(maxHeight: 310)
        }.padding(18).frame(width: item.lab == nil ? 355 : 395)
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 11) {
            Grid(alignment: .leading, horizontalSpacing: 15, verticalSpacing: 7) {
                GridRow { Text("Person").smallLabel(); Text(item.patient.or("No name in file")) }
                GridRow { Text("Category").smallLabel(); Text(item.recordKind.label) }
                GridRow { Text("Source").smallLabel(); Text(item.source.or("Unspecified")) }
                if let lab = item.lab {
                    GridRow { Text("Panel").smallLabel(); Text(lab.panel) }
                    if let method = lab.method, !method.isEmpty {
                        GridRow { Text("Method").smallLabel(); Text(method) }
                    }
                    if lab.calculated {
                        GridRow { Text("Calculated").smallLabel(); Text("Yes") }
                    }
                    if let name = lab.printedName, !name.isEmpty {
                        GridRow { Text("Printed name").smallLabel(); Text(name) }
                    }
                    if let reference = lab.referenceText, !reference.isEmpty {
                        GridRow { Text("Reference").smallLabel(); Text(reference) }
                    }
                }
                GridRow {
                    Text("Date").smallLabel()
                    if let date = item.date {
                        Text(date.formatted(date: .long, time: date == Day.time(720, on: date) ? .omitted : .shortened))
                    } else { Text(corrected?.fullDay ?? "Not supplied") }
                }
            }
            if !item.notes.isEmpty {
                Divider()
                Text(item.notes).frame(maxWidth: .infinity, alignment: .leading)
            }
        }.frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
    }
}

private struct ReviewGroupPicker: View {
    let groups: [Plan.Group]
    let current: Int
    let choose: (Int) -> Void
    @State private var query = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Choose one person").font(.rounded(16, .semibold))
            Text("Only this group will be available for import.").smallLabel()
            if groups.count > 7 { SearchBox(label: "Find a name or ID", query: $query) }
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(query.isEmpty ? groups : groups.filter { $0.label.localizedStandardContains(query) }) { group in
                        Button { choose(group.id) } label: {
                            HStack {
                                Image(systemName: "checkmark").foregroundStyle(Palette.mint).opacity(group.id == current ? 1 : 0)
                                Text(group.label).lineLimit(2)
                                Spacer()
                                Text(group.offsets.count.formatted()).smallLabel()
                            }.padding(8)
                        }.clickable()
                    }
                }
            }.frame(height: min(235, CGFloat(groups.count) * 43))
        }.padding(16).frame(width: 345)
    }
}

private struct ReviewNotes: View {
    let plan: Plan
    let batch: Plan.Batch
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Review notes").font(.rounded(17, .bold))
            Text(plan.filename).smallLabel().lineLimit(2).truncationMode(.middle)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 13) {
                    if !batch.duplicates.isEmpty {
                        Label("Matching rows from this file, the profile or Recently deleted are excluded. Open a row’s details to see why.",
                              systemImage: "square.on.square").wrapText()
                    }
                    if !batch.overlaps.isEmpty {
                        Label("Daily summaries and workout values can change between exports. Overlaps start unchecked. Review each one before including it.",
                              systemImage: "square.on.square").wrapText()
                    }
                    ForEach(plan.warnings, id: \.self) { note in
                        Label(note, systemImage: "info.circle").wrapText()
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxHeight: 285)
        }.padding(18).frame(width: 375)
    }
}
