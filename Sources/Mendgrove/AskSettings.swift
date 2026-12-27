import SwiftUI
import MendgroveCore

#if DEBUG
extension EnvironmentValues {
    @Entry var previewModelStatus:PassageAssets.Status? = nil
}
#endif

struct SearchCapability:View {
    #if DEBUG
    @Environment(\.previewModelStatus) private var preview
    #endif
    @AppStorage("askContextual") private var saved = false
    var selection:Binding<Bool>? = nil
    private var choice:Binding<Bool> { selection ?? $saved }
    private enum Phase: Equatable {
        case checking, available(PassageAssets.Status), requesting, downloaded, failed(String)
    }
    @State private var phase = Phase.checking
    private var status: PassageAssets.Status? {
        switch phase {
        case .available(let value): value
        case .failed, .requesting: .missing
        case .downloaded: .ready
        case .checking: nil
        }
    }
    var body:some View {
        VStack(alignment:.leading,spacing:7) {
            HStack(spacing:10) {
                Image(systemName:"text.magnifyingglass").foregroundStyle(Palette.mint)
                Text("English text matching").font(.system(size:13,weight:.semibold))
                Spacer()
                if phase == .requesting { ProgressView().controlSize(.small); Text("Requesting…").smallLabel() }
                else if let status {
                    switch status {
                    case .unsupported: Text("Unavailable").smallLabel()
                    case .ready:
                        Toggle("Use for similar phrases",isOn:choice).toggleStyle(.switch).controlSize(.small)
                            .help("Use Apple’s downloaded English model to order close matches. Regular search works either way")
                    case .missing:
                        Button("Download…") { confirm = true }
                            .help("Ask macOS for Apple’s optional English text model")
                    }
                } else { ProgressView().controlSize(.small) }
            }
            if status == .unsupported {
                Text("This language model isn’t offered on this Mac. Search by word and phrase is available.").smallLabel().wrapText()
            } else {
                Text(status == .missing ?
                     "Word search works now. You can download Apple’s optional English model to help rank similar passages on this Mac." :
                     "Apple’s optional English model can help sort similar passages. Word search is usually faster with this off.").smallLabel().wrapText()
                if phase == .downloaded { Text("Apple’s English model is ready.").foregroundStyle(Palette.mint) }
                if case .failed(let problem) = phase { Text(problem).foregroundStyle(Palette.orange).wrapText() }
            }
        }.task(id:phase) {
            #if DEBUG
            if let preview { phase = .available(preview); return }
            #endif
            switch phase {
            case .checking:
                let current = await PassageAssets.status()
                if !Task.isCancelled { phase = .available(current) }
            case .requesting:
                do {
                    try await PassageAssets.download()
                    let current = await PassageAssets.status()
                    try Task.checkCancellation()
                    if current == .ready {
                        choice.wrappedValue = true
                        phase = .downloaded
                    } else {
                        phase = .failed("The model isn’t ready yet. Check again later.")
                    }
                } catch {
                    if !Task.isCancelled { phase = .failed(error.localizedDescription) }
                }
            default: break
            }
        }
        .confirmationDialog("Request the English model from Apple?",isPresented:$confirm) {
            Button("Download and Enable") { phase = .requesting }
            Button("Cancel",role:.cancel) {}
        } message: {
            Text("macOS will request language data from Apple without sending your health records. You can keep searching while it downloads.")
        }
    }
    @State private var confirm = false
}

struct AskSettings: View {
    @Environment(Session.self) private var app
    @State private var onOverview = false
    @Environment(\.dismiss) private var dismiss
    let desk:AskController
    @AppStorage("askMatchesOnly") private var matchesOnly = false
    @State private var provider:ModelProvider = .apple
    @State private var discovery = ModelDiscovery()
    @State private var off = false
    @AppStorage("askContextual") private var contextual = false
    @State private var pendingContextual = false

