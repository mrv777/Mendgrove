import SwiftUI
import MendgroveCore

struct RecordDetail: View {
    @Environment(Session.self) private var app
    let record: Record
    @State private var confirmTrash = false
    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(title: record.title,context: "\(app.person.name)   ·   \(record.kind.label)",person: app.person)
            ScrollView {
                VStack(alignment: .leading,spacing: 17) {
                    HStack {
                        SymbolTile(name:record.kind.symbol,tint:record.kind.tint,size:43)
                        VStack(alignment: .leading,spacing:4) {
                            Text(record.date.formatted(date:.long,time:record.displaysTime ? .shortened : .omitted)).font(.rounded(16,.semibold))
                            if let source = record.source, !source.isEmpty { Text(source).foregroundStyle(Palette.text).textSelection(.enabled) }
                        }
                        Spacer(minLength: 2)
                        if let status = record.statusText {
                            Badge(status,tint:record.isOpen ? Palette.green : Palette.text)
                        }
                    }
                    if let reading = record.reading {
                        VStack(alignment:.leading,spacing:12) {
                            HStack(alignment:.firstTextBaseline,spacing:7) {
                                if let duration = reading.duration(for:record.title) {
                                    Text(duration).font(.rounded(30,.bold)).monospacedDigit().textSelection(.enabled)
                                        .help(reading.formatted)
                                } else {
                                    Text(reading.number).font(.rounded(35,.bold)).monospacedDigit().textSelection(.enabled)
                                    Text(reading.unit).font(.title3).foregroundStyle(Palette.text)
                                }
                                Spacer()
                                if reading.status != .unknown { Badge(reading.status.rawValue,tint:reading.status.tint).help(reading.rangeHelp) }
                            }
                            if let range = reading.rangeText {
                                if let lo = reading.low, let hi = reading.high, lo < hi && reading.qualifier.isEmpty {
                                    ReferenceBar(value: reading.value, low: lo, high: hi)
                                }
                                Text("Reported range  \(range) \(reading.unit)").smallLabel()
                            }
                            if let key = record.metric {
                                HStack {
                                    TextAction("Show trend",symbol:"chart.xyaxis.line") { app.dismiss(); app.navigate(.trends, metric: key) }
                                    Spacer()
                                    TextAction("Log another",symbol:"plus") { app.new(.measurement, metric: record) }
                                }.padding(.top,4)
                            }
                        }.surface(17)
                    }
                    if let detail = record.detail, !detail.trim.isEmpty {
                        Text(detail).font(.system(size:15,weight:.medium)).textSelection(.enabled).wrapText()
                    }
                    if let term = HealthTerm.forReading(record) {
                        TermExplanation(term:term)
                    }
                    if let lab = record.lab {
                        VStack(alignment:.leading,spacing:9) {
                            HStack {
                                Label(lab.panel,systemImage:"testtube.2").font(.headline)
                                Spacer()
                                if lab.calculated { Badge("Calculated",tint:Palette.indigo) }
                            }
                            if let original = lab.printedName, original != record.title, !original.trim.isEmpty {
                                Text("Reported as \(original)").smallLabel().textSelection(.enabled).wrapText()
                            }
                            if let method = lab.method, !method.trim.isEmpty {
                                Text("Method  \(method)").smallLabel().textSelection(.enabled).wrapText()
                            }
                            if let reference = lab.referenceText, !reference.trim.isEmpty {
                                Text("Reference  \(reference)").smallLabel().textSelection(.enabled).wrapText()
                            }
                            TextAction("View lab report",symbol:"arrow.up.right") { app.dismiss(); app.navigate(.labs,lab:record.id) }
                        }.surface(14,radius:12)
                    }
                    if let times = record.doseTimes, !times.isEmpty {
                        Label("Daily at " + times.map { Day.time($0,on:.now).shortTime }.joined(separator:", "),systemImage:"clock").foregroundStyle(Palette.text)
                    }
                    if let repeatRule = record.recurrence, repeatRule != .never {
                        Label(repeatRule.rawValue,systemImage:"repeat").foregroundStyle(Palette.text)
                    }
                    if let notes = record.notes, !notes.trim.isEmpty {
                        Text(notes).font(.system(size:14)).lineSpacing(3).wrapText().textSelection(.enabled).surface(15,radius:12)
                    }
                    if let tags = record.tags, !tags.isEmpty {
                        Label(tags.joined(separator:"  ·  "),systemImage:"tag").smallLabel().wrapText()
                    }
                    if let docID = record.sourceID {
                        if let file = app.index.byID[docID] {
                            Button { app.push(.detail(docID,record.sourcePage ?? file.startingPage)) } label: {
                                HStack(spacing:11) {
                                    SymbolTile(name:"doc.text",tint:Palette.blue)
                                    VStack(alignment:.leading,spacing:3) {
                                        Text("Source" + (record.sourcePage.map { "  ·  \(file.document?.study == nil ? "Page":"Slice") \($0 + (file.document?.study?.firstInstance ?? 1) - 1)" } ?? "")).smallLabel()
                                        Text(file.title).font(.headline).lineLimit(2)
                                    }
                                    Spacer()
                                    Image(systemName:"arrow.up.right").foregroundStyle(Palette.mint)
                                }.surface(14,radius:12)
                            }.buttonStyle(.plain)
                        } else {
                            Label("The source is in Recently deleted.",systemImage:"trash").smallLabel()
                        }
                    }
                    if record.kind.isPlanned || record.kind.isOngoing {
                        HStack {
                            Button(actionLabel) { app.complete(record) }.buttonStyle(ActionButtonStyle(filled:false,compact:true))
                            if record.kind.isPlanned && record.isOpen {
                                Button("Export to calendar…") { CalendarExport.save(record,app:app) }.buttonStyle(ActionButtonStyle(filled:false,compact:true))
                            }
                        }
                    }
                }.padding(22)
            }
            PanelFooter(cancel:"Done") {
                Button(role:.destructive) { confirmTrash = true } label: { Image(systemName:"trash") }
                    .help("Move to Recently deleted").accessibilityLabel("Move to Recently deleted")
                if app.library.active.count > 1 {
                    Button { app.push(.transfer(record.id)) } label: { Image(systemName:"person.2.badge.gearshape") }
                        .help("Move to another profile").accessibilityLabel("Move to another profile")
                }
                Button { app.ask(records:[record.id]) } label: { Label("Ask",systemImage:"sparkles") }.help("Ask about this record")
                Button("Edit") { app.push(.edit(record)) }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }.frame(width:553,height: min(sheetHeight,record.reading != nil ? 559 : 487))
            .confirmationDialog("Move “\(record.title)” to Recently deleted?", isPresented:$confirmTrash,titleVisibility:.visible) {
                Button("Move to Recently deleted",role:.destructive) { app.trash(record) }
                Button("Cancel",role:.cancel) {}
            }
    }
    var actionLabel: String {
        if record.kind.isOngoing { return record.isOpen ? "Mark inactive" : "Mark active" }
        return record.isOpen ? "Mark complete" : "Reopen"
    }
}

