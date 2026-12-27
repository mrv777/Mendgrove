import SwiftUI
import MendgroveCore

struct AskResult:View {
    let turn:AskTurn
    let desk:AskController
    let summarize:()->Void
    @Environment(Session.self) private var app
    @State private var revealOverride:Bool?
    private var showSources:Bool {
        revealOverride ?? ((turn.reading?.omitted ?? 0) > 0 || (turn.reading?.usedCount ?? 0) < answer.excerpts.count)
    }
    @State private var showAll = false
    @AppStorage("askMatchesOnly") private var matchesOnly = false
    private var answer:RecordAnswer { turn.answer }
    private var points:[AskPoint] { turn.reading?.points ?? [] }
    private var isReading:Bool { desk.work == .reading(turn.id) }

    var body:some View {
        VStack(alignment:.leading,spacing:17) {
            HStack(alignment:.firstTextBaseline,spacing:14) {
                Text(answer.question).font(.rounded(20,.bold)).foregroundStyle(Palette.ink).wrapText()
                    .accessibilityAddTraits(.isHeader).textSelection(.enabled)
                Spacer(minLength:3)
                if !answer.citations.isEmpty {
                    Menu {
                        Button("Copy with Sources",systemImage:"doc.on.doc") {
                            if let text = textForNote() { Panels.copy(text); app.celebrate("Answer and sources copied") }
                        }
                        Button("Review as a New Note…",systemImage:"square.and.pencil") { note() }
                    } label: { Image(systemName:"ellipsis.circle").font(.system(size:17)) }
                        .fixedSize().menuStyle(.borderlessButton).menuIndicator(.hidden)
                        .help("Copy or save with sources").accessibilityLabel("Answer actions")
                        .disabled(desk.busy)
                }
            }
            if !answer.focus.isEmpty || answer.period != nil {
                HStack {
                    if !answer.focus.isEmpty { Badge(answer.focus,tint:Palette.mint,symbol:"scope") }
                    if let period = answer.period { Badge(period,tint:Palette.blue,symbol:"calendar") }
                }
            }
            if let term = answer.term {
                TermAnswer(term:term,desk:desk)
            }
            if !points.isEmpty { prose }
            if let chart = answer.chart,let fact = answer.facts.first {
                AskChart(chart:chart,fact:fact)
            } else if !answer.facts.isEmpty || !answer.reports.isEmpty || answer.kind == .limited || answer.kind == .empty {
                facts
            }
            if !answer.excerpts.isEmpty { matches }
            if answer.incompleteFiles > 0 {
                let n = answer.incompleteFiles
                Label("\(n) \(n == 1 ? "file has" : "files have") pages without searchable text. Open the originals to check for missing details. Images aren’t interpreted.",systemImage:"doc.badge.ellipsis")
                    .font(.callout).foregroundStyle(Palette.orange).wrapText()
            }
            if !desk.busy && !answer.citations.isEmpty && answer.kind != .limited { followUps }
        }
    }

    private var prose:some View {
        VStack(alignment:.leading,spacing:15) {
            HStack {
                AskMark(size:26)
                Text(points.allSatisfy { $0.sentence == $0.quote } ? "Passages selected by AI" : "AI summary").font(.rounded(17,.bold))
                Spacer()
                Text(turn.via ?? "Local model").smallLabel().lineLimit(1)
            }
            ForEach(Array(points.enumerated()),id:\.offset) { i, point in
                if i != 0 { Divider() }
                VStack(alignment:.leading,spacing:8) {
                    if point.sentence != point.quote {
                        Text(point.sentence).font(.system(size:15,weight:.medium)).lineSpacing(2).textSelection(.enabled).wrapText()
                    }
                    HStack(alignment:.top,spacing:10) {
                        RoundedRectangle(cornerRadius:2).fill(Palette.mint.opacity(0.46)).frame(width:3)
                        Text("“"+point.quote+"”").font(.system(size:point.sentence == point.quote ? 15:13))
                            .foregroundStyle(point.sentence == point.quote ? Palette.ink:Palette.text)
                            .lineSpacing(2).textSelection(.enabled).wrapText()
                    }.fixedSize(horizontal:false,vertical:true)
                    AskLink(source:point.source)
                }
            }
            let partial = (turn.reading?.usedCount ?? 0) < (answer.input?.excerpts.count ?? 0)
            let clipped = (turn.reading?.omitted ?? 0) > 0
            Text((partial ? "Only \(turn.reading?.usedCount ?? 0) passages fit the model. " : "") +
                 (clipped ? "Some wording couldn’t be verified and was left out. " : "") +
                 (answer.excerpts.count > (answer.input?.excerpts.count ?? 0) ? "Some matches are shown only in the original text. " : "") +
                 "AI can misread a record. Check the original for context.").smallLabel().wrapText()
        }.surface()
    }

