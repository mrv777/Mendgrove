import SwiftUI
import PDFKit
import MendgroveCore

struct RecordChooser: View {
    @Environment(Session.self) var app
    @Binding var selected: Set<UUID>
    var maximum: Int = 800
    var height: CGFloat = 377
    var forAI = false
    var preferred = Set<UUID>()
    @State private var query = ""
    @State private var category: Kind?
    @State private var selectedOnly = false
    @State private var matches: RecordMatches<Record>?
    @State private var visible = 65
    private var pending: Bool { matches?.filter != filterIdentity }
    private var results: [Record] { matches?.filter.indexID == app.index.id ? matches?.rows ?? [] : [] }
    private var allResults: Set<UUID>? {
        matches?.selectingAll(selected,for:filterIdentity,maximum:maximum)
    }
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack(spacing:8) {
                SearchBox(label:"Find records",query:$query)
                KindFilter(kind:$category).frame(width:154)
            }
            HStack {
                Toggle("Selected only (\(selected.count))",isOn:$selectedOnly).toggleStyle(.checkbox).font(.system(size:12))
                if pending { ProgressView().controlSize(.small) }
                Spacer()
                if !selectedOnly && allResults != nil {
                    TextAction("Select all") { if let allResults { selected = allResults } }
                }
                TextAction("Clear") { selected.removeAll();selectedOnly = false }.disabled(selected.isEmpty).opacity(selected.isEmpty ? 0.45 : 1)
            }
            Divider()
            ScrollView {
                LazyVStack(spacing:1) {
                    if results.isEmpty && !pending {
                        Text(selectedOnly ? "No selections match these filters." : "No records match.").foregroundStyle(Palette.text).padding(17)
                    }
                    ForEach(Array(results.prefix(visible))) { row in
                        let included = selected.contains(row.id)
                        Button {
                            guard !pending else { return }
                            if selected.contains(row.id) { selected.remove(row.id) }
                            else if selected.count < maximum { selected.insert(row.id) }
                            else { app.alert = "Choose up to \(maximum) records at a time." }
                        } label: {
                            HStack(spacing:10) {
                                Image(systemName:included ? "checkmark.circle.fill" : "circle")
                                    .font(.system(size:17)).foregroundStyle(included ? Palette.mint : Palette.text.opacity(0.45))
                                Image(systemName:row.kind.symbol).font(.system(size:14)).foregroundStyle(row.kind.tint).frame(width:17)
                                VStack(alignment:.leading,spacing:3) {
                                    Text(row.title).font(.system(size:13.5,weight:.medium)).lineLimit(1)
                                    Text(row.summary).font(.system(size:11.5)).foregroundStyle(Palette.text).lineLimit(1)
                                }
                                Spacer(minLength:3)
                                Text(row.date.compactDate).font(.system(size:11)).foregroundStyle(Palette.text)
                            }.padding(.horizontal,8).padding(.vertical,9)
                                .background(included ? Palette.mint.opacity(0.06) : .clear,in:RoundedRectangle(cornerRadius:10))
                        }.clickable().help("\(row.kind.label) · \(row.title) · \(row.date.fullDay)").accessibilityAddTraits(included ? .isSelected:[])
                    }
                    if visible < results.count {
                        TextAction("Show more (\((results.count-visible).formatted()) remaining)") { visible += 75 }.padding(.vertical,12)
                    }
                }
            }.frame(height:height).disabled(pending).opacity(pending ? 0.5 : 1)
        }
        .task(id:filterIdentity) { [filterIdentity] in await refresh(filterIdentity) }
    }
    private var filterIdentity: RecordFilter {
        RecordFilter(query:query,kind:category,indexID:app.index.id,selected:selectedOnly ? selected : nil,preferred:preferred)
    }
    private func refresh(_ filter: RecordFilter) async {
        let index = app.index, kind = filter.kind, term = filter.query
        guard index.id == filter.indexID else { return }
        do {
            if !term.isEmpty { try await Task.sleep(for:.milliseconds(140)) }
            let task = Task.detached(priority:.userInitiated) { () -> [Record] in
                if let chosen = filter.selected, term.trim.isEmpty {
                    return chosen.compactMap { index.byID[$0] }.filter { kind == nil || $0.kind == kind }.sorted { $0.date > $1.date }
                }
                var rows = term.trim.isEmpty ? index.browse(kind:kind,promoting:filter.preferred) : index.search(term,kind:kind,limit:.max,excerpts:false).map(\.record)
                if let chosen = filter.selected { rows.removeAll { !chosen.contains($0.id) } }
                return rows
            }
            let next = await withTaskCancellationHandler(operation:{ await task.value },onCancel:{ task.cancel() })
            try Task.checkCancellation()
            guard filter == filterIdentity else { return }
            matches = RecordMatches(filter:filter,rows:next)
            visible = 65
        } catch {}
    }
}

