import SwiftUI
import MendgroveCore

struct ImportPanel: View {
    @Environment(Session.self) var app
    let inputs: [DocumentInput]
    @State private var files: [FileDraft] = []
    @State private var selected = 0
    private enum Phase { case reading, review, preparing }
    @State private var phase = Phase.reading
    private var working: Bool { phase == .reading }
    private var preparing: Bool { phase == .preparing }
    @State private var readingIndex = 0
    @State private var status = "Reading files…"
    @State private var problem: String?
    @State private var preparation: Task<Void,Never>?
    @State private var showBatchEdit = false
    @State private var includeNew = true
    var included: [FileDraft] { files.filter { $0.selected && $0.problem == nil } }
    var byteCount: Int { included.reduce(0) { $0+($1.record.document?.size ?? 0) } }
    var body: some View {
        VStack(spacing:0) {
            PanelHeader(title:"Review documents",context:"Import for \(app.person.name)",person:app.person)
            if working && files.isEmpty {
                VStack(spacing:15) {
                    SymbolTile(name:"doc.viewfinder",tint:Palette.mint,size:56)
                    Text(status).font(.headline).lineLimit(2).multilineTextAlignment(.center)
                    ProgressView(value:Double(files.count),total:Double(max(1,inputs.count))).frame(width:320)
                    Text("\(files.count) of \(inputs.count) files  ·  Reading text on this Mac").smallLabel()
                }.padding(30).frame(maxWidth:.infinity,maxHeight:.infinity)
            } else if files.isEmpty {
                EmptyMessage("doc.badge.ellipsis","No files to review",problem ?? "Choose a PDF, photo or original file.").frame(maxHeight:.infinity)
            } else {
                HStack(alignment:.top,spacing:0) {
                    if inputs.count > 1 {
                        ScrollView {
                            LazyVStack(alignment:.leading,spacing:7) {
                                HStack {
                                    Text("\(files.count) files").font(.headline)
                                    Spacer()
                                    TextAction(included.isEmpty ? "Select all" : "Clear") {
                                        let toggle = included.isEmpty
                                        includeNew = toggle
                                        for i in files.indices where files[i].problem == nil { files[i].selected = toggle }
                                    }
                                }.padding(7)
                                if !working && included.count > 1 {
                                    TextAction("Edit \(included.count) selected",symbol:"pencil") { showBatchEdit = true }
                                        .padding(.horizontal,7).padding(.bottom,5)
                                        .popover(isPresented:$showBatchEdit) {
                                            BatchDocumentEditor(count:included.count) { changes in
                                                FileDraft.apply(changes,to:&files)
                                                showBatchEdit = false
                                            }
                                        }
                                }
                                ForEach(files.indices,id:\.self) { index in
                                    let file = files[index]
                                    HStack(spacing:8) {
                                        if file.problem == nil {
                                            Toggle("Include",isOn:$files[index].selected).toggleStyle(.checkbox).labelsHidden()
                                        } else { Image(systemName:"exclamationmark.circle").foregroundStyle(Palette.orange) }
                                        Button { selected = index } label: {
                                            VStack(alignment:.leading,spacing:5) {
                                                Text(file.record.title).font(.system(size:13,weight:.medium)).lineLimit(2)
                                                if file.problem != nil {
                                                    Text(file.inRecentlyDeleted ? "Recently deleted" : "Skipped")
                                                        .font(.caption).foregroundStyle(Palette.orange)
                                                }
                                                else { Text(file.record.document?.summary ?? "").font(.caption).foregroundStyle(Palette.text).lineLimit(1) }
                                            }.frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
                                        }.buttonStyle(.plain)
                                    }.padding(9).background(selected == index ? Palette.mint.opacity(0.105): .clear,in:RoundedRectangle(cornerRadius:11))
                                }
                            }.padding(9)
                        }.frame(width:205)
                        Divider()
                    }
                    if files.indices.contains(selected) {
                        if let message = files[selected].problem {
                            let removed = files[selected].inRecentlyDeleted
                            EmptyMessage(removed ? "trash" : "doc.badge.ellipsis",files[selected].record.title,message) {
                                // Keep any other drafts and their edits in the current review.
                                if removed && !working && !files.contains(where: { $0.problem == nil }) {
                                    Button("Show Recently deleted") {
                                        app.dismiss()
                                        app.navigate(.trash)
                                    }.buttonStyle(.borderedProminent)
                                }
                            }.frame(maxHeight:.infinity)
                        } else { FileDraftView(draft:$files[selected]).id(files[selected].id) }
                    }
                }
            }
            if let problem, !files.isEmpty { Text(problem).foregroundStyle(Palette.coral).wrapText().padding(9) }
            if byteCount > VaultStore.maximumAttachmentBytes { Text("Select up to 512 MiB of originals per batch.").foregroundStyle(Palette.orange).padding(8) }
            PanelFooter {
                if working && !files.isEmpty {
                    Text(status).smallLabel().lineLimit(1).truncationMode(.middle)
                    ProgressView(value:Double(files.count),total:Double(inputs.count)).frame(width:125)
                    Text("\(files.count) of \(inputs.count)").monospacedDigit().smallLabel()
                } else if !working {
                    if !included.isEmpty {
                        Text(ByteCountFormatter.string(fromByteCount: Int64(byteCount),countStyle:.file) + "  ·  " + "\(included.reduce(0) { $0 + $1.suggestions.filter(\.selected).count }) readings selected")
                            .smallLabel().lineLimit(1)
                    }
                    if preparing { ProgressView().controlSize(.small) }
                    if app.isSample {
                        Button("Start my library") { app.present(.start(inputs.compactMap(\.url))) }.buttonStyle(.borderedProminent)
                    } else {
                        Button(included.count == 1 ? "Import document" : "Import \(included.count) files") { save() }
                            .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                            .disabled(included.isEmpty || byteCount > VaultStore.maximumAttachmentBytes || preparing)
                    }
                }
            }
        }.frame(width:min(sheetWidth,inputs.count > 1 ? 963 : 837),height:min(sheetHeight,688))
            .background(Palette.canvas).task { await process() }
            .interactiveDismissDisabled(preparing).disabled(preparing)
            .onDisappear { preparation?.cancel() }
    }