struct ReferenceBar: View {
    var value: Double
    var low: Double
    var high: Double
    var body: some View {
        let span = high - low
        let bottom = min(low-span*0.40,value-span*0.11), top = max(high+span*0.40,value+span*0.11)
        let extent = top-bottom
        if extent.isFinite && extent > 0 {
            GeometryReader { geo in
                let w = geo.size.width
                let left = w * (low-bottom)/extent
                let right = w * (high-bottom)/extent
                let pos = w * (value-bottom)/extent
                ZStack(alignment:.leading) {
                    Capsule().fill(Palette.recessed).frame(height:9)
                    RoundedRectangle(cornerRadius: 3).fill(Palette.mint.opacity(0.44)).frame(width:max(right-left,1),height:9).offset(x:left)
                    Capsule().fill(Palette.ink).frame(width:4,height:21).offset(x:pos-2)
                }.frame(height:23)
            }.frame(height:23).accessibilityHidden(true)
        }
    }
}

/// Keep a result attached to the exact filter that produced it. A keystroke
/// changes the live filter before SwiftUI starts the next debounced task.
struct RecordFilter: Equatable, Sendable {
    let query: String
    let kind: Kind?
    let indexID: UUID
    var selected: Set<UUID>?
    var preferred: Set<UUID> = []
}

