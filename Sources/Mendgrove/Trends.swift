import SwiftUI
import Charts
import MendgroveCore

enum TimeWindow: String, Hashable, CaseIterable {
    case month = "1M", quarter = "3M", year = "1Y", all = "All", custom = "Dates"
    func filter(_ rows: [Record], now: Date, custom: ClosedRange<Date>, calendar: Calendar = Calendar(identifier:.gregorian)) -> [Record] {
        guard self != .all else { return rows }
        let months = self == .month ? 1 : self == .quarter ? 3 : 12
        let first = self == .custom ? custom.lowerBound : calendar.date(byAdding:.month,value:-months,to:now) ?? .distantPast
        let last = self == .custom ? custom.upperBound : now
        let start = calendar.startOfDay(for:first)
        let end = calendar.date(byAdding:.day,value:1,to:calendar.startOfDay(for:last)) ?? .distantFuture
        return rows.filter { $0.date >= start && $0.date < end }
    }
}

struct TrendsPage: View {
    @Environment(Session.self) private var app
    @State private var query = ""
    @State private var flagged = false
    @State private var favorites = false
    @State private var period = TimeWindow.all
    @State private var fromDate:Date = Calendar.current.date(byAdding:.year,value:-1,to:.now) ?? .now
    @State private var toDate:Date = .now
    @State private var comparison: MetricKey?
    @State private var autoPair = true
    @State private var showAll = false
    @State private var initialViewChosen = false
    @State private var viewSize = CGSize(width:900,height:738)
    private var listWidth:CGFloat { min(257,max(188,viewSize.width - 505)) }
    var displayed: [Series] {
        let list = Series.matching(app.index.series,query:query)
        if flagged { return list.filter { $0.latest.reading?.status.flagged == true } }
        if favorites { return list.filter { app.index.pins.contains($0.id) } }
        return list
    }

    private func selected(_ items:[Series]) -> Series? {
        if let target = app.focusMetric,let found = items.first(where:{ $0.id == target }) { return found }
        return items.first
    }

