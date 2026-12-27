import SwiftUI
import MendgroveCore

/// Render dates, reported units and flags in predictable columns. The left
/// and right cells always link to the records used for this exact comparison.
struct AskReport:View {
    @Environment(Session.self) private var app
    let answer:RecordAnswer
    private var paired:Bool { answer.reports.count == 2 }
    private var first:Record? { answer.facts.first?.sources.first.flatMap { app.index.byID[$0.recordID] } }
    private var last:Record? { answer.facts.first?.sources.last.flatMap { app.index.byID[$0.recordID] } }
    private var dated:Bool {
        guard let first else { return false }
        return answer.facts.contains { fact in
            guard let id = fact.sources.first?.recordID,let item = app.index.byID[id] else { return false }
            return !Calendar.current.isDate(item.date,inSameDayAs:first.date)
        }
    }
    var body:some View {
        if !answer.facts.isEmpty {
            VStack(alignment:.leading,spacing:0) {
                header
                ForEach(Array(answer.facts.enumerated()),id:\.offset) { _,fact in
                    Divider()
                    if let from = fact.sources.first,let row = app.index.byID[from.recordID] {
                        line(row,fact:fact,dated:dated)
                    }
                }
            }
            Text("Select a value to see the saved result and its source.").smallLabel()
        }
    }
    private var header:some View {
        HStack(spacing:11) {
            Text("Test").frame(maxWidth:.infinity,alignment:.leading)
            if paired {
                Text(first?.date.fullDay ?? "Earlier").frame(maxWidth:.infinity,alignment:.leading)
                Text(last?.date.fullDay ?? "Later").frame(maxWidth:.infinity,alignment:.leading)
            } else {
                Text("Result").frame(maxWidth:.infinity,alignment:.leading)
                Text("Reported range").frame(maxWidth:.infinity,alignment:.leading)
            }
        }.smallLabel().padding(.horizontal,9).padding(.vertical,9)
            .background(Palette.recessed,in:RoundedRectangle(cornerRadius:9))
    }

    private func line(_ row:Record,fact:AnswerFact,dated:Bool) -> some View {
        HStack(spacing:11) {
            VStack(alignment:.leading,spacing:4) {
                HStack(spacing:3) {
                    Text(row.title).font(.system(size:13.5,weight:.semibold)).wrapText()
                    if let term = HealthTerm.forReading(row) { TermInfo(term:term) }
                }
                if let lab = row.lab, lab.calculated || lab.method?.isEmpty == false {
                    Text([lab.calculated ? "Calculated":nil,lab.method].compactMap { $0 }.joined(separator:" · ")).smallLabel().wrapText()
                }
                if dated { Text(row.date.fullDay).smallLabel() }
            }.frame(maxWidth:.infinity,alignment:.leading)
            value(row)
            if paired,let id = fact.sources.last?.recordID,let later = app.index.byID[id] {
                value(later)
            } else {
                VStack(alignment:.leading,spacing:3) {
                    if let reading = row.reading,let range = reading.rangeText {
                        Text([range,reading.unit].joined(separator:" ").trim).font(.system(size:13)).monospacedDigit().wrapText()
                    } else {
                        Text((row.lab?.referenceText ?? "").trim.or("None saved")).smallLabel().wrapText()
                    }
                    if let page = row.sourcePage,let id = row.sourceID,let file = app.index.byID[id],file.personID == row.personID {
                        TextAction("Page \(page)",symbol:"arrow.up.right") { app.show(file,page:page) }
                            .help("Open \(file.title), page \(page)")
                    }
                }.frame(maxWidth:.infinity,alignment:.leading)
            }
        }.padding(.horizontal,9).padding(.vertical,6)
    }

    private func value(_ row:Record) -> some View {
        let result = row.reading?.formatted ?? (row.detail?.trim ?? "").or("Text result")
        return Button { app.show(row) } label: {
            ViewThatFits(in:.horizontal) {
                HStack(spacing:6) {
                    Text(result).fixedSize()
                    flag(row)
                }
                VStack(alignment:.leading,spacing:4) {
                    Text(result).wrapText()
                    flag(row)
                }
            }
            .foregroundStyle(Palette.ink).font(.system(size:13.5,weight:.medium)).monospacedDigit()
            .frame(maxWidth:.infinity,alignment:.leading).padding(.vertical,4)
        }.clickable()
        .accessibilityLabel([row.title,result,row.reading?.status.rawValue,row.date.fullDay,row.source].compactMap { $0 }.joined(separator:", "))
        .help("Open \(row.title) · \(row.date.fullDay)"+(row.reading?.status.flagged == true ? "\n"+(row.reading?.rangeHelp ?? "") : ""))
    }

    @ViewBuilder private func flag(_ row:Record) -> some View {
        if let status = row.reading?.status {
            switch status {
            case .above: Badge("High",tint:Palette.orange,symbol:"arrow.up")
            case .below: Badge("Low",tint:Palette.orange,symbol:"arrow.down")
            case .qualified: Text("Limit or estimate").smallLabel()
            case .inside: Text("In range").font(.system(size:11.5,weight:.medium)).foregroundStyle(Palette.green)
            case .unknown: EmptyView()
            }
        }
    }
}

struct AskLabCounts:View {
    let summary:LabSummary
    let context:String

    var body:some View {
        VStack(alignment:.leading,spacing:9) {
            Text(context).foregroundStyle(Palette.text).font(.system(size:13,weight:.medium)).wrapText()
            ViewThatFits(in:.horizontal) {
                HStack(spacing:8) { total; counts }
                VStack(alignment:.leading,spacing:6) { total; HStack(spacing:6) { counts } }
            }
        }
    }

    private var total:some View {
        Text("\(summary.count) \(summary.count == 1 ? "result":"results")")
            .font(.system(size:13,weight:.semibold)).fixedSize().foregroundStyle(Palette.ink)
    }

    @ViewBuilder private var counts:some View {
        if summary.inside > 0 { Badge("\(summary.inside) in range",tint:Palette.green) }
        if summary.high > 0 { Badge("\(summary.high) high",tint:Palette.orange,symbol:"arrow.up") }
        if summary.low > 0 { Badge("\(summary.low) low",tint:Palette.orange,symbol:"arrow.down") }
        if summary.unclassified > 0 {
            Badge("\(summary.unclassified) not compared").help(summary.breakdown)
        }
    }
}
