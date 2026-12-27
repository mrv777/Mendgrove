import SwiftUI
import MendgroveCore

struct OptionMenu<Content: View>: View {
    let title: String
    var icon: String?
    let content: Content
    init(_ title: String, icon: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title; self.icon = icon; self.content = content()
    }
    var body: some View {
        Menu { content } label: {
            HStack(spacing: 7) {
                if let icon { Image(systemName:icon).foregroundStyle(Palette.mint) }
                Text(title).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 2)
            }.font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.ink)
                .padding(.horizontal, 10).frame(height: 29).background(Color.primary.opacity(0.05),in:RoundedRectangle(cornerRadius: 9))
        }.menuStyle(.borderlessButton).menuIndicator(.visible)
    }
}

struct ReadingFields: View {
    @Binding var form: ReadingDraft
    var compact = false
    var body: some View {
        VStack(alignment:.leading,spacing: 12) {
            HStack(alignment: .top, spacing: 9) {
                LabeledField("Result") {
                    HStack(spacing: 6) {
                        OptionMenu(form.qualifier.or("=")) {
                            ForEach(["", "<", ">", "≤", "≥", "~"],id:\.self) { s in Button(s.or("=  Exact")) { form.qualifier = s } }
                        }.frame(width: 62).controlHelp("Result qualifier","Choose the symbol printed before the result, or = for an exact value")
                        TextField("Value",text:$form.value).fieldStyle()
                    }
                }
                LabeledField("Unit") {
                    TextField("e.g. mg/dL",text:$form.unit).fieldStyle()
                }.frame(maxWidth: compact ? 102 : 152)
            }
            HStack(alignment:.top,spacing: 10) {
                LabeledField("Lower limit") { TextField("Optional",text:$form.low).fieldStyle().help("Enter the lower reference limit, including > if printed") }
                LabeledField("Upper limit") { TextField("Optional",text:$form.high).fieldStyle().help("Enter the upper reference limit, including < if printed") }
            }
            if !compact {
                Text("Copy the printed limits. Include > or < for strict limits and leave missing limits blank.").font(.caption).foregroundStyle(Palette.text).wrapText()
            }
            if let reading = try? form.result(), reading.status != .unknown, !compact {
                HStack {
                    Badge(reading.status.rawValue,tint:reading.status.tint).help(reading.rangeHelp)
                    Text(reading.formatted).font(.body.monospacedDigit())
                }
            }
        }
    }
}