    private func compare(to key:MetricKey) -> Series? {
        guard let partner = comparison ?? (autoPair && !key.unit.isEmpty ? key.pressureCompanion : nil), partner != key else { return nil }
        return app.index.series.first { $0.id == partner }
    }
    var body: some View {
        let visible = displayed
        PageFrame(spacing:17) {
            ScreenHeading("Measurements","Readings stay grouped by name, unit and source.") {
                if !app.previewOnly {
                    Button { app.present(.structured(nil)) } label: { Label("Import data",systemImage:"square.and.arrow.down") }
                        .buttonStyle(ActionButtonStyle(filled:false))
                }
                Menu {
                    Button("Single reading…") { app.new(.measurement) }
                    Divider()
                    ForEach(ReadingSetPreset.allCases) { mode in
                        Button(mode == .custom ? "Multiple measurements…" : mode.rawValue + "…") { app.present(.group(mode,"")) }
                    }
                } label: { Label("Log reading",systemImage:"plus") }
                .menuStyle(.button).controlSize(.large).fixedSize()
            }
            if app.index.series.isEmpty {
                EmptyMessage("chart.xyaxis.line","Start a trend","Add a home reading or a lab result. Each measurement keeps its original unit and source.") {
                    Button("Add a measurement") { app.new(.measurement) }.buttonStyle(.borderedProminent)
                }.surface()
            } else {
                HStack(spacing:12) {
                    SearchBox(label:"Find a measurement or source",query:$query)
                    OptionMenu(favorites ? "Pinned" : flagged ? "Outside range" : "All measurements",icon:"line.3.horizontal.decrease") {
                        Button("All measurements") { favorites = false; flagged = false }
                        Button("Pinned") { favorites = true;flagged = false }
                        Button("Latest outside reported range") { favorites = false;flagged = true }
                    }.frame(width:175)
                    Picker("View",selection:$showAll) {
                        Text("Trends").tag(false)
                        Text("Latest values").tag(true)
                    }.labelsHidden().pickerStyle(.segmented).frame(width:185)
                }
                if visible.isEmpty {
                    EmptyMessage("magnifyingglass","No matching measurements", "Try a different search or include all measurements.") {
                        TextAction("Reset filters") { query = "";flagged = false;favorites = false }
                    }.surface()
                } else if showAll {
                    LatestValues(series:visible) { id in app.focusMetric = id; showAll = false }
                } else if let active = selected(visible) {
                    let compare = compare(to:active.id)
                    HStack(alignment:.top,spacing:15) {
                        seriesList(active,displayed:visible)
                        MetricDisplay(series:active,comparison:compare,period:$period,fromDate:$fromDate,toDate:$toDate) { item in
                            comparison = item?.id
                            autoPair = item != nil
                        }
                        .frame(minWidth:437,maxWidth:.infinity,alignment:.top)
                        .id(active.id)
                    }
                }
            }
        }.onGeometryChange(for:CGSize.self) { $0.size } action: { viewSize = $0 }
            .onAppear {
                guard !initialViewChosen else { return }
                initialViewChosen = true
                if app.focusMetric == nil && app.person.pins.isEmpty && app.index.series.count >= 4 &&
                    app.index.series.allSatisfy({ $0.rows.count == 1 }) { showAll = true }
            }
    }
    func seriesList(_ active: Series, displayed:[Series]) -> some View {
        VStack(alignment:.leading,spacing:7) {
            HStack {
                Text("Metrics").font(.rounded(16,.bold))
                Spacer()
                Text(displayed.count.formatted()).font(.system(size:12,weight:.medium)).foregroundStyle(Palette.text)
            }.padding(8)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing:4) {
                        ForEach(displayed) { series in
                            let style = MetricStyle(series.title)
                            let selected = active.id == series.id
                            Button {
                                if series.id == comparison { comparison = active.id }
                                app.focusMetric = series.id
                            } label: {
                                HStack(spacing:9) {
                                    Image(systemName:style.icon).font(.system(size:15,weight:.semibold)).foregroundStyle(style.color).frame(width:20)
                                    VStack(alignment:.leading,spacing:4) {
                                        Text(series.title).font(.system(size:13,weight:.semibold)).foregroundStyle(Palette.ink).lineLimit(2)
                                        Text(series.latest.reading?.label(for:series.title,compact:true) ?? "—").font(.system(size:12,weight:.medium)).monospacedDigit().foregroundStyle(Palette.text).lineLimit(1)
                                        Text(series.displaySource).font(.system(size:11.5)).foregroundStyle(Palette.text).lineLimit(1)
                                    }
                                    Spacer(minLength:0)
                                    if series.latest.reading?.status.flagged == true {
                                        Image(systemName:"exclamationmark.circle.fill").foregroundStyle(Palette.orange).help(series.latest.reading?.rangeHelp ?? "Outside the reported range").accessibilityLabel("Outside the reported range")
                                    }
                                    if app.index.pins.contains(series.id) {
                                        Image(systemName:"pin.fill").font(.system(size:10)).foregroundStyle(Palette.mint).help("Pinned to Overview")
                                    }
                                }.padding(9).background(selected ? Palette.mint.opacity(0.115) : .clear,in:RoundedRectangle(cornerRadius:11))
                            }.clickable().accessibilityAddTraits(selected ? .isSelected:[])
                                .help("\(series.title) · \(series.displaySource)")
                                .contextMenu {
                                    Button(app.index.pins.contains(series.id) ? "Unpin" : "Pin to overview") { app.pin(series.id) }
                                    Button("Log reading") { app.new(.measurement,metric:series.latest) }
                                    Button("Open latest") { app.show(series.latest) }
                                }
                                .id(series.id)
                        }
                    }
                }.frame(height:min(max(225,viewSize.height - 225),min(655,max(105,CGFloat(displayed.count)*83))))
                .task(id:active.id) {
                    try? await Task.sleep(for:.milliseconds(60))
                    if !Task.isCancelled { proxy.scrollTo(active.id,anchor:.center) }
                }
            }
        }.surface(9,radius:16).frame(minWidth:188,idealWidth:min(229,listWidth),maxWidth:listWidth)
    }
}

struct MetricSnapshot: Sendable {
    var series: Series
    var rows: [Record]
    var trend: Trend
    var samples: [Record]
    fileprivate init(_ series: Series, range: TimeWindow, now: Date, custom:ClosedRange<Date>) {
        self.series = series
        self.rows = range.filter(series.rows,now:now,custom:custom)
        self.trend = Trend(rows:rows)
        self.samples = trend.sampled(maxCount:520)
    }
}

