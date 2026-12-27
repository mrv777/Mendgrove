import SwiftUI
import MendgroveCore

private struct ChoiceButton: View {
    let title: String
    let icon: String
    @Binding var open: Bool

    var body: some View {
        Button { open = true } label: {
            HStack(spacing:6) {
                Image(systemName:icon)
                Text(title).lineLimit(1).truncationMode(.middle)
                Spacer(minLength:0)
                Image(systemName:"chevron.down").font(.system(size:10,weight:.semibold))
            }
            .font(.system(size:13,weight:.medium)).foregroundStyle(Palette.mint)
            .padding(.horizontal,10).frame(height:30)
            .background(Color.primary.opacity(0.045),in:RoundedRectangle(cornerRadius:9))
        }.clickable().help(title)
    }
}

/// The search includes saved page text, so a hit can prefill the page number.
/// Only materialize a page of candidates even for very large libraries.
struct DocumentPicker: View {
    @Environment(Session.self) private var app
    let selected: UUID?
    let select: (Record?,Int?) -> Void
    @State private var open = false
    var body: some View {
        let label = selected.map { app.index.byID[$0]?.title ?? "In Recently deleted" } ?? "None"
        ChoiceButton(title:label,icon:"doc.text",open:$open).accessibilityLabel("Source document, \(label)")
            .popover(isPresented:$open) {
                DocumentChoices(selected:selected) { record,page in
                    open = false
                    select(record,page)
                }
            }
    }
}

struct DocumentChoices: View {
    @Environment(Session.self) private var app
    let selected: UUID?
    let select: (Record?,Int?) -> Void
    @State private var query = ""
    @State private var hits = [Match]()
    @State private var processing = false
    @State private var limit = 80
    var body: some View {
        VStack(alignment:.leading,spacing:9) {
            HStack {
                Text("Source document").font(.rounded(16,.semibold))
                Spacer()
                if processing { ProgressView().controlSize(.small) }
                if selected != nil { TextAction("Unlink") { select(nil,nil) } }
            }
            SearchBox(label:"Search names, clinics or page text",query:$query,autoFocus:true)
            if !processing && hits.isEmpty {
                Text("No matching files.").smallLabel().frame(maxWidth:.infinity,maxHeight:.infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment:.leading,spacing:3) {
                        ForEach(hits.prefix(limit)) { hit in
                            let doc = hit.record
                            Button { select(doc,hit.page ?? 1) } label: {
                                HStack(spacing:10) {
                                    Image(systemName:doc.id == selected ? "checkmark.circle.fill":"doc.text").foregroundStyle(Palette.mint)
                                    VStack(alignment:.leading,spacing:3) {
                                        Text(doc.title).font(.system(size:13,weight:.semibold)).lineLimit(2)
                                        HStack(spacing:6) {
                                            Text(doc.date.fullDay)
                                            if let source = doc.source, !source.isEmpty { Text("· " + source).lineLimit(1) }
                                        }.smallLabel()
                                        if let page = hit.page {
                                            Text("Page \(page) · \(hit.excerpt)").font(.caption).foregroundStyle(Palette.text).lineLimit(2)
                                        }
                                    }
                                    Spacer(minLength:1)
                                }.padding(7).contentShape(Rectangle())
                            }.clickable().help(doc.document?.filename ?? doc.title)
                        }
                        if hits.count > limit { TextAction("Show more") { limit += 80 }.padding(7) }
                    }
                }.disabled(processing).opacity(processing ? 0.5:1)
            }
        }.padding(14).frame(width:352,height:min(404,sheetHeight-40))
        .onChange(of:query) { _,_ in limit = 80 }
        .task(id:"\(app.index.id) \(limit) " + query) {
            let input = query, index = app.index, count = limit + 1
            processing = true
            if !input.isEmpty { try? await Task.sleep(for:.milliseconds(120)) }
            guard !Task.isCancelled else { return }
            let task = Task.detached(priority:.userInitiated) { index.search(input,kind:.document,limit:count) }
            let result = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
            guard !Task.isCancelled else { return }
            hits = result
            processing = false
        }
    }
}

struct SeriesPicker: View {
    @Environment(Session.self) private var app
    var active: MetricKey?
    var comparison: Series?
    let select: (Series?) -> Void
    @State private var open = false

    var body: some View {
        let paired = active?.pressureCompanion == comparison?.id && comparison != nil
        let label = paired ? "Pressure pair" : comparison.map { $0.title } ?? "Compare"
        Group {
            if active != nil {
                ChoiceButton(title:label,icon:"square.split.2x1",open:$open)
                    .accessibilityLabel("Compare measurements, \(label)")
            } else {
                TextAction("Add from history",symbol:"chevron.down") { open = true }
            }
        }
        .popover(isPresented:$open) {
            SeriesChoices(active:active,comparison:comparison?.id) { next in
                open = false
                select(next)
            }
        }
    }
}

struct SeriesChoices: View {
    @Environment(Session.self) private var app
    let active: MetricKey?
    let comparison: MetricKey?
    let select: (Series?) -> Void
    @State private var query = ""
    @State private var sameUnit = false
    var body: some View {
        let list = Series.matching(app.index.series,query:query,excluding:active,unit:sameUnit ? active?.unit:nil)
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Text(active == nil ? "Add a measurement" : "Compare with").font(.rounded(16,.semibold))
                Spacer(minLength:5)
                if comparison != nil { TextAction("Clear comparison") { select(nil) } }
            }
            SearchBox(label:"Name, unit or source",query:$query,autoFocus:true)
            if let active,!active.unit.isEmpty {
                Toggle("Same unit only · \(active.unit)",isOn:$sameUnit).toggleStyle(.checkbox).lineLimit(2)
            }
            if list.isEmpty {
                Text("No matching measurements.").smallLabel().frame(maxWidth:.infinity,maxHeight:.infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment:.leading,spacing:4) {
                        ForEach(list) { item in
                            Button { select(item) } label: {
                                HStack(spacing:9) {
                                    let style = MetricStyle(item.title)
                                    Image(systemName:style.icon).foregroundStyle(style.color).frame(width:21)
                                    VStack(alignment:.leading,spacing:4) {
                                        Text(item.title).font(.system(size:13,weight:.semibold)).lineLimit(2)
                                        Text([item.id.unit,item.displaySource].filter { !$0.isEmpty }.joined(separator:" · ")).smallLabel().lineLimit(2)
                                    }
                                    Spacer(minLength:1)
                                    if comparison == item.id { Image(systemName:"checkmark").foregroundStyle(Palette.mint) }
                                }.padding(7).contentShape(Rectangle())
                            }.clickable()
                        }
                    }
                }
            }
        }.padding(14).frame(width:323,height:min(397,sheetHeight-40))
    }
}
