import SwiftUI
import MendgroveCore

struct AskMode:View {
    @Binding var writing:Bool
    var body:some View {
        Picker("Assistant mode",selection:$writing) {
            Text("Ask").tag(false)
            Text("Write").tag(true)
        }.pickerStyle(.segmented).labelsHidden().frame(width:149)
            .help("Ask about saved records or draft a note from selected sources")
    }
}

struct AssistantPage:View {
    @Environment(Session.self) private var app
    @State private var desk = AskController()
    @State private var writing = false
    @State private var settings = false
    @FocusState private var focused:Bool
    @AppStorage("askMatchesOnly") private var matchesOnly = false
    @AppStorage("askContextual") private var contextual = false

    var body:some View {
        Group {
            if writing { DraftingPage(writing:$writing,requestedScope:desk.scope) }
            else { ask }
        }
        .onAppear {
            writing = app.askLaunch?.draft == true
            desk.load(app)
            if !writing && desk.current == nil { focused = true }
        }
        .task { await desk.refreshCapability() }
        .onDisappear { desk.leave() }
        .onChange(of:app.index.id) { _,_ in desk.changed(app) }
        .onChange(of:writing) { _,new in
            if new { desk.stop() }
            else { focused = true }
        }
        .sheet(isPresented:$settings) { AskSettings(desk:desk) }
        .sheet(isPresented:Binding(get:{desk.reviewing != nil},set:{ if !$0 { desk.dismissReview() } })) {
            if let turn = desk.current,turn.id == desk.reviewing,let input = turn.answer.input,let choice = desk.server {
                AskReview(input:input,choice:choice) {
                    desk.generate(app,for:turn.id,using:choice)
                }
            }
        }
    }

