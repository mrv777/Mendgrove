import SwiftUI
import MendgroveCore

private struct DueDose: Identifiable {
    let medication: Record
    let minute: Int
    var id: String { medication.id.uuidString + "-\(minute)" }
}

struct DoseList: View {
    @Environment(Session.self) var app
    var day: Date
    var limit = Int.max
    private var schedule: [DueDose] {
        let cal = Calendar.current
        let start = cal.startOfDay(for:day)
        var entries: [DueDose] = []
        for row in app.index.medications where row.isOpen && cal.startOfDay(for:row.date) <= start {
            for time in row.doseTimes ?? [] { entries.append(DueDose(medication:row,minute:time)) }
        }
        return entries.sorted { a,b in a.minute == b.minute ? a.medication.title < b.medication.title : a.minute < b.minute }
    }
    var body: some View {
        let entries = schedule
        VStack(spacing:0) {
            if entries.isEmpty {
                Text("No times scheduled for this day. Edit a medication to set a daily check-in.").foregroundStyle(Palette.text)
                    .wrapText().frame(maxWidth:.infinity,alignment:.leading).padding(.vertical,10)
            } else {
                ForEach(Array(entries.prefix(limit))) { entry in
                    doseRow(entry)
                    if entry.id != entries.prefix(limit).last?.id { Divider() }
                }
                if entries.count > limit {
                    TextAction("See all \(entries.count) check-ins",symbol:"chevron.right") { app.navigate(.medications) }
                        .padding(.top,9).frame(maxWidth:.infinity,alignment:.leading)
                }
            }
        }
    }
    private func doseRow(_ entry: DueDose) -> some View {
        let record = entry.medication
        let state = record.dose(on:day,minute:entry.minute)
        return HStack(spacing:14) {
            Text(Day.time(entry.minute,on:day).shortTime).font(.system(size:13,weight:.semibold)).monospacedDigit().frame(width:80,alignment:.leading)
            Button { app.show(record) } label: {
                HStack(spacing:12) {
                    SymbolTile(name:"pills.fill",tint:Palette.violet,size:35)
                    VStack(alignment:.leading,spacing:4) {
                        Text(record.title).font(.system(size:14,weight:.semibold)).lineLimit(1)
                        if let detail = record.detail { Text(detail).smallLabel().lineLimit(1) }
                    }
                }.padding(.vertical,3)
            }.clickable()
            Spacer(minLength:5)
            if let value = state {
                VStack(alignment:.trailing,spacing:3) {
                    Badge(value.status.rawValue,tint:value.status == .taken ? Palette.green:Palette.text,symbol:value.status == .taken ? "checkmark":"forward.end.fill")
                    Text(Calendar.current.isDate(value.timestamp,inSameDayAs:day) ? "Logged \(value.timestamp.shortTime)" : "Logged \(value.timestamp.compactDate)")
                        .font(.caption).foregroundStyle(Palette.text)
                }
                TextAction("Undo") { change(entry,nil) }.help("Undo entry logged \(value.timestamp.fullDay) at \(value.timestamp.shortTime)")
            } else if Calendar.current.startOfDay(for:day) > Calendar.current.startOfDay(for:app.now) {
                Badge("Scheduled",tint:Palette.text)
            } else {
                Button("Skip") { change(entry,.skipped) }.buttonStyle(ActionButtonStyle(filled:false,compact:true))
                Button("Mark taken") { change(entry,.taken) }
                    .buttonStyle(ActionButtonStyle(compact:true)).help("Log as taken on \(day.fullDay)")
            }
        }.padding(.vertical,9)
    }
    private func change(_ entry: DueDose,_ action: DoseState?) {
        guard var record = app.index.byID[entry.medication.id],record.isOpen else { return }
        record.setDose(on:day,minute:entry.minute,state:action)
        app.save(record,toast:action.map { "Logged as \($0.rawValue.lowercased())" } ?? "Log removed")
    }
}

