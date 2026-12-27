import SwiftUI
import MendgroveCore

struct LabExportDraft: Identifiable {
    let id = UUID()
    let table: LabResultsTable
    let sections: [LabResultsTable.Panel]
    let person: Person
    let indexID: UUID
    let sample: Bool
    var offered: Set<UUID> {
        var ids = Set<UUID>()
        for section in sections {
            for line in section.lines {
                if let first = line.first { ids.insert(first.id) }
                if let second = line.second { ids.insert(second.id) }
            }
        }
        return ids
    }
}

struct LabExportSheet: View {
    @Environment(Session.self) private var app
    @Environment(\.dismiss) private var dismiss
    let draft: LabExportDraft
    private let offered: Set<UUID>
    private let preferredHeight: CGFloat
    @State private var selected: Set<UUID>
    @State private var includeName = false
    @State private var includeSources = true
    @State private var preview: PDFOutput?
    @State private var failure: String?
    @State private var work: Task<Void, Never>?
    private var comparing: Bool { draft.table.comparison != nil }
    private var current: Bool { app.index.id == draft.indexID && app.person.id == draft.person.id }
    private var limit: Int { LabResultsPDF.resultLimit }

    init(draft: LabExportDraft) {
        let offered = draft.offered
        self.draft = draft
        self.offered = offered
        let lines = draft.sections.reduce(0) { $0 + $1.lines.count }
        let content = 335 + 55 * lines + 30 * draft.sections.count
        preferredHeight = CGFloat(min(672, max(435, content)))
        _selected = State(initialValue: offered.count <= LabResultsPDF.resultLimit ? offered : [])
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 13) {
                Avatar(person: draft.person, size: 39)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Choose results for a PDF").font(.rounded(20, .bold))
                    Text("\(draft.person.name) · Expanded panels matching your filters").smallLabel().lineLimit(2)
                }
                Spacer()
                if draft.sample { Badge("Sample", tint: Palette.orange) }
            }.padding(.horizontal, 21).padding(.vertical, 16)
            Divider()
            HStack(spacing: 16) {
                Text("\(selected.count.formatted()) of \(offered.count.formatted()) selected")
                    .font(.system(size: 13, weight: .semibold)).monospacedDigit()
                Spacer()
                TextAction("Select all") { selected = offered }
                TextAction("Clear") { selected.removeAll() }
            }.padding(.horizontal, 21).padding(.vertical, 11).disabled(work != nil)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                    Section {
                        ForEach(draft.sections) { group in
                            panel(group)
                            ForEach(group.lines) { line in
                                HStack(alignment: .center, spacing: 12) {
                                    Text(line.leading.row.title).font(.system(size: 13, weight: .medium))
                                        .frame(width: comparing ? 185 : 245, alignment: .leading).lineLimit(3)
                                    result(line.first, repeated: line.repeated)
                                    if comparing { result(line.second, repeated: line.repeated) }
                                }.padding(.horizontal, 14).padding(.vertical, 9)
                                Divider().padding(.horizontal, 14)
                            }
                        }
                    } header: {
                        HStack(spacing: 12) {
                            Text("Test").smallLabel().frame(width: comparing ? 185 : 245, alignment: .leading)
                            column(draft.table.primary, color: Palette.mint)
                            if let other = draft.table.comparison { column(other, color: Palette.indigo) }
                        }.padding(.horizontal, 14).padding(.vertical, 10).background(Palette.panel)
                    }
                }
            }.disabled(work != nil)
                .background(Palette.panel).clipShape(RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(Palette.line))
                .padding(.horizontal, 20)
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 24) {
                    Toggle("Profile name in heading", isOn: $includeName)
                    Toggle("Lab names in headings", isOn: $includeSources)
                }.toggleStyle(.checkbox).disabled(work != nil)
                Text("Dates and source page labels are included. Check selected text for names before sharing. Saved PDFs are unencrypted.")
                    .smallLabel().wrapText()
                if !current {
                    Text("The profile or reports changed. Reopen the selection.").foregroundStyle(Palette.orange)
                } else if selected.count > limit || (offered.count > limit && selected.isEmpty) {
                    Text("Select up to \(limit.formatted()) results, or filter the reports first.").foregroundStyle(Palette.orange)
                } else if let failure {
                    Text(failure).foregroundStyle(Palette.coral).wrapText()
                }
            }.padding(.horizontal, 21).padding(.vertical, 13)
            Divider()
            HStack(spacing: 12) {
                Button("Cancel") { work?.cancel(); dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if work != nil { ProgressView().controlSize(.small) }
                Button("Preview PDF") { prepare() }
                    .keyboardShortcut(.defaultAction).buttonStyle(ActionButtonStyle())
                    .disabled(!current || selected.isEmpty || selected.count > limit || work != nil)
            }.padding(.horizontal, 21).padding(.vertical, 13)
        }.frame(width: min(sheetWidth, comparing ? 790 : 670), height: min(sheetHeight, preferredHeight))
            .background(Palette.canvas)
            .sheet(item: $preview) { output in PDFPreview(output: output).environment(app) }
            .onDisappear { work?.cancel() }
            .onChange(of: app.index.id) { preview = nil; work?.cancel() }
    }

    private func column(_ report: LabReport, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(report.date.fullDay).font(.rounded(13, .bold)).foregroundStyle(color)
            Text(report.source).smallLabel().lineLimit(1).help(report.source)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func panel(_ group: LabResultsTable.Panel) -> some View {
        HStack {
            Text(group.title).font(.rounded(13, .semibold)).lineLimit(2)
            Spacer()
            TextAction("All") { update(group, include: true) }
                .accessibilityLabel("Select all in \(group.title)")
            TextAction("None") { update(group, include: false) }
                .accessibilityLabel("Clear all in \(group.title)")
        }.padding(.horizontal, 14).padding(.vertical, 7).background(Palette.mint.opacity(0.055))
    }

    private func update(_ group: LabResultsTable.Panel, include: Bool) {
        let ids = group.lines.flatMap { [$0.first?.id, $0.second?.id].compactMap { $0 } }
        if include { selected.formUnion(ids) } else { selected.subtract(ids) }
    }

    @ViewBuilder private func result(_ item: LabResultsTable.Entry?, repeated: Bool) -> some View {
        if let item {
            let page = repeated ? item.row.sourcePage.map { "Page \($0)" } : nil
            let details = [item.calculated ? "Calculated" : nil, item.method, page]
                .compactMap { $0 }.joined(separator: " · ")
            Toggle(isOn: Binding(get: { selected.contains(item.id) }, set: { yes in
                if yes { selected.insert(item.id) } else { selected.remove(item.id) }
            })) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.value).font(.system(size: 13, weight: .medium)).monospacedDigit().lineLimit(3)
                    if let reference = item.reference { Text("Ref. \(reference)").smallLabel().lineLimit(2) }
                    if !details.isEmpty {
                        Text(details).font(.system(size: 11.5, weight: .medium)).foregroundStyle(Palette.indigo)
                            .lineLimit(2).help(details)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.toggleStyle(.checkbox)
                .accessibilityLabel([item.row.title, item.value, details, item.source, item.row.date.fullDay]
                    .filter { !$0.isEmpty }.joined(separator: ", "))
        } else {
            Text("—").smallLabel().frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func prepare() {
        guard current, work == nil, !selected.isEmpty else { return }
        let table = draft.table, person = draft.person, sample = draft.sample
        let wanted = selected, name = includeName, sources = includeSources
        failure = nil
        work = Task {
            defer { work = nil }
            let task = Task.detached(priority: .userInitiated) {
                let report = try LabResultsPDF(table: table, selected: wanted, person: person, includeName: name,
                                              includeSources: sources, sample: sample)
                return (try report.render(), report.title)
            }
            do {
                let output = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
                guard !Task.isCancelled, current, wanted == selected, name == includeName, sources == includeSources else { return }
                preview = PDFOutput(data: output.0, title: output.1)
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
    }
}