private struct MetricDisplay: View {
    @Environment(Session.self) var app
    let series: Series
    let comparison: Series?
    @Binding var period: TimeWindow
    @Binding var fromDate: Date
    @Binding var toDate: Date
    let choose: (Series?) -> Void
    @State private var preview:PDFOutput?
    @State private var preparing = false
    @State private var snapshot: MetricSnapshot?
    @State private var second: MetricSnapshot?
    @State private var pending = false
    @State private var renderedKey: Request?
    @State private var historySecondary = false
    @State private var combine:Bool?
    private struct Request: Hashable {
        let key:MetricKey, other:MetricKey?, period:TimeWindow, dates:ClosedRange<Date>, version:UUID, day:String
    }
    private var changeKey: Request {
        Request(key:series.id,other:comparison?.id,period:period,dates:min(fromDate,toDate)...max(fromDate,toDate),
                version:app.index.id,day:Day.key(app.now))
    }
    private var overlay:Bool {
        guard let first = snapshot,let second,!first.series.id.unit.isEmpty,
              first.series.id.unit == second.series.id.unit,!first.trend.points.isEmpty,!second.trend.points.isEmpty else { return false }
        return combine ?? (first.series.id.pressureCompanion == second.series.id)
    }
    private var controls: some View {
        VStack(spacing:11) {
            HStack(spacing:8) {
                SeriesPicker(active:series.id,comparison:comparison,select:choose)
                    .disabled(app.index.series.count < 2).frame(maxWidth:220)
                Spacer(minLength:0)
                Picker("Date range",selection:$period) {
                    ForEach(TimeWindow.allCases,id:\.self) { range in Text(range.rawValue).tag(range) }
                }.pickerStyle(.segmented).labelsHidden().frame(width:212)
                    .help("Show one month, three months, one year, all readings or custom dates")
                let count = (snapshot?.rows.count ?? 0) + (second?.rows.count ?? 0)
                Menu {
                    Text(second != nil ? "Both measurements · \(count.formatted()) readings" : "\(count.formatted()) readings")
                    Button("Preview chart PDF…") { printChart(full:false) }.keyboardShortcut("p")
                    Button("Include complete tables…") { printChart(full:true) }.disabled(count > MeasurementReport.tableLimit)
                    if count > MeasurementReport.tableLimit { Text("Choose up to 1,200 readings for tables") }
                } label: {
                    if preparing { ProgressView().controlSize(.small) }
                    else { Image(systemName:"printer").font(.system(size:14)) }
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).labelsHidden()
                    .frame(width:32,height:30).background(Color.primary.opacity(0.045),in:RoundedRectangle(cornerRadius:9))
                    .help("Preview, print or save charts as PDF")
                    .accessibilityLabel("Print or save charts").disabled(pending || renderedKey != changeKey || preparing || count == 0)
            }
            if period == .custom {
                HStack(spacing:8) {
                    DatePicker("From",selection:$fromDate,in:...toDate,displayedComponents:.date)
                    DatePicker("Through",selection:$toDate,in:fromDate...,displayedComponents:.date)
                    Spacer(minLength:0)
                    Button {
                        let rows = [series.rows,comparison?.rows ?? []]
                        let lo = rows.compactMap { $0.last?.date }.min() ?? app.now
                        let hi = rows.compactMap { $0.first?.date }.max() ?? app.now
                        fromDate = lo
                        toDate = max(lo,hi)
                    } label: { Image(systemName:"arrow.left.and.right") }
                    .accessibilityLabel("Use full date range").help("Use the full date range of these measurements")
                }.datePickerStyle(.compact).font(.system(size:12))
            }
        }
    }

    var body: some View {
        VStack(spacing:14) {
            controls
            charts
        }.sheet(item:$preview) { output in PDFPreview(output:output).environment(app) }
    }

