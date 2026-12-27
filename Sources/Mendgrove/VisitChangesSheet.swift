import SwiftUI
import MendgroveCore

struct VisitChangesSheet: View {
    @Environment(Session.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var personID: UUID
    @State private var revision: UUID
    @State private var now = Date.now
    @State private var selection: VisitChanges.Selection
    let add: (Set<UUID>) -> Void

    @State private var boundary: VisitChanges.Boundary?
    @State private var proposed: VisitChanges.Boundary?
    @State private var review: VisitChanges?
    @State private var loadedBoundary: VisitChanges.Boundary?
    @State private var visible: VisitChanges.Rows?
    @State private var query = ""
    @State private var kind: Kind?
    @State private var chosenOnly = false
    @State private var eventLimit = 4
    @State private var seriesLimit = 25
    @State private var error: String?
    @State private var limitReached = false

    init(personID: UUID, revision: UUID, existing: Set<UUID>, add: @escaping (Set<UUID>) -> Void) {
        _personID = State(initialValue:personID)
        _revision = State(initialValue:revision)
        _selection = State(initialValue:.init(existing:existing))
        self.add = add
    }

    private struct Request: Hashable, Sendable {
        let boundary: VisitChanges.Boundary?
        let kind: Kind?
        let query: String
        let staged: Set<UUID>?
    }
    private var request: Request {
        Request(boundary:boundary,kind:kind,query:query,staged:chosenOnly ? selection.additions : nil)
    }
    private var current: Bool { app.person.id == personID && app.index.id == revision }

    var body: some View {
        VStack(spacing:0) {
            if !current {
                message("The profile or library changed.", "Close and reopen the review to see current records.")
            } else if let error {
                message("Couldn’t review this period", error)
            } else if let review {
                header(review)
                Divider()
                if let visible, loadedBoundary == boundary {
                    results(visible, review:review)
                } else { spinner }
            } else { spinner }
            Divider()
            footer
        }.foregroundStyle(Palette.ink).background(Palette.panel)
            .task(id:request) { await refresh(request) }
            .alert("Change the start date?",isPresented:Binding(get:{ proposed != nil },set:{ if !$0 { proposed = nil } }),presenting:proposed) { next in
                Button("Change date",role:.destructive) { apply(next) }
                Button("Cancel",role:.cancel) {}
            } message: { _ in
                Text("This clears the new choices in this review. Your existing visit summary stays the same.")
            }
            .alert("Visit summaries can include up to 800 records.",isPresented:$limitReached) {
                Button("OK",role:.cancel) {}
            } message: {
                Text("Make room for the full selection. A comparison can add two records. You can also choose individual readings from Visit prep.")
            }
    }

    private func refresh(_ request: Request) async {
        guard current else { return }
        let cached = loadedBoundary == request.boundary ? review : nil
        let index = app.index, person = personID, time = now
        do {
            if !request.query.isEmpty { try await Task.sleep(for:.milliseconds(125)) }
            let job = Task.detached(priority:.userInitiated) {
                let report = try cached ?? VisitChanges(index:index,personID:person,boundary:request.boundary,now:time)
                let rows = try report.filtered(kind:request.kind,query:request.query,staged:request.staged)
                return (report,rows)
            }
            let result = try await withTaskCancellationHandler(operation:{ try await job.value },onCancel:{ job.cancel() })
            try Task.checkCancellation()
            guard current, request == self.request else { return }
            loadedBoundary = request.boundary
            review = result.0
            visible = result.1
            eventLimit = result.1.comparisons.isEmpty ? 30 : 4
            seriesLimit = 25
        } catch is CancellationError {
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }

    private func change(_ next: VisitChanges.Boundary) {
        if selection.additions.isEmpty { apply(next) }
        else { proposed = next }
    }
    private func apply(_ next: VisitChanges.Boundary) {
        selection.clear()
        clearFilters()
        boundary = next
    }
    private func clearFilters() { query = ""; kind = nil; chosenOnly = false }
    private func time(_ date: Date) -> String {
        Calendar.current.component(.second,from:date) == 0 ? date.shortTime : date.formatted(date:.omitted,time:.standard)
    }

    private func header(_ review: VisitChanges) -> some View {
        VStack(alignment:.leading,spacing:13) {
            HStack(spacing:11) {
                Avatar(person:app.person,size:39)
                VStack(alignment:.leading,spacing:3) {
                    Text("Since last visit").font(.rounded(21,.bold)).accessibilityAddTraits(.isHeader)
                    Text(app.person.name).font(.system(size:13,weight:.medium)).foregroundStyle(Palette.text).lineLimit(1)
                }
                Spacer(minLength:6)
                if !review.visits.isEmpty {
                    Menu {
                        Button("Custom date…") { change(.day(review.start)) }
                        Divider()
                        ForEach(review.visits) { visit in
                            Button {
                                if review.anchor?.id != visit.id { change(.visit(visit.id)) }
                            } label: {
                                let type = visit.kind == .appointment ? "Completed appointment" : "Visit"
                                let label = "\(visit.date.fullDay), \(time(visit.date)) · \(visit.title) (\(type))"
                                if review.anchor?.id == visit.id { Label(label,systemImage:"checkmark") }
                                else { Text(label) }
                            }
                        }
                    } label: {
                        Label(review.anchor?.title ?? "Custom date",systemImage:"calendar").lineLimit(1)
                    }.frame(maxWidth:270,alignment:.trailing)
                        .accessibilityLabel("Choose a past visit or a custom date")
                        .accessibilityValue(review.anchor?.title ?? "Custom date")
                }
                if review.anchor == nil {
                    if review.visits.isEmpty { Text("Start date").smallLabel() }
                    DatePicker("Start date",selection:Binding(get:{ review.start },set:{ day in
                        let start = Calendar.current.startOfDay(for:day)
                        if start != review.start { change(.day(start)) }
                    }),in:...now,displayedComponents:.date).labelsHidden().fixedSize()
                }
            }
            HStack(spacing:10) {
                HStack(spacing:6) {
                    Image(systemName:"calendar.badge.clock").accessibilityHidden(true)
                    if review.anchor != nil {
                        Text("After \(review.start.fullDay) at \(time(review.start)) through \(review.today.fullDay)")
                    } else {
                        Text("From \(review.start.fullDay) through \(review.today.fullDay), inclusive")
                    }
                }.font(.system(size:12.5,weight:.medium)).foregroundStyle(Palette.text).wrapText()
                Spacer(minLength:2)
                if !review.rows.events.isEmpty, let count = review.counts[.measurement] {
                    let title = count == 1 ? "See 1 measurement" : "See \(count.formatted()) measurements"
                    TextAction(kind == .measurement ? "See all records" : title,symbol:"chevron.right") {
                        let showAll = kind == .measurement
                        clearFilters()
                        if !showAll { kind = .measurement }
                    }.fixedSize()
                }
            }
            HStack(spacing:13) {
                SearchBox(label:"Find a title or source",query:$query)
                Menu(kind?.plural ?? "All types") {
                    Button("All types") { kind = nil }
                    Divider()
                    ForEach(Kind.allCases) { item in
                        if let count = review.counts[item] {
                            Button { kind = item } label: {
                                Label("\(item.plural) (\(count.formatted()))",systemImage:item.symbol)
                            }
                        }
                    }
                }.frame(width:148).accessibilityLabel("Filter by record type").accessibilityValue(kind?.plural ?? "All types")
                Toggle("Chosen only",isOn:$chosenOnly).toggleStyle(.checkbox).fixedSize()
                    .disabled(selection.additions.isEmpty && !chosenOnly)
                    .help("Review new choices before adding them to Visit prep.")
                    .onChange(of:chosenOnly) { _, enabled in
                        if enabled { query = ""; kind = nil }
                    }
            }
        }.padding(.horizontal,22).padding(.vertical,16)
    }

    private var footer: some View {
        HStack(spacing:14) {
            Button("Cancel") { dismiss() }.buttonStyle(ActionButtonStyle(filled:false)).keyboardShortcut(.cancelAction)
            Spacer(minLength:3)
            if current {
                let count = selection.additions.count
                if count != 0 {
                    TextAction("Clear choices") { selection.clear(); chosenOnly = false }
                }
                Text("\(selection.total) of 800").smallLabel().monospacedDigit()
                    .accessibilityLabel("\(selection.total) of 800 records including existing choices")
                Button(count == 0 ? "Add to summary" : count == 1 ? "Add 1 record" : "Add \(count) records") {
                    guard current, !selection.additions.isEmpty else { return }
                    add(selection.additions)
                    dismiss()
                }.buttonStyle(ActionButtonStyle()).disabled(count == 0 || error != nil || loadedBoundary != boundary)
            }
        }.padding(.horizontal,22).padding(.vertical,13)
    }

    private var spinner: some View {
        ProgressView("Reviewing records…").frame(maxWidth:.infinity,maxHeight:.infinity)
    }
    private func message(_ title:String,_ text:String) -> some View {
        EmptyMessage("calendar",title,text).frame(maxWidth:.infinity,maxHeight:.infinity)
    }
}

private extension VisitChangesSheet {
    func results(_ rows: VisitChanges.Rows, review: VisitChanges) -> some View {
        GeometryReader { geometry in
            let compact = geometry.size.width < 705
            ScrollView {
                LazyVStack(alignment:.leading,spacing:5) {
                    if rows.isEmpty {
                        if review.rows.isEmpty {
                            EmptyMessage("calendar","No records in this period","Choose an earlier start date to see more of \(app.person.firstName)’s history. Open appointments and tasks are excluded.")
                        } else {
                            EmptyMessage("magnifyingglass","No matches","Try a different title, source or type.") {
                                TextAction("Clear filters") { clearFilters() }
                            }
                        }
                    }
                    if !rows.events.isEmpty {
                        heading("Events",count:rows.events.count)
                        ForEach(rows.events.prefix(eventLimit)) { row in
                            choice([row.id]) { event(row) }
                        }
                        if rows.events.count > eventLimit {
                            TextAction("Show more events (\((rows.events.count - eventLimit).formatted()) remaining)") {
                                eventLimit += 40
                            }.padding(7)
                        }
                    }
                    if !rows.comparisons.isEmpty {
                        heading("Measurements",count:rows.comparisons.count)
                            .padding(.top,rows.events.isEmpty ? 0 : 9)
                        Text("Choose a row to add the last reading before this period and the latest one in it. Pairs match by name, source and unit.")
                            .smallLabel().wrapText().padding(.bottom,6)
                        ForEach(rows.comparisons.prefix(seriesLimit)) { pair in
                            choice(pair.ids) { comparison(pair,compact:compact) }
                        }
                        if rows.comparisons.count > seriesLimit {
                            TextAction("Show more measurements (\((rows.comparisons.count - seriesLimit).formatted()) remaining)") {
                                seriesLimit += 40
                            }.padding(7)
                        }
                    }
                }.padding(.horizontal,21).padding(.vertical,16)
            }.background(Palette.canvas).id(ScrollIdentity(boundary:boundary,kind:kind,query:query,chosen:chosenOnly))
        }
    }
    struct ScrollIdentity: Hashable {
        let boundary: VisitChanges.Boundary?
        let kind: Kind?
        let query: String
        let chosen: Bool
    }
    func heading(_ title: String, count: Int) -> some View {
        HStack(spacing:8) {
            Text(title).font(.rounded(16,.bold))
            Text(count.formatted()).font(.rounded(12,.semibold)).foregroundStyle(Palette.text)
                .padding(.horizontal,7).padding(.vertical,3).background(Color.primary.opacity(0.06),in:Capsule())
        }.accessibilityElement(children:.combine).accessibilityAddTraits(.isHeader).padding(.bottom,3)
    }

    func choice<Content: View>(_ ids: [UUID], @ViewBuilder content: () -> Content) -> some View {
        let included = selection.included(ids)
        let chosen = selection.staged(ids)
        let count = ids.filter { !selection.existing.contains($0) }.count
        let action = included ? "In summary" : chosen ? "Chosen" : count == 2 ? "Choose pair" : "Choose"
        return Button {
            if !selection.toggle(ids) { limitReached = true }
            if selection.additions.isEmpty { chosenOnly = false }
        } label: {
            HStack(spacing:12) {
                content()
                HStack(spacing:6) {
                    Text(action).font(.system(size:12,weight:.medium)).lineLimit(1)
                    Image(systemName:included ? "checkmark" : chosen ? "checkmark.circle.fill" : "circle")
                        .font(.system(size:16,weight:.medium)).accessibilityHidden(true)
                }.fixedSize().frame(width:104,alignment:.trailing).foregroundStyle(included ? Palette.text : Palette.mint)
            }.padding(.horizontal,13).padding(.vertical,11)
                .background(chosen ? Palette.mint.opacity(0.07) : Palette.panel,in:RoundedRectangle(cornerRadius:11))
                .overlay(RoundedRectangle(cornerRadius:11).strokeBorder(chosen ? Palette.mint : Palette.line,lineWidth:chosen ? 1.5 : 0.7))
                .accessibilityElement(children:.combine)
        }.clickable().disabled(included).accessibilityAddTraits(chosen || included ? .isSelected : [])
            .accessibilityHint(included ? "Already selected in Visit prep." : chosen ? "Remove this choice." : count == 2 ? "Choose both dated readings." : "Choose one record.")
    }

    func event(_ row: Record) -> some View {
        HStack(spacing:10) {
            SymbolTile(name:row.kind.symbol,tint:row.kind.tint,size:32).accessibilityHidden(true)
            VStack(alignment:.leading,spacing:3) {
                Text(row.title).font(.system(size:13.5,weight:.semibold)).lineLimit(2).help(row.title)
                let details = [row.kind.label,row.statusText,row.source].compactMap { $0?.trim }.filter { !$0.isEmpty }
                Text(details.joined(separator:" · ")).smallLabel().lineLimit(1)
            }.frame(maxWidth:.infinity,alignment:.leading)
            VStack(alignment:.trailing,spacing:2) {
                Text(row.date.fullDay)
                if row.displaysTime { Text(time(row.date)) }
            }.smallLabel().fixedSize()
        }
    }

    func comparison(_ pair: VisitChanges.Comparison, compact: Bool) -> some View {
        let style = MetricStyle(pair.recent.title)
        let sameDay = pair.before.map { Calendar.current.isDate($0.date,inSameDayAs:pair.recent.date) } ?? false
        let partial = !selection.included(pair.ids)
        let layout = compact ? AnyLayout(VStackLayout(alignment:.leading,spacing:9)) : AnyLayout(HStackLayout(spacing:14))
        return layout {
            HStack(spacing:10) {
                SymbolTile(name:style.icon,tint:style.color,size:32).accessibilityHidden(true)
                VStack(alignment:.leading,spacing:3) {
                    Text(pair.recent.title).font(.system(size:13.5,weight:.semibold)).lineLimit(2).help(pair.recent.title)
                    let source = pair.recent.source?.trim.or("Manual") ?? "Manual"
                    let count = pair.count == 1 ? "1 reading" : "\(pair.count.formatted()) readings"
                    Text("\(source) · \(count) in period").smallLabel().lineLimit(2).help(source)
                }
            }.frame(maxWidth:.infinity,alignment:.leading)
            HStack(spacing:10) {
                if let before = pair.before {
                    value(before,before:true,showTime:sameDay,partial:partial)
                    Image(systemName:"arrow.right").font(.caption.bold()).foregroundStyle(Palette.text).accessibilityHidden(true)
                } else {
                    Text("No earlier reading").smallLabel().frame(maxWidth:.infinity,alignment:.leading)
                    Image(systemName:"arrow.right").font(.caption.bold()).hidden()
                }
                value(pair.recent,before:false,showTime:sameDay,partial:partial)
            }.frame(width:compact ? nil : 344)
        }
    }

    func value(_ record: Record, before: Bool, showTime: Bool, partial: Bool) -> some View {
        VStack(alignment:.leading,spacing:3) {
            Text(record.reading?.label(for:record.title) ?? "—").font(.rounded(15,.semibold)).monospacedDigit().wrapText()
                .accessibilityLabel((before ? "Before, " : "Latest, ") + (record.reading?.label(for:record.title) ?? ""))
            Text(record.date.fullDay).smallLabel()
            if showTime { Text(time(record.date)).smallLabel() }
            if partial && selection.existing.contains(record.id) { Text("In summary").smallLabel() }
        }.frame(maxWidth:.infinity,alignment:.leading)
            .help("\(record.title) · \(record.date.fullDay) at \(time(record.date))")
    }
}
