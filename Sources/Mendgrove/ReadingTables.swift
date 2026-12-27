import SwiftUI
import MendgroveCore

struct LatestValues: View {
    @Environment(Session.self) var app
    let series: [Series]
    let select: (MetricKey) -> Void
    @State private var sortedBy = 0
    var ordered: [Series] {
        switch sortedBy {
        case 1: series.sorted { $0.latest.date > $1.latest.date }
        case 2: series.sorted { $0.displaySource < $1.displaySource }
        default: series.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        }
    }
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            GroupTitle("Latest values") {
                OptionMenu(["Name","Most recent","Source"][sortedBy],icon:"arrow.up.arrow.down") {
                    Button("Name") { sortedBy = 0 }
                    Button("Most recent") { sortedBy = 1 }
                    Button("Source") { sortedBy = 2 }
                }.frame(width:140)
            }
            HStack(spacing:10) {
                Text("Measurement").frame(maxWidth:.infinity,alignment:.leading)
                Text("Value").frame(width:106,alignment:.leading)
                Text("Reported range").frame(width:119,alignment:.leading)
                Text("Date").frame(width:102,alignment:.leading)
                Color.clear.frame(width:37,height:1)
            }.smallLabel().padding(.horizontal,9)
            Divider()
            let list = ordered
            let lastID = list.last?.id
            LazyVStack(alignment:.leading,spacing:12) {
            ForEach(list) { item in
                let row = item.latest, reading = row.reading
                HStack(spacing:10) {
                    Button { select(item.id) } label: {
                        HStack(spacing:10) {
                            Image(systemName:MetricStyle(item.title).icon).foregroundStyle(MetricStyle(item.title).color).frame(width:22)
                            VStack(alignment:.leading,spacing:4) {
                                Text(item.title).font(.system(size:14,weight:.semibold)).foregroundStyle(Palette.ink).lineLimit(2)
                                Text(item.displaySource).font(.system(size:12)).foregroundStyle(Palette.text).lineLimit(1)
                            }.frame(maxWidth:.infinity,alignment:.leading)
                            Text(reading?.label(for:row.title,compact:true) ?? "—").font(.system(size:13,weight:.semibold)).monospacedDigit().frame(width:106,alignment:.leading)
                            VStack(alignment:.leading,spacing:4) {
                                Text(reading?.rangeText ?? "—").monospacedDigit()
                                if let status = reading?.status,status != .unknown {
                                    Text(status.rawValue).font(.caption.weight(.medium)).foregroundStyle(status.tint)
                                }
                            }.frame(width:119,alignment:.leading)
                            Text(row.date.fullDay).frame(width:102,alignment:.leading)
                        }.padding(.vertical,4)
                    }.clickable().help("Open chart")
                    Button { app.show(row) } label: { Image(systemName:"info.circle").font(.system(size:15)).foregroundStyle(Palette.mint).padding(7) }
                        .clickable().frame(width:37).help("View record").accessibilityLabel("View \(item.title) record")
                }.padding(.horizontal,9)
                if item.id != lastID { Divider() }
            }
            }
        }.surface(19)
    }
}