    private var charts:some View {
        VStack(spacing:15) {
            if let snapshot {
                if let second {
                    let paired = snapshot.series.id.pressureCompanion == second.series.id
                    let canOverlay = !snapshot.series.id.unit.isEmpty && snapshot.series.id.unit == second.series.id.unit &&
                        !snapshot.trend.points.isEmpty && !second.trend.points.isEmpty
                    if canOverlay {
                        HStack {
                            Text(paired ? "Blood pressure" : "Same unit").font(.rounded(16,.semibold))
                            Spacer()
                            Picker("Compare on",selection:Binding(get:{ overlay },set:{ combine = $0 })) {
                                Text("Together").tag(true)
                                Text("Separate").tag(false)
                            }.labelsHidden().pickerStyle(.segmented).frame(width:180)
                                .help("Use one scale for both series or a separate chart for each")
                        }
                    }
                    if overlay {
                        CombinedChart(first:snapshot,second:second,paired:paired,shared:domain).id(renderedKey)
                    } else {
                        MetricChart(snapshot:snapshot,shared:domain,compact:true)
                        MetricChart(snapshot:second,shared:domain,compact:true)
                        Label("The charts share a timeline. Each has its own unit and vertical scale.",systemImage:"info.circle")
                            .smallLabel().wrapText().frame(maxWidth:.infinity,alignment:.leading)
                    }
                    Picker("History for",selection:$historySecondary) {
                        Text(seriesLabel(snapshot.series,other:second.series)).tag(false)
                        Text(seriesLabel(second.series,other:snapshot.series)).tag(true)
                    }.pickerStyle(.segmented).labelsHidden()
                    let active = historySecondary ? second : snapshot
                    HistoryTable(title:active.series.title,rows:active.rows,hasFlags:active.trend.outside > 0)
                        .id(renderedKey).id(historySecondary)
                } else {
                    if let newest = snapshot.rows.first, LabReportIndex.includes(newest,in:app.index) {
                        HStack {
                            if let panel = newest.lab?.panel {
                                Text(panel).smallLabel().lineLimit(1)
                            }
                            Spacer()
                            TextAction("Open lab report",symbol:"arrow.up.right") {
                                app.navigate(.labs,lab:newest.id)
                            }
                        }
                    }
                    MetricChart(snapshot:snapshot,shared:nil,compact:false)
                    HistoryTable(title:snapshot.series.title,rows:snapshot.rows,hasFlags:snapshot.trend.outside > 0).id(renderedKey)
                }
            } else { ProgressView().frame(height:255) }
        }.opacity(pending ? 0.65 : 1).disabled(pending || renderedKey != changeKey)
            .task(id:changeKey) {
                let primary = series, compare = comparison, now = app.now, period = period, inputKey = changeKey
                pending = true
                let result = await Task.detached(priority:.userInitiated) {
                    let first = MetricSnapshot(primary,range:period,now:now,custom:inputKey.dates)
                    let second = compare.map { MetricSnapshot($0,range:period,now:now,custom:inputKey.dates) }
                    return (first,second)
                }.value
                if !Task.isCancelled {
                    if second?.series.id != result.1?.series.id { historySecondary = false;combine = nil }
                    snapshot = result.0; second = result.1; renderedKey = inputKey; pending = false
                }
            }
    }
    private func printChart(full:Bool) {
        guard let snapshot,!preparing,renderedKey == changeKey else { return }
        let report = MeasurementReport(person:app.person,rows:snapshot.rows,comparison:second?.rows ?? [],
                                       together:overlay,sample:app.isSample)
        let key = changeKey, token = app.pageToken
        preparing = true
        Task {
            defer { preparing = false }
            do {
                let data = try await Task.detached(priority:.userInitiated) { try report.pdf(allReadings:full) }.value
                guard key == changeKey,token == app.pageToken,!app.showSheet else { return }
                preview = PDFOutput(data:data,title:"Measurement trends")
            } catch { if token == app.pageToken { app.fail(error) } }
        }
    }

    func seriesLabel(_ series:Series,other:Series) -> String {
        if series.id.title != other.id.title { return series.title }
        if series.id.source != other.id.source || series.id.lab != other.id.lab || series.id.documentID != other.id.documentID {
            return series.displaySource
        }
        return series.id.unit.or("No unit")
    }
    var domain: ClosedRange<Date>? {
        guard let snapshot,let second else { return nil }
        let first = [snapshot.trend.points.first?.date,second.trend.points.first?.date].compactMap { $0 }.min()
        let last = [snapshot.trend.points.last?.date,second.trend.points.last?.date].compactMap { $0 }.max()
        if let first,let last,first < last { return first...last }
        return nil
    }
}

