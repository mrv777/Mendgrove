import SwiftUI
import Charts
import MendgroveCore

/// A single, explicit vertical scale is only offered when the recorded units match.
/// Cursor labels keep each original date and never interpolate a new reading.
struct CombinedChart:View {
    @Environment(Session.self) private var app
    let first:MetricSnapshot
    let second:MetricSnapshot
    let paired:Bool
    let shared:ClosedRange<Date>?
    private var upper:MetricSnapshot { paired && first.series.id.title == "diastolic blood pressure" ? second:first }
    private var lower:MetricSnapshot { upper.series.id == first.series.id ? second:first }
    private var topColor:Color { paired ? Palette.coral:Palette.mint }
    private var bottomColor:Color { Palette.indigo }
    private var firstHit:Record? { upper.trend.points.last }
    private var secondHit:Record? { lower.trend.points.last }
    private var axis:ClosedRange<Double> {
        let low = min(first.trend.min ?? 0,second.trend.min ?? 0)
        let high = max(first.trend.max ?? 1,second.trend.max ?? 1)
        let padding = low == high ? (low == 0 ? 1 : abs(low)*0.08) : (high-low)*0.16
        return (low-padding)...(high+padding)
    }
    private var dates:ClosedRange<Date> {
        if let shared { return shared }
        let center = first.trend.points.first?.date ?? app.now
        return center.addingTimeInterval(-86_400)...center.addingTimeInterval(86_400)
    }
    private var sameInstant:Bool {
        guard let firstHit,let secondHit else { return false }
        return firstHit.date == secondHit.date
    }
    var body:some View {
        VStack(alignment:.leading,spacing:15) {
            HStack(spacing:11) {
                SymbolTile(name:paired ? "heart.fill":"chart.xyaxis.line",tint:topColor,size:38)
                VStack(alignment:.leading,spacing:3) {
                    Text(paired ? upper.series.displaySource : "Comparison").font(.rounded(18,.bold)).lineLimit(1)
                    Text("Latest exact readings · \(first.series.id.unit)").smallLabel().lineLimit(2)
                }
                Spacer(minLength:3)
                if paired {
                    Button { app.present(.group(.pressure,upper.series.latest.source ?? "")) } label: { Label("Log pair",systemImage:"plus") }
                        .buttonStyle(ActionButtonStyle(filled:false,compact:true))
                }
            }
            HStack(alignment:.top,spacing:11) {
                readout(upper,row:firstHit,top:true)
                readout(lower,row:secondHit,top:false)
            }
            if !sameInstant {
                Label("These readings were recorded at different times.",systemImage:"clock").smallLabel().wrapText()
            }
            plot.frame(height:205)
            Divider()
            HStack(alignment:.top,spacing:12) {
                numbers(upper,top:true)
                numbers(lower,top:false)
            }
            if upper.trend.excluded+lower.trend.excluded > 0 {
                Text("Qualified results appear only in history.").smallLabel()
            }
            if upper.samples.count < upper.trend.points.count || lower.samples.count < lower.trend.points.count {
                Text("The chart keeps local highs and lows. The averages use every exact result.").smallLabel().wrapText()
            }
        }.surface(18)
    }