    func process() async {
        guard working, files.isEmpty else { return }
        defer { phase = .review }
        if inputs.count > 1 {
            let inputs = inputs
            let preflight = Task.detached(priority:.userInitiated) { DocumentInput.needsBatchSelection(inputs) }
            let split = await withTaskCancellationHandler { await preflight.value } onCancel: { preflight.cancel() }
            guard !Task.isCancelled else { return }
            if split { app.present(.folder(inputs.compactMap(\.url))); return }
        }
        guard inputs.count <= 300 else { problem = "Import up to 300 files per batch."; return }
        let id = app.person.id
        var seen = Set(app.index.documents.compactMap(\.document?.digest))
        let removed = FileDraft.recentlyDeleted(in: app.index.trash, for: id)
        var receivedValid = false
        for (offset,input) in inputs.enumerated() {
            guard !Task.isCancelled, app.person.id == id else { return }
            let old = seen, title = input.name
            readingIndex = offset
            status = title
            let work = Task.detached(priority:.userInitiated) {
                try FileDraft.inspect(input,person:id,existing:old,recentlyDeleted:removed) { page, count in
                    if count > 1 {
                        Task { @MainActor in
                            guard working, readingIndex == offset else { return }
                            status = "\(title)  ·  Page \(page) of \(count)"
                        }
                    }
                }
            }
            do {
                var item = try await withTaskCancellationHandler(operation:{ try await work.value },onCancel:{ work.cancel() })
                try Task.checkCancellation()
                if !includeNew { item.selected = false }
                let firstValid = item.selected && !receivedValid
                if item.problem == nil { receivedValid = true }
                files.append(item)
                if firstValid { selected = files.count-1 }
                if let hash = item.record.document?.digest { seen.insert(hash) }
            } catch is CancellationError { return }
            catch { problem = error.localizedDescription; return }
        }
    }
    func save() {
        guard !app.isSample, phase == .review, !app.saving, !included.isEmpty else { return }
        let files = files, id = app.person.id, library = app.library, identity = app.index.id
        let panel = app.panels.last?.id
        phase = .preparing
        problem = nil
        preparation = Task {
            defer { phase = .review; preparation = nil }
            do {
                let job = Task.detached(priority:.userInitiated) {
                    try FileDraft.prepare(files,for:id,in:library)
                }
                let batch = try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
                try Task.checkCancellation()
                guard app.panels.last?.id == panel, app.person.id == id, app.index.id == identity else { throw LibraryError.stale }
                guard !batch.contents.isEmpty else { return }
                var next = library
                next.records.append(contentsOf:batch.records)
                let message = batch.contents.count == 1 ? "Document imported" : "\(batch.contents.count) documents imported"
                if await app.commit(next,adding: batch.contents,toast:message,expected:identity) { app.dismiss(); app.navigate(.documents) }
            } catch is CancellationError {}
            catch { problem = error.localizedDescription }
        }
    }
}

