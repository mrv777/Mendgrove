import SwiftUI
import MendgroveCore

@MainActor var sheetHeight: CGFloat { min(720, max(410, (NSScreen.main?.visibleFrame.height ?? 860) - 135)) }
@MainActor var sheetWidth: CGFloat { min(1000, (NSScreen.main?.visibleFrame.width ?? 1150) - 90) }

struct StartLibrary: View {
    @Environment(Session.self) private var app
    let pending: IncomingRecords
    var total: Int { pending.count }
    @State private var name = ""
    @State private var relationship = "Me"
    @FocusState private var first: Bool
    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .leading) {
                Lake().frame(height: 126)
                HStack(spacing: 7) { MendgroveLogo(side: 36); Text("Mendgrove").font(.rounded(28,.bold)).foregroundStyle(Palette.ink) }
                    .padding(.leading,26)
            }
            VStack(alignment: .leading, spacing: 15) {
                Text("Start your library").font(.rounded(24,.bold))
                Text("Start with one person and add family members later. Anyone with this Mac login can open every profile.")
                    .lineSpacing(3).foregroundStyle(Palette.text).wrapText()
                HStack(spacing: 15) {
                    Avatar(person: Person(name.or("Me")), size: 49)
                    VStack(alignment: .leading, spacing: 9) {
                        LabeledField("Full name") { TextField("Your name", text: $name).fieldStyle().focused($first) }
                        LabeledField("Relationship to you") { RelationshipField(text: $relationship) }
                    }
                }
                if total > 0 {
                    Label("Next, review \(total) selected \(total == 1 ? "file" : "files") for this person.", systemImage: "tray.and.arrow.down").foregroundStyle(Palette.mint)
                } else {
                    Divider()
                    HStack {
                        Text("Moving from another Mac?").foregroundStyle(Palette.text)
                        TextAction("Restore a backup") { app.present(.restore(nil)) }
                    }
                }
                if app.isSample { Text("Sample records stay out of your library.").smallLabel() }
            }.padding(25)
            PanelFooter {
                Button(total == 0 ? "Create library" : "Create and review") { create() }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .disabled(name.trim.isEmpty || relationship.trim.isEmpty || app.saving)
            }
        }.frame(width: 510).onAppear { first = true }
    }
    private func create() {
        app.createLibrary(Person(name.trim,relationship:relationship.trim),pending:pending)
    }
}

struct RelationshipField: View {
    private static let choices = ["Me", "Spouse", "Partner", "Child", "Parent", "Sibling", "Grandparent", "Grandchild", "Relative", "Other"]
    @Binding var text: String
    @State private var custom: Bool

    init(text: Binding<String>) {
        _text = text
        _custom = State(initialValue: !text.wrappedValue.isEmpty && !Self.choices.contains(text.wrappedValue))
    }

    var body: some View {
        HStack(spacing: 8) {
            Menu {
                ForEach(Self.choices,id:\.self) { role in
                    Button {
                        custom = false
                        text = role
                    } label: {
                        if !custom && role == text { Label(role,systemImage:"checkmark") }
                        else { Text(role) }
                    }
                }
                Divider()
                Button("Custom…") {
                    if !custom { text = "" }
                    custom = true
                }
            } label: {
                Text(custom ? "Custom" : text.or("Choose a relationship"))
            }.menuStyle(.borderlessButton).menuIndicator(.visible).fixedSize()
                .padding(.horizontal,10).frame(minHeight:29)
                .background(Color.primary.opacity(0.055),in:RoundedRectangle(cornerRadius:9))
                .accessibilityLabel("Relationship to you")
                .accessibilityValue(custom ? "Custom" : text.or("Choose a relationship"))
                .help("Choose a relationship or enter your own with Custom")
            if custom {
                TextField("Relationship",text:$text).fieldStyle()
            }
            Spacer(minLength:0)
        }
    }
}

