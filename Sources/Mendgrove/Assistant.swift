import SwiftUI
import MendgroveCore

enum WritingTask: String, CaseIterable {
    case summarize = "Summarize", prepare = "Visit questions", dates = "Key dates", compare = "Compare", custom = "Custom"
    var prompt: String {
        switch self {
        case .summarize: "Summarize what is documented in these records. Group related facts and cite each source number."
        case .prepare: "Write up to five short questions I can bring to my next visit. Base each question on a documented fact, with a source number."
        case .dates: "List the documented dates and events in chronological order. Include source numbers and flag unclear dates."
        case .compare: "Compare the selected records chronologically. Quote original results, units and report limits. List differences in what was recorded, without drawing medical conclusions."
        case .custom: ""
        }
    }
}

struct DraftingPage: View {
    @Environment(Session.self) var app
    @Binding var writing:Bool
    let requestedScope: AskScope
    @State private var provider = ModelProvider.apple
    @State private var discovery = ModelDiscovery()
    private var model:String { discovery.selected }
    @State private var selected = Set<UUID>()
    @State private var question = WritingTask.summarize.prompt
    @State private var goal = WritingTask.summarize
    @State private var page: Int?
    @State private var previewText = ""
    @State private var truncated = false
    @State private var rows: [Record] = []
    @State private var output = ""
    @State private var editing = false
    @State private var error: String?
    @State private var progress: Task<Void,Never>?
    private var running: Bool { progress != nil }
    @State private var saved: UUID?
    @State private var savedContent = ""
    @State private var changedSources = false
    @State private var lastPrompt = ""
    @State private var owner: UUID?
    @State private var pad: WorkingDrafts?
    @State private var outputSource = ""
    private struct Inputs: Equatable {
        let selected:Set<UUID>
        let page:Int?
    }
    private var inputs:Inputs { Inputs(selected:selected,page:page) }
    @State private var previous:Inputs?
    @State private var approval: ReviewedPrompt?
    private var review: ReviewedPrompt {
        ReviewedPrompt(person:app.person.id,records:selected,page:page,
                       server:ServerChoice(provider:provider,model:model),question:question,excerpts:previewText)
    }
    @State private var previewExpanded = false
    @State private var requestID = UUID()
    private var ready: Bool {
        owner == app.person.id && inputs == previous && !changedSources && !rows.isEmpty &&
        selected.count == rows.count && !previewText.trim.isEmpty && !question.trim.isEmpty &&
        !running && !discovery.checking && !model.isEmpty && (provider == .apple || approval == review) &&
        question.count + previewText.count <= maximum
    }
    private var maximum: Int { provider == .apple ? 8100 : 24000 }
    var body: some View {
        ScrollViewReader { proxy in
            PageFrame(spacing:17) {
                ScreenHeading("Write a draft","Select records and review the text before generating.") {
                    AskMode(writing:$writing).disabled(running)
                    OptionMenu(provider.rawValue,icon:provider == .apple ? "apple.logo":"desktopcomputer") {
                        ForEach(ModelProvider.allCases) { option in
                            Button(option.rawValue) { if option != provider { provider = option; approval = nil; clear(); setUp() } }
                        }
                    }.frame(width:189).disabled(running)
                }
                providerBar
                HStack(alignment:.top,spacing:16) {
                    VStack(alignment:.leading,spacing:12) {
                        GroupTitle("Sources") {
                            Text("\(selected.count) of 12").smallLabel()
                        }
                        RecordChooser(selected:$selected,maximum:12,height:342,forAI:true,preferred:requestedScope.records)
                    }.surface(17).frame(minWidth:324,maxWidth:.infinity)
                    VStack(alignment:.leading,spacing:15) {
                        VStack(alignment:.leading,spacing:13) {
                            GroupTitle("Request") {
                                OptionMenu(goal.rawValue,icon:"text.bubble") {
                                    ForEach(WritingTask.allCases,id:\.self) { task in
                                        Button(task.rawValue) { goal = task; question = task.prompt;clear() }
                                    }
                                }.frame(width:157)
                            }
                            MultiLine(placeholder:"Ask about the selected records",text:$question,height:75)
                            HStack {
                                Text("Text for the model").font(.system(size:13,weight:.semibold))
                                Spacer()
                                if selected.count == 1,let id = selected.first,let d = app.index.byID[id]?.document, d.pages.count > 1 || page != nil {
                                    OptionMenu(page.map { "Page \($0)" } ?? "All pages") {
                                        Button("All pages") { page = nil }
                                        ForEach(d.pages.indices,id:\.self) { i in Button("Page \(i + 1)") { page = i + 1 } }
                                    }.frame(width:105)
                                }
                                if !selected.isEmpty {
                                    Button { previewExpanded = true } label: { Image(systemName:"arrow.up.left.and.arrow.down.right") }
                                        .buttonStyle(.plain).help("Expand text").accessibilityLabel("Expand text")
                                }
                            }
                            if selected.isEmpty {
                                VStack(spacing:9) {
                                    Image(systemName:"text.badge.checkmark").font(.title2).foregroundStyle(Palette.mint)
                                    Text("Choose records to see exactly what the model will read.").font(.system(size:13)).multilineTextAlignment(.center).foregroundStyle(Palette.text).wrapText()
                                }.padding(14).frame(maxWidth:.infinity,minHeight:133).background(Palette.recessed,in:RoundedRectangle(cornerRadius:12))
                            } else if page != nil && rows.isEmpty {
                                Text("No readable text on this page. Choose another page or edit the page text in Documents.").smallLabel().wrapText()
                            } else {
                                MultiLine(placeholder:"Review or trim the text",text:$previewText,height:131)
                                HStack {
                                    TextAction("Reset text") { fillContext() }
                                    Spacer()
                                    Text("\((previewText.count + question.count).formatted()) / \(maximum.formatted()) characters")
                                        .font(.caption).foregroundStyle(previewText.count + question.count > maximum ? Palette.orange : Palette.text)
                                }
                                if truncated {
                                    Label("Only the excerpts above will be used. Pick a page or fewer sources for more detail.",systemImage:"info.circle").font(.caption).foregroundStyle(Palette.orange).wrapText()
                                }
                            }
                            if changedSources {
                                Label("A source changed. Reload its text before generating or saving a draft.",systemImage:"arrow.clockwise").smallLabel().wrapText()
                                TextAction("Reload and clear the draft") { fillContext() }
                            }
                            if let error { Text(error).foregroundStyle(Palette.coral).wrapText() }
                            if !running {
                                Button { generate() } label: { Label("Generate draft",systemImage:"sparkles").frame(maxWidth:.infinity) }
                                    .buttonStyle(ActionButtonStyle()).disabled(!ready)
                            }
                        }.surface(17)
                        Text("Verify each draft against the originals. Use your clinician for medical decisions.").smallLabel().wrapText()
                    }.frame(minWidth:291,maxWidth:.infinity)
                }.disabled(running)
                if running {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("Preparing a draft with \(provider.rawValue)…")
                        Spacer()
                        Button("Cancel") { cancel() }
                    }.surface().id("result")
                } else if !output.isEmpty {
                    result.surface().id("result")
                }
            }
            .onChange(of:running) { _,on in if on || !output.isEmpty { Task { await Task.yield(); proxy.scrollTo("result",anchor:.bottom) } } }
        }
        .onAppear {
            guard owner == nil else { return }
            owner = app.person.id
            pad = app.drafts
            let requested = requestedScope.records
            if requested.count > 12 {
                error = "Choose up to 12 of the selected records to include in this draft."
            } else if !requestedScope.isProfile && (requested.isEmpty || !requested.allSatisfy({ app.index.byID[$0] != nil })) {
                error = "A selected source is unavailable. Choose the records for this draft."
            } else if let draft = pad?.assistant(for:app.person.id,index:app.index,requested:requested,requestedPage:requestedScope.page) {
                provider = draft.provider
                selected = draft.selected
                page = draft.page
                rows = draft.sources
                previewText = draft.preview
                truncated = draft.truncated
                question = draft.question
                goal = draft.goal
                output = draft.output
                outputSource = draft.source
                lastPrompt = draft.prompt
                saved = draft.saved
                savedContent = draft.savedContent
            } else {
                selected = requested
                page = requestedScope.page
                fillContext()
            }
            previous = inputs
            setUp()
        }
        .onChange(of:review) { _,_ in approval = nil }
        .onChange(of:inputs) { _, new in
            guard new != previous else { return }
            if new.selected != previous?.selected { page = nil }
            previous = inputs
            fillContext()
        }
        .onChange(of:app.index.id) { _,_ in
            guard owner == app.person.id else { return }
            if !selected.allSatisfy({ app.index.byID[$0] != nil }) {
                cancel()
                selected = selected.filter { app.index.byID[$0] != nil }
            } else if rows.contains(where:{ app.index.byID[$0.id] != $0 }) {
                cancel()
                changedSources = true
            }
        }
        .onDisappear {
            cancel()
            discovery.reset()
            guard let owner else { return }
            if changedSources { pad?.assistants[owner] = nil; return }
            pad?.assistants[owner] = AssistantDraft(selected:selected,sources:rows,provider:provider,
                question:question,goal:goal,page:page,preview:previewText,truncated:truncated,
                output:output,source:outputSource,prompt:lastPrompt,saved:saved,savedContent:savedContent)
        }
        .sheet(isPresented:$previewExpanded) {
            VStack(alignment:.leading,spacing:12) {
                Text("Review source text").font(.rounded(20,.bold))
                Text("Edits change only this request. Keep the numbers in brackets for source references.").smallLabel()
                MultiLine(placeholder:"Text to send",text:$previewText,height:330)
                HStack { Spacer(); Button("Done") { previewExpanded = false }.keyboardShortcut(.defaultAction) }
            }.padding(22).frame(width:645,height:min(605,sheetHeight))
        }
    }
    @ViewBuilder var providerBar: some View {
        if provider == .apple {
            HStack(spacing:12) {
                SymbolTile(name:"sparkles",tint:Palette.indigo,size:39)
                VStack(alignment:.leading,spacing:3) {
                    Text("Apple on-device model").font(.system(size:14,weight:.semibold))
                    Text(discovery.issue ?? "Uses the built-in language model on this Mac. No files or images are sent to a server.").smallLabel().wrapText()
                }
                Spacer(minLength:2)
                if discovery.issue != nil { TextAction("Check again") { setUp() } }
                else if discovery.checking { ProgressView().controlSize(.small) }
                else { Badge("On device",tint:Palette.mint,symbol:"checkmark") }
            }.surface(14,radius:15)
        } else {
            VStack(alignment:.leading,spacing:11) {
                HStack {
                    Label(provider.address ?? "",systemImage:"desktopcomputer").font(.system(size:13,weight:.medium,design:.monospaced))
                    Spacer()
                    if discovery.checking { ProgressView().controlSize(.small) }
                    if !discovery.models.isEmpty {
                        OptionMenu(model) {
                            ForEach(discovery.models,id:\.self) { name in Button(name) { discovery.selected = name;clear(); approval = nil } }
                        }.frame(maxWidth:255)
                    }
                    Button(discovery.models.isEmpty ? "Find models" : "Refresh") { connect() }.buttonStyle(ActionButtonStyle(filled:false,compact:true)).disabled(discovery.checking)
                }
                Text("Mendgrove connects only to this Mac’s loopback address. A separate model server may log or forward requests. Use a trusted local model." + (provider == .ollama ? " For local-only operation, start Ollama with OLLAMA_NO_CLOUD=1." : "")).smallLabel().wrapText()
                if let issue = discovery.issue { Text(issue).foregroundStyle(Palette.orange).wrapText() }
                if !discovery.models.isEmpty {
                    Toggle("Send the reviewed text once to this model",isOn:Binding(
                        get:{ approval == review }, set:{ approval = $0 ? review : nil }
                    )).toggleStyle(.checkbox)
                    .disabled(changedSources || rows.isEmpty || question.trim.isEmpty || previewText.trim.isEmpty)
                    .help("Changing the text, sources or model requires a new approval.")
                }
            }.surface(15).disabled(running)
        }
    }
    var result: some View {
        VStack(alignment:.leading,spacing:15) {
            HStack {
                Label("Draft",systemImage:"sparkles").font(.rounded(18,.bold)).foregroundStyle(Palette.indigo)
                Text(outputSource).smallLabel().lineLimit(1)
                Spacer()
                TextAction(editing ? "Finish editing" : "Edit draft",symbol:"pencil") { editing.toggle() }
            }
            if lastPrompt != AssistantContext.prompt(question:question,excerpts:previewText) {
                Badge("Request changed since generation",tint:Palette.orange,symbol:"exclamationmark.triangle")
            }
            if editing { MultiLine(placeholder:"Draft text",text:$output,height:160) }
            else { Text(output).lineSpacing(4).font(.system(size:14)).textSelection(.enabled).wrapText() }
            let refs = DraftReferences(output,count:rows.count)
            if let warning = refs.warning { Label(warning,systemImage:"exclamationmark.triangle").foregroundStyle(Palette.orange).wrapText() }
            Divider()
            Text("Check against the source records").font(.headline)
            ForEach(Array(rows.enumerated()),id:\.element.id) { i,row in
                Button { app.show(row,page:page ?? 1) } label: {
                    HStack {
                        Text("[\(i+1)]").monospacedDigit().fontWeight(refs.numbers.contains(i+1) ? .bold:.regular)
                        Text(row.title).lineLimit(1)
                        Text(row.date.fullDay).smallLabel()
                        Image(systemName:"arrow.up.right").font(.caption)
                    }.foregroundStyle(Palette.mint)
                }.buttonStyle(.plain)
            }
            HStack {
                TextAction("Discard draft") { clear() }
                Spacer()
                Button("Copy") { Panels.copy(output);app.celebrate("Draft copied") }
                let unchanged = saved != nil && savedContent == output
                Button(unchanged ? "Saved as note" : saved == nil ? "Save as draft note" : "Save new copy") { save() }
                    .buttonStyle(ActionButtonStyle(compact:true)).disabled(output.trim.isEmpty || unchanged || changedSources)
            }
        }
    }
    func clear() { error = nil;output = "";saved = nil;savedContent = "";editing = false;lastPrompt = "" }
    func cancel() { progress?.cancel();requestID = UUID();progress = nil }
    func setUp() {
        discovery.reset()
        if provider == .apple { connect() }
    }
    func connect() {
        approval = nil
        discovery.find(provider)
    }
    func fillContext() {
        clear()
        approval = nil
        changedSources = false
        let records = selected.compactMap { app.index.byID[$0] }.sorted {
            $0.date == $1.date ? $0.id.uuidString < $1.id.uuidString : $0.date > $1.date
        }
        let input = AssistantContext(person:app.person.id,records:records,selectedPage:page,budget:maximum-1500)
        previewText = input.text;rows = input.sources;truncated = input.truncated
    }
    func generate() {
        guard ready, rows.allSatisfy({ app.index.byID[$0.id] == $0 }) else { return }
        approval = nil
        clear();cancel()
        let job = UUID()
        requestID = job
        let engine = provider, choice = model
        let prompt = AssistantContext.prompt(question:question,excerpts:previewText)
        lastPrompt = prompt
        progress = Task {
            defer { if requestID == job { progress = nil } }
            do {
                let answer = try await LocalWriter.respond(provider:engine,model:choice,prompt:prompt)
                guard requestID == job,!Task.isCancelled else { return }
                if answer.trim.isEmpty { error = "The model returned no text. Try a shorter request." }
                else {
                    outputSource = engine == .apple ? engine.rawValue : "\(engine.rawValue) · \(choice)"
                    output = answer
                }
            } catch is CancellationError {}
            catch { if requestID == job { self.error = error.localizedDescription } }
        }
    }
    func save() {
        guard owner == app.person.id,inputs == previous,!changedSources,rows.allSatisfy({ app.index.byID[$0.id] == $0 }) else { changedSources = true;return }
        let sources = rows.enumerated().map { "[\($0.offset+1)] \($0.element.title) · \($0.element.date.fullDay)" }.joined(separator:"\n")
        var note = Record(.note,"Assistant draft · \(goal.rawValue)",person:app.person.id,source:outputSource,notes:output + "\n\nSources\n" + sources)
        note.tags = ["AI draft"]
        if rows.count == 1 && rows[0].kind == .document { note.sourceID = rows[0].id;note.sourcePage = page }
        var data = app.library;data.upsert(note)
        let id = app.index.id, content = output
        Task { if await app.commit(data,toast:"Draft saved as a note",expected:id) { saved = note.id; savedContent = content } }
    }
}
