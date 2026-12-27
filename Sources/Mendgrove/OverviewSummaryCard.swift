import SwiftUI
import MendgroveCore

/// Always starts with real, readable values. An unavailable model or a failed
/// refresh must not replace those values with an empty panel.
struct OverviewSummaryCard: View {
    @Environment(Session.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var viewID = UUID()
    @State private var expanded = false
    @State private var pinned: OverviewSummary.Result?
    @State private var explains = false
    @State private var hovering = false
    let input: OverviewSummary
    private var assistant: OverviewAssistant { app.overviewAssistant }
    private var current: OverviewSummary.Result { pinned ?? assistant.result(for:input) }
    private var busy: Bool { assistant.running == input }
    private var issue: String? { assistant.message(for:input) }
    private var guidance: String {
        if let issue { return issue }
        if current.usedAI {
            return "Apple Intelligence chose highlights from this person’s saved records. AI can miss details. Open a source to see the full context."
        }
        if busy { return "These facts are ready to read while Apple Intelligence works on this Mac." }
        if !input.canSummarize { return "This summary comes from one saved entry. More records can make AI selection useful." }
        return "These highlights come directly from saved records. Use the summary menu to ask Apple Intelligence to select key details."
    }

    var body: some View {
        let summary = current
        VStack(alignment:.leading,spacing:6) {
            HStack(spacing:9) {
                mark
                Text("Health summary").font(.rounded(16.5,.bold)).foregroundStyle(Palette.ink)
                    .accessibilityAddTraits(.isHeader)
                status
                Spacer(minLength:3)
                sourcesButton
                menu
            }
            VStack(spacing:expanded ? 5 : 0) {
                ForEach(summary.lines) { line in
                    if let record = app.index.byID[line.id], record.personID == input.owner {
                        SummarySourceRow(line:line,record:record,expanded:expanded)
                    }
                }
            }
            if expanded && summary.usedAI {
                Text("Apple Intelligence can miss details. Check the original records.").smallLabel().wrapText()
            }
        }
        .padding(.horizontal,18).padding(.vertical,13)
        .frame(maxWidth:.infinity,alignment:.leading)
        .background {
            RoundedRectangle(cornerRadius:Palette.radius,style:.continuous).fill(Palette.panel)
            RoundedRectangle(cornerRadius:Palette.radius,style:.continuous)
                .fill(LinearGradient(colors:[Palette.indigo.opacity(0.047),.clear,Palette.mint.opacity(0.023)],startPoint:.topLeading,endPoint:.bottomTrailing))
        }
        .overlay {
            RoundedRectangle(cornerRadius:Palette.radius,style:.continuous)
                .strokeBorder(LinearGradient(colors:[Palette.indigo.opacity(0.24),Palette.line,Palette.mint.opacity(0.23)],startPoint:.topLeading,endPoint:.bottomTrailing))
        }
        .onAppear {
            assistant.appear(input,view:viewID)
            #if DEBUG
            if CommandLine.arguments.contains("--review") && CommandLine.arguments.contains("--sources") { expanded = true }
            #endif
        }
        .onDisappear { assistant.leave(viewID) }
        .onChange(of:assistant.automatic) { _,_ in pinned = nil }
    }
    private var mark: some View {
        Image(systemName:current.usedAI || busy ? "sparkles":"text.alignleft")
            .font(.system(size:13.5,weight:.semibold))
            .foregroundStyle(LinearGradient(colors:[Palette.indigo,Palette.mint],startPoint:.topLeading,endPoint:.bottomTrailing))
            .frame(width:25,height:25)
            .background(LinearGradient(colors:[Palette.indigo.opacity(0.12),Palette.mint.opacity(0.12)],startPoint:.topLeading,endPoint:.bottomTrailing),
                        in:RoundedRectangle(cornerRadius:7,style:.continuous))
            .accessibilityHidden(true)
    }
    private var status: some View {
        Button { explains.toggle() } label: {
            HStack(spacing:5) {
                if busy && !expanded { ProgressView().controlSize(.mini) }
                else if issue != nil { Image(systemName:"info.circle") }
                else if current.usedAI { Image(systemName:"apple.logo") }
                else { Image(systemName:"info.circle") }
                Text(busy && !expanded ? "Summarizing…" : current.usedAI ? "Apple Intelligence":"Saved records")
                    .lineLimit(1).minimumScaleFactor(0.85)
            }
            .font(.system(size:12,weight:.medium))
            .foregroundStyle(current.usedAI || busy ? Palette.indigo:Palette.text)
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
        .help(guidance).accessibilityHint("How this summary was made")
        .popover(isPresented:$explains,arrowEdge:.bottom) {
            VStack(alignment:.leading,spacing:10) {
                Text("About this summary").font(.rounded(16,.bold)).foregroundStyle(Palette.ink)
                Text(guidance).lineSpacing(2).wrapText()
                Text("Mendgrove uses only this profile on this Mac. The summary covers up to three highlights and can leave things out.").smallLabel().wrapText()
                if issue != nil && LocalWriter.appleUnavailable != nil {
                    Link("Apple Intelligence setup ↗",destination:URL(string:"https://support.apple.com/en-us/121115")!)
                        .help("Open Apple Support in your browser")
                }
            }.padding(17).frame(width:308,alignment:.leading)
        }
    }
    private var sourcesButton: some View {
        Button {
            withAnimation(reduceMotion ? nil : .easeInOut(duration:0.17)) {
                // Keep the source list still if background work finishes while
                // the user is about to click. Show the new summary on closing.
                pinned = expanded ? nil : current
                expanded.toggle()
            }
        } label: {
            HStack(spacing:5) {
                Text(expanded ? "Hide sources" : current.lines.count == 1 ? "1 source":"\(current.lines.count) sources")
                    .underline(hovering)
                Image(systemName:expanded ? "chevron.up":"chevron.down").font(.system(size:10,weight:.bold))
            }.font(.system(size:13,weight:.semibold)).foregroundStyle(Palette.mint)
                .contentShape(Rectangle())
        }.buttonStyle(.plain).fixedSize().onHover { hovering = $0 }
            .accessibilityValue(expanded ? "Expanded":"Collapsed")
            .help(expanded ? "Close the list of supporting records" : "Check each highlight against its source")
    }

    private var menu: some View {
        Menu {
            if busy {
                Button("Stop Summarizing",systemImage:"stop.circle") { assistant.stop() }
            } else {
                Button(current.usedAI ? "Refresh AI Summary" : issue == nil ? "Summarize with Apple Intelligence" : "Try Apple Intelligence Again",systemImage:"arrow.clockwise") {
                    pinned = nil
                    expanded = false
                    assistant.refresh(input)
                }.disabled(!input.canSummarize)
            }
            Toggle("Automatic AI Summaries",isOn:Binding(get:{assistant.automatic},set:{assistant.setAutomatic($0)}))
            Divider()
            Button("Copy Summary",systemImage:"doc.on.doc") { Panels.copy(current.text) }
            Button("About This Summary",systemImage:"info.circle") { explains = true }
            Button("Ask About Recent Records",systemImage:"sparkles") {
                app.ask("Summarize my recent records.",submit:true)
            }
        } label: {
            Image(systemName:"ellipsis.circle").font(.system(size:16,weight:.medium))
                .frame(width:25,height:23).contentShape(Rectangle())
        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .foregroundStyle(Palette.text)
            .help("Refresh this summary or change automatic summaries on this Mac")
            .accessibilityLabel("Summary options")
    }

}

private struct SummarySourceRow:View {
    @Environment(Session.self) private var app
    @State private var hover = false
    let line:OverviewSummary.Line
    let record:Record
    let expanded:Bool
    private var target:String {
        switch line.source.destination {
        case .record: "Open record"
        case .report: "Open lab report"
        case .series: "Open measurement history"
        }
    }
    private var kind:Kind { line.source.destination == .report ? .labText : record.kind }

    var body:some View {
        Button {
            app.openSummarySource(line.source,record:record)
        } label: {
            HStack(alignment:.firstTextBaseline,spacing:9) {
                Image(systemName:kind.symbol).font(.system(size:13,weight:.medium))
                    .foregroundStyle(kind.tint).frame(width:25).accessibilityHidden(true)
                VStack(alignment:.leading,spacing:5) {
                    Text(verbatim:SummaryTypography.grouped(line.sentence)).font(.system(size:14.5))
                        .foregroundStyle(Palette.ink).lineSpacing(2).wrapText()
                    if expanded {
                        HStack(alignment:.firstTextBaseline,spacing:8) {
                            Text(verbatim:line.source.title).font(.system(size:13,weight:.semibold))
                                .lineLimit(2).truncationMode(.middle)
                            Text(line.source.date.fullDay).smallLabel().fixedSize()
                        }
                        if line.quote != nil, let quote = line.source.passage {
                            Text(verbatim:"“"+quote+"”").foregroundStyle(Palette.text).wrapText()
                        } else if let evidence = line.source.evidence, evidence != line.sentence {
                            Text(verbatim:SummaryTypography.grouped(evidence)).foregroundStyle(Palette.text).wrapText()
                        }
                    }
                }.frame(maxWidth:.infinity,alignment:.leading)
                Image(systemName:"chevron.right").font(.system(size:10.5,weight:.semibold))
                    .foregroundStyle(hover ? Palette.mint : Palette.text.opacity(0.7)).frame(width:20)
                    .accessibilityHidden(true)
            }.padding(.vertical,expanded ? 8 : 4).contentShape(Rectangle())
                .background(hover ? Palette.mint.opacity(0.08) : Color.clear,in:RoundedRectangle(cornerRadius:9))
        }.buttonStyle(.plain).onHover { hover = $0 }
            .help(target+" · "+line.source.title).accessibilityHint(target)
            .contextMenu {
                Button(target) { app.openSummarySource(line.source,record:record) }
                Button("Copy Highlight") { Panels.copy(line.sentence) }
            }
    }
}

/// Keep a date or reading intact when the summary wraps in a narrow window.
/// Apply this only for display, leaving the original excerpts untouched.
enum SummaryTypography {
    private static let group = try! NSRegularExpression(
        pattern:#"(?i)(?:\b(?:Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Sept|Oct|Nov|Dec)\.? \d{1,2}(?:, \d{4})?\b|\b\d{1,2}:\d{2} (?:AM|PM)\b|[<>≤≥]? ?\d+(?:[,.]\d+)*(?:–\d+(?:[,.]\d+)*)? (?:mg/dL|mmol/L|ng/mL|g/dL|µg/L|U/L|mIU/L|mmHg|mm Hg|bpm|lb|kg|km|mi|ft|in|cm|mm|ms|hr|hrs|min|h|m|steps|°[FC])\b)"#)
    static func grouped(_ sentence:String) -> String {
        let original = sentence as NSString
        let output = NSMutableString(string:sentence)
        for match in group.matches(in:sentence,range:NSRange(location:0,length:original.length)).reversed() {
            var range = match.range
            if original.character(at:range.location) == 32 { range.location += 1; range.length -= 1 }
            let text = original.substring(with:range).replacingOccurrences(of:" ",with:"\u{00a0}")
            output.replaceCharacters(in:range,with:text)
        }
        return output as String
    }
}

extension Session {
    func openSummarySource(_ source:OverviewSummary.Source, record:Record) {
        guard record.id == source.id, record.personID == person.id, index.byID[source.id] == record else { return }
        switch source.destination {
        case .record: show(record)
        case .report: openLabs(record.id)
        case .series:
            if let key = record.metric { navigate(.trends,metric:key) }
            else { show(record) }
        }
    }
}