/// An export belongs to one page, one immutable index and exactly the fields
/// the person selected. Repeating an identical request still gets a new ID.
enum VisitExport {
    enum Format: Sendable { case pdf, csv, json }
    struct Content: Equatable, Sendable {
        var personID: UUID
        var revision: UUID?
        var indexID: UUID
        var pageToken: UUID
        var selected: Set<UUID>
        var questions: String
        var birth: Bool
        var contacts: Bool
        var notes: Bool
    }
    struct Request: Identifiable, Sendable {
        let id = UUID()
        let format: Format
        let content: Content

        func render(in snapshot: LoadedLibrary) async throws -> Data {
            try Task.checkCancellation()
            guard snapshot.selected.id == content.personID, snapshot.revision == content.revision,
                  snapshot.index.id == content.indexID else { throw LibraryError.stale }
            let worker = Task.detached(priority:.userInitiated) { () throws -> Data in
                var rows: [Record] = []
                rows.reserveCapacity(content.selected.count)
                for id in content.selected {
                    try Task.checkCancellation()
                    guard let row = snapshot.index.byID[id], row.personID == content.personID else { throw LibraryError.stale }
                    rows.append(row)
                }
                rows.sort { lhs, rhs in
                    if lhs.date == rhs.date { return lhs.id.uuidString < rhs.id.uuidString }
                    return lhs.date > rhs.date
                }
                var brief = Brief(person:snapshot.selected,records:rows,questions:content.questions)
                brief.includeBirth = content.birth
                brief.includeContact = content.contacts
                brief.includeNotes = content.notes
                brief.sample = snapshot.isSample
                try Task.checkCancellation()
                switch format {
                case .pdf: return try brief.pdf()
                case .csv: return brief.csv()
                case .json: return try brief.json()
                }
            }
            let bytes = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
            try Task.checkCancellation()
            return bytes
        }
    }

    case idle, preparing(Request), writing(Request), preview(PDFOutput), failed(String)

    var request: Request? {
        switch self {
        case .preparing(let job), .writing(let job): job
        default: nil
        }
    }
    func accepts(_ job: Request, current: Content) -> Bool {
        request?.id == job.id && job.content == current
    }
}

