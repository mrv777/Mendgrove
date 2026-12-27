import SwiftUI
import MendgroveCore

/// A question about a measurement can be read at a glance. The written
/// response remains available for copying and for VoiceOver.
struct AskChart:View {
    let chart:AnswerChart
    let fact:AnswerFact
    private var style:MetricStyle { MetricStyle(chart.name) }
    private var trend:Trend { chart.trend }
    var body:some View {
        VStack(alignment:.leading,spacing:13) {
            HStack(spacing:10) {
                SymbolTile(name:style.icon,tint:style.color,size:36)
                VStack(alignment:.leading,spacing:3) {
                    Text(chart.name).font(.rounded(18,.bold)).wrapText()
                    if !chart.source.isEmpty { Text(chart.source).smallLabel().wrapText() }
                }
                Spacer(minLength:5)
                if let row = chart.result {
                    Text(row.inspectionTime).smallLabel().lineLimit(2).multilineTextAlignment(.trailing)
                }
            }
            if let row = chart.result,let reading = row.reading {
                ViewThatFits(in:.horizontal) {
                    HStack(alignment:.center,spacing:14) {
                        result(row,reading)
                        Spacer(minLength:4)
                        limits(row,reading)
                    }
                    VStack(alignment:.leading,spacing:6) {
                        result(row,reading)
                        limits(row,reading)
                    }
                }
                .accessibilityElement(children:.ignore)
                .accessibilityLabel(fact.text)
                if reading.status == .qualified {
                    Text("The report gives a limit or approximation. The chart only uses exact readings.")
                        .smallLabel().wrapText()
                }
            } else if let stat = fact.statistic {
                ViewThatFits(in:.horizontal) {
                    HStack(alignment:.firstTextBaseline,spacing:12) {
                        Text(stat.value).font(.rounded(27,.bold)).monospacedDigit().fixedSize()
                        Text(stat.label.lowercased()).font(.headline).foregroundStyle(Palette.text)
                        Spacer(minLength:4)
                        Text(stat.detail).font(.system(size:13,weight:.medium)).foregroundStyle(Palette.text).fixedSize()
                    }
                    VStack(alignment:.leading,spacing:4) {
                        Text(stat.value).font(.rounded(25,.bold)).monospacedDigit().wrapText()
                        Text(stat.label + " · " + stat.detail).smallLabel().wrapText()
                    }
                }.accessibilityElement(children:.ignore).accessibilityLabel(fact.text).textSelection(.enabled)
            } else {
                Text(fact.text).font(.system(size:16,weight:.medium)).lineSpacing(3).textSelection(.enabled).wrapText()
            }
            if trend.points.count > 1,let first = trend.points.first,let last = trend.points.last,first.date < last.date {
                HistoryPlot(trend:trend,samples:chart.samples,title:chart.name,unit:chart.key.unit,tint:style.color,
                            emphasized:chart.result).frame(height:144)
                HStack(spacing:8) {
                    Text("\(trend.points.count.formatted()) exact readings · \(first.date.fullDay) – \(last.date.fullDay)")
                        .smallLabel().wrapText()
                    Spacer(minLength:5)
                    if trend.lower != nil || trend.upper != nil {
                        HStack(spacing:5) {
                            Rectangle().fill(Palette.mint).frame(width:12,height:2).accessibilityHidden(true)
                            Text("Reported limits").smallLabel()
                        }.fixedSize()
                    }
                }
            } else if let reading = chart.result?.reading,let lower = reading.low,let upper = reading.high,
                      upper > lower,reading.qualifier.isEmpty {
                ReferenceBar(value:reading.value,low:lower,high:upper)
                    .help("The marker shows your result and the shaded strip is the reported range")
            }
            if let row = chart.result ?? trend.points.last,let term = HealthTerm.forReading(row) {
                TermExplanation(term:term)
            }
            Divider()
            AskFactView(fact:fact,showText:false)
        }.surface()
    }
    private func result(_ row:Record,_ reading:Reading) -> some View {
        HStack(alignment:.firstTextBaseline,spacing:6) {
            if let duration = reading.duration(for:row.title) {
                Text(duration).font(.rounded(27,.bold)).help(reading.formatted)
            } else {
                Text(reading.number).font(.rounded(29,.bold))
                Text(reading.unit).font(.system(size:15,weight:.medium)).foregroundStyle(Palette.text)
            }
        }.monospacedDigit().textSelection(.enabled)
    }
    @ViewBuilder private func limits(_ row:Record,_ reading:Reading) -> some View {
        if reading.status != .unknown {
            HStack(spacing:8) {
                Badge(reading.status.rawValue,tint:reading.status.tint).help(reading.rangeHelp)
                if let limits = reading.rangeText {
                    Text("Reported \(limits) \(reading.unit)").smallLabel().wrapText()
                }
            }
        } else if let limits = row.lab?.referenceText, !limits.isEmpty {
            Text("Reported \(limits)").smallLabel().wrapText()
        } else if row.lab != nil {
            Text("No reference range saved").smallLabel()
        }
    }
}
