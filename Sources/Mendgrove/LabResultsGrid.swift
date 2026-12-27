import SwiftUI
import MendgroveCore

private typealias LabEntry = LabResultsTable.Entry

struct LabGridLayout {
    let width: CGFloat
    var compact: Bool { width < 765 }
    var padding: CGFloat { compact ? 12 : 17 }
    var gap: CGFloat { compact ? 8 : 13 }
    var result: CGFloat { compact ? 110 : min(width * 0.19, 208) }
    var reference: CGFloat { compact ? 98 : min(width * 0.19, 208) }
    var status: CGFloat { compact ? 76 : 102 }
    var actions: CGFloat { compact ? 58 : 67 }
    var test: CGFloat { min(325, max(137, width * 0.285)) }
}

struct LabGridHeader: View {
    let table: LabResultsTable
    let layout: LabGridLayout
    let scrolled: Bool
    let jump: () -> Void

    var body: some View {
        HStack(spacing: layout.gap) {
            if let other = table.comparison {
                test.frame(width: layout.test, alignment: .leading)
                source(table.primary, tint: Palette.mint)
                source(other, tint: Palette.indigo)
            } else {
                test.frame(maxWidth: .infinity, alignment: .leading)
                Text("Result").frame(width: layout.result, alignment: .leading)
                Text(layout.compact ? "Reference" : "Reference range").frame(width: layout.reference, alignment: .leading)
                Text("Status").frame(width: layout.status, alignment: .leading)
                Text("Links").frame(width: layout.actions)
            }
        }.font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.text)
            .padding(.horizontal, layout.padding).padding(.vertical, table.comparison == nil ? 10 : 8)
            .background(Palette.panel)
            .clipShape(UnevenRoundedRectangle(topLeadingRadius: 14, topTrailingRadius: 14))
            .overlay(alignment: .bottom) { Divider() }
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private var test: some View {
        if scrolled {
            Button(action: jump) {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.up.circle").foregroundStyle(Palette.mint)
                    if table.comparison == nil {
                        source(table.primary, tint: Palette.mint)
                    } else {
                        Text("Reports")
                    }
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
                .help("Back to report selection")
                .accessibilityLabel("Return to report selection, \(table.primary.date.fullDay), \(table.primary.source)")
        } else { Text("Test") }
    }

    private func source(_ report: LabReport, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(report.date.fullDay).font(.rounded(13, .bold)).foregroundStyle(tint)
            Text(report.source).font(.system(size: 11.5, weight: .medium)).lineLimit(1)
                .truncationMode(.middle).help(report.source)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct LabPanelHeading: View {
    let group: LabResultsTable.Panel
    let collapsed: Bool
    let compact: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                    .font(.system(size: 10.5, weight: .bold)).foregroundStyle(Palette.text).frame(width: 11)
                Text(group.title).font(.rounded(14, .semibold)).foregroundStyle(Palette.ink)
                    .lineLimit(2).help(group.title)
                Text(group.lines.count.formatted()).smallLabel().monospacedDigit()
                Spacer(minLength: 0)
                if group.outsideCount > 0 {
                    Text("\(group.outsideCount.formatted()) outside range").font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Palette.orange)
                }
            }.padding(.horizontal, compact ? 12 : 17).padding(.vertical, 9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Palette.panel).overlay(Palette.mint.opacity(0.045))
        }.buttonStyle(.plain).accessibilityAddTraits(.isHeader)
            .accessibilityHint(collapsed ? "Expand panel" : "Collapse panel")
    }
}

struct LabGridLine: View {
    @Environment(Session.self) private var app
    let line: LabResultsTable.Line
    let comparing: Bool
    let layout: LabGridLayout
    let focused: Bool

    var body: some View {
        HStack(alignment: .center, spacing: layout.gap) {
            if comparing {
                testName.frame(width: layout.test, alignment: .leading)
                comparisonValue(line.first, report: "First report")
                comparisonValue(line.second, report: "Second report")
            } else {
                let item = line.leading
                Button { app.show(item.row) } label: {
                    HStack(alignment: .center, spacing: layout.gap) {
                        testName.frame(maxWidth: .infinity, alignment: .leading)
                        LabValue(item: item).frame(width: layout.result, alignment: .leading)
                        reference(item).frame(width: layout.reference, alignment: .leading)
                        LabFlag(item: item, compact: layout.compact).frame(width: layout.status, alignment: .leading)
                    }.frame(maxWidth: .infinity).contentShape(Rectangle())
                }.clickable().contextMenu { LabRowActions(item: item) }
                    .accessibilityLabel(description(item))
                links(item).frame(width: layout.actions)
            }
        }.padding(.horizontal, layout.padding).padding(.vertical, comparing ? 10 : 8)
            .frame(minHeight: comparing ? 62 : 48, alignment: .leading)
            .background(focused ? Palette.mint.opacity(0.08) : .clear)
            .background(Palette.panel)
            .overlay(alignment: .bottom) { Divider().padding(.horizontal, layout.padding) }
    }