struct RecordMatches<Row: Identifiable> where Row.ID == UUID {
    let filter: RecordFilter
    let rows: [Row]

    func hit(_ id: UUID?, for current: RecordFilter) -> Row? {
        guard filter == current, let id else { return nil }
        return rows.first { $0.id == id }
    }

    func selectingAll(_ selection: Set<UUID>, for current: RecordFilter, maximum: Int) -> Set<UUID>? {
        guard filter == current, !rows.isEmpty, rows.count <= maximum else { return nil }
        let merged = selection.union(rows.map(\.id))
        return merged.count <= maximum ? merged : nil
    }
}

struct SearchPanel: View {
    @Environment(Session.self) private var app
    @State private var query = ""
    @State private var matches: RecordMatches<Match>?
    @State private var selection: UUID?
    @State private var kind: Kind?
    private var filter: RecordFilter { .init(query:query,kind:kind,indexID:app.index.id) }
    private var searching: Bool { matches?.filter != filter }
    private var rows: [Match] { matches?.filter.indexID == app.index.id ? matches?.rows ?? [] : [] }
    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(title:"Search records",context:app.person.name,person:app.person)
            HStack {
                SearchBox(label:"Names, tags, notes and document text",query:$query, autoFocus:true)
                    .onSubmit { go(selection) }
                KindFilter(kind:$kind).frame(width:166)
            }.padding(17)
            if rows.isEmpty {
                Spacer()
                if searching { ProgressView() }
                else { EmptyMessage("magnifyingglass",query.isEmpty ? "No records" : "No results", "Try another phrase or choose a different category.") }
                Spacer()
            } else {
                List(rows,selection:$selection) { match in
                    let row = match.record
                    HStack(spacing: 11) {
                        SymbolTile(name:row.displaySymbol,tint:row.displayTint,size:33)
                        VStack(alignment:.leading,spacing:4) {
                            HStack {
                                Text(row.title).font(.headline).lineLimit(1)
                                if let page = match.page { Badge("p. \(page)",tint:Palette.blue) }
                                Spacer()
                                Text(row.date.fullDay).font(.caption)
                            }
                            Text(match.excerpt).lineLimit(2).font(.system(size:12))
                        }
                    }.padding(.vertical,5).contentShape(Rectangle()).tag(match.id)
                }.listStyle(.inset).scrollContentBackground(.hidden)
                    .contextMenu(forSelectionType: UUID.self) { _ in } primaryAction: { ids in
                        go(ids.first)
                    }
                    .disabled(searching).opacity(searching ? 0.5 : 1)
            }
            PanelFooter {
                if searching { ProgressView().controlSize(.small) }
                else { Text(rows.count == 100 ? "First 100 matches" : "\(rows.count) results").smallLabel() }
                Button {
                    app.ask(query,submit:!query.trim.isEmpty)
                } label: { Label("Ask Mendgrove",systemImage:"sparkles") }
                .help("Ask using all records for this profile").disabled(query.count > 600)
                Button("Open") { go(selection) }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .disabled(searching || selection == nil)
            }
        }.frame(width:650,height:min(sheetHeight,555))
            .task(id:filter) { [filter] in
                let index = app.index
                guard index.id == filter.indexID else { return }
                do {
                    if !filter.query.isEmpty { try await Task.sleep(for:.milliseconds(115)) }
                    let task = Task.detached(priority:.userInitiated) { index.search(filter.query,kind:filter.kind) }
                    let result = await withTaskCancellationHandler(operation:{ await task.value },onCancel:{ task.cancel() })
                    try Task.checkCancellation()
                    guard self.filter == filter else { return }
                    matches = RecordMatches(filter:filter,rows:result)
                    selection = result.first?.id
                } catch {}
            }
    }
    private func go(_ id: UUID?) {
        if let hit = matches?.hit(id,for:filter) { app.show(hit.record,page:hit.page) }
    }
}