private struct BatchDocumentEditor:View {
    let count:Int
    let apply:(DocumentFields)->Void
    @State private var fields = DocumentFields()
    @Environment(\.dismiss) private var dismiss
    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            Text("Edit \(count) documents").font(.rounded(18,.bold))
            LabeledField("Lab, clinic or device") { TextField("Leave unchanged",text:$fields.source).fieldStyle() }
            LabeledField("Category") {
                OptionMenu(fields.category.or("Leave unchanged")) {
                    Button("Leave unchanged") { fields.category = "" }
                    Divider()
                    ForEach(DocumentCategories.common,id:\.self) { option in Button(option) { fields.category = option } }
                }
            }
            if !fields.source.trim.isEmpty || !fields.category.isEmpty {
                Toggle("Replace existing values",isOn:$fields.replace).toggleStyle(.checkbox)
            }
            LabeledField("Add tags") { TextField("Separate with commas",text:$fields.tags).fieldStyle() }
            Text("Dates, names, notes and results stay as entered. You can still review each file.").smallLabel().wrapText()
            HStack {
                Button("Cancel") { dismiss() }
                Spacer()
                Button("Apply to selected") { apply(fields) }.buttonStyle(.borderedProminent).disabled(fields.isEmpty)
            }
        }.padding(19).frame(width:323)
    }
}

