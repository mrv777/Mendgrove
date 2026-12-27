import SwiftUI
import Charts
import MendgroveCore

private extension SleepStages.Stage {
    var tint:Color {
        switch self {
        case .deep: Color.pair(0x5641B2,0x9383fa)
        case .core, .light: Color.pair(0x3b86e1,0x4389e7)
        case .rem: Color.pair(0x24b6ae,0x46d4c0)
        }
    }
}

struct SleepStageChart:View {
    @Environment(Session.self) private var app
    let groups:[SleepStages]
    @State private var chosen:String?
    @State private var day:Int?
    @State private var hover:Int?
    @State private var table = false

    var body:some View {
        if let group = groups.first(where:{ $0.source == chosen }) ?? groups.first {
            VStack(alignment:.leading,spacing:14) {
                GroupTitle("Sleep stages") {
                    if groups.count > 1 {
                        OptionMenu(group.source,icon:"applewatch") {
                            ForEach(groups) { other in
                                Button(other.source) { chosen = other.source; day = nil; hover = nil }
                            }
                        }.frame(maxWidth:215)
                    } else { Text(group.source).smallLabel().lineLimit(1).truncationMode(.middle) }
                    Picker("Sleep view",selection:$table) {
                        Image(systemName:"chart.bar.fill").tag(false).accessibilityLabel("Bars").help("View sleep stages as stacked bars")
                        Image(systemName:"tablecells").tag(true).accessibilityLabel("Table").help("Review daily values in a table")
                    }.pickerStyle(.segmented).labelsHidden().frame(width:85)
                }
                if table { grid(group) }
                else {
                    HStack(alignment:.center,spacing:18) {
                        column(group)
                            .frame(minWidth:150,maxWidth:195)
                        bars(group).frame(height:155)
                    }
                }
                Text("Each bar shows recorded stage minutes. Some days may be incomplete. The watch reports total sleep separately.").smallLabel().wrapText()
                if group.omitted > 0 {
                    Label(group.omitted == 1 ? "One day has conflicting values. View individual readings for details." :
                            "\(group.omitted) days have conflicting values. View individual readings for details.",systemImage:"info.circle")
                        .font(.callout).foregroundStyle(Palette.orange).wrapText()
                }
            }.surface(18)
        }
    }
    private func column(_ group:SleepStages)->some View {
        let slot = day ?? hover
        return VStack(alignment:.leading,spacing:11) {
            HStack {
                Text(slot.map { date($0,in:group).fullDay } ?? "Daily averages").font(.system(size:13.5,weight:.semibold))
                Spacer(minLength:2)
                if day != nil {
                    Button { day = nil; hover = nil } label: { Image(systemName:"xmark.circle.fill").foregroundStyle(.secondary) }
                        .buttonStyle(.plain).help("Show averages").accessibilityLabel("Show averages")
                }
            }
            ForEach(group.stages) { stage in
                let point = point(for:slot,stage:stage,in:group)
                let values = group.segments.lazy.filter { $0.stage == stage }.map(\.point.value)
                let average = values.reduce(0,+) / Double(max(values.count,1))
                let value = slot == nil && !values.isEmpty ? average : point?.value
                Button {
                    if let point { app.show(point.record) }
                    else if let metric = group.metrics[stage] { app.navigate(.trends,metric:metric.id) }
                } label: {
                    HStack(spacing:7) {
                        Circle().fill(stage.tint).frame(width:10,height:10)
                        Text(stage.rawValue)
                        Spacer(minLength:2)
                        Text(duration(value)).fontWeight(.semibold).monospacedDigit()
                        Image(systemName:"chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                    }.padding(.vertical,2)
                }.clickable().help(point == nil ? "See \(stage.title) history" : "Open this \(stage.title.lowercased()) record")
            }
            Text(slot == nil ? "\(group.coverage) of \(group.days) days" :
                    day == nil ? "Click a bar to select" : "Click a stage for details").smallLabel()
        }
    }
    private func bars(_ group:SleepStages)->some View {
        let slots = Array(0..<group.days)
        let every = max(1,Int(ceil(Double(group.days)/5)))
        let ticks = slots.filter { $0 % every == 0 }
        let selected = day ?? hover
        return Chart {
            ForEach(group.segments) { segment in
                let x = Double(segment.point.slot)
                RectangleMark(xStart:.value("Start",x-0.35),xEnd:.value("End",x+0.35),
                              yStart:.value("Base",segment.lowerMinutes/60),yEnd:.value("Top",segment.upperMinutes/60))
                    .foregroundStyle(segment.stage.tint)
                    .opacity(selected == nil || selected == segment.point.slot ? 1 : 0.34)
                    .accessibilityLabel(segment.stage.title + " on " + segment.point.day.fullDay)
                    .accessibilityValue(duration(segment.point.value))
            }
        }
        .chartXScale(domain:-0.5...(Double(group.days)-0.5))
        .chartYScale(domain:0...max(1,ceil((group.segments.map(\.upperMinutes).max() ?? 0)/60)))
        .chartXAxis {
            AxisMarks(values:ticks.map(Double.init)) { value in
                if let x = value.as(Double.self) {
                    AxisValueLabel(centered:false) { Text(date(Int(x),in:group).formatted(.dateTime.month(.abbreviated).day())) }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position:.trailing,values:.automatic(desiredCount:4)) { value in
                AxisGridLine()
                if let hour = value.as(Double.self) {
                    AxisValueLabel { Text(hour.display + " h") }
                }
            }
        }
        .chartOverlay { proxy in
            GeometryReader { g in
                if let frame = proxy.plotFrame {
                    let bounds = g[frame]
                    Rectangle().fill(.clear).contentShape(Rectangle())
                        .onContinuousHover { phase in
                            switch phase {
                            case .active(let point):
                                hover = InspectionLayout.slot(at:point,in:bounds,days:group.days)
                            case .ended: hover = nil
                            }
                        }.onTapGesture(coordinateSpace:.local) { point in
                            let slot = InspectionLayout.slot(at:point,in:bounds,days:group.days)
                            day = day == slot ? nil : slot
                        }
                }
            }
        }
    }
    private func date(_ slot:Int,in group:SleepStages)->Date {
        Calendar(identifier:.gregorian).date(byAdding:.day,value:slot,to:group.start) ?? group.start
    }
    private func point(for slot:Int?,stage:SleepStages.Stage,in group:SleepStages)->WatchMetric.Point? {
        group.segments.first { $0.point.slot == slot && $0.stage == stage }?.point
    }
    private func duration(_ minutes:Double?) -> String {
        guard let value = minutes else { return "—" }
        let rounded = Int(value.rounded())
        if rounded == 0 && value > 0 { return "<1 min" }
        return rounded < 60 ? "\(rounded) min" : "\(rounded/60)h \(rounded%60)m"
    }
    private func grid(_ group:SleepStages) -> some View {
        VStack(alignment:.leading,spacing:6) {
            HStack {
                Text("Date").frame(width:112,alignment:.leading)
                ForEach(group.stages) { stage in
                    Text(stage.rawValue).frame(maxWidth:.infinity,alignment:.trailing)
                }
            }.smallLabel().padding(.trailing,12)
            Divider()
            ScrollView {
                LazyVStack(spacing:0) {
                    ForEach((0..<group.days).reversed(),id:\.self) { index in
                        HStack {
                            Text(date(index,in:group).fullDay).frame(width:112,alignment:.leading)
                            ForEach(group.stages) { stage in
                                if let point = point(for:index,stage:stage,in:group) {
                                    Button(duration(point.value)) { app.show(point.record) }
                                        .buttonStyle(.link).monospacedDigit()
                                        .accessibilityLabel(stage.title + ", " + duration(point.value))
                                        .help("Open \(stage.title.lowercased()) on \(point.day.fullDay)")
                                        .frame(maxWidth:.infinity,alignment:.trailing)
                                } else {
                                    Text("—").foregroundStyle(.secondary).frame(maxWidth:.infinity,alignment:.trailing)
                                }
                            }
                        }.padding(.vertical,6).padding(.trailing,12)
                        Divider()
                    }
                }
            }.frame(height:160)
        }
    }
}
