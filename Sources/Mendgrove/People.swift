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
    @Binding var text: String
    var body: some View {
        HStack(spacing: 7) {
            TextField("Relationship", text: $text).fieldStyle()
            OptionMenu("Choose") {
                ForEach(["Me", "Spouse", "Partner", "Child", "Parent", "Sibling", "Grandparent", "Grandchild", "Relative", "Other"], id:\.self) { role in
                    Button(role) { text = role }
                }
            }.frame(width: 92)
        }
    }
}

struct PersonEditor: View {
    @Environment(Session.self) var app
    @State var person: Person
    private let original: Person
    init(person: Person) { original = person; _person = State(initialValue: person) }
    @State private var photoTask: Task<Void,Never>?
    private var loadingPhoto:Bool { photoTask != nil }
    @FocusState var focused: Bool
    var isNew: Bool { app.library.person(person.id) == nil }
    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(title: isNew ? "Add family member" : "Edit profile", context: "Only a name and relationship are required.")
            ScrollView {
                VStack(alignment: .leading, spacing: 19) {
                    HStack(spacing: 17) {
                        Button { pickPhoto() } label: {
                            Avatar(person: person, size: 75).overlay(alignment: .bottomTrailing) {
                                Image(systemName:"camera.fill").foregroundStyle(.primary).padding(7).background(.regularMaterial,in:Circle())
                            }
                        }.buttonStyle(.plain).disabled(loadingPhoto).controlHelp("Choose profile photo")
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
                            }.disabled(loadingPhoto)
                        }
                    }
                    LabeledField("Full name") { TextField("Name",text:$person.name).fieldStyle().focused($focused) }
                    LabeledField("Relationship") { RelationshipField(text: $person.relationship) }
                    HStack(alignment: .top, spacing: 16) {
                        LabeledField("Date of birth") {
                            if person.birth != nil {
                                HStack {
                                    DatePicker("Birth date", selection: Binding(get: { person.birthDate ?? .now },set: { person.birth = Day.key($0) }),
                                               in: ...Calendar.current.startOfDay(for: .now).addingTimeInterval(86_399), displayedComponents:.date)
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
                }.padding(23)
            }
            PanelFooter {
                Button(isNew ? "Add member" : "Save changes") {
                    var data = app.library
                    person.name = person.name.trim; person.relationship = person.relationship.trim
                    if let i = data.people.firstIndex(where: { $0.id == person.id }) { data.people[i] = person }
                    else { data.people.append(person) }
                    let message = isNew ? "\(person.name) added" : "Profile updated"
                    let identity = app.index.id, selected = person.id
                    Task { if await app.commit(data, selecting: selected, toast: message, expected: identity) { app.back() } }
                }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .disabled(person.name.trim.isEmpty || person.relationship.trim.isEmpty || loadingPhoto)
            }
        }.frame(width: 545, height: min(700,sheetHeight)).protectEdits(person != original).onAppear { focused = isNew }
            .onDisappear { photoTask?.cancel(); photoTask = nil }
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

struct FamilyPage: View {
    @Environment(Session.self) var app
    @State private var retiring: Person?
    @State private var showArchived = false
    var body: some View {
        PageFrame {
            ScreenHeading("Family", "Switch profiles to keep each person’s records and measurements together.") {
                Button { app.newPerson() } label: { Label("Add member",systemImage:"person.badge.plus") }.buttonStyle(ActionButtonStyle())
            }
            let family = app.state.family
            let columns = app.library.active.count == 4 ? Array(repeating:GridItem(.flexible(),spacing:16),count:2) : [GridItem(.adaptive(minimum:304,maximum:590),spacing:16)]
            LazyVGrid(columns: columns,spacing:16) {
                ForEach(app.library.active) { person in
                    member(person, summary: family[person.id])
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
                GroupTitle("Family agenda") { TextAction("Care calendar",symbol:"chevron.right") { app.navigate(.planner) } }
                let rows = family.upcoming
                if rows.isEmpty { Text("No open tasks or appointments.").foregroundStyle(Palette.text) }
                else {
                    VStack(spacing: 0) {
                        ForEach(Array(rows.prefix(10))) { row in CalendarRow(row: row,owner:app.library.person(row.personID)) }
                    }
                }
            }.surface()
            Text("Everyone with access to this Mac login can view these profiles. Only keep records you have permission to manage.").smallLabel().wrapText()
        }.confirmationDialog("Archive \(retiring?.name ?? "this profile")?", isPresented: Binding(get: { retiring != nil },set: { if !$0 { retiring = nil } }), titleVisibility:.visible, presenting: retiring) { person in
            Button("Archive profile") { toggle(person) }
            Button("Cancel", role:.cancel) {}
        } message: { _ in Text("Records stay in your library. The profile is hidden from the switcher and shared agenda until restored.") }
    }
    func member(_ person: Person, summary: FamilySummary.Member) -> some View {
        let next = summary.upcoming.first { $0.isUpcoming(at:app.now) }
        let current = person.id == app.person.id
        return VStack(alignment:.leading,spacing:15) {
            HStack(spacing: 13) {
                Avatar(person: person,size:49)
                VStack(alignment:.leading,spacing:5) {
                    Text(person.name).font(.rounded(18,.bold)).lineLimit(2).help(person.name)
                    Text([person.relationship, person.age].compactMap { $0 }.joined(separator:"  ·  ")).foregroundStyle(Palette.text).lineLimit(1)
                }
                Spacer(minLength:0)
                Menu {
                    Button("Edit profile…") { app.present(.person(person)) }
                    if app.library.active.count > 1 { Button("Archive profile…") { retiring = person } }
                } label: { Image(systemName:"ellipsis.circle").font(.title3) }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .controlHelp("Profile actions for \(person.name)","Manage \(person.name)’s profile")
            }
            HStack(spacing: 14) {
                Label(summary.recordCount == 1 ? "1 record" : "\(summary.recordCount.formatted()) records",systemImage:"list.bullet")
                Label(summary.fileCount == 1 ? "1 file" : "\(summary.fileCount.formatted()) files",systemImage:"doc")
            }.smallLabel()
            Divider()
            if let next { Text("\(next.date.compactDate)  ·  \(next.title)").lineLimit(1) }
            else { Text("Nothing scheduled").foregroundStyle(Palette.text) }
            HStack {
                Button(current ? "Open overview" : "Switch profile") { app.choose(person.id) }.buttonStyle(ActionButtonStyle(filled: current,compact:true))
                Spacer()
                if current { Badge("Selected",tint:Palette.mint,symbol:"checkmark") }
            }
        }.surface().overlay(RoundedRectangle(cornerRadius:Palette.radius).strokeBorder(current ? person.tint.opacity(0.5) : .clear,lineWidth:1.2))
    }
    func toggle(_ person: Person) {
        var data = app.library
        guard let i = data.people.firstIndex(where: { $0.id == person.id }) else { return }
        data.people[i].archived.toggle()
        let identity = app.index.id
        Task { await app.commit(data, toast: person.archived ? "Profile restored" : "Profile archived", expected: identity) }
    }
}
