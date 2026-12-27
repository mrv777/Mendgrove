import SwiftUI
import MendgroveCore
import Charts

/// The index holds all open plans in date order, including elapsed appointments.
/// Derive the small dashboard and the next summary refresh in a single pass.
struct OverviewAgenda {
    private(set) var next = [Record]()
    private(set) var weekCount = 0
    private(set) var overdue = 0
    private(set) var firstTimed: UUID?

    init(_ plans: [Record], now: Date, calendar: Calendar = .current) {
        let week = calendar.date(byAdding:.day,value:7,to:now) ?? now
        for row in plans {
            guard row.isUpcoming(at:now,calendar:calendar) else {
                if row.kind == .reminder && row.isOpen { overdue += 1 }
                continue
            }
            if firstTimed == nil && !row.dateOnly { firstTimed = row.id }
            if next.count < 3 { next.append(row) }
            if row.date <= week { weekCount += 1 }
            else if next.count == 3 && firstTimed != nil { break }
        }
    }
}

struct Overview: View {
    @Environment(Session.self) var app
    var person: Person { app.person }
    var greeting: String {
        if person.relationship.keyForm != "me" { return "\(person.firstName)’s overview" }
        let hour = Calendar.current.component(.hour, from: app.now)
        let line = hour < 12 ? "Good morning" : hour < 18 ? "Good afternoon" : "Good evening"
        return "\(line), \(person.firstName)"
    }
    private struct Focus: Hashable {
        let person:UUID
        let index:UUID
        let day:Date
        let firstTimed:UUID?
    }
    private struct Snapshot: Sendable {
        let key:Focus
        let digest: OverviewDigest
        let brief: OverviewSummary
    }
    @State private var snapshot:Snapshot?
    private var digest:OverviewDigest? { snapshot?.digest.indexID == app.index.id ? snapshot?.digest : nil }
    var measurements: [Series] { digest?.readings ?? Array(app.index.series.prefix(3).filter { $0.rows.count > 1 || $0.latest.lab == nil }) }
    private var study:Record? { digest?.studies.first }
    var recent: [Record] { app.index.recent }
    var body: some View {
        let agenda = OverviewAgenda(app.index.upcoming,now:app.now)
        let focus = Focus(person:person.id,index:app.index.id,day:Calendar.current.startOfDay(for:app.now),firstTimed:agenda.firstTimed)
        PageFrame(spacing: 23) {
            VStack(alignment:.leading,spacing:14) {
                hero(agenda)
                if let snapshot, snapshot.key == focus, !snapshot.brief.sources.isEmpty,
                   snapshot.brief.isValid(for:app.index,person:app.person.id) {
                    OverviewSummaryCard(input:snapshot.brief).id(focus)
                }
            }
            if app.index.records.isEmpty { gettingStarted }
            else {
                if let digest, let day = digest.day {
                    DayOverview(day:day,reports:digest.recentLabs)
                } else if let digest,digest.showLabsFirst { OverviewLabs(reports:digest.recentLabs) }
                if digest?.day == nil && !measurements.isEmpty {
                    VStack(spacing: 13) {
                        GroupTitle("Health highlights") {
                            TextAction("All measurements", symbol: "chevron.right") { app.navigate(.trends) }
                        }
                        HStack(alignment: .top, spacing: 15) {
                            ForEach(measurements) { series in HighlightCard(series: series) }
                            if measurements.count == 1 {
                                VStack(alignment: .leading, spacing: 9) {
                                    Label("Track a new measurement", systemImage: "chart.xyaxis.line").font(.headline)
                                    Text("Add a lab value or a home reading to see how it changes over time.").foregroundStyle(Palette.text).wrapText()
                                    TextAction("Add measurement", symbol: "plus") { app.new(.measurement) }
                                }.frame(height: 107, alignment: .center).surface(18)
                            }
                        }
                    }
                }
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 18) {
                        records.frame(minWidth: 345, maxWidth: .infinity)
                        secondary(agenda).frame(minWidth: 285, idealWidth: 339, maxWidth: 398)
                    }
                    VStack(alignment: .leading, spacing: 18) { secondary(agenda); records }
                }
                if app.index.medications.contains(where: \.isOpen) {
                    VStack(spacing: 10) {
                        GroupTitle("Today’s medications") {
                            TextAction("Medications", symbol: "chevron.right") { app.navigate(.medications) }
                        }
                        DoseList(day: app.now, limit: 4)
                    }.surface()
                }
                if let digest,digest.day == nil,!digest.showLabsFirst,!digest.recentLabs.isEmpty { OverviewLabs(reports:digest.recentLabs) }
                if !app.index.documents.isEmpty {
                    DocumentStrip()
                }
            }
        }.task(id:focus) {
            let index = app.index, key = focus, now = app.now
            let worker = Task.detached(priority:.userInitiated) {
                let digest = OverviewDigest(index:index,pins:index.pins)
                try Task.checkCancellation()
                let brief = OverviewSummary(index:index,digest:digest,owner:key.person,now:now)
                return Snapshot(key:key,digest:digest,brief:brief)
            }
            let value = await withTaskCancellationHandler(operation:{ try? await worker.value },onCancel:{ worker.cancel() })
            if !Task.isCancelled && app.index.id == key.index { snapshot = value }
        }
    }

    @ViewBuilder private func secondary(_ agenda: OverviewAgenda) -> some View {
        if agenda.next.isEmpty, agenda.overdue == 0, let study { StudyHighlight(record:study) }
        else { calendar(agenda) }
    }

    private func hero(_ agenda: OverviewAgenda) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 7) {
                Text(app.now.formatted(.dateTime.weekday(.wide).month(.wide).day())).font(.system(size: 14, weight: .medium)).foregroundStyle(Palette.text)
                Text(greeting).font(.rounded(33, .bold)).foregroundStyle(Palette.ink)
                    .lineLimit(1).minimumScaleFactor(0.68).accessibilityAddTraits(.isHeader)
                let showRecords = agenda.next.isEmpty && agenda.overdue == 0 && !app.index.documents.isEmpty
                Button { app.navigate(showRecords ? .documents : .planner) } label: {
                    HStack(spacing: 6) {
                        Image(systemName: showRecords ? "doc.on.doc" : "calendar").font(.system(size: 14, weight: .semibold))
                        Text(showRecords ? "\(app.index.documents.count) \(app.index.documents.count == 1 ? "document" : "documents") on file" : planText(agenda))
                        Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold))
                    }.font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.pair(0x10685e,0x8de6d4))
                }.buttonStyle(.plain).padding(.top, 8)
            }.frame(maxWidth: 425, alignment: .leading)
            Spacer(minLength: 15)
            if !app.index.records.isEmpty {
                VStack {
                    Spacer()
                    Button { app.ask() } label: {
                        Label("Ask Mendgrove",systemImage:"sparkles")
                            .font(.system(size:13,weight:.semibold))
                            .padding(.horizontal,14).padding(.vertical,9)
                            .foregroundStyle(Palette.ink).background(.regularMaterial,in:Capsule())
                            .overlay(Capsule().strokeBorder(.white.opacity(0.28)))
                    }.buttonStyle(.plain).help("Ask about this profile (⌘J)")
                }.padding(.bottom,19)
            }
        }.padding(.horizontal, 28).frame(height: 156)
            .background { Lake() }
            .clipShape(RoundedRectangle(cornerRadius: 21, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 21, style: .continuous).strokeBorder(.primary.opacity(0.04)))
    }
    private func planText(_ agenda: OverviewAgenda) -> String {
        let pending = agenda.weekCount
        if let first = agenda.next.first {
            if pending == 1 || pending == 0 {
                return (first.kind == .reminder ? "Task due" : "Appointment") + " · " + first.date.compactDate
            }
        }
        if pending == 0 { return "Open care calendar" }
        return pending == 1 ? "1 item in the next 7 days" : "\(pending) items in the next 7 days"
    }
    var records: some View {
        VStack(alignment: .leading, spacing: 8) {
            GroupTitle("Recent records") { TextAction("Timeline", symbol: "chevron.right") { app.navigate(.timeline) } }
            if recent.isEmpty {
                EmptyMessage("doc.badge.plus", "No records yet", "Add a visit, a note or a document to start a timeline."){
                    TextAction("Add a note") { app.new(.note) }
                }
            } else {
                VStack(spacing: 0) {
                    ForEach(recent) { row in
                        RecordCell(row: row)
                        if row.id != recent.last?.id { Divider().padding(.leading, 51) }
                    }
                }.padding(.horizontal, -4)
            }
        }.surface(19)
    }
    private func calendar(_ agenda: OverviewAgenda) -> some View {
        let next = agenda.next
        return VStack(alignment: .leading, spacing: 12) {
            GroupTitle("Up next") { TextAction("Calendar", symbol: "chevron.right") { app.navigate(.planner) } }
            if agenda.overdue > 0 {
                TextAction(agenda.overdue == 1 ? "1 past-due task" : "\(agenda.overdue) past-due tasks",symbol:"clock") {
                    app.navigate(.planner)
                }
            }
            if next.isEmpty {
                EmptyMessage("calendar", "Nothing upcoming", "Keep the next appointment or task here.")
            } else {
                VStack(spacing: 0) {
                    ForEach(next) { row in
                        CalendarRow(row: row)
                        if row.id != next.last?.id { Divider().padding(.leading, 58) }
                    }
                }.padding(.horizontal, -4)
            }
            Button { app.new(.appointment) } label: {
                Label("Add appointment", systemImage: "plus").frame(maxWidth: .infinity)
            }.buttonStyle(ActionButtonStyle(filled: false))
        }.surface(19)
    }
    var gettingStarted: some View {
        VStack(alignment: .leading, spacing: 18) {
            GroupTitle("Start \(person.firstName)’s timeline") {
                TextAction("Edit profile", symbol: "chevron.right") { app.present(.person(person)) }
            }
            HStack(alignment: .top, spacing: 14) {
                if app.previewOnly {
                    starter("note.text","Add a note","Try a fictional note for this person.",Palette.indigo) { app.new(.note) }
                } else {
                    starter("doc.viewfinder","Import records","Choose PDFs, photos, lab reports or a watch export.",Palette.blue) { app.chooseFiles() }
                }
                starter("waveform.path.ecg", "Log a reading", "Enter a value, such as weight or heart rate.", Palette.coral) { app.new(.measurement) }
                starter("person.2.fill", "Add a person", "Give another family member their own timeline.", Palette.violet) { app.newPerson() }
            }
            VStack(alignment: .leading, spacing: 15) {
                GroupTitle("Quick add")
                HStack(spacing: 8) {
                    ForEach([Kind.allergy, .medication, .appointment, .immunization, app.previewOnly ? .visit : .note]) { kind in
                        Button { app.new(kind) } label: { Label(kind.label, systemImage: kind.symbol).lineLimit(1) }
                            .buttonStyle(ActionButtonStyle(filled: false, compact: true))
                    }
                }
            }.surface()
        }
    }
    func starter(_ icon: String, _ title: String, _ description: String, _ tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 12) {
                SymbolTile(name: icon, tint: tint, size: 44)
                HStack {
                    Text(title).font(.rounded(17, .semibold))
                    Spacer()
                    Image(systemName: "arrow.up.right").foregroundStyle(tint)
                }
                Text(description).foregroundStyle(Palette.text).wrapText().frame(minHeight: 52, alignment: .topLeading)
            }.surface(18)
        }.buttonStyle(.plain)
    }
}

