import SwiftUI
import MendgroveCore

private typealias Results = LabResultsTable

private struct LabRequest: Equatable, Sendable {
    let index: UUID
    let focus: UUID?
    let first: UUID?
    let second: UUID?
    let filter: Results.Filter
    let query: String
    let panel: String?
}

/// A search reuses both the report index and the matched set. A report
/// change reuses only the index. None of this work runs inside a row body.
private struct LabPageData: Sendable {
    let request: LabRequest
    let history: LabReportIndex
    let table: Results?
    let sections: [Results.Panel]
    let visibleCount: Int

    init(_ request: LabRequest, index: RecordsIndex, reusing previous: Self?) throws {
        self.request = request
        let old = previous?.request.index == request.index ? previous : nil
        let history = old?.history ?? LabReportIndex(index: index)
        self.history = history
        try Task.checkCancellation()
        let selected = (request.first ?? request.focus).flatMap { history.report(containing: $0) }
        if let primary = selected ?? history.reports.first {
            let other = request.second.flatMap { history.report(containing: $0) }
            if let cached = old?.table, primary.id == cached.primary.id, cached.comparison?.id == other?.id {
                table = cached
            } else {
                table = Results(primary: primary, comparison: other)
            }
        } else { table = nil }
        try Task.checkCancellation()
        let filter: Results.Filter = table?.comparison == nil && request.filter.comparisonOnly ? .all : request.filter
        sections = table?.sections(query: request.query, filter: filter, panel: request.panel) ?? []
        visibleCount = sections.reduce(0) { $0 + $1.lines.count }
    }
}

struct LabResultsPage: View {
    @Environment(Session.self) private var app
    @State private var data: LabPageData?
    @State private var first: UUID?
    @State private var second: UUID?
    @State private var query = ""
    @State private var panel: String?
    @State private var filter = Results.Filter.all
    @State private var collapsed = Set<String>()
    @State private var showingInfo = false
    @State private var showingAdd = false
    @State private var export: LabExportDraft?
    @State private var showingDocuments = false
    @State private var scrolled = false
    @State private var top = UUID()

    init(first:UUID? = nil,second:UUID? = nil) {
        _first = State(initialValue:first)
        _second = State(initialValue:second)
    }

    private var request: LabRequest {
        LabRequest(index: app.index.id, focus: app.focusLab, first: first, second: second,
                   filter: filter, query: query, panel: panel)
    }

