import SwiftUI
import MendgroveCore

struct ReadingSetEditor:View {
    @Environment(Session.self) private var app
    @State private var draft:ReadingSet
    @State private var starting:ReadingSet?
    @State private var requested:ReadingSetPreset?
    @State private var error:String?
    @State private var expanded = Set<UUID>()
    @FocusState private var focus:UUID?

    init(preset:ReadingSetPreset,source:String = "") {
        _draft = State(initialValue:ReadingSet(preset,source:source))
    }
    private var count:Int { draft.lines.filter(\.entered).count }
    private var enableSave:Bool {
        count > 0 && (draft.preset != .pressure || draft.lines.prefix(2).allSatisfy(\.entered))
    }
    private var document: Record? { draft.linked.flatMap { app.index.byID[$0] } }
    private var sources:[String] {
        var seen = Set<String>()
        return app.index.series.prefix(100).compactMap { item in
            guard let name = item.latest.source?.trim,!name.isEmpty,seen.insert(name.keyForm).inserted else { return nil }
            return name
        }
    }

    var body:some View {
        VStack(spacing:0) {
            PanelHeader(title:"Log measurements",context:"One date and source for \(app.person.name)",person:app.person)
            ScrollView {
                VStack(alignment:.leading,spacing:16) {
                    Picker("Start with",selection:Binding(get:{ draft.preset },set:{ pick($0) })) {
                        ForEach(ReadingSetPreset.allCases) { preset in Text(preset.rawValue).tag(preset) }
                    }.labelsHidden().pickerStyle(.segmented).controlSize(.large)
                    HStack(alignment:.top,spacing:19) {
                        LabeledField("Collection date") {
                            DatePicker("Collection date",selection:$draft.date,displayedComponents:[.date,.hourAndMinute]).labelsHidden().controlSize(.large)
                        }.frame(width:233)
                        LabeledField("Lab, clinic or device") {
                            HStack {
                                TextField("Manual if blank",text:$draft.source).fieldStyle()
                                if !sources.isEmpty {
                                    OptionMenu("Recent") {
                                        ForEach(sources,id:\.self) { label in Button(label) { draft.source = label } }
                                    }.frame(width:92)
                                }
                            }
                        }
                    }
                    VStack(alignment:.leading,spacing:11) {
                        HStack(spacing:10) {
                            Text("Measurement").frame(maxWidth:.infinity,alignment:.leading)
                            Text("Result").frame(width:160,alignment:.leading)
                            Text("Unit").frame(width:94,alignment:.leading)
                            Text("Limits").frame(width:53)
                            Color.clear.frame(width:22,height:1)
                        }.smallLabel()
                        ForEach($draft.lines) { $line in
                            let index = draft.lines.firstIndex(where:{ $0.id == line.id }) ?? 0
                            entry($line,index:index)
                        }
                        HStack(spacing:12) {
                            if draft.lines.count < 60 {
                                TextAction("Add row",symbol:"plus") { draft.lines.append(ReadingLine()) }
                                if !app.index.series.isEmpty {
                                    SeriesPicker { series in
                                        guard let series else { return }
                                        if draft.source.trim.isEmpty && count == 0 { draft.source = series.latest.source ?? "" }
                                        let next = ReadingLine(series.title,series.id.unit)
                                        if let blank = draft.lines.firstIndex(where:{ !$0.hasInput && $0.title.trim.isEmpty && $0.form.unit.trim.isEmpty }) {
                                            draft.lines[blank] = next
                                        } else { draft.lines.append(next) }
                                        focus = next.id
                                    }.fixedSize()
                                }
                            }
                            Spacer()
                            if draft.preset == .pressure { Text("Heart rate is optional.").smallLabel() }
                            else { Text("Empty results are skipped.").smallLabel() }
                        }.padding(.top,2)
                    }.surface(16,radius:14)
                    if !app.index.documents.isEmpty { sourceFile }
                    LabeledField("Notes for these readings") {
                        MultiLine(placeholder:"Add context, such as the time of day or device used",text:$draft.notes,height:63)
                    }
                    if app.isSample { Text("Sample entries are temporary.").smallLabel() }
                }.padding(22)
            }
            if let error { Text(error).foregroundStyle(Palette.coral).wrapText().padding(8) }
            PanelFooter {
                Text("\(count) \(count == 1 ? "result" : "results")").smallLabel()
                Button(app.isSample ? "Save to sample" : "Save readings") { save() }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(!enableSave)
            }
        }
        .frame(width:min(sheetWidth,715),height:min(sheetHeight,666)).background(Palette.canvas)
        .protectEdits(starting.map { $0 != draft } ?? false)
        .onAppear {
            if starting == nil { starting = draft }
            if draft.preset != .custom { focus = draft.lines.first?.id }
        }
        .confirmationDialog("Replace the measurement rows?",isPresented:Binding(get:{ requested != nil },set:{ if !$0 { requested = nil } }),titleVisibility:.visible,presenting:requested) { value in
            Button("Use \(value.rawValue)",role:.destructive) { replace(with:value) }
            Button("Keep current rows",role:.cancel) {}
        } message:{ _ in Text("This clears names, values, units and limits. Your date, source and notes will stay.") }
    }