struct RecordCell: View {
    @Environment(Session.self) private var app
    let row: Record
    var hideDate = false
    var showKind = false
    var body: some View {
        Button { app.show(row) } label: {
            HStack(spacing: 12) {
                let style = MetricStyle(row.title)
                SymbolTile(name: row.reading != nil ? style.icon : row.displaySymbol, tint: row.reading != nil ? style.color : row.displayTint)
                VStack(alignment: .leading, spacing: 4) {
                    Text(row.title).font(.system(size: 14, weight: .semibold)).foregroundStyle(Palette.ink).lineLimit(1)
                    Text(subtitle).foregroundStyle(Palette.text).font(.system(size: 12)).lineLimit(1)
                }
                Spacer(minLength: 4)
                if let status = row.reading?.status, status.flagged {
                    Image(systemName: "exclamationmark.circle").foregroundStyle(status.tint).help(status.rawValue).accessibilityLabel(status.rawValue)
                }
                if !hideDate {
                    Text(row.date.compactDate).font(.system(size: 12)).foregroundStyle(Palette.text).lineLimit(1).fixedSize()
                }
                Image(systemName: "chevron.right").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.tertiary)
            }.padding(.vertical, 11).padding(.horizontal, 5)
        }.clickable().contextMenu { RowContext(row: row) }
    }
    var subtitle: String {
        if showKind && row.kind.label != row.summary { return row.kind.label + "  ·  " + row.summary }
        return row.summary
    }
}