    private var facts:some View {
        VStack(alignment:.leading,spacing:13) {
            HStack(alignment:.firstTextBaseline,spacing:10) {
                Image(systemName:answer.kind == .empty ? "magnifyingglass" : answer.kind == .limited ? "info.circle" : "text.book.closed")
                    .foregroundStyle(Palette.mint)
                Text(answer.title).font(.rounded(17,.bold)).foregroundStyle(Palette.ink).wrapText()
                Spacer()
                if !answer.reports.isEmpty {
                    TextAction(answer.reports.count == 2 ? "Full comparison" : "Full report",symbol:"arrow.right") {
                        if let first = answer.reports.first,answer.isCurrent(app.index,person:app.person.id) {
                            app.openLabs(first,comparing:answer.reports.dropFirst().first)
                        }
                    }.fixedSize()
                } else if answer.kind == .changes {
                    TextAction("Visit prep",symbol:"arrow.right") { app.navigate(.prep) }.fixedSize()
                }
            }
            if let counts = answer.labSummary {
                AskLabCounts(summary:counts,context:answer.reportContext)
            } else if !answer.explanation.isEmpty {
                Text(answer.explanation).font(.system(size:13)).lineSpacing(2).foregroundStyle(Palette.text)
                    .wrapText().textSelection(.enabled)
            }
            if answer.labSummary != nil || answer.reports.count == 2 {
                AskReport(answer:answer)
                if let counts = answer.labSummary {
                    let note = [answer.reportNote,counts.explanation].filter { !$0.isEmpty }.joined(separator:" ")
                    if !note.isEmpty { Text(note).smallLabel().lineSpacing(2).wrapText() }
                }
            } else {
                ForEach(Array(answer.facts.enumerated()),id:\.offset) { i,item in
                    if i != 0 { Divider() }
                    AskFactView(fact:item)
                }
            }
        }.surface()
    }

    private var matches:some View {
        VStack(alignment:.leading,spacing:13) {
            HStack(alignment:.firstTextBaseline,spacing:10) {
                if points.isEmpty {
                    Text(!answer.facts.isEmpty || answer.kind == .limited ? "Matching text" : answer.title)
                        .font(.rounded(17,.bold)).foregroundStyle(Palette.ink)
                    Spacer()
                    if answer.input != nil && !desk.busy && (desk.server != nil || (!matchesOnly && desk.appleIssue == nil)) {
                        TextAction(desk.server != nil ? "Review for "+(desk.server?.provider.rawValue ?? "AI") :
                                    turn.message == nil ? "Summarize" : "Try again",symbol:"sparkles",action:summarize)
                    }
                } else {
                    TextAction(showSources ? "Hide source text" : "Show source text (\(answer.excerpts.count))",
                               symbol:showSources ? "chevron.up" : "chevron.down") { revealOverride = !showSources }
                }
            }
            if isReading {
                HStack(spacing:10) {
                    ProgressView().controlSize(.small)
                    Text("Checking passages with \(desk.server?.provider.rawValue ?? "Apple Intelligence")…")
                        .foregroundStyle(Palette.text)
                }
            }
            if let message = turn.message { Text(message).smallLabel().wrapText() }
            if points.isEmpty && answer.facts.isEmpty && answer.kind != .limited && !answer.explanation.isEmpty {
                Text(answer.explanation).smallLabel().wrapText()
            }
            if points.isEmpty || showSources {
                let visible = showAll ? answer.excerpts.count : min(3,answer.excerpts.count)
                ForEach(Array(answer.excerpts.prefix(visible).enumerated()),id:\.offset) { i,item in
                    if i != 0 { Divider() }
                    VStack(alignment:.leading,spacing:7) {
                        AskLink(source:item,full:true)
                        AskPassage(source:item)
                    }
                }
                if answer.excerpts.count > 3 {
                    TextAction(showAll ? "Show fewer passages" : "Show \(answer.excerpts.count-3) more passages",
                               symbol:showAll ? "chevron.up" : "chevron.down") { showAll.toggle() }
                }
            }
        }.frame(maxWidth:.infinity,alignment:.leading).surface()
    }