    var body: some View {
        VStack(alignment:.leading,spacing:0) {
            Text("Search & AI").font(.rounded(22,.bold)).padding(.horizontal,22).padding(.top,20)
            ScrollView {
                VStack(alignment:.leading,spacing:15) {
                    Text("Mendgrove looks up records and calculates values on this Mac. For questions about notes or documents, you can also ask AI to summarize the matching text.").foregroundStyle(Palette.text).wrapText()
                    Toggle("Use AI for document questions in Assistant",isOn:Binding(get:{!off},set:{off = !$0})).toggleStyle(.switch)
                    if !off {
                        Picker("Language model",selection:$provider) {
                            ForEach(ModelProvider.allCases) { choice in Text(choice.rawValue).tag(choice) }
                        }.labelsHidden().pickerStyle(.segmented).frame(maxWidth:.infinity)
                            .onChange(of:provider) { _,_ in reset() }
                        if provider == .apple {
                            Label(desk.appleIssue ?? "Summarizes selected excerpts on this Mac when you ask.",systemImage:"apple.logo")
                                .foregroundStyle(desk.appleIssue == nil ? Palette.mint : Palette.orange).wrapText()
                            if desk.appleIssue != nil {
                                HStack(spacing:13) {
                                    Button("Check again") { Task { await desk.refreshCapability() } }
                                    Link("Apple setup guide ↗",destination:URL(string:"https://support.apple.com/en-us/121115")!)
                                        .help("Open Apple Support in your browser")
                                }
                            }
                        } else {
                            server
                        }
                    } else {
                        Text("Shows saved values, calculated changes and matching passages without generating text.").smallLabel().wrapText()
                    }
                    Divider()
                    VStack(alignment:.leading,spacing:6) {
                        Toggle("Automatic summaries on Overview",isOn:$onOverview)
                            .toggleStyle(.switch).controlSize(.small)
                            .help("Use Apple Intelligence when you open a profile’s Overview on this Mac")
                        Text("Uses Apple Intelligence on this Mac for the person you open. A summary from saved facts is always available.").smallLabel().wrapText()
                    }
                    Divider()
                    SearchCapability(selection:$pendingContextual)
                    Divider()
                    Text("Conversations last only while this library is open. Switching profiles keeps the records separate. A record change clears earlier answers.").smallLabel().wrapText()
                }.padding(22).frame(maxWidth:.infinity,alignment:.leading)
            }
            Divider()
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Done") {
                    desk.server = !off && provider != .apple ? ServerChoice(provider:provider,model:discovery.selected) : nil
                    matchesOnly = off || desk.server != nil
                    contextual = pendingContextual
                    app.overviewAssistant.setAutomatic(onOverview)
                    dismiss()
                }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                    .disabled(!off && provider != .apple && (discovery.selected.isEmpty || discovery.checking))
            }.padding(.horizontal,20).padding(.vertical,14)
        }.frame(width:545,height:min(518,sheetHeight)).background(Palette.panel)
        .onAppear {
            pendingContextual = contextual
            onOverview = app.overviewAssistant.automatic
            off = desk.server == nil && matchesOnly
            if let current = desk.server { provider = current.provider; reset() }
        }.onDisappear { discovery.reset() }
    }
    private var server:some View {
        VStack(alignment:.leading,spacing:9) {
            HStack {
                Text(provider.address ?? "").font(.system(size:13,design:.monospaced)).foregroundStyle(Palette.ink)
                Spacer()
                if discovery.checking { ProgressView().controlSize(.small) }
                Button(discovery.models.isEmpty ? "Find models" : "Refresh") { discovery.find(provider) }.disabled(discovery.checking)
            }
            if !discovery.models.isEmpty {
                Picker("Model",selection:$discovery.selected) {
                    ForEach(discovery.models,id:\.self) { name in Text(name).tag(name) }
                }
            }
            if let problem = discovery.issue { Text(problem).foregroundStyle(Palette.orange).wrapText() }
            Text("Choose a downloaded chat model that supports structured output. Review excerpts before each request. A local server may log or forward them. When you leave Assistant, search returns to records only.").smallLabel().wrapText()
        }
    }
    private func reset() {
        discovery.reset(keeping:provider == desk.server?.provider ? desk.server?.model : nil)
    }
}

struct AskReview:View {
    @Environment(\.dismiss) private var dismiss
    let input:AskInput
    let choice:ServerChoice
    let proceed:()->Void
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            Text("Review text for \(choice.provider.rawValue)").font(.rounded(22,.bold))
            Text("Only this question and these passages go to \(choice.model) at \(choice.provider.address ?? "the local server"). The server controls logging and any onward connections.").smallLabel().wrapText()
            Divider()
            ScrollView {
                VStack(alignment:.leading,spacing:13) {
                    Text(input.question).font(.headline)
                    ForEach(Array(input.excerpts.enumerated()),id:\.offset) { i,item in
                        Text("[\(i+1)] "+item.excerpt).textSelection(.enabled).wrapText()
                    }
                }.frame(maxWidth:.infinity,alignment:.leading)
            }
            Divider()
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Send to \(choice.provider.rawValue)") { proceed() }
                    .buttonStyle(.borderedProminent)
            }
        }.padding(22).frame(width:595,height:min(553,sheetHeight)).background(Palette.panel)
    }
}