    var body: some View {
        GeometryReader { geo in
            let margin: CGFloat = geo.size.width >= 950 ? 32 : 23
            let layout = LabGridLayout(width: min(1250, max(400, geo.size.width - 2 * margin)))
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                        if let data, data.request.index == app.index.id {
                            heading(data, layout: layout).padding(.top, 18).id(top).padding(.bottom, 16)
                            if let table = data.table {
                                selectors(data.history, table: table, layout: layout)
                                if table.comparison != nil {
                                    comparisonTools(table, compact: layout.compact)
                                }
                                Section {
                                    results(data, table: table, layout: layout)
                                } header: {
                                    controls(data, table: table, layout: layout) {
                                        proxy.scrollTo(top, anchor: .top)
                                    }.background(Palette.canvas)
                                }
                            } else {
                                introduction(data.history)
                            }
                            if !data.history.unlinkedDocuments.isEmpty {
                                pending(data.history.unlinkedDocuments).padding(.top, 18)
                            }
                        } else {
                            ProgressView("Preparing lab results…").frame(maxWidth: .infinity, minHeight: 260)
                        }
                    }
                    .frame(maxWidth: 1250, alignment: .leading)
                    .padding(.horizontal, margin).padding(.bottom, 38)
                    .frame(maxWidth: .infinity)
                }
                .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y > 150 } action: { _, next in
                    scrolled = next
                }
                .task(id: request) { await refresh(proxy) }
            }
        }
        .sheet(item: $export) { draft in LabExportSheet(draft: draft).environment(app) }
    }

    private func refresh(_ proxy: ScrollViewProxy) async {
        let snapshot = app.index, goal = request, old = data
        if !goal.query.isEmpty && old?.request.query != goal.query {
            try? await Task.sleep(for: .milliseconds(125))
        }
        guard !Task.isCancelled else { return }
        let work = Task.detached(priority: .userInitiated) {
            try LabPageData(goal, index: snapshot, reusing: old)
        }
        do {
            let next = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
            guard !Task.isCancelled, goal == request else { return }
            data = next
            if old?.request.index != goal.index { showingDocuments = next.table == nil }
            if next.table?.comparison == nil && second != nil { second = nil }
            if next.table?.comparison == nil && filter.comparisonOnly { filter = .all }
            if let panel, next.table?.panels.contains(panel) != true { self.panel = nil }
            if old?.request != goal { collapsed.removeAll() }
            await Task.yield()
            guard !Task.isCancelled else { return }
            if let id = goal.focus, goal.first == nil, old?.request.focus != id,
               next.table?.primary.records.contains(where: { $0.id == id }) == true {
                proxy.scrollTo(id, anchor: .center)
            } else if old != nil && (old?.request.first != first || old?.request.second != second) {
                proxy.scrollTo(top, anchor: .top)
            }
        } catch {
            if !Task.isCancelled { app.fail(error) }
        }
    }

    private func resetFilters() {
        query = ""
        panel = nil
        filter = .all
        collapsed.removeAll()
    }

    private func select(_ primary: LabReport, _ other: LabReport?) {
        resetFilters()
        first = primary.id
        second = other?.id
    }

    private func heading(_ data: LabPageData, layout: LabGridLayout) -> some View {
        let count = data.history.reports.count
        let label = count == 1 ? "1 report" : "\(count.formatted()) reports"
        return ScreenHeading("Lab results", "\(label) for \(app.person.firstName)") {
            if let table = data.table {
                Button { app.askLabs(table.primary,comparison:table.comparison) } label: {
                    Label("Summary",systemImage:"text.alignleft")
                }.buttonStyle(ActionButtonStyle(filled:false,compact:layout.compact))
                    .help(table.comparison == nil ? "Summarize this entire report" : "Summarize changes between the two selected reports")
            }
            if let table = data.table, data.history.reports.count > 1 {
                let comparing = table.comparison != nil
                Button {
                    let others = data.history.reports
                    let i = others.firstIndex { $0.id == table.primary.id } ?? 0
                    let previous = others.indices.contains(i + 1) ? others[i + 1] : others[0]
                    select(table.primary, comparing ? nil : previous)
                } label: {
                    Label(comparing ? (layout.compact ? "Done" : "End comparison") : "Compare",
                          systemImage: comparing ? "xmark" : "rectangle.split.2x1")
                }.buttonStyle(ActionButtonStyle(filled: false, compact: layout.compact))
                    .help(comparing ? "Return to a single report" : "Choose two reports to compare side by side")
            }
            if !app.previewOnly {
                Button { app.chooseFiles() } label: {
                    Label("Import", systemImage: "square.and.arrow.down")
                }.buttonStyle(ActionButtonStyle(filled:false,compact:layout.compact))
            }
            Button { showingAdd.toggle() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "plus")
                    Text(layout.compact ? "Add" : "Add result")
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
                }
            }.buttonStyle(ActionButtonStyle(compact: layout.compact)).controlHelp("Add lab result","Add a numeric or text result to a report")
                .popover(isPresented: $showingAdd) {
                    VStack(alignment: .leading, spacing: 4) {
                        addOption("Numeric result", "Number, unit and reference limits", "number", Palette.mint) { app.addLab() }
                        addOption("Text result", "A finding such as “Not detected”", "text.alignleft", Palette.indigo) { app.new(.labText) }
                        if !app.previewOnly {
                            Divider().padding(.horizontal, 7)
                            addOption("Import health data", "Choose an export or paste a CSV", "tablecells", Palette.blue) {
                                app.present(.structured(nil))
                            }
                        }
                    }.frame(width: 272).padding(10)
                }
        }
    }

    private func addOption(_ name: String, _ note: String, _ symbol: String, _ color: Color, action: @escaping () -> Void) -> some View {
        Button { showingAdd = false; action() } label: {
            HStack(spacing: 10) {
                SymbolTile(name: symbol, tint: color, size: 32)
                VStack(alignment: .leading, spacing: 3) {
                    Text(name).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Palette.ink)
                    Text(note).smallLabel()
                }
            }.padding(7).frame(maxWidth: .infinity, alignment: .leading)
        }.clickable()
    }

    @ViewBuilder private func selectors(_ history: LabReportIndex, table: Results, layout: LabGridLayout) -> some View {
        HStack(spacing: layout.compact ? 8 : 13) {
            LabReportCard(report: table.primary, reports: history.reports, excluded: table.comparison?.id,
                          tint: Palette.mint, compact: layout.compact, selecting: { select($0, table.comparison) },
                          showOutside: { filter = filter == .outside ? .all : .outside })
            if let second = table.comparison {
                LabReportCard(report: second, reports: history.reports, excluded: table.primary.id,
                              tint: Palette.indigo, compact: layout.compact, selecting: { select(table.primary, $0) },
                              showOutside: { filter = filter == .outside ? .all : .outside })
            }
        }
    }

    private func comparisonTools(_ table: Results, compact: Bool) -> some View {
        HStack(spacing: compact ? 8 : 12) {
            ForEach([Results.Filter.all, .matched, .single, .differences]) { choice in
                let title = choice == .all ? "All" : choice == .matched ? "Both" : choice == .single ? "One report" : "Check format"
                Button { filter = choice } label: {
                    HStack(spacing: 5) {
                        Text(title)
                        Text(table.count(choice).formatted()).monospacedDigit().fontWeight(.semibold)
                    }.font(.system(size: 12, weight: .medium))
                        .foregroundStyle(choice == filter ? Palette.mint : Palette.text)
                        .padding(.horizontal, 9).frame(height: 26)
                        .background(choice == filter ? Palette.mint.opacity(0.10) : .clear, in: Capsule())
                }.buttonStyle(.plain).help(choice.rawValue)
                    .accessibilityAddTraits(choice == filter ? .isSelected : [])
            }
            Spacer(minLength: 0)
            Button { showingInfo.toggle() } label: {
                Label(compact ? "Matching" : "How tests match", systemImage: "info.circle")
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.text)
            }.buttonStyle(.plain).popover(isPresented: $showingInfo) {
                VStack(alignment: .leading, spacing: 9) {
                    Text("Comparing reports").font(.rounded(16, .bold))
                    Text("Names are matched across reports. Repeated names use the closest matching panel, unit and method first. Review the printed names and source pages to confirm the pairing.")
                    Text("Use each report’s own reference limits. Units, methods and specimens can differ. Values stay in their original units.")
                    Text("Check format shows changes in units, result type or method. A missing entry means that result is absent from this report.")
                }.frame(width: 315).padding(18).fixedSize(horizontal: false, vertical: true)
            }
            if let other = table.comparison {
                Button { select(other, table.primary) } label: {
                    Image(systemName: "arrow.left.arrow.right").fontWeight(.medium).foregroundStyle(Palette.mint)
                        .frame(width: 24, height: 24)
                }.clickable().help("Swap reports").accessibilityLabel("Swap reports")
            }
        }.padding(.top, 10)
    }

    private func controls(_ data: LabPageData, table: Results, layout: LabGridLayout, jump: @escaping () -> Void) -> some View {
        VStack(spacing: 11) {
            HStack(spacing: 10) {
                SearchBox(label: layout.compact ? "Search results" : "Search tests, panels or units", query: $query)
                OptionMenu(panel ?? "All panels", icon: "square.grid.2x2") {
                    Button("All panels (\(table.panels.count))") { panel = nil }
                    Divider()
                    ForEach(table.panels, id: \.self) { name in Button(name) { panel = name } }
                }.frame(width: layout.compact ? 135 : 181)
                OptionMenu("\(filter.rawValue) · \(data.visibleCount.formatted())", icon: "line.3.horizontal.decrease") {
                    ForEach(Results.Filter.allCases) { choice in
                        if !choice.comparisonOnly || table.comparison != nil {
                            Button("\(choice.rawValue) (\(table.count(choice).formatted()))") { filter = choice }
                        }
                    }
                }.frame(width: layout.compact ? 164 : 203)
                if data.sections.count > 1 {
                    let open = collapsed.count < data.sections.count
                    Button {
                        collapsed = open ? Set(data.sections.map(\.id)) : []
                    } label: {
                        Image(systemName: open ? "chevron.up.chevron.down" : "chevron.down")
                            .foregroundStyle(Palette.text).frame(width: 27, height: 28)
                    }.clickable().help(open ? "Collapse panels" : "Expand panels")
                        .accessibilityLabel(open ? "Collapse panels" : "Expand panels")
                }
                Button {
                    let shown = data.sections.filter { !collapsed.contains($0.id) }
                    export = LabExportDraft(table: table, sections: shown, person: app.person,
                                            indexID: app.index.id, sample: app.isSample)
                } label: {
                    Label("PDF", systemImage: "square.and.arrow.up")
                }.buttonStyle(ActionButtonStyle(filled: false, compact: true))
                    .disabled(data.request != request || data.sections.count == collapsed.count)
                    .help("Choose results from the expanded panels for a PDF")
                    .accessibilityLabel("Choose results for a PDF")
            }
            if !data.sections.isEmpty {
                LabGridHeader(table: table, layout: layout, scrolled: scrolled, jump: jump)
            }
        }.padding(.top, 13)
    }

    @ViewBuilder private func results(_ data: LabPageData, table: Results, layout: LabGridLayout) -> some View {
        if data.sections.isEmpty {
            EmptyMessage("magnifyingglass", "No matching results", "Try a different test name, panel or filter.") {
                TextAction("Clear filters") { resetFilters() }
            }.surface().padding(.top, 10)
        } else {
            ForEach(data.sections) { group in
                let hidden = collapsed.contains(group.id)
                LabPanelHeading(group: group, collapsed: hidden, compact: layout.compact) {
                    if hidden { collapsed.remove(group.id) } else { collapsed.insert(group.id) }
                }
                if !hidden {
                    ForEach(group.lines) { line in
                        LabGridLine(line: line, comparing: table.comparison != nil, layout: layout,
                                    focused: line.first?.id == app.focusLab && app.focusLab != nil)
                    }
                }
            }
            Color.clear.frame(height: 9).background(Palette.panel)
                .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: 14, bottomTrailingRadius: 14))
            Text(table.comparison == nil
                 ? "Flags use the reference limits saved with each result. Text and qualified results are shown as recorded."
                 : "Tests are aligned by name. Labs can use different units, methods and reference ranges.")
                .smallLabel().wrapText().padding(.top, 11)
        }
    }

    private func introduction(_ history: LabReportIndex) -> some View {
        EmptyMessage("testtube.2", "Start a lab history",
                     history.unlinkedDocuments.isEmpty
                     ? "Enter a number or text result. Keep each test’s units and reference limits with the original."
                     : "Open a lab document below to review it and add linked results.") {
            TextAction("Add a number", symbol: "plus") { app.addLab() }
            TextAction("Add text", symbol: "plus") { app.new(.labText) }
        }.surface(28)
    }

    private func pending(_ docs: [Record]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Button { showingDocuments.toggle() } label: {
                HStack {
                    Image(systemName: "doc.text").foregroundStyle(Palette.blue)
                    Text("Lab documents without linked results").font(.rounded(15, .semibold))
                    Text(docs.count.formatted()).smallLabel()
                    Spacer()
                    Image(systemName: showingDocuments ? "chevron.up" : "chevron.down").smallLabel()
                }.foregroundStyle(Palette.ink)
            }.buttonStyle(.plain)
            if showingDocuments {
                ForEach(docs.prefix(10)) { doc in
                    Divider()
                    HStack {
                        Button { app.show(doc) } label: {
                            Text(doc.title).foregroundStyle(Palette.blue).lineLimit(2)
                        }.buttonStyle(.plain)
                        Text(doc.date.fullDay).smallLabel()
                        Spacer()
                        Menu("Add result") {
                            Button("Numeric result") { app.new(.measurement, source: doc) }
                            Button("Text result") { app.new(.labText, source: doc) }
                        }.menuStyle(.borderlessButton).fixedSize()
                    }
                }
                if docs.count > 10 { TextAction("See all documents") { app.navigate(.documents) } }
            }
        }.surface(17)
    }
}