struct VisitPage: View {
    @Environment(Session.self) var app
    @State private var selected = Set<UUID>()
    @State private var priority = Set<UUID>()
    @State private var questions = ""
    @State private var owner: UUID?
    @State private var pad: WorkingDrafts?
    @State private var includeNotes = false
    @State private var birth = true
    @State private var contacts = true
    @State private var output = VisitExport.idle
    @State private var reviewing = false
    private var busy: Bool { output.request != nil }
    private var content: VisitExport.Content {
        .init(personID:app.person.id,revision:app.state.revision,indexID:app.index.id,pageToken:app.pageToken,
              selected:selected,questions:questions,birth:birth,contacts:contacts,notes:includeNotes)
    }
    private var essentials: Set<UUID> {
        Set([Kind.allergy,.condition,.medication,.device].flatMap { app.index.byKind[$0] ?? [] }.filter(\.isOpen).prefix(800).map(\.id))
    }
    private var latest: [UUID] { app.index.series.prefix(50).map(\.latest.id) }
    private func select(_ values:Set<UUID>) { selected = values; priority = values }
    private var rows: [Record] { selected.compactMap { app.index.byID[$0] } }
    var body: some View {
        PageFrame(spacing:18) {
            ScreenHeading("Visit prep","Build a printable summary for \(app.person.name).") {
                Button { app.present(.report(true)) } label: { Label("Emergency card",systemImage:"staroflife.fill") }.buttonStyle(ActionButtonStyle(filled:false)).disabled(busy)
            }
            HStack(alignment:.top,spacing:17) {
                VStack(alignment:.leading,spacing:13) {
                    GroupTitle("Choose records") {
                        Menu("Quick select") {
                            Button("Active medications, allergies, conditions and devices") { select(essentials) }
                            Button("Active records and latest measurements") { select(essentials.union(latest.prefix(800-essentials.count))) }
                            Button("Latest measurements") { select(Set(latest)) }
                            Button("Recent 20 entries") { select(Set(app.index.history.prefix(20).map(\.id))) }
                        }.menuStyle(.borderlessButton).fixedSize()
                    }
                    Button { reviewing = true } label: {
                        HStack(spacing:10) {
                            SymbolTile(name:"calendar.badge.clock",tint:Palette.mint,size:33)
                            VStack(alignment:.leading,spacing:2) {
                                Text("Since last visit").font(.system(size:13.5,weight:.semibold))
                                Text("Review events and compare readings").smallLabel().wrapText()
                            }
                            Spacer(minLength:2)
                            Image(systemName:"chevron.right").font(.caption.bold()).foregroundStyle(Palette.mint)
                        }.padding(.horizontal,10).padding(.vertical,9)
                            .background(Palette.mint.opacity(0.065),in:RoundedRectangle(cornerRadius:12))
                    }.clickable()
                    RecordChooser(selected:$selected,height:352,preferred:priority)
                }.surface(17).frame(minWidth:339,maxWidth:.infinity).disabled(busy)
                VStack(alignment:.leading,spacing:15) {
                    VStack(alignment:.leading,spacing:12) {
                        GroupTitle("Questions for the visit")
                        MultiLine(placeholder:"What would you like to ask or discuss?",text:$questions,height:105)
                        HStack {
                            Menu("From a note") {
                                ForEach(Array((app.index.byKind[.note] ?? []).prefix(30))) { note in
                                    Button(note.title) { questions += (questions.isEmpty ? "" : "\n") + (note.notes?.or(note.title) ?? note.title) }
                                }
                            }.disabled(app.index.byKind[.note]?.isEmpty != false).menuStyle(.borderlessButton).fixedSize()
                            Spacer()
                            TextAction("Save as note") {
                                let record = Record(.note,"Visit questions",person:app.person.id,notes:questions.trim)
                                app.save(record,toast:"Questions saved")
                            }.disabled(questions.trim.isEmpty).opacity(questions.trim.isEmpty ? 0.45:1)
                        }
                        if !questions.trim.isEmpty {
                            Text("Kept until you switch libraries or quit. Save a note to keep these questions.").smallLabel().wrapText()
                        }
                    }.surface(17).disabled(busy)
                    VStack(alignment:.leading,spacing:13) {
                        GroupTitle("Visit summary")
                        VStack(alignment:.leading,spacing:9) {
                            Toggle("Date of birth",isOn:$birth)
                            Toggle("Emergency and clinician contacts",isOn:$contacts)
                            Toggle("Notes on selected records",isOn:$includeNotes)
                        }.toggleStyle(.checkbox).disabled(busy)
                        Divider()
                        let total = rows.count
                        Text(total == 1 ? "1 record selected" : "\(total.formatted()) records selected").font(.headline)
                        Text("Includes name and recorded blood type. Original documents stay in Mendgrove. Review the preview before sharing.").smallLabel().wrapText()
                        if case .failed(let message) = output { Text(message).foregroundStyle(Palette.coral).wrapText() }
                        if busy {
                            HStack {
                                ProgressView().controlSize(.small)
                                if case .preparing = output {
                                    Text("Preparing export…")
                                    Spacer()
                                    Button("Cancel") { output = .idle }.keyboardShortcut(.cancelAction)
                                } else { Text("Saving export…") }
                            }
                        } else {
                            Button { export(.pdf) } label: {
                                Label("Preview & print",systemImage:"doc.richtext").frame(maxWidth:.infinity)
                            }.buttonStyle(ActionButtonStyle())
                            HStack {
                                TextAction("Save JSON",symbol:"square.and.arrow.up") { export(.json) }
                                Spacer()
                                if rows.contains(where: { $0.reading != nil }) {
                                    TextAction("Readings CSV",symbol:"square.and.arrow.up") { export(.csv) }
                                }
                            }
                        }
                    }.surface(17)
                }.frame(minWidth:260,idealWidth:340,maxWidth:388)
            }
            Text("This summary covers one person. Use Library & backups to move everything, including the original files, to another Mac.").smallLabel().wrapText()
        }.onAppear {
                guard owner == nil else { return }
                owner = app.person.id
                pad = app.drafts
                if let draft = pad?.visit(for:app.person.id,index:app.index) {
                    selected = draft.selected
                    priority = draft.priority
                    questions = draft.questions
                    birth = draft.birth
                    contacts = draft.contacts
                    includeNotes = draft.notes
                } else { select(essentials) }
            }
            .onChange(of:app.index.id) { _,_ in
                if owner == app.person.id {
                    selected = selected.filter { app.index.byID[$0] != nil }
                    priority = priority.filter { app.index.byID[$0] != nil }
                }
            }
            .onDisappear {
                output = .idle
                guard let owner else { return }
                pad?.visits[owner] = VisitDraft(selected:selected,priority:priority,questions:questions,
                                               notes:includeNotes,birth:birth,contacts:contacts)
            }
            .onChange(of:content) { _,_ in output = .idle }
            .task(id:output.request?.id) { [job = output.request] in
                if let job { await prepare(job) }
            }
            .sheet(item:Binding<PDFOutput?>(get:{
                if case .preview(let pdf) = output { return pdf }
                return nil
            },set:{ if $0 == nil, case .preview = output { output = .idle } })) { pdf in
                PDFPreview(output:pdf).environment(app)
            }
            .sheet(isPresented:$reviewing) {
                VisitChangesSheet(personID:app.person.id,revision:app.index.id,existing:selected) { additions in
                    let merged = selected.union(additions)
                    guard merged.count <= VisitChanges.Selection.limit,
                          additions.allSatisfy({ app.index.byID[$0]?.personID == app.person.id }) else { return }
                    select(merged)
                    app.celebrate(additions.count == 1 ? "Added 1 record" : "Added \(additions.count) records")
                }.environment(app).frame(width:min(910,sheetWidth),height:min(680,sheetHeight))
            }
    }
    private func export(_ format: VisitExport.Format) {
        guard !busy, owner == app.person.id else { return }
        output = .preparing(.init(format:format,content:content))
    }
    private func current(_ job: VisitExport.Request) -> Bool {
        !Task.isCancelled && app.selectedPage == .prep && !app.changingProfile && !app.showSheet &&
            owner == app.person.id && output.accepts(job,current:content)
    }
    private func prepare(_ job: VisitExport.Request) async {
        defer { if output.request?.id == job.id { output = .idle } }
        guard current(job) else { return }
        do {
            let result = try await job.render(in:app.state)
            guard current(job) else { return }
            let destination: URL?
            switch job.format {
            case .pdf:
                output = .preview(PDFOutput(data:result,title:"Visit summary"))
                return
            case .csv: destination = Panels.save("Selected readings \(Day.key(.now)).csv",type:.commaSeparatedText)
            case .json: destination = Panels.save("Selected records \(Day.key(.now)).json",type:.json)
            }
            // The native save panel runs a nested event loop. Check ownership again.
            guard let destination, current(job) else { return }
            output = .writing(job)
            try await OriginalExport.write(result,to:destination,libraries:app.repo.directory,active:app.state.url)
            if current(job) { app.celebrate("Exported \(destination.lastPathComponent)") }
        } catch is CancellationError {
        } catch {
            if current(job) { output = .failed(error.localizedDescription) }
        }
    }
}