struct KindFilter: View {
    @Binding var kind: Kind?
    var body: some View {
        OptionMenu(kind?.plural ?? "All categories",icon:"line.3.horizontal.decrease") {
            Button("All categories") { kind = nil }
            Divider()
            ForEach(Kind.allCases) { type in
                Button { kind = type } label: { Label(type.plural,systemImage:type.symbol) }
            }
        }
    }
}

struct TimelinePage: View {
    @Environment(Session.self) var app
    @State private var query = ""
    @State private var kind: Kind?
    @State private var period = 0
    @State private var matches: [Record] = []
    @State private var plans: [Record] = []
    @State private var expanded = false
    @State private var limit = 120
    @State private var appliedKey: String?
    private var loading: Bool { appliedKey != key }
    @State private var newest = true
    @State private var includeValues = true
    @State private var groupRelated = true
    @State private var groups = [UUID:ActivityFeed.Group]()
    @State private var rawCount = 0
    var body: some View {
        PageFrame(spacing:17) {
            ScreenHeading("Timeline", "All of \(app.person.firstName)’s records in date order.") {
                Button { app.new(.note) } label: { Label("Add note",systemImage:"plus") }.buttonStyle(ActionButtonStyle())
            }
            HStack(spacing:11) {
                SearchBox(label:"Search timeline",query:$query)
                KindFilter(kind:$kind).frame(width:178)
                OptionMenu(period == 0 ? "All dates" : "Last \(period) days",icon:"calendar") {
                    ForEach([0,30,90,365],id:\.self) { days in Button(days == 0 ? "All dates" : "Last \(days) days") { period = days } }
                }.frame(width:142)
            }
            HStack {
                let total = rawCount + plans.count
                Text(loading ? "Searching…" : "\(total.formatted()) \(total == 1 ? "record" : "records")").smallLabel()
                if !matches.isEmpty {
                    Button { newest.toggle() } label: {
                        Label(newest ? "Newest first":"Oldest first",systemImage:newest ? "arrow.down":"arrow.up")
                            .font(.system(size:12,weight:.medium)).foregroundStyle(Palette.mint).padding(.horizontal,7).padding(.vertical,5)
                    }.clickable().help("Reverse history order")
                }
                Spacer()
                if kind == nil {
                    if query.trim.isEmpty {
                        Toggle("Group related",isOn:$groupRelated).toggleStyle(.checkbox).font(.system(size:12))
                            .help("Collect lab reports, CT files and each day of watch readings into single entries")
                    }
                    Toggle("Include measurements",isOn:$includeValues).toggleStyle(.checkbox).font(.system(size:12))
                }
            }
            if !plans.isEmpty {
                VStack(alignment:.leading,spacing:10) {
                    HStack {
                        Label("Open appointments & tasks",systemImage:"calendar").font(.rounded(16,.bold)).foregroundStyle(Palette.ink)
                        Spacer()
                        Text("Soonest first").smallLabel()
                        if plans.count > 3 {
                            TextAction(expanded ? "Show fewer" : "Show all \(plans.count)",symbol:expanded ? "chevron.up":"chevron.down") { expanded.toggle() }
                        }
                    }
                    LazyVStack(spacing:0) {
                        ForEach(Array(plans.prefix(expanded ? plans.count : 3))) { row in
                            if row.id != plans.first?.id { Divider().padding(.leading,58) }
                            CalendarRow(row:row).contextMenu { RowContext(row:row) }
                        }
                    }
                }.surface(16).disabled(loading).opacity(loading ? 0.5 : 1)
            }
            if !loading && matches.isEmpty && plans.isEmpty {
                EmptyMessage("clock.arrow.circlepath","No matching history",query.isEmpty ? "Log a visit, a symptom or an observation." : "Try another phrase or reset your filters.") {
                    Button("Reset filters") { query = "";period = 0;kind = nil;includeValues = true }
                    Button("New record") { app.new(.note) }.buttonStyle(.borderedProminent)
                }.surface()
            } else {
                LazyVStack(alignment:.leading,spacing:0) {
                    ForEach(Array(matches.prefix(limit).enumerated()),id:\.element.id) { i,row in
                        if !matches.indices.contains(i-1) || !Calendar.current.isDate(row.date,equalTo:matches[i-1].date,toGranularity:.month) {
                            Text(row.date.formatted(.dateTime.month(.wide).year())).font(.rounded(16,.bold)).padding(.top,15).padding(.bottom,8)
                        }
                        HStack(spacing: 15) {
                            VStack(alignment:.trailing,spacing:4) {
                                Text(row.date.formatted(.dateTime.month(.abbreviated).day())).font(.system(size:13,weight:.semibold))
                                if row.displaysTime && groups[row.id] == nil { Text(row.date.shortTime).font(.system(size:11)).foregroundStyle(Palette.text) }
                            }.frame(width:66,alignment:.trailing)
                            VStack(spacing:3) {
                                Rectangle().fill(Palette.line).frame(width:1)
                                Circle().fill(row.displayTint).frame(width:8,height:8)
                                Rectangle().fill(Palette.line).frame(width:1)
                            }.frame(height:65)
                            Group {
                                if let group = groups[row.id] { GroupedActivityCell(row:row,group:group) }
                                else { RecordCell(row:row,hideDate:true,showKind:true) }
                            }.padding(.horizontal,12)
                                .background(Palette.panel,in:RoundedRectangle(cornerRadius:14))
                        }
                    }
                    if limit < matches.count {
                        Button("Show more") { limit += 120 }.buttonStyle(ActionButtonStyle(filled:false)).padding(.top,14).frame(maxWidth:.infinity)
                    }
                }.disabled(loading).opacity(loading ? 0.5 : 1)
            }
        }.onAppear { kind = app.timelineFilter }
            .task(id:key) { await filter() }
    }
    var key: String {
        [query,kind?.rawValue ?? "",String(period),String(newest),String(includeValues),String(groupRelated),app.index.id.uuidString,Day.key(app.now)].joined(separator:"/")
    }
    func filter() async {
        let requested = key
        let text = query, index = app.index, type = kind, reverse = !newest, include = includeValues
        let range = period, now = app.now
        let combine = groupRelated && query.trim.isEmpty && kind == nil
        do {
            if !text.trim.isEmpty { try await Task.sleep(for:.milliseconds(150)) }
            let work = Task.detached(priority:.userInitiated) { () throws -> (ActivityFeed,[Record]) in
                var result = text.trim.isEmpty ? (type.map { index.byKind[$0] ?? [] } ?? index.records) : index.search(text,kind:type,limit:Int.max,excerpts:false).map(\.record)
                if !include && type == nil { result.removeAll { $0.kind == .measurement || $0.kind == .labText } }
                let today = Calendar.current.startOfDay(for:now)
                if range > 0, let start = Calendar.current.date(byAdding:.day,value:1-range,to:today), let end = Calendar.current.date(byAdding:.day,value:1,to:today) {
                    result.removeAll { $0.date < start || $0.date >= end }
                }
                let open = result.reversed().filter { $0.kind.isPlanned && $0.isOpen }
                result.removeAll { $0.kind.isPlanned && $0.isOpen }
                if reverse { result.reverse() }
                return (try ActivityFeed(result,index:index,group:combine,includeReadings:include),open)
            }
            let result = try await withTaskCancellationHandler(operation:{try await work.value},onCancel:{work.cancel()})
            try Task.checkCancellation()
            guard key == requested else { return }
            matches = result.0.records; groups = result.0.groups; rawCount = result.0.total; plans = result.1; appliedKey = requested; limit = 120; expanded = false
        } catch {}
    }
}

