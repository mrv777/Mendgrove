import SwiftUI
import MendgroveCore

struct LabReportCard: View {
    @Environment(Session.self) private var app
    let report: LabReport
    let reports: [LabReport]
    let excluded: UUID?
    let tint: Color
    let compact: Bool
    let selecting: (LabReport) -> Void
    let showOutside: () -> Void
    @State private var choosing = false
    @State private var legend = false
    private var comparing: Bool { excluded != nil }
    private var tight: Bool { comparing && compact }

    var body: some View {
        HStack(spacing: tight ? 10 : 16) {
            Button { legend.toggle() } label: {
                LabCountRing(report: report, diameter: tight ? 50 : comparing ? 61 : 70)
            }.buttonStyle(.plain).help("See the range breakdown")
                .accessibilityLabel("\(report.records.count) \(report.records.count == 1 ? "result" : "results"). See the range breakdown.")
                .popover(isPresented: $legend) { breakdown }
            VStack(alignment: .leading, spacing: tight ? 5 : 6) {
                dateChooser
                Text(report.source).font(.system(size: tight ? 12 : 13.5, weight: .medium))
                    .foregroundStyle(tint).lineLimit(1).allowsTightening(true).minimumScaleFactor(0.83)
                    .truncationMode(.middle).help(report.source)
                HStack(spacing: tight ? 5 : 8) {
                    Text("\(report.panelCount.formatted()) \(report.panelCount == 1 ? "panel" : "panels")").smallLabel()
                    if comparing || compact {
                        Text("·").smallLabel()
                        outside
                    } else {
                        Text("·").smallLabel()
                        Text("\((report.records.count - report.textCount).formatted()) numeric").smallLabel()
                        if report.textCount > 0 {
                            Text("·").smallLabel()
                            Text("\(report.textCount.formatted()) text").smallLabel()
                        }
                    }
                }.lineLimit(1).minimumScaleFactor(0.88)
            }.frame(maxWidth: .infinity, alignment: .leading)
            if !comparing && !compact {
                VStack(alignment: .leading, spacing: 6) {
                    outside
                    legendRow("In range", count: report.inRangeCount, color: Palette.green)
                    legendRow("Not compared", count: other, color: Palette.text)
                        .help("Text results, limits, estimates and tests without numeric ranges")
                }.padding(.trailing, 10)
            }
            if !report.documents.isEmpty { documentLink }
            if !comparing && reports.count > 1 {
                let index = reports.firstIndex { $0.id == report.id } ?? 0
                HStack(spacing: 3) {
                    adjacent(index + 1, symbol: "chevron.left", title: "Older report")
                    adjacent(index - 1, symbol: "chevron.right", title: "Newer report")
                }
            }
        }.surface(tight ? 12 : 17)
    }

    private var other: Int { report.records.count - report.outsideCount - report.inRangeCount }

    @ViewBuilder private var dateChooser: some View {
        let day = Text(report.date.fullDay).font(.rounded(tight ? 16 : 20, .bold))
            .foregroundStyle(Palette.ink).lineLimit(1).minimumScaleFactor(0.8)
        if reports.count == 1 {
            day
        } else {
            Button { choosing.toggle() } label: {
                HStack(spacing: 7) {
                    day
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 11, weight: .bold)).foregroundStyle(tint)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
                .help("Choose the collection date and source").accessibilityLabel("Choose report, \(report.date.fullDay), \(report.source)")
                .popover(isPresented: $choosing, arrowEdge: .bottom) {
                    LabReportChooser(reports: reports, current: report.id, excluded: excluded) {
                        choosing = false
                        selecting($0)
                    }
                }
        }
    }

    private var outside: some View {
        Button(action: showOutside) {
            HStack(spacing: 4) {
                if !tight {
                    Image(systemName: report.outsideCount == 0 ? "minus.circle" : "arrow.up.arrow.down.circle.fill")
                        .symbolRenderingMode(.hierarchical)
                }
                Text("\(report.outsideCount.formatted()) \(tight ? "outside" : "outside range")")
            }.font(.system(size: 12, weight: .semibold))
                .foregroundStyle(report.outsideCount > 0 ? Palette.orange : Palette.text)
        }.buttonStyle(.plain).help("Toggle results outside their own reference limits")
            .disabled(report.outsideCount == 0)
    }

