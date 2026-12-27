import SwiftUI
import Charts
import MendgroveCore

struct WatchPage:View {
    @Environment(Session.self) private var app
    @State private var through:Date?
    init(through:Date? = nil) {
        _through = State(initialValue:through)
    }
    @State private var source:String?
    @State private var days = 14
    @State private var report:WatchReport?
    @State private var stages = [SleepStages]()
    @State private var updating = false
    @State private var showMore = false
    @State private var workoutCount = 8
    @State private var width:CGFloat = 854
    private struct Request:Hashable { let index:UUID, day:Date?, source:String?, length:Int }
    private var request:Request { Request(index:app.index.id,day:through,source:source,length:days) }

    var body:some View {
        PageFrame(spacing:18) {
            ScreenHeading("Watch data","Daily readings and workouts for \(app.person.firstName).") {
                Button { app.present(.watchHelp) } label: { Label("Export guide",systemImage:"questionmark.circle") }
                    .buttonStyle(ActionButtonStyle(filled:false))
                if !app.previewOnly {
                    Button { app.chooseFiles() } label: { Label("Import",systemImage:"square.and.arrow.down") }
                        .buttonStyle(ActionButtonStyle())
                }
            }
            if let report {
                if report.newest == nil { introduction }
                else {
                    controls(report)
                    VStack(alignment:.leading,spacing:18) {
                        if report.conflictedDays > 0 {
                            let count = report.conflictedDays
                            Label("Conflicting readings on \(count) \(count == 1 ? "day":"days") were left out. Check the originals in Measurements.",systemImage:"info.circle")
                                .foregroundStyle(Palette.text).wrapText()
                        }
                        if !report.metrics.isEmpty { daily(report) }
                        if !stages.isEmpty { SleepStageChart(groups:stages).id(request) }
                        if !report.workouts.isEmpty { exercises(report) }
                        if report.workouts.isEmpty && report.metrics.isEmpty {
                            EmptyMessage("calendar","No exact readings in this period","Choose another date, or jump to the latest recorded day.") {
                                TextAction("Show latest") { through = nil; source = nil }
                            }.surface()
                        }
                    }.disabled(updating).opacity(updating ? 0.65:1)
                    Text("Sources stay separate. An activity can appear more than once if you import it through different services.").smallLabel().wrapText()
                }
            } else { ProgressView().frame(maxWidth:.infinity,minHeight:280) }
        }
        .onGeometryChange(for:CGFloat.self) { $0.size.width } action: { width = $0 }
        .task(id:request) {
            let index = app.index, source = source, through = through, days = days
            updating = true
            let next = Task.detached(priority:.userInitiated) {
                let report = try WatchReport(index:index,source:source,through:through,days:days)
                return (report,SleepStages.groups(report))
            }
            do {
                let (result,grouped) = try await withTaskCancellationHandler { try await next.value } onCancel: { next.cancel() }
                guard !Task.isCancelled else { return }
                stages = grouped
                report = result
                showMore = false
                workoutCount = 8
                updating = false
                if source != nil && result.source == nil { self.source = nil }
            } catch { if !Task.isCancelled { updating = false; app.fail(error) } }
        }
    }

    private var introduction:some View {
        VStack(alignment:.leading,spacing:16) {
            ZStack(alignment:.leading) {
                Lake()
                VStack(alignment:.leading,spacing:8) {
                    Image(systemName:"applewatch.radiowaves.left.and.right").font(.system(size:32,weight:.medium))
                    Text(app.previewOnly ? "Explore watch data" : "Start with a watch file").font(.rounded(23,.bold))
                    Text(app.previewOnly ? "Open Alex Morgan’s sample profile to explore\nreadings, sleep and workouts." : "Drop one export here or choose Import.\nCheck the profile and readings before saving.")
                        .font(.system(size:13.5,weight:.medium)).lineSpacing(2)
                }.foregroundStyle(Palette.ink).padding(24)
            }.frame(height:175).clipShape(RoundedRectangle(cornerRadius:20))
            GroupTitle("Choose an export")
            HStack(alignment:.top,spacing:14) {
                way("Garmin Connect","FIT, TCX, activity CSV, wellness ZIP or daily and sleep summaries.","figure.run",Palette.blue)
                way("Apple Watch","Export all health data on your iPhone, then select the Health ZIP here.","heart.fill",Palette.coral)
                way("Other devices","Compatible FIT or TCX workouts and selected Fitbit, Oura and WHOOP files.","waveform.path.ecg",Palette.mint)
            }
        }
    }
    private func way(_ label:String,_ content:String,_ symbol:String,_ tint:Color) -> some View {
        Button { app.present(.watchHelp) } label: {
            VStack(alignment:.leading,spacing:11) {
                SymbolTile(name:symbol,tint:tint)
                Text(label).font(.rounded(16,.bold)).lineLimit(1).minimumScaleFactor(0.85)
                Text(content).smallLabel().lineSpacing(2).wrapText().frame(minHeight:75,alignment:.topLeading)
            }.frame(maxWidth:.infinity,alignment:.leading).surface(17)
        }.clickable()
    }