private struct MetricChart: View {
    @Environment(Session.self) var app
    let snapshot: MetricSnapshot
    let shared: ClosedRange<Date>?
    let compact: Bool
    var trend: Trend { snapshot.trend }
    var series: Series { snapshot.series }
    var active: Record? { snapshot.rows.first }
    var style: MetricStyle { MetricStyle(series.title) }
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack(spacing:10) {
                SymbolTile(name:style.icon,tint:style.color,size:38)
                VStack(alignment:.leading,spacing:3) {
                    Text(series.title).font(.rounded(18,.bold)).lineLimit(2).foregroundStyle(Palette.ink)
                    Text(series.displaySource).smallLabel().lineLimit(2).help(series.displaySource)
                }
                if let term = HealthTerm.forReading(series.latest) { TermInfo(term:term) }
                Spacer()
                let pinned = app.index.pins.contains(series.id)
                Button { app.pin(series.id) } label: {
                    Image(systemName:pinned ? "pin.fill":"pin").font(.system(size:15)).foregroundStyle(pinned ? Palette.mint : Palette.text).padding(6)
                }.clickable().help(pinned ? "Unpin" : "Pin to overview").accessibilityLabel(pinned ? "Unpin" : "Pin to overview")
                Button { app.new(.measurement,metric:series.latest) } label: { Label("Log",systemImage:"plus") }
                    .buttonStyle(ActionButtonStyle(filled:false,compact:true)).help("Log a new reading with this unit and source")
            }
            if let active,let reading = active.reading {
                HStack(alignment:.firstTextBaseline,spacing:6) {
                    if let duration = reading.duration(for:series.title) {
                        Text(duration).font(.rounded(26,.bold)).monospacedDigit().foregroundStyle(Palette.ink).help(reading.formatted)
                    } else {
                        Text(reading.number).font(.rounded(31,.bold)).monospacedDigit().foregroundStyle(Palette.ink)
                        Text(reading.unit).font(.system(size:14,weight:.medium)).foregroundStyle(Palette.text)
                    }
                    Spacer(minLength:4)
                    Text(active.date.fullDay).help(active.inspectionTime).font(.system(size:13,weight:.medium)).foregroundStyle(Palette.text)
                }.lineLimit(1).minimumScaleFactor(0.7)
                if reading.status != .unknown {
                    HStack {
                        Badge(reading.status.rawValue,tint:reading.status.tint).help(reading.rangeHelp)
                        if let range = reading.rangeText {
                            Text("Reported range \(range) \(reading.unit)").foregroundStyle(Palette.text).font(.caption)
                        }
                    }
                }
                if trend.points.count > 1 {
                    HistoryPlot(trend:trend,samples:snapshot.samples,title:series.title,unit:series.id.unit,tint:style.color,shared:shared)
                        .frame(height:compact ? 145 : 207).padding(.top,3)
                    if !compact {
                        Divider()
                        HStack(spacing:12) {
                            stat("Average",series.statLabel(trend.mean,average:true))
                            stat("Lowest",series.statLabel(trend.min))
                            stat("Highest",series.statLabel(trend.max))
                            stat("Change",series.statLabel(trend.change,signed:true))
                        }
                        if let first = trend.points.first,let last = trend.points.last {
                            Text("\(trend.points.count.formatted()) readings  ·  \(first.date.fullDay) – \(last.date.fullDay)  ·  " +
                                 (trend.change == nil ? "Change unavailable for tied readings":"Change from first to last"))
                                .font(.system(size:11.5)).foregroundStyle(Palette.text).wrapText()
                        }
                        if trend.withLimits > 0 {
                            let varies = trend.lower == nil && trend.upper == nil
                            let reason = varies ? " Limits vary or are missing. See each row." : ""
                            Text("\(trend.outside.formatted()) of \(trend.withLimits.formatted()) readings with limits were outside their reported range." + reason)
                                .font(.system(size:12,weight:.medium)).foregroundStyle(Palette.text).wrapText()
                        }
                    }
                } else {
                    if let lo = reading.low, let hi = reading.high, reading.qualifier.isEmpty {
                        ReferenceBar(value:reading.value,low:lo,high:hi)
                    }
                    Text("A trend needs at least two exact results with the same unit and source.").smallLabel().wrapText()
                }
                if trend.excluded > 0 {
                    Text("The chart and statistics exclude \(trend.excluded) qualified \(trend.excluded == 1 ? "result" : "results"). See the table for exact wording.")
                        .smallLabel().wrapText()
                }
                if trend.points.count > snapshot.samples.count {
                    Text("The chart shows local highs and lows. Statistics include all exact readings.").smallLabel()
                }
            } else {
                Text("No readings in this date range. Select All to see the full history.").foregroundStyle(Palette.text).frame(minHeight:90)
            }
        }.surface(18)
    }
    func stat(_ label: String, _ number: String) -> some View {
        VStack(alignment:.leading,spacing:4) {
            Text(label).font(.system(size:12,weight:.medium)).foregroundStyle(Palette.text)
            Text(number).font(.rounded(17,.semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
}

struct HistoryPlot:View {
    @Environment(Session.self) private var app
    let trend:Trend
    let samples:[Record]
    let title:String
    let unit:String
    let tint:Color
    var shared:ClosedRange<Date>? = nil
    var emphasized:Record? = nil
    var bounds: ClosedRange<Double> { trend.domain }
    var xBounds: ClosedRange<Date> {
        if let shared { return shared }
        let start = trend.points.first?.date ?? app.now, end = trend.points.last?.date ?? app.now
        if start < end { return start...end }
        return start.addingTimeInterval(-86_400)...start.addingTimeInterval(86_400)
    }
    var body:some View {
        let y = bounds, x = xBounds
        return Chart {
            if let lower = trend.lower, let upper = trend.upper {
                RectangleMark(xStart:.value("Start",x.lowerBound),xEnd:.value("End",x.upperBound),yStart:.value("Lower",lower),yEnd:.value("Upper",upper))
                    .foregroundStyle(Palette.mint.opacity(0.085)).accessibilityHidden(true)
            }
            if let lower = trend.lower {
                RuleMark(y:.value("Lower limit",lower)).lineStyle(StrokeStyle(lineWidth:1.3,dash:[5,4])).foregroundStyle(Palette.mint.opacity(0.8))
            }
            if let upper = trend.upper {
                RuleMark(y:.value("Upper limit",upper)).lineStyle(StrokeStyle(lineWidth:1.3,dash:[5,4])).foregroundStyle(Palette.mint.opacity(0.8))
            }
            ForEach(samples) { row in
                if let number = row.reading?.value {
                    AreaMark(x:.value("Date",row.date),yStart:.value("Floor",y.lowerBound),yEnd:.value("Reading",number))
                        .foregroundStyle(LinearGradient(colors:[tint.opacity(0.18),tint.opacity(0.002)],startPoint:.top,endPoint:.bottom))
                        .accessibilityHidden(true)
                    LineMark(x:.value("Date",row.date),y:.value("Reading",number))
                        .foregroundStyle(tint).lineStyle(StrokeStyle(lineWidth:2.3,lineCap:.round,lineJoin:.round))
                    if samples.count < 55 {
                        PointMark(x:.value("Date",row.date),y:.value("Reading",number))
                            .symbolSize(row.reading?.status.flagged == true ? 50 : 28).foregroundStyle(row.reading?.status.flagged == true ? Palette.orange : tint)
                    }
                }
            }
            if let row = emphasized,let reading = row.reading,reading.qualifier.isEmpty {
                let ink = reading.status.flagged ? Palette.orange : tint
                PointMark(x:.value("Date",row.date),y:.value("Reading",reading.value))
                    .symbolSize(155).foregroundStyle(ink.opacity(0.18)).accessibilityHidden(true)
                PointMark(x:.value("Date",row.date),y:.value("Reading",reading.value))
                    .symbolSize(55).foregroundStyle(ink).accessibilityHidden(true)
            }
        }
        .chartYScale(domain:y).chartXScale(domain:x,range:.plotDimension(startPadding:8,endPadding:8))
        .mendgroveTimeAxis(x)
        .chartYAxis { AxisMarks(position:.trailing,values:.automatic(desiredCount:5)) }
        .chartOverlay { proxy in
            ChartInspection(proxy:proxy,series:[InspectionSeries(trend:trend,name:title,tint:tint)]) { app.show($0) }
        }
        .accessibilityLabel("Trend for \(title) in \(unit)")
        .accessibilityHint("Choose a reading in the history table for details")
    }
}