struct TrashPage: View {
    @Environment(Session.self) var app
    @State var toPurge = Set<UUID>()
    @State var showConfirm = false
    var body: some View {
        PageFrame {
            ScreenHeading("Recently deleted", "\(app.person.name)  ·  Items stay here until you restore or permanently delete them.") {
                if !app.index.trash.isEmpty { Button("Empty deleted items…",role:.destructive) {
                    toPurge = Set(app.index.trash.map(\.id)); showConfirm = true
                } }
            }
            if app.index.trash.isEmpty {
                EmptyMessage("trash","No deleted records","Deleted items for this profile will appear here.").surface()
            } else {
                LazyVStack(spacing:8) {
                    ForEach(app.index.trash) { row in
                        HStack(spacing:12) {
                            SymbolTile(name:row.displaySymbol,tint:row.displayTint)
                            VStack(alignment:.leading,spacing:4) {
                                Text(row.title).font(.headline).lineLimit(1)
                                let deleted = row.deleted?.compactDate ?? ""
                                Text("\(row.kind.label) · \(row.date.fullDay) · Deleted \(deleted)").smallLabel()
                            }
                            Spacer()
                            Button("Restore") { var item = row; item.deleted = nil; app.save(item,toast:"Record restored") }
                            Button(role:.destructive) { toPurge = [row.id]; showConfirm = true } label: { Image(systemName:"trash.slash") }
                                .help("Delete permanently").accessibilityLabel("Delete permanently")
                        }.surface(14,radius:13)
                    }
                }
            }
        }.confirmationDialog("Permanently delete \(toPurge.count) \(toPurge.count == 1 ? "item" : "items") for \(app.person.name)?", isPresented:$showConfirm,titleVisibility:.visible) {
            Button("Delete permanently",role:.destructive) {
                var library = app.library; library.purge(toPurge)
                Task { await app.commit(library,toast:"Deleted permanently") }
            }
            Button("Cancel",role:.cancel) {}
        } message:{ Text("This cannot be undone. Confirmed measurements remain when a linked document is removed.") }
    }
}

