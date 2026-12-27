import SwiftUI
import MendgroveCore

struct CarePage: View {
    @Environment(Session.self) private var app
    @State private var wholeFamily = false
    @State private var selected: Date?
    @State private var month = Date.now
    @State private var category: Kind?
    @State private var completed = false
    @State private var count = 30
    private var calendar: Calendar { .current }
    private var records: [Record] {
        let family = app.state.family
        let rows: [Record]
        if wholeFamily {
            rows = completed ? family.completed : family.upcoming
        } else {
            let member = family[app.person.id]
            rows = completed ? member.completed : member.upcoming
        }
        guard let category else { return rows }
        return rows.filter { $0.kind == category }
    }
    private func planCount(_ id: UUID) -> Int {
        let member = app.state.family[id]
        let plans = completed ? member.completed : member.upcoming
        guard let category else { return plans.count }
        return plans.lazy.filter { $0.kind == category }.count
    }
    var body: some View {
        let rows = records
        let focus = selected.map { day in rows.filter { calendar.isDate($0.date,inSameDayAs:day) } } ?? rows
        PageFrame(spacing:18) {
            ScreenHeading("Care calendar",wholeFamily ? "Appointments and tasks across all active profiles." : "Appointments and tasks for \(app.person.name).") {
                Button { add(.reminder) } label: { Label("Task",systemImage:"plus") }.buttonStyle(ActionButtonStyle(filled:false))
                Button { add(.appointment) } label: { Label("Appointment",systemImage:"plus") }.buttonStyle(ActionButtonStyle())
            }
            HStack(spacing:15) {
                Picker("View profiles",selection:$wholeFamily) {
                    Text(app.person.firstName).tag(false)
                    Text("Family").tag(true)
                }.pickerStyle(.segmented).labelsHidden().frame(width:190)
                Spacer()
                OptionMenu(category?.plural ?? "All items",icon:"line.3.horizontal.decrease") {
                    Button("All items") { category = nil }
                    Button("Appointments") { category = .appointment }
                    Button("Tasks") { category = .reminder }
                }.frame(width:149)
                Picker("Status",selection:$completed) {
                    Text("Open").tag(false)
                    Text("Completed").tag(true)
                }.pickerStyle(.segmented).labelsHidden().frame(width:182)
            }
            HStack(alignment:.top,spacing:16) {
                VStack(alignment:.leading,spacing:15) {
                    calendarCard(rows:rows)
                    if wholeFamily {
                        VStack(alignment:.leading,spacing:11) {
                            GroupTitle("Profiles")
                            ForEach(app.library.active) { person in
                                Button { app.choose(person.id,page:.planner) } label: {
                                    HStack {
                                        Avatar(person:person,size:27)
                                        Text(person.name).font(.system(size:13,weight:.medium)).lineLimit(1)
                                        Spacer()
                                        Text(planCount(person.id).formatted()).smallLabel()
                                    }.padding(2)
                                }.clickable()
                            }
                        }.surface(16)
                    }
                }.frame(minWidth:276,idealWidth:360,maxWidth:393)
                VStack(alignment:.leading,spacing:10) {
                    GroupTitle(selected?.fullDay ?? (completed ? "Completed" : "Agenda")) {
                        if selected != nil { TextAction("All dates") { selected = nil } }
                        else { Text(focus.count.formatted()).smallLabel() }
                    }
                    if focus.isEmpty {
                        EmptyMessage("calendar",completed ? "No completed items" : "Nothing planned",selected == nil ? "Change a filter or choose a date." : "Choose another date to see its agenda.") {
                            if !completed { TextAction("Add appointment") { add(.appointment) } }
                        }
                    } else {
                        LazyVStack(spacing:0) {
                            ForEach(Array(focus.prefix(count))) { row in
                                planningRow(row)
                                if row.id != focus.last?.id { Divider() }
                            }
                        }
                        if count < focus.count { TextAction("Show more") { count += 30 } }
                    }
                }.surface(16).frame(minWidth:312,maxWidth:.infinity)
            }
            Label("Check-ins are in the app. Export an item to an .ics file to use it in another calendar.",systemImage:"calendar.badge.clock").smallLabel().wrapText()
        }
    }
    private func calendarCard(rows: [Record]) -> some View {
        let start = calendar.dateInterval(of:.month,for:month)?.start ?? month
        let offset = (calendar.component(.weekday,from:start)-calendar.firstWeekday+7)%7
        let days = calendar.range(of:.day,in:.month,for:month)?.count ?? 31
        let cells = 7*((days+offset+6)/7)
        let grouped = Dictionary(grouping:rows,by:{ calendar.startOfDay(for:$0.date) })
        return VStack(alignment:.leading,spacing:14) {
            HStack(spacing:9) {
                Text(month.formatted(.dateTime.month(.wide).year())).font(.rounded(17,.bold)).lineLimit(1)
                Spacer(minLength:2)
                Button { move(-1) } label: { Image(systemName:"chevron.left").padding(5) }.clickable().controlHelp("Previous month")
                Button { move(1) } label: { Image(systemName:"chevron.right").padding(5) }.clickable().controlHelp("Next month")
            }
            LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:3),count:7),spacing:5) {
                ForEach(0..<7,id:\.self) { i in
                    Text(calendar.veryShortStandaloneWeekdaySymbols[(calendar.firstWeekday-1+i)%7]).font(.system(size:11,weight:.medium)).foregroundStyle(Palette.text)
                }
                ForEach(0..<cells,id:\.self) { i in
                    if i >= offset,i < offset+days,let day = calendar.date(byAdding:.day,value:i-offset,to:start) {
                        dayButton(day,entries:grouped[calendar.startOfDay(for:day)] ?? [])
                    } else { Color.clear.frame(height:37) }
                }
            }
            HStack {
                TextAction("Today") { month = app.now;selected = app.now }
                Spacer()
                if let selected { Text(selected.formatted(.dateTime.weekday(.wide))).smallLabel() }
            }
        }.surface(16)
    }
    func dayButton(_ day: Date, entries: [Record]) -> some View {
        let on = selected.map { calendar.isDate(day,inSameDayAs:$0) } ?? false
        let today = calendar.isDateInToday(day)
        return Button { selected = on ? nil : day } label: {
            VStack(spacing:4) {
                Text(day.formatted(.dateTime.day())).font(.system(size:13,weight:today || on ? .bold : .medium))
                    .foregroundStyle(on ? .white : today ? Palette.mint : Palette.ink)
                HStack(spacing:2.5) {
                    ForEach(Array(entries.prefix(3))) { entry in
                        let tint = wholeFamily ? app.library.person(entry.personID)?.tint ?? Palette.mint : entry.kind.tint
                        Circle().fill(on ? Color.white : tint).frame(width:4.5,height:4.5)
                    }
                }.frame(height:5)
            }.frame(maxWidth:.infinity).frame(height:37)
                .background(on ? Palette.action : today ? Palette.mint.opacity(0.13) : Color.clear,in:RoundedRectangle(cornerRadius:10))
        }.clickable().help(day.fullDay + " · " + "\(entries.count) items").accessibilityLabel(day.fullDay + ", " + "\(entries.count) items")
    }
    func planningRow(_ row: Record) -> some View {
        let who = app.library.person(row.personID)
        let late = row.isOpen && !row.isUpcoming(at:app.now,calendar:calendar)
        let past = row.kind == .reminder ? "Past due" : "Past appointment"
        return HStack(spacing:10) {
            Button { app.complete(row) } label: {
                Image(systemName:row.isOpen ? "circle" : "checkmark.circle.fill").font(.system(size:19))
                    .foregroundStyle(row.isOpen ? Palette.text.opacity(0.64) : Palette.mint).padding(3)
            }.clickable().help(row.isOpen ? "Mark complete" : "Reopen").accessibilityLabel(row.isOpen ? "Complete \(row.title)" : "Reopen \(row.title)")
            Button { app.show(row) } label: {
                VStack(alignment:.leading,spacing:5) {
                    HStack(spacing:5) {
                        Image(systemName:row.kind.symbol).foregroundStyle(row.kind.tint)
                        Text(row.title).font(.system(size:14,weight:.semibold)).lineLimit(2)
                    }
                    Text([late ? past : nil,row.date.compactDate,row.dateOnly ? nil : row.date.shortTime].compactMap { $0 }.joined(separator:"  ·  "))
                        .font(.system(size:12,weight:.medium)).foregroundStyle(late ? Palette.orange:Palette.text).lineLimit(2)
                    if wholeFamily,let who { Text(who.name).font(.system(size:12,weight:.semibold)).foregroundStyle(who.tint) }
                    else if let detail = row.detail { Text(detail).smallLabel().lineLimit(1) }
                }.padding(.vertical,7).frame(maxWidth:.infinity,alignment:.leading)
            }.clickable()
            Menu {
                Button("View details") { app.show(row) }
                Button("Edit…") {
                    if row.personID != app.person.id { app.choose(row.personID,page:.planner,panel:.edit(row)) }
                    else { app.present(.edit(row)) }
                }
                Button("Export calendar file…") { CalendarExport.save(row,app:app) }
            } label: { Image(systemName:"ellipsis.circle").font(.system(size:16)) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .controlHelp("Actions for \(row.title)","View, edit or export this calendar entry")
        }.padding(.vertical,5)
    }
    func move(_ offset: Int) {
        month = calendar.date(byAdding:.month,value:offset,to:month) ?? month
        selected = nil
    }
    func add(_ kind: Kind) {
        let day = selected ?? app.now
        let time = selected != nil && !calendar.isDateInToday(day) ? Day.time(9*60,on:day) : app.now.addingTimeInterval(3600)
        app.new(kind,date:time)
    }
}