private struct FileDraftView: View {
    @Binding var draft: FileDraft
    @State private var page = 1
    @State private var textMode = false
    @State private var image: CGImage?
    @State private var showImage = false
    @State private var showDates = false
    @State private var expanded: UUID?
    var document: Document? { draft.record.document }
    var body: some View {
        HStack(spacing:0) {
            VStack(spacing:9) {
                HStack {
                    Text(document?.filename ?? "").font(.system(size:12,weight:.semibold)).truncationMode(.middle).lineLimit(1)
                    Spacer()
                    if image != nil && !textMode {
                        Button { showImage = true } label: { Image(systemName:"arrow.up.left.and.arrow.down.right") }
                            .buttonStyle(.borderless).help("Enlarge preview").accessibilityLabel("Enlarge preview")
                    }
                    Button { textMode.toggle() } label: {
                        Image(systemName:textMode ? "photo" : "text.alignleft")
                    }.buttonStyle(.borderless).help(textMode ? "Show image" : "Show text").accessibilityLabel(textMode ? "Show image" : "Show text")
                }
                Group {
                    if !textMode, let image {
                        Image(decorative:image,scale:1).resizable().scaledToFit()
                            .shadow(color:.black.opacity(0.12),radius:6,y:3)
                            .onTapGesture { showImage = true }
                            .help("Click for a larger view")
                    } else if let doc = document,doc.pages.indices.contains(page-1),!doc.pages[page-1].isEmpty {
                        ScrollView { Text(doc.pages[page-1]).font(.system(size:12)).frame(maxWidth:.infinity,alignment:.leading).textSelection(.enabled).wrapText() }
                    } else {
                        VStack(spacing:12) {
                            FileImage(file:document,side:106)
                            Text(textMode ? "No text on this page" : "Original file").smallLabel()
                        }
                    }
                }.frame(maxWidth:.infinity,maxHeight:.infinity)
                if let doc = document {
                    if doc.pageCount > 1 {
                        HStack {
                            Button { page = max(1,page-1) } label: { Image(systemName:"chevron.left") }.disabled(page == 1).controlHelp("Previous page")
                            Text("\(page) of \(doc.pageCount)").monospacedDigit().font(.caption)
                            Button { page = min(doc.pageCount,page+1) } label: { Image(systemName:"chevron.right") }.disabled(page == doc.pageCount).controlHelp("Next page")
                        }
                    }
                    Text(doc.summary).smallLabel()
                }
            }.padding(15).frame(minWidth:229,idealWidth:283,maxWidth:350,maxHeight:.infinity).background(Palette.recessed)
                .task(id:page) {
                    let input = draft.input, page = page
                    image = nil
                    if ["dcm","dicom"].contains(input.fileExtension) || (document?.size ?? 0) > (256 << 20) { return }
                    let preview = Task.detached(priority:.userInitiated) { () -> CGImage? in
                        guard let data = try? input.bytes() else { return nil }
                        return ScanEffects.preview(data,page:page,maxPixels:1810)
                    }
                    let cg = await withTaskCancellationHandler(operation:{ await preview.value },onCancel:{ preview.cancel() })
                    if !Task.isCancelled { image = cg }
                }
                .popover(isPresented:$showImage) {
                    if let image {
                        ImportZoom(image:image,show:$showImage)
                    }
                }
            Divider()
            ScrollView {
                VStack(alignment:.leading,spacing:14) {
                    if !draft.selected {
                        Button("Include this file") { draft.selected = true }.buttonStyle(ActionButtonStyle(compact:true))
                    }
                    LabeledField("Document title") { TextField("Title",text:$draft.record.title).fieldStyle() }
                    HStack(alignment:.top,spacing:11) {
                        LabeledField("Record date") {
                            DatePicker("Record date",selection:Binding(get:{ draft.record.date },set:{ draft.record.date = $0; draft.dateReviewed = true }),displayedComponents:.date).labelsHidden()
                        }
                        LabeledField("Category") {
                            OptionMenu(draft.record.detail?.or("Choose") ?? "Choose") {
                                Button("No category") { draft.record.detail = nil }
                                ForEach(DocumentCategories.common,id:\.self) { value in Button(value) { draft.record.detail = value } }
                            }
                        }
                    }
                    dateCheck
                    if ["csv","tsv","json","xml","ccda","cda","zip","fit","tcx"].contains(draft.input.fileExtension) {
                        Label("This will be saved as a file. To import its entries, choose this file alone in Review data.",systemImage:"tablecells").smallLabel().wrapText()
                    }
                    LabeledField("Lab, clinic or device") {
                        TextField("Optional",text: Binding(get:{draft.record.source ?? ""},set:{draft.record.source = $0})).fieldStyle()
                    }
                    if let doc = document {
                        ForEach(doc.warnings,id:\.self) { notice in Label(notice,systemImage:"info.circle").font(.caption).foregroundStyle(Palette.orange).wrapText() }
                    }
                    if !draft.suggestions.isEmpty {
                        Divider()
                        ReadingSuggestions(rows:$draft.suggestions,expanded:$expanded,goTo:{ page = $0 })
                    } else {
                        Text("No measurements selected. You can link readings to this document later.").smallLabel().wrapText()
                    }
                    LabeledField("Tags") {
                        TextField("Separate with commas", text:Binding(get:{ (draft.record.tags ?? []).joined(separator:",") },
                            set:{ draft.record.tags = $0.components(separatedBy:",") })).fieldStyle()
                    }
                    LabeledField("Notes") {
                        MultiLine(placeholder:"Add context",text:Binding(get:{ draft.record.notes ?? "" },set:{ draft.record.notes = $0 }),height:66)
                    }
                }.padding(18)
            }.frame(minWidth:348,maxWidth:.infinity)
        }
    }
    private var dateCheck: some View {
        VStack(alignment:.leading,spacing:8) {
            if !draft.dateReviewed {
                Label(draft.inferredDate ? "Check the date from the filename." : "Check the date. It starts at today.",systemImage:"calendar.badge.clock")
                    .font(.system(size:12,weight:.semibold)).foregroundStyle(Palette.orange).wrapText()
            } else {
                Label("Using \(draft.record.date.fullDay)",systemImage:"checkmark.circle").font(.system(size:12,weight:.medium)).foregroundStyle(Palette.mint)
            }
            let suggestions = draft.dateSuggestions
            if !suggestions.isEmpty {
                ForEach(suggestions.prefix(showDates ? suggestions.count : 1)) { suggestion in
                    VStack(alignment:.leading,spacing:5) {
                        HStack {
                            Button {
                                page = suggestion.page
                            } label: {
                                Text("\(suggestion.label) · p. \(suggestion.page)").font(.system(size:11.5,weight:.semibold)).foregroundStyle(Palette.text).wrapText()
                            }.buttonStyle(.plain).help("Show the source page")
                            Spacer(minLength:5)
                            Button {
                                page = suggestion.page
                                draft.record.date = suggestion.date
                                draft.dateReviewed = true
                            } label: {
                                Text("Use \(suggestion.date.fullDay)").font(.system(size:12,weight:.semibold)).foregroundStyle(Palette.mint)
                            }.buttonStyle(.plain)
                        }
                        Text(suggestion.line).font(.system(size:12,design:.monospaced)).wrapText().textSelection(.enabled)
                    }.padding(10).background(Palette.recessed,in:RoundedRectangle(cornerRadius:9))
                }
                if suggestions.count > 1 {
                    TextAction(showDates ? "Show fewer" : "More dates (\(suggestions.count-1))",symbol:showDates ? "chevron.up":"chevron.down") { showDates.toggle() }
                }
            }
        }
    }
}