struct PrintPanel: View {
    @Environment(Session.self) var app
    let emergency: Bool
    @State private var contacts = true
    @State private var birth = true
    @State private var exclude = Set<UUID>()
    @State private var pdf: PDFOutput?
    @State private var busy = false
    @State private var error: String?
    private var available: [Record] {
        [Kind.allergy,.medication,.condition,.device].flatMap { app.index.byKind[$0] ?? [] }.filter(\.isOpen)
    }
    var body: some View {
        VStack(spacing:0) {
            PanelHeader(title:"Emergency card",context:app.person.name,person:app.person)
            ScrollView {
                VStack(alignment:.leading,spacing:14) {
                    Label("Check the details before printing.",systemImage:"staroflife.fill")
                        .font(.rounded(17,.bold)).foregroundStyle(Palette.coral)
                    Text("Includes the name and any recorded blood type. Choose the active records and contacts to include. Notes, original files and medication logs stay out of the card.").foregroundStyle(Palette.text).wrapText()
                    Toggle("Date of birth",isOn:$birth)
                    Toggle("Emergency and clinician contacts",isOn:$contacts)
                    Divider()
                    GroupTitle("Active records")
                    if available.isEmpty { Text("No active medications, allergies, conditions or devices recorded.").foregroundStyle(Palette.text).wrapText() }
                    ForEach(available) { entry in
                        Toggle(isOn:Binding(get:{ !exclude.contains(entry.id) },set:{ newValue in
                            if newValue { exclude.remove(entry.id) } else { exclude.insert(entry.id) }
                        })) {
                            HStack(spacing:12) {
                                SymbolTile(name:entry.kind.symbol,tint:entry.kind.tint,size:31)
                                VStack(alignment:.leading,spacing:3) {
                                    Text(entry.title).fontWeight(.semibold).lineLimit(2)
                                    Text(entry.detail?.or(entry.kind.label) ?? entry.kind.label).smallLabel().lineLimit(2)
                                }
                            }
                        }
                    }
                    if let error { Text(error).foregroundStyle(Palette.coral).wrapText() }
                }.padding(23)
            }
            PanelFooter {
                Button("Preview & print") { generate() }.controlSize(.large).keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
            }
        }.frame(width:510,height:min(sheetHeight,570)).disabled(busy)
            .sheet(item:$pdf) { result in PDFPreview(output:result).environment(app) }
    }
    func generate() {
        var report = Brief(person:app.person,records:available.filter { !exclude.contains($0.id) },emergency:emergency)
        report.sample = app.isSample;report.includeBirth = birth;report.includeContact = contacts
        busy = true
        let value = report
        Task {
            defer { busy = false }
            do {
                let bytes = try await Task.detached { try value.pdf() }.value
                pdf = PDFOutput(data:bytes,title:"Emergency card")
            } catch { self.error = error.localizedDescription }
        }
    }
}