struct MedicationPage: View {
    @Environment(Session.self) var app
    @State var day = Date.now
    @State var showInactive = false
    @State private var logLimit = 20
    private struct Taken: Identifiable {
        var row: Record
        var log: DoseLog
        var id: String { row.id.uuidString + log.id }
    }
    private var log: [Taken] {
        app.index.medications.flatMap { row in (row.doseLog ?? []).map { Taken(row:row,log:$0) } }
            .sorted { $0.log.timestamp > $1.log.timestamp }
    }
    var body: some View {
        PageFrame(spacing:19) {
            ScreenHeading("Medications","\(app.person.firstName)’s daily schedule and check-in history.") {
                Button { app.new(.medication) } label: { Label("Add medication",systemImage:"plus") }.buttonStyle(ActionButtonStyle())
            }
            if app.index.medications.isEmpty {
                EmptyMessage("pills.fill","Build a medication list","Record the name, dose, directions and optional check-in times from the prescription or label.") {
                    Button("Add medication") { app.new(.medication) }.buttonStyle(.borderedProminent)
                }.surface()
            } else {
                VStack(alignment:.leading,spacing:12) {
                    GroupTitle("Daily check-ins") {
                        HStack(spacing:9) {
                            if !Calendar.current.isDateInToday(day) { TextAction("Today") { day = app.now } }
                            Button { shift(-1) } label: { Image(systemName:"chevron.left").padding(5) }.clickable().controlHelp("Previous day")
                            Text(day.fullDay).font(.system(size:13,weight:.medium)).foregroundStyle(Palette.ink)
                            Button { shift(1) } label: { Image(systemName:"chevron.right").padding(5) }.clickable().controlHelp("Next day")
                        }
                    }
                    week
                    DoseList(day:day)
                    Text("Logs are for your records. Times are local to this Mac and check-ins appear only in Mendgrove.").smallLabel().wrapText()
                }.surface()
                VStack(alignment:.leading,spacing:11) {
                    GroupTitle("Medication list") {
                        Picker("Status",selection:$showInactive) {
                            Text("Active").tag(false)
                            Text("Inactive").tag(true)
                        }.pickerStyle(.segmented).labelsHidden().frame(width:180)
                    }
                    let rows = app.index.medications.filter { $0.isOpen != showInactive }
                    if rows.isEmpty { Text(showInactive ? "No inactive medications." : "No active medications.").foregroundStyle(Palette.text).padding(6) }
                    else {
                        ForEach(rows) { item in
                            HStack {
                                RecordCell(row:item,hideDate:true)
                                if !(item.doseTimes ?? []).isEmpty { Badge("\(item.doseTimes?.count ?? 0) daily",tint:Palette.violet,symbol:"clock") }
                                Button("Edit") { app.present(.edit(item)) }.buttonStyle(ActionButtonStyle(filled:false,compact:true))
                            }
                        }
                    }
                }.surface()
                let history = log
                if !history.isEmpty {
                    VStack(alignment:.leading,spacing:10) {
                        GroupTitle("Check-in history")
                        let recorded = history.filter { $0.log.status == .taken }.count
                        HStack {
                            Badge("\(recorded) taken",tint:Palette.green,symbol:"checkmark")
                            Badge("\(history.count-recorded) skipped",tint:Palette.text)
                            Spacer()
                            Text("Most recently logged first").smallLabel()
                        }
                        LazyVStack(spacing:0) {
                            ForEach(Array(history.prefix(logLimit))) { entry in
                                historyRow(entry)
                                Divider()
                            }
                        }
                        if history.count > logLimit { TextAction("Show more") { logLimit += 40 } }
                    }.surface()
                }
            }
        }
    }
    var week: some View {
        let calendar = Calendar.current
        let start = calendar.dateInterval(of:.weekOfYear,for:day)?.start ?? day
        return HStack(spacing:8) {
            ForEach(0..<7,id:\.self) { offset in
                if let date = calendar.date(byAdding:.day,value:offset,to:start) {
                    let selected = calendar.isDate(date,inSameDayAs:day)
                    Button { day = date } label: {
                        VStack(spacing:6) {
                            Text(date.formatted(.dateTime.weekday(.abbreviated))).font(.system(size:12,weight:.medium))
                            Text(date.formatted(.dateTime.day())).font(.rounded(20,.semibold))
                            let values = times(on:date)
                            HStack(spacing:4) {
                                ForEach(Array(values.prefix(5).enumerated()),id:\.offset) { _,value in
                                    Circle().fill(dot(value,selected:selected)).frame(width:6,height:6)
                                }
                            }.frame(height:6)
                        }.padding(.vertical,12).frame(maxWidth:.infinity).foregroundStyle(selected ? Color.white : Palette.ink)
                            .background(selected ? Palette.action : Palette.recessed,in:RoundedRectangle(cornerRadius:14))
                    }.buttonStyle(.plain).help(date.fullDay).accessibilityLabel(date.fullDay)
                        .accessibilityAddTraits(selected ? .isSelected:[])
                }
            }
        }
    }
    func times(on date: Date) -> [DoseState?] {
        app.index.medications.filter { $0.isOpen && Calendar.current.startOfDay(for:$0.date) <= date }.flatMap { row in
            (row.doseTimes ?? []).map { row.dose(on:date,minute:$0)?.status }
        }
    }
    func dot(_ value: DoseState?,selected: Bool) -> Color {
        switch value {
        case .taken: selected ? .white : Palette.green
        case .skipped: selected ? .orange : Palette.orange
        case nil: selected ? .white.opacity(0.35) : Palette.text.opacity(0.24)
        }
    }
    private func historyRow(_ entry: Taken) -> some View {
        let day = Day.date(entry.log.day) ?? entry.log.timestamp
        return HStack(spacing:12) {
            Text(day.fullDay).frame(width:115,alignment:.leading).smallLabel()
            Text(Day.time(entry.log.minute,on:day).shortTime).frame(width:80,alignment:.leading).smallLabel()
            Text(entry.row.title).fontWeight(.medium).lineLimit(1)
            Spacer()
            Text("Logged \(entry.log.timestamp.compactDate), \(entry.log.timestamp.shortTime)").font(.caption).foregroundStyle(Palette.text).lineLimit(2)
            Badge(entry.log.status.rawValue,tint:entry.log.status == .taken ? Palette.green : Palette.text)
            TextAction("Undo") {
                guard var row = app.index.byID[entry.row.id] else { return }
                row.setDose(on:day,minute:entry.log.minute,state:nil)
                app.save(row,toast:"Log removed")
            }
        }.padding(.vertical,9).help("Logged \(entry.log.timestamp.fullDay) at \(entry.log.timestamp.shortTime)")
    }
    func shift(_ n: Int) { day = Calendar.current.date(byAdding:.day,value:n,to:day) ?? day }
}