struct RecordEditor: View {
    @Environment(Session.self) var app
    @State var row: Record
    private let original:Record
    @State private var form: ReadingDraft
    @State private var panel: String
    @State private var referenceText: String
    @State private var calculated: Bool
    @State private var method: String
    @State private var tags: String
    @State private var details: String
    @State private var source: String
    @State private var notes: String
    @State private var error: String?
    @State private var active: Bool
    @State private var times: [Int]
    @State private var frequency: Recurrence
    @FocusState private var focus: Bool
    init(record: Record) {
        original = record
        _row = State(initialValue: record)
        _form = State(initialValue: ReadingDraft(record.reading))
        _panel = State(initialValue:record.lab?.panel ?? "")
        _referenceText = State(initialValue:record.lab?.referenceText ?? "")
        _calculated = State(initialValue:record.lab?.calculated ?? false)
        _method = State(initialValue:record.lab?.method ?? "")
        _tags = State(initialValue: (record.tags ?? []).joined(separator: ", "))
        _details = State(initialValue:record.detail ?? "")
        _source = State(initialValue:record.source ?? "")
        _notes = State(initialValue:record.notes ?? "")
        _active = State(initialValue:record.completed == nil)
        _times = State(initialValue:record.doseTimes ?? [])
        _frequency = State(initialValue: record.recurrence ?? .never)
    }
    private var changed:Bool {
        row != original || form != ReadingDraft(original.reading) ||
        panel != (original.lab?.panel ?? "") || referenceText != (original.lab?.referenceText ?? "") ||
        calculated != (original.lab?.calculated ?? false) || method != (original.lab?.method ?? "") ||
        tags != (original.tags ?? []).joined(separator:", ") ||
        details != (original.detail ?? "") || source != (original.source ?? "") ||
        notes != (original.notes ?? "") || active != (original.completed == nil) ||
        times != (original.doseTimes ?? []) || frequency != (original.recurrence ?? .never)
    }
    var isNew: Bool { app.index.byID[row.id] == nil }
    var kind: Kind { row.kind }
    var header: String { (isNew ? "Add " : "Edit ") + kind.label.lowercased() }
    var detailsTitle: String {
        switch kind {
        case .labText: "Reported result"
        case .medication: "Dose and form"
        case .allergy: "Reaction"
        case .condition, .symptom: "Severity or status"
        case .immunization: "Dose, manufacturer or lot"
        case .provider: "Specialty and phone"
        case .visit, .appointment, .procedure, .reminder: "Location"
        case .insurance: "Policy or member number"
        case .familyHistory: "Relative"
        case .document: "Category"
        case .expense: "Amount and currency"
        case .device: "Model and serial number"
        default: "Details"
        }
    }
    var sourceLabel: String {
        switch kind {
        case .measurement, .labText, .document: "Lab, clinic or device"
        case .medication: "Prescriber or pharmacy"
        case .provider, .insurance: "Organization"
        case .appointment, .visit, .condition, .allergy, .immunization, .procedure: "Clinician or clinic"
        default: "Source"
        }
    }
    var body: some View {
        VStack(spacing:0) {
            PanelHeader(title: header,context:"For \(app.person.name)",person:app.person)
            ScrollView {
                VStack(alignment:.leading,spacing:16) {
                    HStack(alignment:.top,spacing:14) {
                        LabeledField("Record type") {
                            if isNew {
                                OptionMenu(kind.label,icon:kind.symbol) {
                                    ForEach(Kind.allCases.filter { $0 != .document }) { choice in
                                        Button { row.kind = choice; error = nil } label: { Label(choice.label,systemImage:choice.symbol) }
                                    }
                                }
                            } else {
                                Label(kind.label,systemImage:kind.symbol).foregroundStyle(kind.tint).font(.headline).frame(height:29)
                            }
                        }
                        LabeledField(kind == .measurement || kind == .labText ? "Collection date" : kind == .medication ? "Start date" : kind.isPlanned ? "Due" : "Date") {
                            HStack(spacing: 7) {
                                DatePicker("Date",selection:$row.date,displayedComponents: row.displaysTime ? [.date,.hourAndMinute] : [.date])
                                    .labelsHidden().controlSize(.large)
                                if kind.timeOptional {
                                    Toggle(isOn:Binding(get:{ !row.dateOnly },set:{ row.dateOnly = !$0 })) {
                                        Label("Include time", systemImage:row.dateOnly ? "clock" : "clock.fill")
                                    }
                                        .toggleStyle(.button).labelStyle(.iconOnly)
                                        .frame(width:30).help(row.dateOnly ? "Include time" : "Use date only")
                                }
                            }
                        }
                    }
                    LabeledField(kind == .measurement ? "Measurement name" : kind == .labText ? "Test name" : "Title") {
                        HStack {
                            TextField(kind == .measurement ? "e.g. Resting heart rate" : "Name this record",text:$row.title).fieldStyle().focused($focus)
                            if kind == .measurement && isNew {
                                OptionMenu("Choose") { templates }.frame(width: 98)
                            }
                        }
                    }
                    if kind == .measurement {
                        ReadingFields(form:$form).surface(15,radius:13)
                    }
                    HStack(alignment:.top, spacing:13) {
                        if kind != .measurement {
                            LabeledField(detailsTitle) {
                                if kind == .document {
                                    HStack {
                                        TextField("Category",text:$details).fieldStyle()
                                        Menu {
                                            ForEach(DocumentCategories.common,id:\.self) { category in Button(category) { details = category } }
                                        } label: { Image(systemName:"list.bullet").foregroundStyle(Palette.mint) }.menuStyle(.borderlessButton).fixedSize()
                                            .controlHelp("Common categories","Choose a document category")
                                    }
                                } else { TextField(kind == .labText ? "e.g. None seen" : "Optional",text:$details).fieldStyle() }
                            }
                        }
                        LabeledField(sourceLabel) {
                            HStack {
                                TextField(kind == .measurement ? "Leave blank for manual readings" : "Optional",text:$source).fieldStyle()
                                if !commonSources.isEmpty {
                                    Menu {
                                        ForEach(commonSources,id:\.self) { value in Button(value) { source = value } }
                                    } label: { Image(systemName:"clock.arrow.circlepath").foregroundStyle(Palette.mint) }.menuStyle(.borderlessButton).fixedSize().help("Recent sources").accessibilityLabel("Recent sources")
                                }
                            }
                        }
                    }
                    if kind.isOngoing { Toggle("Active",isOn:$active).toggleStyle(.switch) }
                    if kind == .medication { schedule }
                    if kind.isPlanned {
                        HStack {
                            Text("Repeat").font(.headline)
                            Spacer()
                            OptionMenu(frequency.rawValue) {
                                ForEach(Recurrence.allCases,id:\.self) { value in Button(value.rawValue) { frequency = value } }
                            }.frame(width:165)
                        }
                        Text(frequency == .never ? "This will appear in your care calendar. No system alert is scheduled." : "Completing this item adds the next occurrence to the care calendar. No system alert is scheduled.")
                            .font(.caption).foregroundStyle(Palette.text).wrapText()
                    }
                    if kind == .measurement || kind == .labText {
                        HStack(alignment:.top,spacing:12) {
                            LabeledField("Lab panel") { TextField(kind == .labText ? "e.g. Urinalysis" : "Optional, e.g. Lipid panel",text:$panel).fieldStyle() }
                            if kind == .labText || !panel.trim.isEmpty || !referenceText.isEmpty {
                                LabeledField("Reference text") { TextField("e.g. Negative",text:$referenceText).fieldStyle() }
                            }
                        }
                        if kind == .labText || !panel.trim.isEmpty {
                            HStack(alignment:.bottom,spacing:15) {
                                LabeledField("Test method") {
                                    TextField("Optional, as printed on the report",text:$method).fieldStyle()
                                        .help("Use the lab’s wording. Different methods appear in separate charts")
                                }
                                Toggle("Calculated result",isOn:$calculated)
                                    .help("Select only if the report marks this result as calculated").padding(.bottom,7)
                            }
                        }
                    }
                    if kind != .document && !app.index.documents.isEmpty { attachment }
                    LabeledField(kind == .medication ? "Directions and notes" : "Notes") {
                        MultiLine(placeholder:"Add details or questions",text:$notes,height: kind == .note ? 146 : 78)
                    }
                    LabeledField("Tags") { TextField("Separate with commas",text:$tags).fieldStyle() }
                    if app.isSample {
                        Label("Sample changes last only for this session.",systemImage:"info.circle").font(.caption).foregroundStyle(Palette.text)
                    }
                }.padding(.horizontal,23).padding(.vertical,19)
            }
            if let error { Text(error).foregroundStyle(Palette.coral).wrapText().padding(.horizontal,16).padding(.vertical,7) }
            PanelFooter {
                Button(app.isSample ? "Save to sample" : "Save") { submit() }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(row.title.trim.isEmpty)
            }
        }.frame(width: 568,height: min(sheetHeight,kind == .measurement || kind == .medication ? 702 : 622))
            .protectEdits(changed)
            .onAppear { focus = isNew && row.title.isEmpty }
    }
    var commonSources: [String] {
        var seen = Set<String>()
        var names = [String]()
        for r in (app.index.byKind[kind] ?? []).prefix(3000) {
            if let value = r.source?.trim, !value.isEmpty, seen.insert(value).inserted { names.append(value) }
            if names.count >= 12 { break }
        }
        return names
    }
    @ViewBuilder var templates: some View {
        if !app.index.series.isEmpty {
            Section("Recent measurements") {
                ForEach(Array(app.index.series.prefix(20))) { s in
                    Button("\(s.title) · \(s.id.unit) · \(s.displaySource)") {
                        row.title = s.title; source = s.latest.source ?? ""; form = ReadingDraft(); form.unit = s.id.unit
                        panel = s.latest.lab?.panel ?? ""
                        method = s.latest.lab?.method ?? ""
                        calculated = s.latest.lab?.calculated ?? false
                        referenceText = ""
                        row.lab = nil
                    }
                }
            }
        }
        Section("Common measurements") {
            ForEach(Measurements.templates, id:\.name) { option in
                Button("\(option.name) · \(option.unit)") {
                    row.title = option.name; form = ReadingDraft(); form.unit = option.unit
                    panel = ""; method = ""; calculated = false; referenceText = ""; row.lab = nil
                }
            }
        }
    }
    var attachment: some View {
        let record = row.sourceID.flatMap { app.index.byID[$0] }
        return LabeledField("Source document") {
            HStack(spacing:14) {
                DocumentPicker(selected:row.sourceID) { doc,page in
                    row.sourceID = doc?.id; row.sourcePage = page
                    if source.trim.isEmpty { source = doc?.source ?? "" }
                    if panel.trim.isEmpty, let doc, doc.detail == "Lab report" { panel = doc.title }
                }
                if let doc = record?.document,doc.pageCount > 1 {
                    Stepper("Page \(row.sourcePage ?? 1)",value: Binding(get:{ row.sourcePage ?? 1 },set:{ row.sourcePage = $0 }), in:1...doc.pageCount).fixedSize()
                }
            }
        }
    }
    var schedule: some View {
        VStack(alignment:.leading,spacing:11) {
            GroupTitle("Daily schedule") {
                if times.count < 12 {
                    TextAction("Add time",symbol:"plus") {
                        if let time = [480,1080,720,1260,360,900,600,1320,840,300,660,1200].first(where:{ !times.contains($0) }) { times.append(time) }
                    }
                }
            }
            if times.isEmpty { Text("Add a time for a daily check-in. Leave blank for an as-needed medicine.").smallLabel().wrapText() }
            ForEach(times.indices,id:\.self) { i in
                HStack {
                    DatePicker("Time \(i+1)",selection:Binding(get:{ Day.time(times.indices.contains(i) ? times[i]:0, on:.now) },set:{ date in
                        let parts = Calendar.current.dateComponents([.hour,.minute],from:date)
                        if times.indices.contains(i) { times[i] = 60*(parts.hour ?? 0)+(parts.minute ?? 0) }
                    }),displayedComponents:.hourAndMinute)
                    Spacer()
                    Button { if times.indices.contains(i) { times.remove(at:i) } } label: { Image(systemName:"minus.circle") }.buttonStyle(.plain).controlHelp("Remove time")
                }
            }
            if !times.isEmpty { Text("Times are local to this Mac and appear in the app.").font(.caption).foregroundStyle(Palette.text) }
        }.surface(15,radius:13)
    }
    func submit() {
        do {
            var copy = row
            copy.title = copy.title.trim
            if !kind.timeOptional { copy.dateOnly = false }
            if copy.dateOnly { copy.date = Day.time(720,on:copy.date) }
            copy.reading = kind == .measurement ? try form.result() : nil
            if kind != .measurement { copy.detail = details.trim.isEmpty ? nil : details.trim }
            if kind == .labText && details.trim.isEmpty { throw LibraryError.invalid("Enter the result exactly as it appears on the report.") }
            if kind == .labText || (kind == .measurement && !panel.trim.isEmpty) {
                var info = row.lab ?? LabInfo(panel)
                info.panel = panel.trim.or("Lab results")
                info.referenceText = referenceText.trim.isEmpty ? nil : referenceText.trim
                info.calculated = calculated
                info.method = method.trim.isEmpty ? nil : method.trim
                copy.lab = info
            } else { copy.lab = nil }
            copy.notes = notes.trim.isEmpty ? nil : notes.trim
            copy.source = source.trim.isEmpty ? nil : source.trim
            copy.tags = tags.components(separatedBy:",").map(\.trim).filter { !$0.isEmpty }
            if kind.isOngoing { copy.completed = active ? nil : (copy.completed ?? .now) }
            if kind.isPlanned { copy.recurrence = frequency }
            if kind == .medication {
                guard Set(times).count == times.count else { throw LibraryError.invalid("Each scheduled time must be different.") }
                copy.doseTimes = times.sorted()
            }
            app.save(copy,close:true,toast:isNew ? "\(kind.label) added" : "Record updated")
        } catch { self.error = error.localizedDescription }
    }
}

enum DocumentCategories {
    static let common = ["Lab report","Visit summary","Imaging","Prescription","Immunization","Dental","Vision","Insurance","Bill","School","Other"]
}