    private var testName: some View {
        let item = line.leading
        return VStack(alignment: .leading, spacing: 4) {
            Text(item.row.title).font(.system(size: 13.5, weight: .medium)).foregroundStyle(Palette.ink)
                .lineLimit(3).help(HealthTerm.forReading(item.row)?.explanation ?? item.row.title)
            if !comparing {
                if let name = item.printedName { Text(name).smallLabel().lineLimit(2).help(name) }
                method(item)
                if line.repeated { repeatLabel(item) }
            } else {
                if line.unitMismatch { difference("Different units") }
                if line.methodMismatch { difference("Check method") }
                if line.typeMismatch { difference("Different formats") }
                if line.repeated { Text("Repeated test").smallLabel() }
            }
        }
    }

    private func difference(_ title: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "info.circle")
            Text(title)
        }.font(.system(size: 11.5, weight: .medium)).foregroundStyle(Palette.indigo)
    }

    @ViewBuilder private func method(_ item: LabEntry) -> some View {
        if item.calculated || item.method != nil {
            let method = [item.calculated ? "Calculated" : nil, item.method].compactMap { $0 }.joined(separator: " · ")
            Text(method).font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Palette.indigo).lineLimit(2).help(method)
        }
    }

    @ViewBuilder private func repeatLabel(_ item: LabEntry) -> some View {
        let page = item.row.sourcePage.map { "Page \($0)" }
        let time = item.row.date == Day.time(720, on: item.row.date) ? nil : item.row.date.shortTime
        let text = [time, page].compactMap { $0 }.joined(separator: " · ")
        if !text.isEmpty || !comparing { Text(text.or("Repeated test")).smallLabel().monospacedDigit() }
    }

    private func reference(_ item: LabEntry) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(item.reference ?? "—").font(.system(size: 12.5)).foregroundStyle(Palette.text)
                .monospacedDigit().lineLimit(3).help(item.reference ?? "No reference supplied")
            if let reading = item.row.reading, let low = reading.low, let high = reading.high,
               low < high, reading.qualifier.isEmpty {
                LabRangeMarker(reading: reading, low: low, high: high).frame(maxWidth: 115)
                    .help("The dot shows this result against the shaded reference range")
            }
            if let extra = item.row.lab?.referenceText?.trim, !extra.isEmpty, extra != item.reference {
                Text(extra).smallLabel().lineLimit(2).help(extra)
            }
        }
    }

    private func links(_ item: LabEntry) -> some View {
        HStack(spacing: 3) {
            if let document = item.document {
                let page = item.row.sourcePage ?? 1
                action("doc.text", name: "Open \(document.title), page \(page)") {
                    app.show(document, page: page)
                }
            } else { Color.clear.frame(width: 26, height: 26) }
            if let metric = item.row.metric {
                action("chart.xyaxis.line", name: "Show \(item.row.title) in Measurements") {
                    app.navigate(.trends, metric: metric)
                }
            } else {
                action("chevron.right", name: "Open \(item.row.title)") { app.show(item.row) }
            }
        }
    }

    private func action(_ icon: String, name: String, run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Image(systemName: icon).font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.mint)
                .frame(width: 26, height: 26)
        }.clickable().help(name).accessibilityLabel(name)
    }

    private func comparisonValue(_ item: LabEntry?, report: String) -> some View {
        HStack(spacing: 3) {
            if let item {
                Button { app.show(item.row) } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        LabValue(item: item)
                        if item.outside || item.row.reading?.status == .qualified {
                            LabFlag(item: item, compact: true)
                        }
                        if let range = item.reference {
                            Text("Ref. \(range)").smallLabel().monospacedDigit().lineLimit(3).help(range)
                        } else { Text("No reference").smallLabel() }
                        if let extra = item.row.lab?.referenceText?.trim, !extra.isEmpty, extra != item.reference {
                            Text(extra).smallLabel().lineLimit(2).help(extra)
                        }
                        if let printed = item.printedName { Text(printed).smallLabel().lineLimit(2).help(printed) }
                        method(item)
                        if line.panelMismatch { Text(item.panel).smallLabel().lineLimit(2) }
                        if line.repeated { repeatLabel(item) }
                    }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }.clickable().contextMenu { LabRowActions(item: item) }.accessibilityLabel(description(item))
                Menu {
                    LabRowActions(item: item)
                } label: {
                    Image(systemName: "ellipsis.circle").font(.system(size: 14)).foregroundStyle(Palette.text)
                        .frame(width: 22, height: 24)
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel("Actions for \(item.row.title), \(item.source) on \(item.row.date.fullDay)")
                    .help("Source, measurements and editing")
            } else {
                Text("Not reported").smallLabel().frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityLabel("\(report), \(line.leading.row.title) not reported")
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func description(_ item: LabEntry) -> String {
        [item.row.title, item.printedName, item.value, item.reference.map { "Reference \($0)" },
         item.row.reading?.status.rawValue, item.calculated ? "Calculated" : nil, item.method,
         item.source, item.row.date.fullDay].compactMap { $0 }.joined(separator: ", ")
    }
}

private struct LabValue: View {
    let item: LabEntry
    var body: some View {
        Group {
            if let reading = item.row.reading {
                Text(reading.number).font(.rounded(15, .semibold)).foregroundColor(item.outside ? Palette.orange : Palette.ink)
                + Text(reading.unit.isEmpty ? "" : " \(reading.unit)").font(.system(size: 12)).foregroundColor(Palette.text)
            } else {
                Text(item.value).font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.ink)
            }
        }.monospacedDigit().lineLimit(3).help(item.value)
    }
}