private struct ImportZoom: View {
    let image: CGImage
    @Binding var show: Bool
    @State private var zoom = 1.0
    var body: some View {
        let width = min(sheetWidth-32,650)
        let height = sheetHeight-56
        let fitting = min(width-26,(height-80) * CGFloat(image.width)/CGFloat(max(1,image.height)))
        VStack(spacing:9) {
            HStack(spacing:12) {
                Text("Original preview").font(.headline)
                Spacer()
                Image(systemName:"minus.magnifyingglass")
                Slider(value:$zoom,in:1...3.5).frame(width:130).controlHelp("Zoom","Magnify the original page")
                Image(systemName:"plus.magnifyingglass")
                Button("Fit") { zoom = 1 }
                Button("Done") { show = false }
            }
            ScrollView([.horizontal,.vertical]) {
                Image(decorative:image,scale:1).resizable().scaledToFit().frame(width:fitting*zoom)
                    .frame(minWidth:width-26,minHeight:height-80)
            }
        }.padding(13).frame(width:width,height:height)
    }
}

struct ReadingSuggestions: View {
    @Binding var rows: [SuggestedReading]
    @Binding var expanded: UUID?
    let goTo: (Int) -> Void
    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            Text("Suggested readings (\(rows.count))").font(.rounded(16,.semibold))
            Text("Compare each value, unit and range to the original. Check only the readings you want to add.").smallLabel().wrapText()
            LazyVStack(spacing: 8) {
                ForEach($rows) { $item in
                    VStack(alignment:.leading,spacing:8) {
                        HStack(spacing:8) {
                            Toggle("Include \(item.title)",isOn:$item.selected).labelsHidden().toggleStyle(.checkbox)
                                .onChange(of:item.selected) { _,active in if active { goTo(item.page) } }
                            Button {
                                expanded = expanded == item.id ? nil : item.id
                                goTo(item.page)
                            } label: {
                                HStack {
                                    VStack(alignment:.leading,spacing:3) {
                                        Text(item.title.or("Unnamed reading")).font(.system(size:13,weight:.semibold)).lineLimit(2)
                                        HStack(spacing:5) {
                                            Text("p. \(item.page)").smallLabel()
                                            if item.existing { Text("Already linked").font(.caption).foregroundStyle(Palette.mint) }
                                            if !item.selected && expanded != item.id, let range = try? item.form.result().rangeText {
                                                Text("Range " + range).font(.caption).foregroundStyle(Palette.text).lineLimit(1)
                                            }
                                        }
                                    }
                                    Spacer(minLength:3)
                                    Text((try? item.form.result().formatted) ?? "Check value").font(.system(size:13,weight:.semibold)).foregroundStyle(Palette.ink).lineLimit(2)
                                    Image(systemName:expanded == item.id ? "chevron.up" : "chevron.down").font(.caption)
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain).help(expanded == item.id ? "Collapse reading" : "Check the source text and edit this result")
                        }
                        if item.selected || expanded == item.id {
                            Text(item.line).font(.system(size:12,design:.monospaced)).textSelection(.enabled).wrapText().padding(9)
                                .frame(maxWidth:.infinity,alignment:.leading).background(Palette.recessed,in:RoundedRectangle(cornerRadius:8))
                            if item.existing { Text("A matching value is linked to this file. Selecting it will add a second copy.").font(.caption).foregroundStyle(Palette.orange).wrapText() }
                        }
                        if expanded == item.id {
                            TextField("Name",text:$item.title).fieldStyle()
                            ReadingFields(form:$item.form,compact:true)
                        } else if item.selected {
                            HStack {
                                Text((try? item.form.result().rangeText) ?? "No reported range").font(.caption).foregroundStyle(Palette.text)
                                Spacer()
                                TextAction("Correct reading") { expanded = item.id }
                            }
                        }
                    }.surface(11,radius:11)
                }
            }
        }
    }
}

