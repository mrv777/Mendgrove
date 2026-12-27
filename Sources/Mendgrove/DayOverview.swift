import SwiftUI
import MendgroveCore

/// Files from one day benefit from a direct comparison. Keep the report's
/// own limits and open original readings instead of describing a trend.
struct DayOverview:View {
    let day:DayReadings
    let reports:[LabReport]
    @Environment(Session.self) private var app
    @State private var hover = false

    var body:some View {
        if let visit = day.visit, reports.count == 1, let report = reports.first,
           Calendar.current.isDate(report.date,inSameDayAs:day.date) {
            HStack(alignment:.top,spacing:16) {
                VStack(alignment:.leading,spacing:13) {
                    GroupTitle("Visit") {
                        TextAction("Summary",symbol:"text.alignleft") {
                            app.ask("What happened at my visit on " + Day.key(visit.date) + "?",submit:true)
                        }.help("Find the visit and its linked records on \(visit.date.fullDay)")
                    }
                    Button { app.show(visit) } label: {
                        VStack(alignment:.leading,spacing:14) {
                            HStack(spacing:13) {
                                SymbolTile(name:"stethoscope",tint:Palette.mint,size:50)
                                VStack(alignment:.leading,spacing:5) {
                                    Text(visit.title).font(.rounded(17,.bold)).lineLimit(2)
                                    Text(visit.source?.trim.or("Visit record") ?? "Visit record")
                                        .font(.system(size:13,weight:.medium)).foregroundStyle(Palette.text).lineLimit(1)
                                }
                                Spacer(minLength:0)
                                Image(systemName:"chevron.right").font(.system(size:11,weight:.semibold)).foregroundStyle(Palette.text)
                            }.frame(height:69,alignment:.leading)
                            Label(visit.date.fullDay,systemImage:"calendar").smallLabel()
                        }.surface(18)
                            .overlay(RoundedRectangle(cornerRadius:Palette.radius).strokeBorder(hover ? Palette.mint.opacity(0.5):.clear))
                    }.buttonStyle(.plain).onHover { hover = $0 }
                        .help("Open \(visit.title) · \(visit.date.fullDay)").contextMenu { RowContext(row:visit) }
                }.frame(maxWidth:.infinity)
                VStack(alignment:.leading,spacing:13) {
                    GroupTitle("Lab results") {
                        TextAction("Summary",symbol:"text.alignleft") { app.askLabs(report) }
                            .help("Review the counts and saved limits for this report")
                    }
                    ReportTile(report:report)
                }.frame(maxWidth:.infinity)
            }
        } else if !reports.isEmpty { OverviewLabs(reports:reports) }
        VStack(alignment:.leading,spacing:13) {
            GroupTitle("Measurements · " + day.date.fullDay) {
                TextAction("All measurements",symbol:"chevron.right") { app.navigate(.trends) }
            }
            if day.linked {
                Label("Times come from the records. A document may show when it was updated or printed instead of when a reading was taken.",systemImage:"clock")
                    .font(.system(size:13)).foregroundStyle(Palette.text).wrapText()
            }
            VStack(alignment:.leading,spacing:0) {
                HStack(spacing:12) {
                    Text(day.source.or("Measurement")).lineLimit(1).frame(maxWidth:.infinity,alignment:.leading)
                    ForEach(day.times,id:\.self) { date in
                        Text(date.shortTime).frame(maxWidth:.infinity,alignment:.leading)
                    }
                }.smallLabel().padding(.horizontal,11).padding(.vertical,9)
                    .background(Palette.recessed,in:RoundedRectangle(cornerRadius:9))
                ForEach(day.lines) { line in
                    Divider()
                    HStack(spacing:12) {
                        HStack(alignment:.center,spacing:5) {
                            if app.index.pins.contains(line.id) {
                                Image(systemName:"pin.fill").font(.system(size:10.5)).foregroundStyle(Palette.mint).controlHelp("Pinned measurement")
                            }
                            Text(line.name).font(.system(size:13.5,weight:.medium)).wrapText()
                            if let row = line.entries.values.first,let term = HealthTerm.forReading(row) { TermInfo(term:term) }
                        }.frame(maxWidth:.infinity,alignment:.leading)
                            .contextMenu {
                                Button("Show chart") { app.navigate(.trends,metric:line.id) }
                                Button(app.index.pins.contains(line.id) ? "Unpin" : "Pin to Overview") { app.pin(line.id) }
                            }
                        ForEach(day.times,id:\.self) { date in
                            cell(line,date:date).frame(maxWidth:.infinity,alignment:.leading)
                        }
                    }.padding(.horizontal,11).padding(.vertical,4)
                }
            }
            Text("Select a value to open the entry. A dash means there’s no value at that time.").smallLabel().wrapText()
        }.surface()
    }

    @ViewBuilder private func cell(_ line:DayReadings.Line,date:Date) -> some View {
        if let row = line.entries[date],let value = row.reading {
            Button { app.show(row) } label: {
                HStack(spacing:6) {
                    Text(value.label(for:line.name)).font(.rounded(15,.semibold)).monospacedDigit()
                        .foregroundStyle(Palette.ink).wrapText()
                    if value.status.flagged {
                        Image(systemName:value.status == .above ? "arrow.up.circle":"arrow.down.circle").foregroundStyle(Palette.orange)
                    }
                }.padding(.vertical,6)
            }.clickable()
                .controlHelp("\(line.name), \(value.formatted), \(date.shortTime), \(value.status.rawValue)",
                             "Open \(line.name) · \(date.shortTime)" + (value.status == .unknown ? "" : "\n" + value.rangeHelp))
        } else {
            Text("—").foregroundStyle(Palette.text)
                .controlHelp("No \(line.name) at \(date.shortTime)","No reading at this record time")
        }
    }
}