    private func controls(_ report:WatchReport) -> some View {
        VStack(alignment:.leading,spacing:12) {
            HStack(spacing:10) {
                OptionMenu(report.source ?? "All sources",icon:"applewatch") {
                    Button("All sources") { source = nil;through = nil }
                    Divider()
                    ForEach(report.availableSources,id:\.self) { item in
                        Button(item) { source = item; through = nil }
                    }
                }.frame(maxWidth:210)
                Spacer(minLength:0)
                if updating { ProgressView().controlSize(.small) }
                Picker("Period",selection:$days) {
                    Text("7 days").tag(7)
                    Text("14 days").tag(14)
                    Text("30 days").tag(30)
                    Text("90 days").tag(90)
                }.labelsHidden().pickerStyle(.segmented).frame(width:294)
            }
            HStack(spacing:12) {
                HStack(spacing:8) {
                    Button { shift(-1,report) } label: { Image(systemName:"chevron.left") }.help("Previous period").accessibilityLabel("Previous period")
                    Button { shift(1,report) } label: { Image(systemName:"chevron.right") }.help("Next period").accessibilityLabel("Next period")
                        .disabled(report.newest.map { Calendar.current.startOfDay(for:$0) <= report.end } ?? true)
                }.buttonStyle(.bordered)
                Text("\(report.start.fullDay) – \(report.end.fullDay)").font(.system(size:13.5,weight:.semibold)).lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength:2)
                if through != nil { TextAction("Latest") { through = nil } }
                DatePicker("End date",selection:Binding(get:{through ?? report.end},set:{through = $0}),displayedComponents:.date)
                    .datePickerStyle(.compact).fixedSize().font(.system(size:12))
            }
        }
    }
    private func shift(_ direction:Int,_ report:WatchReport) {
        if let value = Calendar.current.date(byAdding:.day,value:days*direction,to:report.end) {
            if let newest = report.newest,value >= Calendar.current.startOfDay(for:newest) { through = nil }
            else { through = value }
        }
    }

    private func daily(_ report:WatchReport) -> some View {
        let maxCols = width < 704 ? 2:3
        let n = min(maxCols,report.metrics.count)
        let list = report.metrics.prefix(showMore ? report.metrics.count:n)
        return VStack(alignment:.leading,spacing:12) {
            GroupTitle("Daily averages") {
                if report.metrics.count > n {
                    TextAction(showMore ? "Show fewer" : "All \(report.metrics.count) metrics",
                               symbol:showMore ? "chevron.up":"chevron.down") { showMore.toggle() }
                }
            }
            LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:14,alignment:.top),count:n),spacing:14) {
                ForEach(list) { metric in
                    WatchTile(metric:metric,days:report.days,start:report.start).id(metric.points.last?.record.id)
                }
            }
            Text("Each day uses the last exact reading for that source. Averages exclude blank days. Changes compare the previous \(report.days) days.")
                .smallLabel().wrapText()
        }
    }

    private func exercises(_ report:WatchReport) -> some View {
        VStack(alignment:.leading,spacing:11) {
            GroupTitle("Workouts") {
                Text("\(report.workouts.count.formatted()) \(report.workouts.count == 1 ? "session":"sessions")").smallLabel()
            }
            VStack(alignment:.leading,spacing:0) {
                let wide = width >= 837
                HStack(spacing:10) {
                    Text("Activity").frame(maxWidth:.infinity,alignment:.leading)
                    Text("Date").frame(width:100,alignment:.leading)
                    Text("Duration").frame(width:92,alignment:.trailing)
                    Text("Distance").frame(width:96,alignment:.trailing)
                    if wide { Text("Avg. pulse").frame(width:100,alignment:.trailing) }
                    Color.clear.frame(width:19,height:3)
                }.smallLabel().padding(.bottom,10)
                Divider()
                ForEach(report.workouts.prefix(workoutCount)) { workout in
                    Button { app.present(.workout(workout)) } label: {
                        HStack(spacing:10) {
                            HStack(spacing:12) {
                                let activity = SportStyle(workout.sport)
                                SymbolTile(name:activity.symbol,tint:activity.tint,size:38)
                                VStack(alignment:.leading,spacing:4) {
                                    Text(workout.sport).font(.system(size:14,weight:.semibold)).lineLimit(1)
                                    Text(workout.device).smallLabel().lineLimit(1)
                                }
                            }.frame(maxWidth:.infinity,alignment:.leading)
                            VStack(alignment:.leading,spacing:4) {
                                Text(workout.date.compactDate)
                                Text(workout.date.shortTime).smallLabel()
                            }.frame(width:100,alignment:.leading)
                            value(workout,"Workout duration",width:92)
                            value(workout,"Workout distance",width:96)
                            if wide { value(workout,"Workout average heart rate",width:100) }
                            Image(systemName:"chevron.right").font(.system(size:11,weight:.semibold)).foregroundStyle(.tertiary).frame(width:19)
                        }.padding(.vertical,11).contentShape(Rectangle())
                    }.clickable()
                    if workout.id != report.workouts.last?.id { Divider() }
                }
                if report.workouts.count > workoutCount {
                    TextAction("Show more workouts") { workoutCount += 30 }.padding(.top,10)
                }
            }.surface(17)
        }
    }

    private func value(_ workout:WatchWorkout,_ title:String,width:CGFloat) -> some View {
        let rows = workout.matches(title)
        let label = rows.count == 1 ? (rows[0].reading?.label(for:title,compact:true) ?? "—") : rows.isEmpty ? "—" : "Multiple"
        return Text(label).font(.system(size:13.5,weight:.medium)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
            .frame(width:width,alignment:.trailing).help(label)
    }
}