struct ReadingReview: View {
    @Environment(Session.self) var app
    let sourceID: UUID
    let candidates: [ScanCandidate]
    @State private var rows: [SuggestedReading] = []
    @State private var expanded: UUID?
    @State private var page = 1
    @State private var documentImage: CGImage?
    @State private var data: Data?
    @State private var issue: String?
    @State private var date: Date = .now
    @State private var source = ""
    @State private var zoom = false
    var count: Int { rows.filter(\.selected).count }
    var body: some View {
        VStack(spacing:0) {
            if let file = app.index.byID[sourceID] {
                PanelHeader(title:"Review readings",context:"\(app.person.name)  ·  \(file.title)",person:app.person)
                HStack(spacing:0) {
                    VStack(spacing:10) {
                        HStack {
                            Text("Original · Page \(page)").font(.headline)
                            Spacer()
                            if documentImage != nil { TextAction(zoom ? "Fit" : "Enlarge") { zoom.toggle() } }
                        }
                        if let image = documentImage {
                            if zoom {
                                ScrollView([.horizontal,.vertical]) {
                                    Image(decorative:image,scale:1).resizable().scaledToFit().frame(width:760)
                                }
                            } else { Image(decorative:image,scale:1).resizable().scaledToFit().shadow(color:.black.opacity(0.1),radius:6) }
                        } else if let doc = file.document,doc.pages.indices.contains(page-1) {
                            ScrollView { Text(doc.pages[page-1]).textSelection(.enabled) }
                        } else { Text("Check the original before adding a result.").smallLabel() }
                        Spacer(minLength:0)
                    }.padding(15).frame(maxWidth:.infinity)
                    Divider()
                    ScrollView {
                        VStack(alignment:.leading,spacing:14) {
                            LabeledField("Collection date") { DatePicker("Date",selection:$date,displayedComponents:.date).labelsHidden() }
                            LabeledField("Lab or clinic") { TextField("Optional",text:$source).fieldStyle() }
                            ReadingSuggestions(rows:$rows,expanded:$expanded,goTo:{ page = $0 })
                        }.padding(17)
                    }.frame(width: 410)
                }
                if let issue { Text(issue).foregroundStyle(Palette.coral).padding(9) }
                PanelFooter {
                    Button(count == 1 ? "Add reading" : "Add \(count) readings") { accept(file) }
                        .buttonStyle(.borderedProminent).disabled(count == 0).keyboardShortcut(.defaultAction)
                }
            }
        }.frame(width:min(928,sheetWidth),height:min(680,sheetHeight)).background(Palette.canvas)
            .task {
                if let file = app.index.byID[sourceID], let doc = file.document {
                    date = file.date; source = file.source ?? ""
                    let index = app.index, id = sourceID, values = candidates
                    page = candidates.first?.page ?? 1
                    async let bytes = app.state.original(doc)
                    let task = Task.detached(priority:.userInitiated) {
                        let linked = LinkedReadings(rows:index.records.filter { $0.sourceID == id })
                        return values.map { SuggestedReading(candidate:$0,index:linked) }
                    }
                    let result = await withTaskCancellationHandler(operation:{ await task.value },onCancel:{ task.cancel() })
                    guard !Task.isCancelled else { return }
                    rows = result
                    do { data = try await bytes }
                    catch { issue = error.localizedDescription }
                }
            }
            .task(id:[page, data?.count ?? 0]) {
                guard let data else { return }
                let pg = page
                documentImage = nil
                let work = Task.detached { ScanEffects.preview(data,page:pg,maxPixels:2100) }
                let result = await withTaskCancellationHandler(operation:{ await work.value },onCancel:{ work.cancel() })
                if !Task.isCancelled { documentImage = result }
            }
    }
    func accept(_ file: Record) {
        do {
            var original = file
            original.source = source.trim.isEmpty ? nil : source.trim
            original.date = date
            let result = try rows.filter(\.selected).map { try $0.record(for:original) }
            var next = app.library; next.records.append(contentsOf:result)
            Task { if await app.commit(next,toast:"Measurements added") { app.back() } }
        } catch { issue = error.localizedDescription }
    }
}