struct HistoryTable: View {
    @Environment(Session.self) var app
    let title: String
    let rows: [Record]
    let hasFlags: Bool
    @State private var sort = 0
    @State private var limit = 40
    @State private var table: [Record] = []
    @State private var applied:[Int] = []
    private var settings:[Int] { [sort,outside ? 1:0] }
    private var isUpdating:Bool { settings != applied }
    @State private var outside = false
    @State private var exporting = false
    var body: some View {
        VStack(alignment:.leading,spacing:11) {
            GroupTitle("History") {
                if exporting || isUpdating { ProgressView().controlSize(.small) }
                else if !table.isEmpty {
                    TextAction("Export CSV",symbol:"square.and.arrow.up") { export() }
                }
            }
            HStack(spacing:8) {
                Text("\(table.count.formatted()) \(table.count == 1 ? "reading" : "readings")").smallLabel()
                Spacer()
                if hasFlags {
                    Toggle("Outside range",isOn:$outside).toggleStyle(.checkbox).font(.system(size:12))
                }
            }
            if !isUpdating && table.isEmpty && outside {
                Text("No results outside the reported range.").smallLabel()
            }
            if !table.isEmpty {
                HStack(spacing:7) {
                    sortButton("Date",mode:0).frame(minWidth:86,maxWidth:.infinity,alignment:.leading)
                    sortButton("Value",mode:2).frame(minWidth:76,maxWidth:.infinity,alignment:.leading)
                    Text("Range").frame(minWidth:83,maxWidth:.infinity,alignment:.leading)
                    Text("Source").frame(width:52)
                }.padding(.horizontal,6).font(.system(size:12,weight:.medium)).foregroundStyle(Palette.text)
                Divider()
                LazyVStack(spacing:0) {
                    ForEach(Array(table.prefix(limit))) { row in
                        HStack(spacing:7) {
                            Button { app.show(row) } label: {
                                HStack(spacing:7) {
                                    VStack(alignment:.leading,spacing:4) {
                                        Text(row.date.fullDay).lineLimit(1).minimumScaleFactor(0.8)
                                        Text(row.date.shortTime).font(.caption).foregroundStyle(Palette.text)
                                    }.frame(minWidth:86,maxWidth:.infinity,alignment:.leading)
                                    Text(row.reading?.label(for:row.title,compact:true) ?? "—").font(.system(size:13,weight:.semibold)).monospacedDigit().lineLimit(2).minimumScaleFactor(0.83)
                                        .frame(minWidth:76,maxWidth:.infinity,alignment:.leading)
                                    VStack(alignment:.leading,spacing:3) {
                                        Text(row.reading?.rangeText ?? "—").font(.system(size:12.5))
                                        if let status = row.reading?.status,status != .unknown {
                                            Text(status.rawValue).font(.system(size:11,weight:.medium)).foregroundStyle(status.tint)
                                        }
                                    }.frame(minWidth:83,maxWidth:.infinity,alignment:.leading)
                                }.padding(.vertical,9)
                            }.clickable().contextMenu { RowContext(row:row) }.help("View reading")
                            if let id = row.sourceID,let source = app.index.byID[id] {
                                Button { app.show(source,page:row.sourcePage ?? 1) } label: {
                                    Image(systemName:"doc.text").foregroundStyle(Palette.mint).padding(6)
                                }.clickable().frame(width:52).help("Open \(source.title)").accessibilityLabel("Open original document")
                            } else {
                                Button { app.show(row) } label: { Image(systemName:"chevron.right").font(.caption).padding(6).foregroundStyle(Palette.text) }
                                    .clickable().frame(width:52).accessibilityLabel("View reading")
                            }
                        }.padding(.horizontal,6)
                        Divider()
                    }
                }
                if table.count > limit { TextAction("Show more") { limit += 60 }.frame(maxWidth:.infinity) }
                Text("Range labels use the limits supplied with each result. Tests from different labs can use different methods.").font(.system(size:11.5)).foregroundStyle(Palette.text).wrapText()
            }
        }.surface(17)
            .task(id:settings) {
                let order = sort, filtered = outside, all = rows
                let list = await Task.detached {
                    var results = filtered ? all.filter { $0.reading?.status.flagged == true } : all
                    if order == 1 { results.reverse() }
                    if order == 2 { results.sort { ($0.reading?.value ?? 0) > ($1.reading?.value ?? 0) } }
                    if order == 3 { results.sort { ($0.reading?.value ?? 0) < ($1.reading?.value ?? 0) } }
                    return results
                }.value
                if !Task.isCancelled { table = list;limit = 40; applied = settings }
            }
    }
    func sortButton(_ label: String, mode: Int) -> some View {
        Button { sort = sort == mode ? mode+1 : mode } label: {
            HStack(spacing:4) {
                Text(label)
                Image(systemName:sort == mode ? "arrow.down" : sort == mode+1 ? "arrow.up" : "arrow.up.arrow.down")
                    .font(.system(size:10,weight:.semibold))
            }.foregroundStyle(sort/2 == mode/2 ? Palette.mint : Palette.text)
        }.buttonStyle(.plain).help("Sort by \(label.lowercased())")
    }
    func export() {
        let rows = table, person = app.person, identity = app.index.id
        exporting = true
        Task {
            let csv = await Task.detached(priority:.userInitiated) { Brief(person: person,records:rows).csv() }.value
            exporting = false
            guard app.index.id == identity else { return }
            Panels.export(csv,name:"Measurements \(Day.key(.now)).csv",type:.commaSeparatedText,app:app)
        }
    }
}