private struct GroupedActivityCell:View {
    @Environment(Session.self) private var app
    let row:Record
    let group:ActivityFeed.Group

    private var metadata:(name:String, detail:String, icon:String, color:Color, flags:Int) {
        switch group {
        case let .lab(_,source,count,panels,outside):
            return ("Lab results · \(source)","\(count) \(count == 1 ? "result":"results")  ·  \(panels) \(panels == 1 ? "panel":"panels")","testtube.2",Palette.blue,outside)
        case .watch(let count):
            return ("Watch data","\(count) readings and workout values","applewatch",Palette.green,0)
        case .study(let files):
            return (row.title,"\(row.document?.study?.count ?? 0) slices  ·  \(files) linked \(files == 1 ? "file":"files")","square.3.layers.3d",Palette.indigo,0)
        }
    }
    var body:some View {
        let values = metadata
        Button {
            switch group {
            case .lab(let id,_,_,_,_): app.openLabs(id)
            case .watch: app.openWatch(through:row.date)
            case .study: app.show(row)
            }
        } label: {
            HStack(spacing:12) {
                SymbolTile(name:values.icon,tint:values.color)
                VStack(alignment:.leading,spacing:4) {
                    Text(values.name).font(.system(size:14,weight:.semibold)).foregroundStyle(Palette.ink).lineLimit(1)
                    Text(values.detail).font(.system(size:12)).foregroundStyle(Palette.text).lineLimit(1)
                }
                Spacer(minLength:4)
                if values.flags > 0 { Badge("\(values.flags) outside range",tint:Palette.orange) }
                Image(systemName:"chevron.right").font(.system(size:10.5,weight:.semibold)).foregroundStyle(.tertiary)
            }.padding(.vertical,11).padding(.horizontal,5)
        }.clickable()
    }
}