    private var followUps:some View {
        HStack(spacing:10) {
            if let chart = answer.chart,let result = chart.result,
               chart.trend.points.first.map({$0.date < result.date}) == true {
                Button("And the one before?") { desk.send(app,text:"And the one before?") }.buttonStyle(ActionButtonStyle(filled:false,compact:true))
                Button("Show the change") { desk.send(app,text:"How has it changed?") }.buttonStyle(ActionButtonStyle(filled:false,compact:true))
            }
            if desk.scoped {
                Button("Ask across this profile") { desk.reset() }.buttonStyle(ActionButtonStyle(filled:false,compact:true))
            }
            Spacer(minLength:5)
            TextAction("Ask another question",symbol:"arrow.up") { desk.buttonToken = UUID() }
        }.padding(.horizontal,3)
    }
    private func textForNote() -> String? {
        guard answer.isCurrent(app.index,person:app.person.id) else { return nil }
        var lines = [answer.question,"",answer.title]
        if let period = answer.period { lines.append(period) }
        if !answer.explanation.isEmpty { lines.append(answer.explanation) }
        let list = answer.citations
        func label(_ item:AskSource) -> String {
            guard let i = list.firstIndex(of:item) else { return "" }
            return "[\(i+1)]"
        }
        for fact in answer.facts { lines.append(fact.text+" "+fact.sources.map(label).joined(separator:" ")) }
        if !points.isEmpty {
            lines += ["","AI summary · "+(turn.via ?? "Local model"),"Verify the wording against the originals."]
            for point in points { lines.append(point.sentence+" "+label(point.source)) }
        }
        lines += ["","Sources"]
        for (i,item) in list.enumerated() {
            guard let record = app.index.byID[item.recordID],record.personID == app.person.id else { return nil }
            var line = "[\(i+1)] "+record.title+" · "+record.date.fullDay
            if let page = item.page { line += " · p. \(page)" }
            if let link = record.sourceID,let doc = app.index.byID[link] {
                line += " · "+doc.title
                if let page = record.sourcePage { line += " · p. \(page)" }
            }
            lines.append(line)
            if answer.excerpts.contains(item) { lines.append(item.excerpt) }
        }
        return lines.joined(separator:"\n")
    }
    private func note() {
        guard let text = textForNote() else { return }
        var note = Record(.note,String(answer.question.prefix(100)),person:app.person.id,source:"Ask Mendgrove",notes:text)
        note.tags = ["AI draft"]
        if let item = answer.citations.first,
           answer.citations.allSatisfy({$0.recordID == item.recordID}),
           app.index.byID[item.recordID]?.kind == .document {
            note.sourceID = item.recordID
            if answer.citations.allSatisfy({$0.page == item.page}) { note.sourcePage = item.page }
        }
        app.present(.edit(note))
    }
}

struct AskFactView:View {
    let fact:AnswerFact
    var showText = true
    @Environment(Session.self) private var app
    @State private var expanded = false
    var body:some View {
        VStack(alignment:.leading,spacing:8) {
            if showText {
                Text(fact.text).font(.system(size:14.5,weight:.medium)).foregroundStyle(Palette.ink)
                    .lineSpacing(2).textSelection(.enabled).wrapText()
            }
            HStack(alignment:.firstTextBaseline,spacing:11) {
                if let first = fact.sources.first {
                    AskLink(source:first)
                }
                if fact.sources.count > 1 {
                    TextAction(expanded ? "Hide" : "+\(fact.sources.count-1) more",symbol:expanded ? "chevron.up":"chevron.down") {
                        expanded.toggle()
                    }.fixedSize()
                }
                Spacer(minLength:3)
                if let key = fact.metric {
                    TextAction(showText ? "Chart" : "Full history",symbol:"chart.xyaxis.line") { app.navigate(.trends,metric:key) }.fixedSize().help("Open all saved readings for this series")
                }
            }
            if let n = fact.sourceCount,n > fact.sources.count {
                Text("Showing \(fact.sources.count) example sources from \(n.formatted()) readings.").smallLabel().wrapText()
            }
            if expanded {
                ForEach(Array(fact.sources.dropFirst().enumerated()),id:\.offset) { _,item in
                    AskLink(source:item,full:true)
                }
            }
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
}

private struct AskLink:View {
    let source:AskSource
    var full = false
    @Environment(Session.self) private var app
    var body:some View {
        if let item = app.index.byID[source.recordID],item.personID == app.person.id {
            HStack(spacing:8) {
                if item.document == nil,source.page == nil,let id = item.sourceID, let document = app.index.byID[id], document.personID == item.personID,document.document != nil {
                    sourceButton(document,page:item.sourcePage)
                    Button("Entry") { open(item.id,page:nil) }.buttonStyle(.link).font(.callout).fixedSize().help("Show the saved entry")
                } else {
                    sourceButton(item,page:source.page)
                }
                if full,let doc = item.document,let page = source.page {
                    if doc.correctedPages?.contains(page) == true { Badge("Edited text",tint:Palette.orange).help("The saved transcript was edited. Check it against the original page") }
                    else if doc.usedOCR { Badge("OCR",tint:Palette.blue).help("Text recognition was used in this file. Verify names and numbers on the page") }
                }
            }
        }
    }
    private func sourceButton(_ row:Record,page:Int?) -> some View {
        Button { open(row.id,page:page) } label: {
            HStack(spacing:6) {
                Image(systemName:row.kind == .document ? "doc.text":"arrow.up.right.square").font(.system(size:12))
                Text(row.title).lineLimit(1).truncationMode(.middle)
                if let page { Text("p. \(page)").fixedSize().monospacedDigit() }
                Text(row.date.fullDay).fontWeight(.regular).foregroundStyle(Palette.text).fixedSize()
            }.font(.system(size:12,weight:.semibold)).foregroundStyle(Palette.mint)
        }.clickable().help("Open \(row.title)"+(page.map{", page \($0)"} ?? ""))
    }
    private func open(_ id:UUID,page:Int?) {
        guard let row = app.index.byID[id],row.personID == app.person.id else { return }
        app.show(row,page:page)
    }
}