    func readout(_ item:MetricSnapshot,row:Record?,top:Bool) -> some View {
        let name = paired ? (top ? "Systolic" : "Diastolic") : item.series.title
        let tint = top ? topColor:bottomColor
        return Button {
            if let row { app.show(row) }
        } label: {
            VStack(alignment:.leading,spacing:5) {
                HStack(spacing:6) {
                    Image(systemName:top ? "circle.fill":"diamond.fill").font(.system(size:9,weight:.bold)).foregroundStyle(tint)
                    Text(name).font(.system(size:13,weight:.semibold)).lineLimit(2)
                    Spacer(minLength:2)
                    Image(systemName:"chevron.right").font(.caption2).foregroundStyle(.tertiary)
                }
                if !paired { Text(item.series.displaySource).smallLabel().lineLimit(1) }
                if let row {
                    Text(row.reading?.number ?? "—").font(.rounded(27,.bold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
                    Text(row.inspectionTime).font(.system(size:11.5,weight:.medium)).foregroundStyle(Palette.text).lineLimit(2)
                }
            }.frame(maxWidth:.infinity,alignment:.leading).padding(12).background(tint.opacity(0.075),in:RoundedRectangle(cornerRadius:13))
        }.clickable().help("Open \(name)")
    }

    func numbers(_ item:MetricSnapshot,top:Bool) -> some View {
        let n = item.trend.points.count
        return HStack(spacing:8) {
            Image(systemName:top ? "circle.fill":"diamond.fill").foregroundStyle(top ? topColor:bottomColor).font(.system(size:9))
            VStack(alignment:.leading,spacing:3) {
                Text("Average · \(n.formatted()) \(n == 1 ? "reading" : "readings")").font(.system(size:11.5,weight:.medium)).foregroundStyle(Palette.text).lineLimit(2)
                Text(item.trend.mean?.formatted(.number.precision(.significantDigits(1...5))) ?? "—").font(.rounded(17,.semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
            }
        }.frame(maxWidth:.infinity,alignment:.leading)
    }

    private func plotName(_ item:MetricSnapshot,top:Bool) -> String {
        if paired { return top ? "Systolic":"Diastolic" }
        return upper.series.id.title == lower.series.id.title ? item.series.displaySource:item.series.title
    }

    var plot:some View {
        Chart {
            ForEach(upper.samples) { row in
                if let reading = row.reading {
                    LineMark(x:.value("Time",row.date),y:.value(upper.series.title,reading.value),series:.value("Series","First"))
                        .foregroundStyle(topColor).lineStyle(StrokeStyle(lineWidth:2.3,lineCap:.round,lineJoin:.round))
                    if upper.samples.count < 56 {
                        PointMark(x:.value("Time",row.date),y:.value(upper.series.title,reading.value))
                            .symbolSize(32).foregroundStyle(topColor)
                    }
                }
            }
            ForEach(lower.samples) { row in
                if let reading = row.reading {
                    LineMark(x:.value("Time",row.date),y:.value(lower.series.title,reading.value),series:.value("Series","Second"))
                        .foregroundStyle(bottomColor).lineStyle(StrokeStyle(lineWidth:2.1,lineCap:.round,lineJoin:.round,dash:[5,4]))
                    if lower.samples.count < 56 {
                        PointMark(x:.value("Time",row.date),y:.value(lower.series.title,reading.value))
                            .symbol(.diamond).symbolSize(43).foregroundStyle(bottomColor)
                    }
                }
            }
        }
        .mendgroveTimeAxis(dates)
        .chartYAxis { AxisMarks(position:.trailing,values:.automatic(desiredCount:5)) }
        .chartYScale(domain:axis)
        .chartXScale(domain:dates,range:.plotDimension(startPadding:8,endPadding:8))
        .chartOverlay { proxy in
            ChartInspection(proxy:proxy,series:[
                InspectionSeries(trend:upper.trend,name:plotName(upper,top:true),tint:topColor),
                InspectionSeries(trend:lower.trend,name:plotName(lower,top:false),tint:bottomColor,diamond:true)
            ]) { app.show($0) }
        }
        .accessibilityLabel("\(upper.series.title) and \(lower.series.title) in \(first.series.id.unit)")
    }
}

extension View {
    func mendgroveTimeAxis(_ range: ClosedRange<Date>) -> some View {
        let span = range.upperBound.timeIntervalSince(range.lowerBound)
        let style: Date.FormatStyle
        if span < 86_400 {
            style = Calendar.current.isDate(range.lowerBound,inSameDayAs:range.upperBound) ? .dateTime.hour().minute() : .dateTime.day().hour().minute()
        } else if span < 86400 * 155 {
            style = .dateTime.month(.abbreviated).day()
        } else if span < 86400 * 1500 {
            style = .dateTime.month(.abbreviated).year()
        } else { style = .dateTime.year() }
        return chartXAxis {
            AxisMarks(values:.automatic(desiredCount:4)) { item in
                AxisGridLine()
                if let date = item.as(Date.self) {
                    AxisValueLabel(centered:false,anchor:.top,collisionResolution:.greedy(minimumSpacing:6)) {
                        Text(date,format:style).fixedSize()
                    }
                }
            }
        }
    }
}