struct PDFOutput: Identifiable {
    let id = UUID()
    let data: Data
    let title: String
}

struct PDFPreview: View {
    @Environment(Session.self) private var app
    @Environment(\.dismiss) private var dismiss
    let output: PDFOutput
    @State private var error: String?
    @State private var status: String?
    @State private var zoom: CGFloat?
    @State private var exporting = false
    var body: some View {
        VStack(spacing:0) {
            HStack(spacing:13) {
                VStack(alignment:.leading,spacing:4) {
                    Text(output.title).font(.rounded(19,.bold))
                    Text(app.person.name).smallLabel()
                }
                Spacer()
                Button("Fit page") { zoom = nil }
                Button { zoom = min(3,(zoom ?? 0.8)+0.25) } label: { Image(systemName:"plus.magnifyingglass") }.help("Enlarge").accessibilityLabel("Enlarge")
                Button { zoom = max(0.45,(zoom ?? 0.8)-0.25) } label: { Image(systemName:"minus.magnifyingglass") }.help("Reduce").accessibilityLabel("Reduce")
            }.padding(17)
            ReportPDF(data:output.data,scale:zoom)
            if let error { Text(error).foregroundStyle(Palette.coral).padding(.top,5) }
            HStack {
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if let status { Label(status,systemImage:"checkmark.circle.fill").foregroundStyle(Palette.mint).lineLimit(1) }
                Button("Print…") {
                    guard let doc = PDFDocument(data:output.data),
                          let job = doc.printOperation(for:NSPrintInfo.shared,scalingMode:.pageScaleDownToFit,autoRotate:true) else {
                        error = "Printing isn’t available. Save the PDF and use Preview to print it.";return
                    }
                    job.showsPrintPanel = true;job.run()
                }.keyboardShortcut("p")
                Button("Save PDF…") { save() }.keyboardShortcut("s").buttonStyle(.borderedProminent)
            }.controlSize(.large).padding(15)
        }.frame(width:min(sheetWidth,790),height:sheetHeight).disabled(exporting)
    }
    func save() {
        guard let dest = Panels.save("\(output.title) \(Day.key(.now)).pdf",type:.pdf,title:"Save PDF") else { return }
        exporting = true;error = nil;status = nil
        Task {
            defer { exporting = false }
            do {
                try await OriginalExport.write(output.data,to:dest,libraries:app.repo.directory,active:app.state.url)
                status = "PDF saved"
            } catch { self.error = error.localizedDescription }
        }
    }
}

private struct ReportPDF: NSViewRepresentable {
    let data: Data
    let scale: CGFloat?
    func makeNSView(context: Context) -> PDFView {
        let v = PDFView()
        v.displayMode = .singlePageContinuous
        v.displayDirection = .vertical
        v.document = PDFDocument(data:data)
        v.autoScales = true
        return v
    }
    func updateNSView(_ view: PDFView,context: Context) {
        if let scale {
            view.autoScales = false
            if abs(view.scaleFactor-scale) > 0.001 { view.scaleFactor = scale }
        } else if !view.autoScales { view.autoScales = true }
    }
}
