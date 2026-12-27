import SwiftUI
import MendgroveCore

struct OverviewLabs:View {
    @Environment(Session.self) private var app
    let reports:[LabReport]
    var body:some View {
        VStack(spacing:13) {
            GroupTitle("Lab reports") {
                if let latest = reports.first {
                    TextAction("Latest summary",symbol:"text.alignleft") { app.askLabs(latest) }
                        .help("Summarize the report from \(latest.date.fullDay)")
                }
                if reports.count > 1 {
                    TextAction("Compare reports",symbol:"rectangle.split.2x1") { app.openLabs(reports[0].id,comparing:reports[1].id) }
                }
                TextAction("All results",symbol:"chevron.right") { app.navigate(.labs) }
            }
            HStack(spacing:15) {
                ForEach(reports) { report in ReportTile(report:report) }
            }
        }
    }
}

struct ReportTile:View {
    @Environment(Session.self) private var app
    @State private var hover = false
    let report:LabReport
    var body:some View {
        Button { app.openLabs(report.id) } label: {
            VStack(alignment:.leading,spacing:14) {
                HStack(spacing:13) {
                    ReportRing(report:report)
                    VStack(alignment:.leading,spacing:5) {
                        Text(report.date.fullDay).font(.rounded(18,.bold)).foregroundStyle(Palette.ink)
                        Text(report.source).font(.system(size:13,weight:.medium)).foregroundStyle(Palette.text)
                        Text("\(report.panelCount) \(report.panelCount == 1 ? "panel":"panels")").smallLabel()
                    }.lineLimit(1).minimumScaleFactor(0.83)
                    Spacer(minLength:0)
                    Image(systemName:"chevron.right").font(.system(size:11,weight:.semibold)).foregroundStyle(Palette.text.opacity(0.67))
                }
                HStack(spacing:12) {
                    key(report.inRangeCount,"In range",Palette.green)
                    if report.outsideCount > 0 { key(report.outsideCount,"Outside",Palette.orange) }
                    let rest = report.records.count - report.inRangeCount - report.outsideCount
                    if rest > 0 { key(rest,"Not compared",Palette.text) }
                    Spacer(minLength:0)
                }.lineLimit(1).minimumScaleFactor(0.83)
            }.surface(18).overlay(RoundedRectangle(cornerRadius:Palette.radius).strokeBorder(hover ? Palette.mint.opacity(0.5):.clear))
        }.buttonStyle(.plain).onHover { hover = $0 }
            .help("Open \(report.source), \(report.date.fullDay). Text, estimates and results without ranges can’t be compared with numeric limits")
    }
    private func key(_ count:Int,_ title:String,_ tint:Color) -> some View {
        HStack(spacing:5) {
            Circle().fill(tint).frame(width:7,height:7)
            Text("\(count) \(title.lowercased())").font(.system(size:12,weight:.medium)).foregroundStyle(Palette.text)
        }
    }
}

private struct ReportRing:View {
    let report:LabReport
    var body:some View {
        let count = Double(max(1,report.records.count))
        let main = Double(report.inRangeCount)/count
        let edge = Double(report.inRangeCount + report.outsideCount)/count
        return ZStack {
            Circle().stroke(Palette.text.opacity(0.35),lineWidth:5.5)
            Circle().trim(from:0,to:main).stroke(Palette.green,lineWidth:5.5).rotationEffect(.degrees(-90))
            Circle().trim(from:main,to:edge).stroke(Palette.orange,lineWidth:5.5).rotationEffect(.degrees(-90))
            VStack(spacing:0) {
                Text("\(report.records.count)").font(.rounded(20,.bold)).monospacedDigit().minimumScaleFactor(0.5).lineLimit(1)
                Text(report.records.count == 1 ? "result":"results").font(.system(size:10.5)).foregroundStyle(Palette.text)
            }.padding(6)
        }.frame(width:63,height:63).padding(3)
    }
}

struct StudyHighlight:View {
    @Environment(Session.self) private var app
    let record:Record
    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            GroupTitle("Latest imaging") { TextAction("Open",symbol:"arrow.up.right") { app.show(record) } }
            Button { app.show(record) } label: {
                VStack(alignment:.leading,spacing:10) {
                    ZStack {
                        Color(white:0.04)
                        FileImage(file:record.document,side:140)
                        VStack {
                            HStack {
                                Text("DICOM").font(.system(size:10.5,weight:.bold,design:.rounded)).foregroundStyle(.white.opacity(0.9))
                                Spacer()
                            }
                            Spacer()
                            HStack {
                                Spacer()
                                Image(systemName:"arrow.up.left.and.arrow.down.right").font(.system(size:12,weight:.bold)).foregroundStyle(.white)
                                    .padding(8).background(.white.opacity(0.18),in:Circle())
                            }
                        }.padding(10)
                    }.frame(height:162).clipShape(RoundedRectangle(cornerRadius:12,style:.continuous))
                    Text(record.title).font(.system(size:14,weight:.semibold)).foregroundStyle(Palette.ink).lineLimit(2)
                    Text([record.date.fullDay,record.document?.study.map { "\($0.count) slices" }].compactMap { $0 }.joined(separator:"  ·  ")).smallLabel().lineLimit(1)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).contextMenu { RowContext(row:record) }
            let files = app.index.documents.filter { $0.sourceID == record.id }
            if files.isEmpty {
                TextAction("All documents",symbol:"chevron.right") { app.go(.documents) }
            } else {
                Menu {
                    ForEach(files) { file in
                        Button { app.show(file) } label: { Label(file.title,systemImage:file.displaySymbol) }
                    }
                } label: {
                    Label(files.count == 1 ? "1 linked file" : "\(files.count) linked files",systemImage:"paperclip")
                }.menuStyle(.borderlessButton).fixedSize().foregroundStyle(Palette.mint)
            }
        }.surface(19)
    }
}