    private func adjacent(_ offset: Int, symbol: String, title: String) -> some View {
        Button { if reports.indices.contains(offset) { selecting(reports[offset]) } } label: {
            Image(systemName: symbol).font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Palette.ink).frame(width: 29, height: 29)
                .background(Palette.recessed, in: Circle())
        }.buttonStyle(.plain).disabled(!reports.indices.contains(offset))
            .opacity(reports.indices.contains(offset) ? 1 : 0.35).help(title).accessibilityLabel(title)
    }

    private var breakdown: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(report.date.fullDay).font(.rounded(17, .bold))
            Text(report.source).smallLabel().lineLimit(3)
            Divider()
            legendRow("Outside range", count: report.outsideCount, color: Palette.orange)
            legendRow("In range", count: report.inRangeCount, color: Palette.green)
            legendRow("Text results", count: report.textCount, color: Palette.text)
            let summary = LabSummary(rows:report.records)
            legendRow("Limit or estimate", count: summary.qualified, color: Palette.text)
            legendRow("No numeric range", count: summary.missing, color: Palette.text)
            Text("Flags use the numeric limits recorded with each result.").smallLabel().wrapText()
        }.frame(width: 245, alignment: .leading).padding(18)
    }

    private func legendRow(_ title: String, count: Int, color: Color) -> some View {
        HStack(spacing: 6) {
            Circle().fill(color.opacity(0.85)).frame(width: 7, height: 7)
            Text("\(count.formatted())  \(title)").smallLabel().monospacedDigit()
        }
    }

    @ViewBuilder private var documentLink: some View {
        if let doc = report.documents.first, report.documents.count == 1 {
            Button { app.show(doc, page: firstPage(doc)) } label: { sourceLabel }
                .clickable().help("Open \(doc.title) · \(doc.date.fullDay)")
                .accessibilityLabel("Open source document, \(doc.title)")
        } else {
            Menu {
                ForEach(report.documents) { doc in
                    Button("\(doc.title) · \(doc.date.fullDay)") { app.show(doc, page: firstPage(doc)) }
                }
            } label: { sourceLabel }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("Open a source document")
        }
    }

    private func firstPage(_ doc: Record) -> Int {
        report.records.lazy.filter { $0.sourceID == doc.id }.compactMap(\.sourcePage).min() ?? 1
    }

    private var sourceLabel: some View {
        HStack(spacing: 6) {
            Image(systemName: report.documents.count == 1 ? "doc.text" : "doc.on.doc")
            if !comparing {
                Text(report.documents.count == 1 ? "Original" : "\(report.documents.count.formatted()) files")
            }
        }.font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.blue)
            .padding(.horizontal, comparing ? 8 : 11).frame(height: 31)
            .background(Palette.blue.opacity(0.085), in: RoundedRectangle(cornerRadius: 10))
    }
}

private struct LabCountRing: View {
    let report: LabReport
    let diameter: CGFloat
    var body: some View {
        let n = Double(report.records.count)
        let normal = Double(report.inRangeCount) / n
        let end = normal + Double(report.outsideCount) / n
        let width = diameter * 0.088
        ZStack {
            Circle().stroke(Palette.text.opacity(0.18), lineWidth: width)
            Circle().trim(from: 0, to: normal).stroke(Palette.green, lineWidth: width).rotationEffect(.degrees(-90))
            Circle().trim(from: normal, to: min(1, end)).stroke(Palette.orange, lineWidth: width).rotationEffect(.degrees(-90))
            VStack(spacing: 0) {
                Text(report.records.count.formatted()).font(.rounded(diameter < 54 ? 17 : 20, .bold))
                    .monospacedDigit().foregroundStyle(Palette.ink).lineLimit(1).minimumScaleFactor(0.55)
                if diameter >= 60 {
                    Text(report.records.count == 1 ? "result" : "results")
                        .font(.system(size: 10, weight: .medium)).foregroundStyle(Palette.text)
                }
            }.padding(.horizontal, width)
        }.frame(width: diameter, height: diameter)
    }
}

private struct LabReportChooser: View {
    let reports: [LabReport]
    let current: UUID
    let excluded: UUID?
    let select: (LabReport) -> Void
    @State private var query = ""
    @State private var shown = 80

    var body: some View {
        let terms = query.keyForm.split(whereSeparator: \.isWhitespace)
        let matches = terms.isEmpty ? reports : reports.filter { report in
            let key = [report.source, report.date.fullDay, Day.key(report.date)].joined(separator: " ").keyForm
            return terms.allSatisfy { key.contains($0) }
        }
        VStack(alignment: .leading, spacing: 10) {
            Text("Choose a report").font(.rounded(16, .semibold))
            if reports.count > 5 { SearchBox(label: "Search by date or source", query: $query, autoFocus: true) }
            if matches.isEmpty {
                Text("No reports match this search.").smallLabel().padding(.vertical, 16)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(matches.prefix(shown)) { report in
                            Button { select(report) } label: {
                                HStack(spacing: 9) {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(report.date.fullDay).font(.rounded(14, .semibold)).foregroundStyle(Palette.ink)
                                        Text(report.source).smallLabel().lineLimit(1)
                                    }
                                    Spacer()
                                    Text(report.id == excluded ? "In comparison" : "\(report.records.count.formatted()) \(report.records.count == 1 ? "result" : "results")")
                                        .smallLabel()
                                    Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(Palette.mint)
                                        .opacity(current == report.id ? 1 : 0)
                                }.padding(9)
                            }.clickable().disabled(excluded == report.id).opacity(excluded == report.id ? 0.53 : 1)
                        }
                        if matches.count > shown { TextAction("Show more reports") { shown += 80 } }
                    }
                }.frame(height: min(CGFloat(matches.count) * 59, 330))
            }
        }.frame(width: 340).padding(16)
    }
}