private struct LabFlag: View {
    let item: LabEntry
    let compact: Bool
    var body: some View {
        label.help(item.row.reading?.rangeHelp ?? "This result was reported as text")
    }
    @ViewBuilder private var label: some View {
        switch item.row.reading?.status {
        case .above: Badge("High", tint: Palette.orange, symbol: "arrow.up")
        case .below: Badge("Low", tint: Palette.orange, symbol: "arrow.down")
        case .inside:
            HStack(spacing: 4) {
                if !compact { Image(systemName: "checkmark.circle") }
                Text("In range")
            }.font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.green)
        case .qualified: Text(item.row.reading?.qualifier == "~" ? "Estimate" : "Limit only").smallLabel()
        case .unknown: Text("No range").smallLabel()
        case nil: Text("Text").smallLabel()
        }
    }
}

/// The middle 60% of the rail is always the supplied two-sided reference
/// interval. The numeric text and flag carry the exact result at either edge.
private struct LabRangeMarker: View {
    let reading: Reading
    let low: Double
    let high: Double

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let fraction = min(1, max(0, 0.2 + 0.6 * ((reading.value - low) / (high - low))))
            ZStack(alignment: .leading) {
                Capsule().fill(Palette.text.opacity(0.14)).frame(height: 4)
                Capsule().fill(Palette.green.opacity(0.28)).frame(width: width * 0.6, height: 4).offset(x: width * 0.2)
                Circle().fill(reading.status.tint).frame(width: 7, height: 7)
                    .overlay(Circle().stroke(Palette.panel, lineWidth: 1))
                    .offset(x: max(0, min(width - 7, width * fraction - 3.5)))
            }.frame(width: width, height: 8, alignment: .leading)
        }.frame(height: 8).accessibilityHidden(true)
    }
}

private struct LabRowActions: View {
    @Environment(Session.self) private var app
    let item: LabEntry
    var body: some View {
        Button { app.show(item.row) } label: { Label("View result", systemImage: "info.circle") }
        if let doc = item.document {
            let page = item.row.sourcePage ?? 1
            Button { app.show(doc, page: page) } label: {
                Label("Open original · Page \(page)", systemImage: "doc.text")
            }
        }
        if let metric = item.row.metric {
            Button { app.navigate(.trends, metric: metric) } label: {
                Label("Show in Measurements", systemImage: "chart.xyaxis.line")
            }
        }
        Divider()
        Button { app.present(.edit(item.row)) } label: { Label("Edit result…", systemImage: "pencil") }
    }
}