struct PersonEditor: View {
    @Environment(Session.self) var app
    @State var person: Person
    private let original: Person
    init(person: Person) { original = person; _person = State(initialValue: person) }
    @State private var details = false
    @State private var photoTask: Task<Void,Never>?
    private var loadingPhoto:Bool { photoTask != nil }
    @FocusState var focused: Bool
    var isNew: Bool { app.library.person(person.id) == nil }
    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(title: isNew ? "Add family member" : "Edit profile",
                        context: isNew ? (app.previewOnly ? "Use a fictional name. Changes disappear when you quit." :
                            "Start with a name and relationship. Add details anytime.") : person.name)
            ScrollView {
                VStack(alignment:.leading,spacing:18) {
                    HStack(spacing:20) {
                        Button { pickPhoto() } label: {
                            Avatar(person:person,size:68)
                                .overlay {
                                    if person.name.trim.isEmpty && person.photo == nil {
                                        Image(systemName:"person.fill").font(.system(size:29)).foregroundStyle(.white)
                                    }
                                }
                                .overlay(alignment:.bottomTrailing) {
                                    Image(systemName:"camera.fill").font(.system(size:12)).padding(6)
                                        .background(.regularMaterial,in:Circle())
                                }
                        }.buttonStyle(.plain).disabled(loadingPhoto || app.previewOnly).controlHelp("Choose profile photo")
                        VStack(alignment:.leading,spacing:13) {
                            LabeledField("Full name") { TextField("Name",text:$person.name).fieldStyle().focused($focused) }
                            LabeledField("Relationship to you") { RelationshipField(text:$person.relationship) }
                        }
                    }
                    Divider()
                    if isNew {
                        DisclosureGroup(isExpanded:$details) {
                            optionalFields.padding(.top,16)
                        } label: {
                            VStack(alignment:.leading,spacing:4) {
                                Text("More details").font(.headline)
                                Text("Photo, birth date, blood type, contacts and notes").smallLabel()
                            }
                        }.help("These details can also be added later in Health details")
                    } else {
                        optionalFields
                    }
                }.padding(23)
            }
            PanelFooter {
                Button(isNew ? "Add member" : "Save changes") { save() }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .disabled(person.name.trim.isEmpty || person.relationship.trim.isEmpty || loadingPhoto)
            }
        }.frame(width:520,height:min(isNew && !details ? 373 : 700,sheetHeight))
            .protectEdits(person != original).onAppear { focused = isNew }
            .onDisappear { photoTask?.cancel(); photoTask = nil }
    }

    private var optionalFields: some View {
        VStack(alignment:.leading,spacing:18) {
            VStack(alignment: .leading,spacing: 12) {
                HStack(spacing: 10) {
                    ForEach(Array(Palette.colors.enumerated()),id:\.offset) { idx,color in
                        Button { person.color = idx } label: {
                            Circle().fill(color).frame(width: 23,height: 23).overlay {
                                if person.color == idx { Image(systemName:"checkmark").font(.caption.bold()).foregroundStyle(.white) }
                            }
                        }.buttonStyle(.plain).controlHelp("Profile color \(idx+1)","Use this color for profile initials")
                            .accessibilityAddTraits(person.color == idx ? .isSelected:[])
                    }
                }
                HStack {
                    TextAction(person.photo == nil ? "Choose photo" : "Change photo") { pickPhoto() }
                    if person.photo != nil { TextAction("Remove") { person.photo = nil } }
                    if loadingPhoto { ProgressView().controlSize(.small) }
                }.disabled(loadingPhoto || app.previewOnly)
            }
            HStack(alignment: .top, spacing: 16) {
                LabeledField("Date of birth") {
                    if person.birth != nil {
                        HStack {
                            DatePicker("Birth date", selection: Binding(get: { person.birthDate ?? .now },set: { person.birth = Day.key($0) }),
                                       in: ...(Day.date(Day.key(.now)) ?? .now), displayedComponents:.date)
                                .labelsHidden().controlSize(.large)
                            Button { person.birth = nil } label: { Image(systemName:"xmark.circle.fill") }
                                .buttonStyle(.plain).controlHelp("Clear date of birth")
                        }
                    } else {
                        Button("Add birth date") { person.birth = Day.key(.now) }.controlSize(.large)
                    }
                }
                LabeledField("Blood type") {
                    OptionMenu(person.bloodType.or("Unknown")) {
                        Button("Unknown") { person.bloodType = "" }
                        ForEach(["A+", "A−", "B+", "B−", "AB+", "AB−", "O+", "O−"], id:\.self) { value in Button(value) { person.bloodType = value } }
                    }
                }
            }
            Divider()
            HStack(spacing: 13) {
                LabeledField("Emergency contact") { TextField("Name", text:$person.emergencyName).fieldStyle() }
                LabeledField("Phone") { TextField("Phone number", text:$person.emergencyPhone).fieldStyle() }
            }
            HStack(spacing: 13) {
                LabeledField("Primary clinician") { TextField("Name", text:$person.doctor).fieldStyle() }
                LabeledField("Phone") { TextField("Phone number", text:$person.doctorPhone).fieldStyle() }
            }
            LabeledField("Notes") { MultiLine(placeholder:"Preferences or details for your family",text:$person.notes,height:65) }
        }
    }

    private func save() {
        var updated = person
        updated.name = person.name.trim
        updated.relationship = person.relationship.trim
        guard !updated.name.isEmpty, !updated.relationship.isEmpty, !loadingPhoto else { return }
        let identity = app.index.id
        Task {
            if await app.saveProfile(updated,expected:identity) { app.back() }
        }
    }
    func pickPhoto() {
        guard !loadingPhoto, let file = Panels.open("Choose a profile photo", types:[.image]).first else { return }
        photoTask = Task {
            let result = await Task.detached {
                guard let info = try? file.resourceValues(forKeys: [.fileSizeKey]), (info.fileSize ?? .max) < 80_000_000,
                      let bytes = try? Data(contentsOf: file, options:.mappedIfSafe) else { return Data?.none }
                return ScanEffects.portrait(bytes)
            }.value
            guard !Task.isCancelled else { return }
            photoTask = nil
            if let result { person.photo = result }
            else { app.alert = "Choose a readable image under 80 MB." }
        }
    }
}