private struct SportStyle {
    let symbol:String
    let tint:Color
    init(_ sport:String) {
        let name = sport.keyForm
        if name.contains("run") { symbol = "figure.run";tint = Palette.orange }
        else if name.contains("cycl") || name.contains("bik") { symbol = "figure.outdoor.cycle";tint = Palette.blue }
        else if name.contains("walk") { symbol = "figure.walk";tint = Palette.green }
        else if name.contains("hiking") { symbol = "figure.hiking";tint = Palette.mint }
        else if name.contains("swim") { symbol = "figure.pool.swim";tint = Palette.indigo }
        else { symbol = "figure.mixed.cardio";tint = Palette.violet }
    }
}

struct WorkoutPanel:View {
    @Environment(Session.self) private var app
    let workout: WatchWorkout
    var body:some View {
        VStack(spacing:0) {
            PanelHeader(title:workout.sport,context:"\(workout.date.fullDay) · \(workout.date.shortTime)",person:app.person)
            ScrollView {
                VStack(alignment:.leading,spacing:13) {
                    Label(workout.device,systemImage:"applewatch").font(.headline)
                    VStack(spacing:1) {
                        ForEach(workout.rows) { original in
                            if let row = app.index.byID[original.id],let result = row.reading {
                                Button { app.push(.detail(row.id,1)) } label: {
                                    HStack(spacing:9) {
                                        let style = MetricStyle(row.title)
                                        SymbolTile(name:style.icon,tint:style.color,size:36)
                                        Text(row.title.replacingOccurrences(of:"Workout ",with:"").capitalized).lineLimit(2)
                                        Spacer()
                                        Text(result.label(for:row.title)).font(.rounded(16,.bold)).monospacedDigit()
                                        Image(systemName:"chevron.right").font(.caption).foregroundStyle(.secondary)
                                    }.padding(.vertical,10)
                                }.clickable()
                            }
                        }
                    }.surface(13)
                    if let file = workout.rows.first?.sourceID,let source = app.index.byID[file] {
                        TextAction("Open original",symbol:"arrow.up.right") { app.push(.detail(source.id,1)) }
                    }
                }.padding(22)
            }
            PanelFooter(cancel:"Done") {}
        }.frame(width:500,height:min(sheetHeight,CGFloat(workout.rows.count)*59+252)).background(Palette.canvas)
    }
}
