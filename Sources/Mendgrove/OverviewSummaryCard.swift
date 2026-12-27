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
        HStack(alignment:.top,spacing:13) {
            mark
            VStack(alignment:.leading,spacing:7) {
                HStack(spacing:10) {
                    Text("Health summary").font(.rounded(16.5,.bold)).foregroundStyle(Palette.ink)
                        .accessibilityAddTraits(.isHeader)
                    status
                    Spacer(minLength:3)
                    sourcesButton
                    menu
                }
                Text(verbatim:SummaryTypography.grouped(current.text)).font(.system(size:15)).foregroundStyle(Palette.ink)
                    .lineSpacing(3).wrapText().textSelection(.enabled)
                    .frame(maxWidth:.infinity,alignment:.leading)
                if expanded { sourceList }
            }
        }
        .padding(.horizontal,18).padding(.vertical,14)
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
            .font(.system(size:17.5,weight:.semibold))
            .foregroundStyle(LinearGradient(colors:[Palette.indigo,Palette.mint],startPoint:.topLeading,endPoint:.bottomTrailing))
            .frame(width:35,height:35)
            .background(LinearGradient(colors:[Palette.indigo.opacity(0.12),Palette.mint.opacity(0.12)],startPoint:.topLeading,endPoint:.bottomTrailing),
                        in:RoundedRectangle(cornerRadius:11,style:.continuous))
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

    private var sourceList: some View {
        VStack(alignment:.leading,spacing:7) {
            Divider().padding(.top,5)
            ForEach(Array(current.lines.enumerated()),id:\.element.id) { offset,line in
                if let row = app.index.byID[line.id], row.personID == input.owner {
                    SummarySourceRow(number:offset+1,line:line,record:row)
                }
            }
            Text(current.usedAI ? "Apple Intelligence selected these highlights. It can miss details. Open a source to check the full record." :
                "The records are listed in the same order as the summary. Select one for details.")
                .smallLabel().wrapText().padding(.top,3)
        }
    }
}

private struct SummarySourceRow:View {
    @Environment(Session.self) private var app
    @State private var hover = false
    let number:Int
    let line:OverviewSummary.Line
    let record:Record
    private var target:String {
        switch line.source.destination {
        case .record: "Open record"
        case .report: "Open lab report"
        case .series: "Open measurement history"
        }
    }
    var body:some View {
        Button {
            app.openSummarySource(line.source,record:record)
        } label: {
            HStack(spacing:10) {
                Text(String(number)).font(.rounded(12,.semibold)).foregroundStyle(Palette.text)
                    .frame(width:19,height:19).background(Palette.line,in:Circle())
                SymbolTile(name:line.source.destination == .report ? Kind.labText.symbol : record.kind.symbol,
                           tint:line.source.destination == .report ? Kind.labText.tint:record.kind.tint,size:29)
                VStack(alignment:.leading,spacing:3) {
                    HStack(alignment:.firstTextBaseline,spacing:8) {
                        Text(verbatim:line.source.title).font(.system(size:13.5,weight:.semibold)).foregroundStyle(Palette.ink)
                            .lineLimit(2).truncationMode(.middle)
                        Text(line.source.date.fullDay).smallLabel().fixedSize()
                    }
                    if line.quote != nil, let quote = line.source.passage {
                        Text(verbatim:"“"+quote+"”").foregroundStyle(Palette.text).wrapText()
                    } else {
                        Text(verbatim:SummaryTypography.grouped(line.source.evidence ?? line.sentence))
                            .foregroundStyle(Palette.text).wrapText()
                    }
                }
                Spacer(minLength:4)
                Image(systemName:"arrow.up.right").font(.system(size:11,weight:.semibold)).foregroundStyle(Palette.mint)
            }.padding(.horizontal,9).padding(.vertical,7).contentShape(Rectangle())
                .background(hover ? Palette.mint.opacity(0.085) : Color.clear,in:RoundedRectangle(cornerRadius:10))
        }.buttonStyle(.plain).onHover { hover = $0 }
            .help(target+" · "+line.source.title).accessibilityHint(target)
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