    @ViewBuilder private func entry(_ binding:Binding<ReadingLine>,index:Int) -> some View {
        let line = binding.wrappedValue
        let required = draft.preset == .pressure && index < 2
        let open = expanded.contains(line.id)
        HStack(spacing:10) {
            if required {
                Label(index == 0 ? "Systolic" : "Diastolic",systemImage:index == 0 ? "arrow.up.heart.fill":"arrow.down.heart.fill")
                    .font(.system(size:14,weight:.semibold)).foregroundStyle(index == 0 ? Palette.coral:Palette.indigo).frame(maxWidth:.infinity,alignment:.leading)
            } else {
                TextField("Name",text:binding.title).fieldStyle().accessibilityLabel("Measurement \(index+1)")
            }
            HStack(spacing:6) {
                OptionMenu(line.form.qualifier.or("=")) {
                    ForEach(["","<",">","≤","≥","~"],id:\.self) { item in Button(item.or("=  Exact")) { binding.form.qualifier.wrappedValue = item } }
                }.frame(width:47).accessibilityLabel("Qualifier for \(line.title)")
                TextField("Value",text:binding.form.value).fieldStyle().focused($focus,equals:line.id)
                    .accessibilityLabel("Result for \(line.title.or("row \(index+1)"))")
            }.frame(width:160)
            if required { Text("mmHg").smallLabel().frame(width:94,alignment:.leading) }
            else { TextField("Unit",text:binding.form.unit).fieldStyle().frame(width:94).accessibilityLabel("Unit for \(line.title)") }
            Button {
                if open { expanded.remove(line.id) } else { expanded.insert(line.id) }
            } label: {
                let entered = !line.form.low.trim.isEmpty || !line.form.high.trim.isEmpty
                Image(systemName:open ? "chevron.up" : entered ? "checkmark.circle.fill":"slider.horizontal.3")
                    .font(.system(size:14,weight:.medium)).foregroundStyle(open || entered ? Palette.mint:Palette.text)
                    .frame(width:53,height:26)
            }.clickable().help("Reported limits").accessibilityLabel("Reported limits for \(line.title)")
            if required || draft.lines.count == 1 { Color.clear.frame(width:22,height:2) }
            else {
                Button { draft.lines.removeAll { $0.id == line.id } } label: {
                    Image(systemName:"minus.circle").font(.system(size:14)).foregroundStyle(Palette.text).frame(width:22,height:26)
                }.clickable().help("Remove row").accessibilityLabel("Remove \(line.title)")
            }
        }
        if open {
            HStack(alignment:.center,spacing:12) {
                Text("Only enter the limits printed on this report.").smallLabel().wrapText()
                LabeledField("Lower limit") { TextField("Optional",text:binding.form.low).fieldStyle() }.frame(width:125)
                LabeledField("Upper limit") { TextField("Optional",text:binding.form.high).fieldStyle() }.frame(width:125)
            }.padding(11).background(Palette.recessed,in:RoundedRectangle(cornerRadius:10))
        }
    }

    private var sourceFile:some View {
        LabeledField("Source document") {
            HStack(spacing:18) {
                DocumentPicker(selected:draft.linked) { record,page in
                    draft.linked = record?.id; draft.page = page ?? 1
                    if draft.source.trim.isEmpty { draft.source = record?.source ?? "" }
                }.frame(maxWidth:285)
                if let document {
                    TextAction("Use \(document.date.fullDay)") { draft.date = document.date }
                    if let file = document.document, file.pageCount > 1 {
                        Stepper("Page \(draft.page)",value:$draft.page,in:1...file.pageCount).fixedSize()
                    }
                }
                Spacer(minLength:0)
            }
        }
    }
    private func pick(_ value:ReadingSetPreset) {
        guard value != draft.preset else { return }
        let original = draft.preset.lines()
        if draft.lines.contains(where:\.hasInput) || draft.lines.map(\.title) != original.map(\.title) ||
            draft.lines.map(\.form.unit) != original.map(\.form.unit) { requested = value }
        else { replace(with:value) }
    }
    private func replace(with value:ReadingSetPreset) {
        requested = nil;expanded.removeAll();error = nil
        draft.use(value);focus = value == .custom ? nil : draft.lines.first?.id
    }
    private func save() {
        do {
            let rows = try draft.records(for:app.person.id,index:app.index)
            var data = app.library
            data.records.append(contentsOf:rows)
            let identity = app.index.id
            Task {
                if await app.commit(data,toast:rows.count == 1 ? "Reading saved" : "\(rows.count) readings saved",expected:identity) {
                    app.dismiss()
                    app.navigate(.trends,metric:rows.first?.metric)
                }
            }
        } catch { self.error = error.localizedDescription }
    }
}