struct RowContext: View {
    @Environment(Session.self) var app
    let row: Record
    var body: some View {
        Button("Open") { app.show(row) }
        if let metric = row.metric { Button("Show trend") { app.navigate(.trends, metric: metric) } }
        if let id = row.sourceID, let file = app.index.byID[id] {
            Button("Open source") { app.show(file, page: row.sourcePage) }
        }
        Button("Edit…") { app.present(.edit(row)) }
        if app.library.active.count > 1 { Button("Move to another profile…") { app.present(.transfer(row.id)) } }
        Button("Ask About This Record") { app.ask(records:[row.id]) }
        Button("Use in Draft") { app.ask(records:[row.id],draft:true) }
        Divider()
        Button("Move to Recently deleted", role: .destructive) { app.trash(row) }
    }
}

struct CalendarRow: View {
    @Environment(Session.self) var app
    let row: Record
    var owner: Person? = nil
    var overdue: Bool { row.isOpen && !row.isUpcoming(at:app.now) }
    var body: some View {
        Button { app.show(row) } label: {
            HStack(spacing: 12) {
                VStack(spacing: 0) {
                    Text(row.date.formatted(.dateTime.month(.abbreviated)).uppercased()).font(.system(size: 10, weight: .bold))
                        .foregroundStyle(overdue ? Palette.orange : Palette.coral)
                    Text(row.date.formatted(.dateTime.day())).font(.rounded(21, .semibold)).foregroundStyle(Palette.ink)
                }.frame(width: 44, height: 46).background(Palette.recessed, in: RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 5) {
                    Text(row.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    let when = overdue ? (row.kind == .reminder ? "Past due" : "Past appointment") : (row.dateOnly ? "All day" : row.date.shortTime)
                    let detail = owner?.name ?? row.detail?.trim ?? ""
                    Text([row.kind.label,when,detail == row.kind.label ? "" : detail].filter { !$0.isEmpty }.joined(separator: "  ·  "))
                        .lineLimit(1).font(.system(size: 12)).foregroundStyle(overdue ? Palette.orange : Palette.text)
                }
                Spacer(minLength: 3)
                if let owner { Avatar(person: owner, size: 26) }
                else { Image(systemName: "chevron.right").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.tertiary) }
            }.padding(.vertical, 12).padding(.horizontal, 5)
        }.clickable().help("Open \(row.kind.label.lowercased()) · \(row.date.fullDay), \(row.dateOnly ? "All day" : row.date.shortTime)" + (owner.map { " · " + $0.name } ?? ""))
    }
}

