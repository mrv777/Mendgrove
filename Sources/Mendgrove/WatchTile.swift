import SwiftUI
import Charts
import MendgroveCore

struct WatchTile:View {
    @Environment(Session.self) private var app
    let metric:WatchMetric
    let days:Int
    let start:Date
    #if DEBUG
    @Environment(\.chartProbe) private var review
    #endif
    @State private var focus:Int?
    private var tint:Color { MetricStyle(metric.title).color }
    private var selected:WatchMetric.Point? { metric.points.first { $0.slot == focus } }
    private var label:String {
        let suffix = " · daily total"
        return metric.title.hasSuffix(suffix) ? String(metric.title.dropLast(suffix.count)):metric.title
    }
    private var range:ClosedRange<Double> {
        let maximum = metric.points.map(\.value).max() ?? 1
        let minimum = metric.points.map(\.value).min() ?? 0
        let span = max(0,maximum)-min(0,minimum)
        return span > 0 ? min(0,minimum*1.12)...max(0,maximum*1.12) : 0...1
    }
    private func number(_ value:Double) -> String {
        if value != 0 && (abs(value) < 0.01 || abs(value) > 1e7) { return value.display }
        return value.formatted(.number.precision(.fractionLength(0...(abs(value) >= 1000 ? 0:1))))
    }
    private func time(_ value:Double) -> String? {
        guard metric.id.unit == "hr",label.keyForm.contains("sleep") else { return nil }
        return Reading((value*60).rounded()/60,"hr").duration(for:label,compact:true)
    }
    private var focusedDuration:String? {
        if focus == nil { return time(metric.mean) }
        return selected?.record.reading?.duration(for:metric.title,compact:true)
    }
    var body:some View {
        VStack(alignment:.leading,spacing:11) {
            Button { app.navigate(.trends,metric:metric.id) } label: {
                HStack(spacing:7) {
                    Image(systemName:MetricStyle(metric.title).icon).foregroundStyle(tint)
                    Text(label).font(.rounded(15,.bold)).foregroundStyle(Palette.ink).lineLimit(2).minimumScaleFactor(0.88)
                    Spacer(minLength:1)
                    Image(systemName:"chevron.right").font(.caption.weight(.medium)).foregroundStyle(Palette.text)
                }
            }.clickable().help("See all readings for \(metric.title)")
            HStack(alignment:.firstTextBaseline,spacing:5) {
                Text(focusedDuration ?? (focus == nil ? number(metric.mean) : selected?.value.display ?? "—"))
                    .font(.rounded(28,.bold)).monospacedDigit().foregroundStyle(Palette.ink).lineLimit(1).minimumScaleFactor(0.65)
                if focusedDuration == nil {
                    Text(metric.id.unit).font(.system(size:13,weight:.medium)).foregroundStyle(Palette.text).lineLimit(1)
                }
            }
            Text(inspectionLabel).smallLabel().lineLimit(1).minimumScaleFactor(0.82)
            chart.frame(height:80)
            HStack(spacing:6) {
                if let previous = metric.previousMean {
                    let diff = metric.mean-previous
                    let arrow = abs(diff) < 1e-10 ? "equal" : diff > 0 ? "arrow.up.right":"arrow.down.right"
                    Image(systemName:arrow).font(.caption.weight(.semibold)).foregroundStyle(tint)
                    Text(time(abs(diff)) ?? number(abs(diff))).font(.system(size:13,weight:.bold)).monospacedDigit().lineLimit(1)
                    Text("vs. prior \(days) days").smallLabel().lineLimit(1).minimumScaleFactor(0.8)
                } else {
                    Text("No earlier comparison").smallLabel().lineLimit(1)
                }
            }.help(metric.previousMean.map { "Earlier average \(time($0) ?? (number($0) + " " + metric.id.unit)) across \(metric.previousDays) days with readings" } ?? "No readings in the preceding period")
            Divider()
            Text(metric.source).smallLabel().lineLimit(1).help(metric.source).truncationMode(.middle)
        }.frame(maxWidth:.infinity,alignment:.leading).surface(16,radius:17)
    }
    private var inspectionLabel:String {
        if let selected { return selected.day.fullDay + " · Click bar to open" }
        if let focus, let day = Calendar(identifier:.gregorian).date(byAdding:.day,value:focus,to:start) {
            return day.fullDay + " · No reading"
        }
        return "Average · \(metric.points.count) of \(days) days"
    }
    private var chart:some View {
        Chart {
            ForEach(metric.points) { point in
                RectangleMark(xStart:.value("From",Double(point.slot)-0.34),xEnd:.value("To",Double(point.slot)+0.34),
                              yStart:.value("Baseline",0.0),yEnd:.value("Recorded",point.value))
                    .foregroundStyle(LinearGradient(colors:[tint,tint.opacity(0.52)],startPoint:.top,endPoint:.bottom))
                    .cornerRadius(days < 30 ? 3:1)
                    .opacity(focus == nil || point.slot == focus ? 1:0.38)
                    .accessibilityLabel(point.day.fullDay)
                    .accessibilityValue(point.record.reading?.label(for:metric.title) ?? "\(point.value.display) \(metric.id.unit)")
                if point.value == 0 {
                    PointMark(x:.value("Day",Double(point.slot)),y:.value("Recorded",0.0)).foregroundStyle(tint).symbolSize(20)
                }
            }
            RuleMark(y:.value("Period average",metric.mean))
                .foregroundStyle(tint.opacity(0.7))
                .lineStyle(StrokeStyle(lineWidth:1.2,dash:[3,3]))
        }
        .chartXScale(domain:-0.5...(Double(days)-0.5))
        .chartYScale(domain:range)
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartOverlay { proxy in
            GeometryReader { geometry in
                if let anchor = proxy.plotFrame {
                    let plot = geometry[anchor]
                    Rectangle().fill(.clear).contentShape(Rectangle())
                        .onContinuousHover { phase in
                            switch phase {
                            case .active(let point):
                                focus = InspectionLayout.slot(at:point,in:plot,days:days)
                            case .ended: focus = nil
                            }
                        }
                        .onTapGesture(coordinateSpace:.local) { point in
                            guard let slot = InspectionLayout.slot(at:point,in:plot,days:days),
                                  let record = metric.points.first(where:{ $0.slot == slot })?.record else { return }
                            focus = nil
                            app.show(record)
                        }
                        .accessibilityHidden(true)
                    if let focus {
                        let dx = plot.width/CGFloat(days)
                        Capsule().fill(tint.opacity(0.08)).frame(width:dx,height:plot.height)
                            .position(x:plot.minX+dx*(CGFloat(focus)+0.5),y:plot.midY)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
            }
        }
        #if DEBUG
        .onAppear { if let review { focus = Int(review.x*CGFloat(days)) } }
        #endif
        .accessibilityLabel("Daily \(label)")
    }
}
