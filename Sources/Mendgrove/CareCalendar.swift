import SwiftUI
import MendgroveCore

/// The family agenda may open a sheet for another person. Keep the selected
/// date and filters intact across that change of record owner.
struct CalendarViewState: Equatable {
    enum Scope { case person, family }
    var scope: Scope = .person
    var day: Date?
    var month = Date.now
    var category: Kind?
    var completed = false
    var limit = 30
}

struct CarePage: View {
    @Environment(Session.self) private var app
    private var view: CalendarViewState { app.calendarView }
    private var wholeFamily: Bool { view.scope == .family }
    private var calendar: Calendar { .current }
    private var records: [Record] {
        let family = app.state.family
        let rows: [Record]
        if wholeFamily {
            rows = view.completed ? family.completed : family.upcoming
        } else {
            let member = family[app.person.id]
            rows = view.completed ? member.completed : member.upcoming
        }
        guard let category = view.category else { return rows }
        return rows.filter { $0.kind == category }
    }
    private func planCount(_ id: UUID) -> Int {
        let member = app.state.family[id]
        let plans = view.completed ? member.completed : member.upcoming
        guard let category = view.category else { return plans.count }
        return plans.lazy.filter { $0.kind == category }.count
    }
    var body: some View {
        @Bindable var app = app
        let rows = records
        let focus = view.day.map { day in rows.filter { calendar.isDate($0.date,inSameDayAs:day) } } ?? rows
        PageFrame(spacing:18) {
            ScreenHeading("Care calendar",wholeFamily ? "Appointments and tasks across all active profiles." : "Appointments and tasks for \(app.person.name).") {
                addControl(.reminder)
                addControl(.appointment)
            }
            HStack(spacing:15) {
                if app.library.active.count > 1 {
                    Picker("View profiles",selection:$app.calendarView.scope) {
                        Text(app.person.firstName).tag(CalendarViewState.Scope.person)
                        Text("Family").tag(CalendarViewState.Scope.family)
                    }.pickerStyle(.segmented).labelsHidden().frame(width:190)
                        .help("Show only \(app.person.name) or everyone in your family")
                }
                Spacer()
                OptionMenu(view.category?.plural ?? "All items",icon:"line.3.horizontal.decrease") {
                    Button("All items") { app.calendarView.category = nil }
                    Button("Appointments") { app.calendarView.category = .appointment }
                    Button("Tasks") { app.calendarView.category = .reminder }
                }.frame(width:149)
                Picker("Status",selection:$app.calendarView.completed) {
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
                    GroupTitle(view.day?.fullDay ?? (view.completed ? "Completed" : "Agenda")) {
                        if view.day != nil { TextAction("All dates") { app.calendarView.day = nil } }
                        else { Text(focus.count.formatted()).smallLabel() }
                    }
                    if focus.isEmpty {
                        EmptyMessage("calendar",view.completed ? "No completed items" : "Nothing planned",view.emptyHint)
                    } else {
                        LazyVStack(spacing:0) {
                            ForEach(Array(focus.prefix(view.limit))) { row in
                                planningRow(row)
                                if row.id != focus.last?.id { Divider() }
                            }
                        }
                        if view.limit < focus.count { TextAction("Show more") { app.calendarView.limit += 30 } }
                    }
                }.surface(16).frame(minWidth:312,maxWidth:.infinity)
            }
            Label("Check-ins are in the app. Export an item to an .ics file to use it in another calendar.",systemImage:"calendar.badge.clock").smallLabel().wrapText()
        }
    }
    private func calendarCard(rows: [Record]) -> some View {
        let start = calendar.dateInterval(of:.month,for:view.month)?.start ?? view.month
        let offset = (calendar.component(.weekday,from:start)-calendar.firstWeekday+7)%7
        let days = calendar.range(of:.day,in:.month,for:view.month)?.count ?? 31
        let cells = 7*((days+offset+6)/7)
        let grouped = Dictionary(grouping:rows,by:{ calendar.startOfDay(for:$0.date) })
        return VStack(alignment:.leading,spacing:14) {
            HStack(spacing:9) {
                Text(view.month.formatted(.dateTime.month(.wide).year())).font(.rounded(17,.bold)).lineLimit(1)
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
                TextAction("Today") { app.calendarView.month = app.now; app.calendarView.day = app.now }
                Spacer()
                if let selected = view.day { Text(selected.formatted(.dateTime.weekday(.wide))).smallLabel() }
            }
        }.surface(16)
    }
    func dayButton(_ day: Date, entries: [Record]) -> some View {
        let on = view.day.map { calendar.isDate(day,inSameDayAs:$0) } ?? false
        let today = calendar.isDateInToday(day)
        return Button { app.calendarView.day = on ? nil : day } label: {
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
        app.calendarView.month = calendar.date(byAdding:.month,value:offset,to:view.month) ?? view.month
        app.calendarView.day = nil
    }
    @ViewBuilder private func addControl(_ kind: Kind) -> some View {
        if wholeFamily && app.library.active.count > 1 {
            Menu {
                PlanOwners(profiles:app.profileChoices) { app.addPlan(kind,for:$0) }
            } label: {
                Label(kind.label,systemImage:"plus")
                    .font(.system(size:13,weight:.semibold))
                    .foregroundStyle(Palette.mint)
            }.menuStyle(.borderlessButton).menuIndicator(.visible).fixedSize()
                .padding(.horizontal,14).frame(minHeight:35)
                .background(Palette.mint.opacity(0.09),in:Capsule())
                .controlHelp("Add \(kind.label.lowercased())","Choose who this \(kind.label.lowercased()) is for")
        } else {
            Button { app.addPlan(kind, for:app.person.id) } label: { Label(kind.label,systemImage:"plus") }
                .buttonStyle(ActionButtonStyle(filled:kind == .appointment))
                .help("Add a new \(kind.label.lowercased()) for \(app.person.name)")
        }
    }
}

struct PlanOwners:View {
    let profiles:[ProfileChoice]
    let select:(UUID) -> Void
    var body:some View {
        Section("Who is this for?") {
            ForEach(profiles) { person in
                Button(person.title) { select(person.id) }
            }
        }
    }
}

extension CalendarViewState {
    func newItemDate(now:Date, calendar:Calendar = .current) -> Date {
        let next = now.addingTimeInterval(3600)
        guard let day else { return next }
        if calendar.isDate(day,inSameDayAs:now) {
            // Keep a deliberate choice of today even in the last hour.
            return calendar.isDate(day,inSameDayAs:next) ? next : now
        }
        return calendar.date(bySettingHour:9,minute:0,second:0,of:day) ?? day
    }
    var emptyHint:String {
        if day != nil { return "Choose All dates to see the full agenda." }
        if category != nil { return "Choose All items to see both appointments and tasks." }
        return completed ? "Finished appointments and tasks will appear here." : "Add an appointment or task to see it here."
    }
}

extension Session {
    var isFamilyCalendar:Bool { selectedPage == .planner && calendarView.scope == .family }

    /// File and toolbar menus follow the same rules as the visible calendar.
    /// A stale single-person action can never silently assign a shared plan.
    func addFromMenu(_ kind:Kind) {
        guard !commandsDisabled else { return }
        if kind.isPlanned && selectedPage == .planner {
            guard !isFamilyCalendar else { return }
            addPlan(kind,for:person.id)
        } else { new(kind) }
    }

    func addPlan(_ kind:Kind, for owner:UUID, calendar:Calendar = .current) {
        guard kind.isPlanned, !commandsDisabled, library.person(owner)?.archived == false,
              owner == person.id || isFamilyCalendar else { return }
        let time = calendarView.newItemDate(now:now, calendar:calendar)
        if owner == person.id {
            new(kind,date:time)
        } else {
            let row = Record(kind,person:owner,date:time)
            choose(owner,page:.planner,panel:.edit(row))
        }
    }
}