struct HighlightCard: View {
    @Environment(Session.self) var app
    let series: Series
    @State private var hovering = false
    var style: MetricStyle { MetricStyle(series.title) }
    var body: some View {
        let row = series.latest
        Button { app.navigate(.trends, metric: series.id) } label: {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 6) {
                    Image(systemName: style.icon).foregroundStyle(style.color).font(.system(size: 14, weight: .semibold))
                    Text(series.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(.tertiary)
                }
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    if let duration = row.reading?.duration(for:row.title,compact:true) {
                        Text(duration).font(.rounded(26,.bold)).monospacedDigit().foregroundStyle(Palette.ink)
                    } else {
                        Text(row.reading?.number ?? "—").font(.rounded(29, .bold)).monospacedDigit().foregroundStyle(Palette.ink)
                        Text(series.id.unit).font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.text)
                    }
                    Spacer(minLength: 4)
                    Text(row.date.compactDate).font(.system(size: 11.5)).foregroundStyle(Palette.text)
                }.lineLimit(1).minimumScaleFactor(0.72)
                let rows = Array(series.rows.prefix(22).filter { $0.reading?.qualifier == "" }.reversed())
                let report = row.reading
                if report?.qualifier.isEmpty == true,rows.count > 1,let first = rows.first,first.date < row.date {
                    Sparkline(rows:rows,tint:style.color).frame(height:36)
                    let sameDay = Calendar.current.isDate(first.date,inSameDayAs:row.date)
                    HStack(spacing:4) {
                        Text("\(rows.count) readings")
                        Spacer(minLength:1)
                        Text(sameDay ? "Same day" : "Since " + first.date.formatted(.dateTime.month(.abbreviated).day()))
                    }.font(.system(size:11.5,weight:.medium)).foregroundStyle(Palette.text)
                        .lineLimit(1).minimumScaleFactor(0.8)
                } else {
                    VStack(alignment:.leading,spacing:5) {
                        if let report,report.status == .qualified {
                            Text("Limit or estimate").fontWeight(.semibold)
                            Text("Excluded from trends")
                        } else if let report, let range = report.rangeText {
                            Text(report.status.rawValue).foregroundStyle(report.status.tint).fontWeight(.semibold)
                            Text("Reported range \(range)")
                        } else {
                            Text("Add a reading from another date to see a trend.").wrapText()
                        }
                    }.frame(height:59,alignment:.leading).font(.system(size:12)).foregroundStyle(Palette.text)
                }
            }.surface(17).overlay(RoundedRectangle(cornerRadius: Palette.radius).stroke(style.color.opacity(hovering ? 0.42 : 0), lineWidth: 1))
        }.buttonStyle(.plain)
            .onHover { hovering = $0 }
            .help("Open \(series.title) · \(series.displaySource)")
            .contextMenu {
                Button("Log another reading") { app.new(.measurement, metric: row) }
                Button(app.index.pins.contains(series.id) ? "Unpin" : "Pin to overview") { app.pin(series.id) }
                Button("Open latest") { app.show(row) }
            }
    }
}