    private var ask:some View {
        ScrollViewReader { proxy in
            PageFrame(spacing:18) {
                ScreenHeading("Ask Mendgrove",desk.turns.isEmpty ? "Find answers in \(app.person.firstName)’s records. Open any source to check it." : "Answers from \(app.person.firstName)’s records") {
                    if !desk.turns.isEmpty {
                        history
                        Button { desk.reset(); focused = true } label: { Label("New",systemImage:"plus") }
                            .buttonStyle(ActionButtonStyle(filled:false,compact:true)).help("Start over with the full profile")
                    }
                    AskMode(writing:$writing)
                }.padding(.top,18).id("ask-top").padding(.top,-18)
                composer
                if let error = desk.error {
                    HStack(spacing:12) {
                        Image(systemName:"info.circle.fill").foregroundStyle(Palette.orange)
                        Text(error).wrapText()
                        Spacer()
                        if let target = desk.switchTarget {
                            Button("Switch to \(target.firstName)") { desk.switchProfile(app) }
                                .buttonStyle(ActionButtonStyle(compact:true))
                        }
                    }.surface(15)
                }
                if desk.searching {
                    HStack(spacing:12) {
                        ProgressView().controlSize(.small)
                        Text("Finding records and checking dates…").foregroundStyle(Palette.text)
                        Spacer()
                        Button("Stop") { desk.stop() }
                    }.surface()
                } else if let turn = desk.current,turn.answer.isCurrent(app.index,person:app.person.id) {
                    AskResult(turn:turn,desk:desk) {
                        if desk.server == nil { desk.generate(app,for:turn.id,using:nil) }
                        else { desk.review(turn.id) }
                    }.id(turn.id)
                } else if app.index.records.isEmpty {
                    EmptyMessage("doc.text.magnifyingglass","No records for \(app.person.firstName) yet","Add a note or measurement to give Mendgrove something to search.") {
                        if !app.previewOnly { TextAction("Import records",symbol:"square.and.arrow.down") { app.chooseFiles() } }
                        TextAction("Add note",symbol:"plus") { app.new(.note) }
                    }.frame(maxWidth:.infinity).surface(24)
                } else {
                    AskIdeas(desk:desk)
                }
                footer
            }
            .onChange(of:desk.buttonToken) { _,_ in
                proxy.scrollTo("ask-top",anchor:.top)
                if !desk.busy { focused = true }
            }
        }
    }
    private var history:some View {
        Menu {
            ForEach(desk.turns) { item in
                Button { desk.select(item.id) } label: {
                    if desk.selected == item.id { Label(item.historyTitle,systemImage:"checkmark") }
                    else { Text(item.historyTitle) }
                }
            }
            Divider()
            Button("Clear Conversation") { desk.reset(scope:desk.scope) }
        } label: { Image(systemName:"clock.arrow.circlepath").font(.system(size:15,weight:.medium)) }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help("Recent questions in this conversation").accessibilityLabel("Recent questions")
    }
    private var composer:some View {
        @Bindable var desk = desk
        return VStack(alignment:.leading,spacing:14) {
            HStack(alignment:.top,spacing:13) {
                AskMark(size:36)
                VStack(alignment:.leading,spacing:5) {
                    TextField(desk.turns.isEmpty ? "Ask a question about these records…" : "Ask a follow-up or change the subject…",
                              text:$desk.question,axis:.vertical)
                        .focused($focused).textFieldStyle(.plain)
                        .font(.system(size:17)).lineLimit(1...4).padding(.top,6)
                        .accessibilityLabel("Ask about \(app.person.name)’s records")
                        .onSubmit { submit() }
                        .onKeyPress(.return) {
                            if desk.canSubmit { submit() }
                            return .handled
                        }
                    if desk.question.count > 520 {
                        Text("\(desk.question.count) of 600 characters").font(.caption).foregroundStyle(desk.question.count > 600 ? Palette.coral : Palette.text)
                    }
                }
                if !desk.question.isEmpty {
                    Button { desk.question = ""; focused = true } label: {
                        Image(systemName:"xmark.circle.fill").font(.system(size:15)).foregroundStyle(Palette.text)
                    }.buttonStyle(.plain).padding(.top,7).help("Clear question").accessibilityLabel("Clear question")
                }
            }
            HStack(spacing:11) {
                scope
                Spacer(minLength:3)
                Button { settings = true } label: {
                    HStack(spacing:6) {
                        Image(systemName:"slider.horizontal.3")
                        Text(modelLabel).lineLimit(1)
                    }.font(.system(size:12,weight:.medium)).foregroundStyle(Palette.text)
                }.clickable().disabled(desk.busy).controlHelp("Search and AI options","Choose how to search or summarize records")
                if desk.busy {
                    Button { desk.stop() } label: { Label("Stop",systemImage:"stop.fill") }
                        .buttonStyle(ActionButtonStyle(filled:false))
                } else {
                    Button { submit() } label: {
                        HStack(spacing:7) { Text("Ask"); Image(systemName:"arrow.up").fontWeight(.bold) }
                    }.buttonStyle(ActionButtonStyle()).keyboardShortcut(.return,modifiers:[.command])
                        .disabled(!desk.canSubmit).help("Ask (⌘Return)")
                }
            }
        }.padding(.horizontal,20).padding(.vertical,17)
            .background(Palette.panel,in:RoundedRectangle(cornerRadius:21))
            .overlay(RoundedRectangle(cornerRadius:21).strokeBorder(
                LinearGradient(colors:[Palette.mint,Palette.blue,Palette.indigo],startPoint:.leading,endPoint:.trailing)
                    .opacity(focused ? 0.64 : 0.24),lineWidth:focused ? 1.45 : 1))
            .shadow(color:Palette.indigo.opacity(focused ? 0.064 : 0.025),radius:11,y:4)
    }
    private func submit() {
        guard desk.canSubmit else { return }
        focused = false
        desk.send(app)
    }
    private var modelLabel:String {
        if let choice = desk.server { return choice.provider.rawValue }
        if !matchesOnly && desk.appleIssue != nil { return "Records only · Options" }
        if matchesOnly { return "Records only" }
        return desk.checking ? "Search & AI" : "Apple Intelligence"
    }
    @ViewBuilder private var scope:some View {
        HStack(spacing:8) {
            Avatar(person:app.person,size:24)
            if desk.scoped {
                let reporting = !desk.scope.reportIDs.isEmpty
                let row = !reporting && desk.scope.records.count == 1 ? desk.scope.records.first.flatMap { app.index.byID[$0] } : nil
                let name = reporting ? desk.scope.reportIDs.count == 2 ? "Two lab reports" :
                    "Lab report · " + (desk.scope.reportIDs.first.flatMap { app.index.byID[$0]?.date.fullDay } ?? "Saved results") :
                    row?.title ?? "\(desk.scope.records.count) records"
                Menu {
                    if let id = desk.scope.reportIDs.first {
                        Button("Show selected results") { app.openLabs(id,comparing:desk.scope.reportIDs.dropFirst().first) }
                    }
                    if let row {
                        if let file = row.document,let page = desk.windowPage,file.pageCount > 1 {
                            Button("Page \(page) only") { desk.reset(scope:AskScope(records:[row.id],page:page)) }
                        }
                        Button(row.document == nil ? "This record" : "Entire file") {
                            desk.reset(scope:AskScope(records:[row.id]))
                        }
                    }
                    Divider()
                    Button("All of \(app.person.firstName)’s records") { desk.reset() }
                } label: {
                    HStack(spacing:6) {
                        Text(name).lineLimit(1).truncationMode(.middle)
                        if let page = desk.scope.page { Text("p. \(page)").fixedSize() }
                        Image(systemName:"chevron.down").font(.caption)
                    }.foregroundStyle(Palette.mint)
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize(horizontal:false,vertical:true)
                    .frame(maxWidth:285,alignment:.leading).disabled(desk.busy)
                    .help("Selected sources for \(app.person.name). Changing scope starts a new conversation.")
            } else {
                Text("All of \(app.person.firstName)’s records").foregroundStyle(Palette.text).lineLimit(1)
            }
        }.font(.system(size:12.5,weight:.medium))
    }
    private var footer:some View {
        HStack(alignment:.top,spacing:8) {
            Image(systemName:"info.circle").foregroundStyle(Palette.text).accessibilityHidden(true)
            VStack(alignment:.leading,spacing:5) {
                Text("Mendgrove looks up saved information. Check important details in the originals. Ask a clinician about medical decisions.").smallLabel().wrapText()
                if !matchesOnly,desk.server == nil,let issue = desk.appleIssue {
                    Text("Record search still works. "+issue).smallLabel().wrapText()
                }
            }
            Spacer()
            TextAction("Options") { settings = true }.disabled(desk.busy)
        }.padding(.horizontal,5)
    }
}

struct AskMark:View {
    let size:CGFloat
    var body:some View {
        Image(systemName:"sparkles").font(.system(size:size*0.56,weight:.semibold))
            .symbolRenderingMode(.monochrome).foregroundStyle(.white)
            .frame(width:size,height:size)
            .background(LinearGradient(colors:[Color(hex:0x008a79),Color(hex:0x137ba6),Color(hex:0x5855bb)],
                startPoint:.topLeading,endPoint:.bottomTrailing),in:RoundedRectangle(cornerRadius:size*0.34))
            .accessibilityHidden(true)
    }
}