extension Session {
    /// Creating a profile opens it. Editing someone else from Family leaves
    /// the current person and the shared agenda in place.
    func saveProfile(_ person:Person, expected:UUID) async -> Bool {
        var updated = library
        let position = updated.people.firstIndex { $0.id == person.id }
        if let position { updated.people[position] = person }
        else { updated.people.append(person) }
        let message = position == nil ? "\(person.name) added" : "Profile updated"
        return await commit(updated,selecting:position == nil ? person.id : nil,toast:message,expected:expected)
    }
}

struct FamilyPage: View {
    @Environment(Session.self) var app
    @State private var retiring: Person?
    @State private var showArchived = false
    var body: some View {
        PageFrame {
            ScreenHeading("Family", "Choose a person to open their overview.") {
                Button { app.newPerson() } label: { Label("Add member",systemImage:"person.badge.plus") }.buttonStyle(ActionButtonStyle())
            }
            let family = app.state.family
            let members = app.library.active
            let columns = members.count == 2 || members.count == 4 ? Array(repeating:GridItem(.flexible(),spacing:16),count:2) : [GridItem(.adaptive(minimum:304,maximum:590),spacing:16)]
            LazyVGrid(columns: columns,spacing:16) {
                ForEach(members) { person in
                    member(person, summary:family[person.id], canArchive:members.count > 1)
                }
            }
            let archived = app.library.people.filter(\.archived)
            if !archived.isEmpty {
                DisclosureGroup("Archived profiles (\(archived.count))", isExpanded: $showArchived) {
                    ForEach(archived) { person in
                        HStack {
                            Avatar(person: person)
                            Text(person.name).fontWeight(.medium)
                            Spacer()
                            Button("Restore profile") { toggle(person) }
                        }.padding(.vertical,5)
                    }
                }.surface()
            }
            VStack(alignment: .leading, spacing: 14) {
                GroupTitle("Family agenda") { TextAction("Family calendar",symbol:"chevron.right") { app.openFamilyCalendar() } }
                let rows = family.upcoming
                if rows.isEmpty { Text("No open tasks or appointments.").foregroundStyle(Palette.text) }
                else {
                    VStack(spacing: 0) {
                        ForEach(Array(rows.prefix(10))) { row in CalendarRow(row: row,owner:app.library.person(row.personID)) }
                    }
                }
            }.surface()
            Text("Everyone using this Mac login can open these profiles. Only add records you have permission to manage.").smallLabel().wrapText()
        }.confirmationDialog("Archive \(retiring?.name ?? "this profile")?", isPresented: Binding(get: { retiring != nil },set: { if !$0 { retiring = nil } }), titleVisibility:.visible, presenting: retiring) { person in
            Button("Archive profile") { toggle(person) }
            Button("Cancel", role:.cancel) {}
        } message: { _ in Text("Records stay in your library. The profile is hidden from the switcher and shared agenda until restored.") }
    }
    private func member(_ person: Person, summary: FamilySummary.Member, canArchive: Bool) -> some View {
        let next = summary.upcoming.first { $0.isUpcoming(at:app.now) }
        let current = person.id == app.person.id
        let records = summary.recordCount == 1 ? "1 record" : "\(summary.recordCount.formatted()) records"
        let files = summary.fileCount == 1 ? "1 file" : "\(summary.fileCount.formatted()) files"
        let caption = [person.relationship, person.age].compactMap { $0 }.joined(separator:"  ·  ")
        return Button { app.choose(person.id) } label: {
            VStack(alignment:.leading,spacing:14) {
                HStack(spacing:12) {
                    Avatar(person:person,size:47)
                    VStack(alignment:.leading,spacing:5) {
                        Text(person.name).font(.rounded(18,.bold)).foregroundStyle(Palette.ink).lineLimit(2)
                        Text(caption).foregroundStyle(Palette.text).lineLimit(1)
                    }
                    Spacer(minLength:0)
                }.padding(.trailing,27)
                HStack(spacing:12) {
                    Label(records,systemImage:"list.bullet")
                    Label(files,systemImage:"doc")
                    Spacer(minLength:1)
                    if current { Badge("Current",tint:Palette.mint,symbol:"checkmark") }
                }.smallLabel().frame(minHeight:22)
                Divider()
                HStack(spacing:8) {
                    Image(systemName:"calendar").foregroundStyle(Palette.text)
                    if let next {
                        Text(next.date.compactDate).fontWeight(.semibold)
                        Text(next.title).lineLimit(1)
                    } else {
                        Text("Nothing scheduled").foregroundStyle(Palette.text)
                    }
                    Spacer(minLength:0)
                    Image(systemName:"chevron.right").font(.system(size:11,weight:.semibold)).foregroundStyle(.secondary)
                }.font(.system(size:13))
            }.surface(18)
        }.buttonStyle(FamilyCardStyle(selected:current))
            .accessibilityLabel("Open \(person.name)’s overview")
            .accessibilityValue("\(caption), \(records), \(files)" + (current ? ", current profile" : ""))
            .accessibilityAddTraits(current ? .isSelected : [])
            .help("Open \(person.name)’s overview")
            .overlay(alignment:.topTrailing) {
                Menu {
                    Button("Edit profile…") { app.present(.person(person)) }
                    if canArchive { Button("Archive profile…") { retiring = person } }
                } label: { Image(systemName:"ellipsis.circle").font(.title3) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .controlHelp("Profile actions for \(person.name)","Manage \(person.name)’s profile")
                    .padding(.trailing,17).padding(.top,21)
            }
    }
    func toggle(_ person: Person) {
        var data = app.library
        guard let i = data.people.firstIndex(where: { $0.id == person.id }) else { return }
        data.people[i].archived.toggle()
        let identity = app.index.id
        Task { await app.commit(data, toast: person.archived ? "Profile restored" : "Profile archived", expected: identity) }
    }
}

private struct FamilyCardStyle: ButtonStyle {
    let selected:Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.modifier(Feedback(selected:selected,pressed:configuration.isPressed))
    }

    private struct Feedback: ViewModifier {
        let selected:Bool
        let pressed:Bool
        @State private var hover = false
        @Environment(\.isEnabled) private var enabled
        func body(content:Content) -> some View {
            let bounds = RoundedRectangle(cornerRadius:Palette.radius,style:.continuous)
            let active = enabled && (pressed || hover)
            content.contentShape(bounds)
                .overlay {
                    bounds.fill(Palette.mint.opacity(active ? (pressed ? 0.09 : 0.035) : 0))
                        .strokeBorder(Palette.mint.opacity(active ? 0.68 : selected ? 0.42 : 0),lineWidth:1.2)
                        .allowsHitTesting(false)
                }.onHover { hover = $0 }
        }
    }
}