struct Sparkline: View {
    let rows: [Record]
    let tint: Color
    var body: some View {
        let values = rows.compactMap { $0.reading?.value }
        let low = values.min() ?? 0, high = values.max() ?? 1
        let pad = max((high-low) * 0.22, max(abs(high)*0.000001, 0.0000001))
        let floor = low-pad
        Chart {
            ForEach(rows) { point in
                if let reading = point.reading {
                    AreaMark(x: .value("Date", point.date), yStart: .value("Start", floor), yEnd: .value("Value", reading.value))
                        .interpolationMethod(.monotone)
                        .foregroundStyle(LinearGradient(colors: [tint.opacity(0.23),tint.opacity(0.006)], startPoint: .top, endPoint: .bottom))
                        .accessibilityHidden(true)
                    LineMark(x: .value("Date", point.date), y: .value("Value", reading.value))
                        .interpolationMethod(.monotone).lineStyle(StrokeStyle(lineWidth: 2.35, lineCap: .round))
                        .foregroundStyle(tint)
                }
            }
            if let end = rows.last, let reading = end.reading {
                PointMark(x: .value("Date", end.date), y: .value("Value", reading.value)).symbolSize(38).foregroundStyle(tint)
            }
        }.chartXAxis(.hidden).chartYAxis(.hidden).chartYScale(domain: floor...high+pad)
            .chartXScale(range: .plotDimension(startPadding: 1, endPadding: 4)).allowsHitTesting(false)
    }
}
