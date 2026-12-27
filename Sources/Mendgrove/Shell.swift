import SwiftUI
import MendgroveCore
import UniformTypeIdentifiers

@main
struct EntryPoint {
    @MainActor static func main() {
        #if DEBUG
        if CommandLine.arguments.contains("--sample"),CommandLine.arguments.contains("--window-check") {
            WindowCheck.arm()
        }
        if CommandLine.arguments.contains("--review") {
            ReviewRunner.start()
            return
        }
        #endif
        MendgroveApp.main()
    }
}

struct MendgroveApp: App {
    @Environment(\.openWindow) private var openWindow
    @Environment(\.scenePhase) private var appPhase
    @State private var app: Session = {
        #if DEBUG
        let args = CommandLine.arguments
        if args.contains("--sample") && args.contains("--window-check") { return ReviewRunner.sampleSession() }
        #endif
        return Session(previewOnly:AppBuild.previewOnly)
    }()
    @StateObject private var menus = MenuState()
    @AppStorage("appearance") var appearance = "System"
    var body: some Scene {
        Window(AppBuild.name, id: "main") {
            AppRoot().environment(app)
                .defaultAppStorage(app.preferences ?? .standard)
                .onChange(of:CommandStatus(app), initial:true) { _,next in menus.publish(next) }
                .preferredColorScheme(appearance == "Light" ? .light : appearance == "Dark" ? .dark : nil)
                .tint(Palette.mint)
                .task {
                    await app.start()
                    #if DEBUG
                    if CommandLine.arguments.contains("--window-check"), CommandLine.arguments.contains("--sample") {
                        await WindowCheck.run(app)
                    }
                    #endif
                }
                .onOpenURL { url in if url.isFileURL { app.receive([url]) } }
                .frame(minWidth: 954, minHeight: 640)
        }
        .defaultLaunchBehavior(.presented)
        .onChange(of: appPhase, initial: true) {
            // A background launch can skip presentation of the single window.
            // Request that same scene once the launch event has been delivered.
            if !app.startupDone {
                Task { @MainActor in
                    await Task.yield()
                    if !app.startupDone && NSApp.windows.allSatisfy({ !$0.canBecomeMain }) {
                        openWindow(id: "main")
                    }
                }
            }
        }
        .defaultSize(width: 1280, height: 860)
        .windowResizability(.contentMinSize)
        .windowToolbarStyle(.unified)
        .commands {
            SidebarCommands()
            MendgroveCommands(app:app,menus:menus)
        }
    }
}

struct AppRoot: View {
    @Environment(Session.self) private var app
    @State private var isTargeted = false
    @Environment(\.scenePhase) private var phase
    var body: some View {
        @Bindable var app = app
        Group {
            if app.loading {
                VStack(spacing: 18) { MendgroveLogo(side: 76); ProgressView().controlSize(.small) }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error = app.startupError {
                VStack(spacing: 20) {
                    EmptyMessage("externaldrive.badge.exclamationmark", "Couldn’t open your library", error) {
                        Button("Choose a library") {
                            if let url = Panels.open("Select a library").first { app.present(.restore(url)) }
                        }
                        Button("Restore backup…") { app.present(.restore(nil)) }.buttonStyle(.borderedProminent)
                        Button("New library…") { app.present(.start([])) }
                    }
                    if let locations = try? app.repo.locations() {
                        ForEach(locations) { location in Button(location.display) { app.open(location.url) } }
                    }
                }.frame(maxWidth: .infinity,maxHeight: .infinity)
            } else {
                NavigationSplitView(columnVisibility: $app.columnVisibility) {
                    Sidebar().navigationSplitViewColumnWidth(min: 206, ideal: 230, max: 255)
                } detail: {
                    ZStack {
                        Palette.canvas.ignoresSafeArea()
                        if app.changingProfile { ProgressView() }
                        else { ContentPage().id(app.pageToken) }
                    }
                    .navigationTitle(app.selectedPage.rawValue)
                    .navigationSubtitle(app.isSample ? "Sample · \(app.person.name)" : app.person.name)
                    .toolbar { AppTools() }
                }.navigationSplitViewStyle(.balanced)
                    .disabled(app.saving || app.changingProfile)
                    .dropDestination(for: URL.self) { items, _ in
                        guard items.allSatisfy(\.isFileURL) && !items.isEmpty else { return false }
                        app.receive(items); return true
                    } isTargeted: { isTargeted = $0 }
            }
        }
        .overlay {
            if isTargeted {
                RoundedRectangle(cornerRadius: 22).fill(Palette.mint.opacity(0.10)).strokeBorder(Palette.mint, style: StrokeStyle(lineWidth: 3, dash: [8,6]))
                    .padding(12).overlay {
                        Label("Import for \(app.person.name)",systemImage: "tray.and.arrow.down").font(.headline)
                            .padding(20).background(.regularMaterial,in:Capsule())
                    }.allowsHitTesting(false)
            }
        }
        .overlay(alignment: .bottom) {
            if let notice = app.notice, !app.showSheet {
                Label(notice.message, systemImage: notice.symbol).font(.system(size: 13, weight: .medium))
                    .lineLimit(2).padding(.horizontal, 21).padding(.vertical, 12)
                    .background(.regularMaterial, in: Capsule()).shadow(color: .black.opacity(0.09), radius: 9, y: 4)
                    .padding(.bottom, 22).transition(.opacity).allowsHitTesting(false)
            }
        }
        .animation(.easeOut(duration: 0.17), value: app.notice?.id)
        .alert("Mendgrove", isPresented: Binding(get: { app.alert != nil && !app.showSheet },set:{ if !$0 { app.alert = nil } })) {
            Button("OK") { app.alert = nil }
        } message: { Text(app.alert ?? "") }
        .sheet(isPresented: Binding(get:{ app.showSheet }, set:{ if !$0 { app.dismiss() } })) {
            PanelHost().environment(app).tint(Palette.mint)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willBeginSheetNotification)) { note in
            if let parent = note.object as? NSWindow { app.sheetWindows.insert(ObjectIdentifier(parent)) }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEndSheetNotification)) { note in
            if let parent = note.object as? NSWindow { app.sheetWindows.remove(ObjectIdentifier(parent)) }
        }
        .onChange(of: phase) { _, value in if value == .active { app.now = .now } }
        .onReceive(Timer.publish(every: 60, on: .main, in: .common).autoconnect()) { time in
            if phase == .active { app.now = time }
        }
    }
}

struct Sidebar: View {
    @Environment(Session.self) private var app
    @State private var profiles = false
    var body: some View {
        GeometryReader { geo in
            let room = geo.size.height + (app.isSample ? 0 : 71) - (app.index.trash.isEmpty ? 0 : 36)
            sidebar(compact: room < 766, small: room < 704)
        }
    }
    private func sidebar(compact: Bool, small: Bool) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                MendgroveLogo(side: small ? 25 : 29)
                Text("Mendgrove").font(.rounded(23,.bold)).tracking(-0.5).foregroundStyle(Palette.ink)
                Spacer()
            }.padding(.horizontal, 22).padding(.top, small ? 4 : 10).padding(.bottom, compact ? 9 : 16)
            Button { profiles.toggle() } label: {
                HStack(spacing: 10) {
                    Avatar(person: app.person, size: small ? 31 : 37)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(app.person.name).font(.system(size: 13.5, weight: .semibold)).lineLimit(1)
                        Text(app.person.relationship).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 2)
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 11,weight:.semibold)).foregroundStyle(.secondary)
                }.padding(small ? 7 : 10).contentShape(Rectangle()).background(.primary.opacity(0.046),in:RoundedRectangle(cornerRadius: 15,style: .continuous))
            }.clickable().help("\(app.person.name) · Switch profiles or manage your family").accessibilityLabel("Switch profile, \(app.person.name), \(app.person.relationship)").padding(.horizontal, 13).padding(.bottom,small ? 0 : 7)
                .popover(isPresented: $profiles, arrowEdge: .trailing) {
                    ProfileMenu(isPresented: $profiles).environment(app)
                }
            ScrollViewReader { proxy in
                List(selection: Binding<SectionPage?>(get: { app.selectedPage }, set: { if let page = $0, page != app.selectedPage { app.navigate(page) } })) {
                    if small {
                        ForEach(SectionPage.primary + SectionPage.records + SectionPage.care) { page in
                            let groupStart = page == SectionPage.records.first || page == SectionPage.care.first
                            item(page,compact:true)
                                .listRowInsets(EdgeInsets(top:groupStart ? 6 : 1,leading:6,bottom:1,trailing:6))
                        }
                    } else {
                        ForEach(SectionPage.primary) { page in item(page,compact:compact) }
                        Section("Records") {
                            ForEach(SectionPage.records) { page in item(page,compact:compact) }
                        }
                        Section("Care") {
                            ForEach(SectionPage.care) { page in item(page,compact:compact) }
                        }
                    }
                }.listStyle(.sidebar).scrollContentBackground(.hidden)
                .environment(\.defaultMinListRowHeight, small ? 23 : compact ? 27 : 31)
                .controlSize(small ? .small : .regular)
                .onChange(of:app.selectedPage,initial:true) { _,page in
                    if page != .trash && page != .storage { proxy.scrollTo(page) }
                }
            }
            VStack(spacing: 6) {
                if app.previewOnly {
                    VStack(alignment:.leading,spacing:6) {
                        Label("Sample preview",systemImage:"person.2.fill").font(.system(size:13,weight:.semibold))
                        Text("Edits reset when you quit.").smallLabel().lineLimit(1).minimumScaleFactor(0.9)
                        if !small || app.index.trash.isEmpty {
                            TextAction("What’s new",symbol:"chevron.right") { app.present(.changes) }
                        }
                    }.frame(maxWidth:.infinity,alignment:.leading).padding(compact ? 9 : 13)
                        .background(Palette.mint.opacity(0.075),in:RoundedRectangle(cornerRadius:15))
                } else if app.isSample && small && !app.index.trash.isEmpty {
                    Button { leaveSample() } label: {
                        Text(app.hasUserLibrary ? "Leave sample" : "Start my library").frame(maxWidth:.infinity)
                    }.buttonStyle(ActionButtonStyle(compact:true))
                        .help("Leave the sample. Its changes are temporary.")
                } else if app.isSample {
                    VStack(alignment: .leading, spacing: compact ? 6 : 8) {
                        if compact {
                            Text("Sample · Changes aren’t saved").font(.system(size:11.5,weight:.medium)).foregroundStyle(Palette.text).lineLimit(1).minimumScaleFactor(0.90)
                        } else {
                            Label("Sample family",systemImage: "person.2").font(.system(size: 13,weight: .semibold))
                            Text("Changes here are temporary.").font(.system(size: 11.5)).foregroundStyle(Palette.text).wrapText()
                        }
                        Button { leaveSample() } label: {
                            Text(app.hasUserLibrary ? "Open my library" : "Start my library").frame(maxWidth: .infinity)
                        }.buttonStyle(ActionButtonStyle(compact: true))
                    }.padding(compact ? 8 : 13).background(Palette.mint.opacity(0.075), in: RoundedRectangle(cornerRadius: 17))
                        .padding(.bottom, 3)
                }
                if !app.index.trash.isEmpty { bottomItem(.trash) }
                bottomItem(.storage)
            }.padding(.horizontal, 13).padding(.bottom, small ? 5 : 13)
        }
    }
    private func leaveSample() {
        if let url = try? app.repo.current() { app.open(url) } else { app.present(.start([])) }
    }
    func item(_ page: SectionPage, compact:Bool) -> some View {
        Label {
            Text(page.rawValue).font(.system(size: 14, weight: app.selectedPage == page ? .semibold : .regular)).foregroundStyle(Palette.ink)
        } icon: {
            Image(systemName: page.symbol).font(.system(size: 15, weight:.medium)).foregroundStyle(app.selectedPage == page ? Palette.mint : page.color).frame(width: 20)
        }.padding(.vertical, compact ? 1 : 3).tag(page).id(page).help(page.helpTag)
    }
    func bottomItem(_ page: SectionPage) -> some View {
        Button { app.go(page) } label: {
            HStack(spacing: 10) {
                Image(systemName: page.symbol).frame(width: 18)
                Text(page.rawValue).font(.system(size: 13, weight: .medium))
                Spacer()
                if page == .trash { Text("\(app.index.trash.count)").foregroundStyle(.secondary) }
            }.padding(.horizontal, 9).frame(height: 30).foregroundStyle(app.selectedPage == page ? Palette.mint : Palette.text)
                .background(app.selectedPage == page ? Palette.mint.opacity(0.11) : .clear, in: RoundedRectangle(cornerRadius: 10))
        }.clickable().help(page.helpTag)
    }
}

struct ProfileMenu: View {
    @Environment(Session.self) var app
    @Binding var isPresented: Bool
    @State private var query = ""

    var body: some View {
        let members = app.library.active
        let results = Self.matches(members,query:query)
        VStack(alignment:.leading,spacing:5) {
            Text("Switch profile").font(.headline).padding(.horizontal,8).padding(.vertical,6)
            if members.count > 6 {
                TextField("Find a person",text:$query)
                    .textFieldStyle(.roundedBorder).padding(.horizontal,5)
                    .onSubmit { if results.count == 1, let person = results.first { open(person) } }
            }
            if members.count > 6 {
                ScrollView {
                    LazyVStack(spacing:2) {
                        if results.isEmpty { Text("No matching profiles").foregroundStyle(Palette.text).padding() }
                        ForEach(results) { person in row(person) }
                    }
                }.frame(height:310)
            } else {
                VStack(spacing:2) {
                    ForEach(members) { person in row(person) }
                }
            }
            Divider()
            Button { isPresented = false; app.newPerson() } label: {
                Label("Add family member",systemImage:"person.badge.plus")
                    .frame(maxWidth:.infinity,alignment:.leading).padding(7)
            }.clickable()
            Button { isPresented = false; app.go(.family) } label: {
                Label("Manage family",systemImage:"person.2")
                    .frame(maxWidth:.infinity,alignment:.leading).padding(7)
            }.clickable()
        }.frame(width:264).padding(11)
    }

    static func matches(_ members:[Person], query:String) -> [Person] {
        let key = query.keyForm
        guard !key.isEmpty else { return members }
        return members.filter { $0.name.keyForm.contains(key) || $0.relationship.keyForm.contains(key) }
    }

    private func open(_ person:Person) {
        isPresented = false
        app.switchProfile(person.id)
    }

    private func row(_ person:Person) -> some View {
        let selected = person.id == app.person.id
        let subtitle = [person.relationship,person.age].compactMap { $0 }.joined(separator:"  ·  ")
        return Button { open(person) } label: {
            HStack(spacing:10) {
                Avatar(person:person,size:35)
                VStack(alignment:.leading,spacing:3) {
                    Text(person.name).font(.system(size:13,weight:.semibold)).lineLimit(2).wrapText()
                    Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength:1)
                if selected { Image(systemName:"checkmark").foregroundStyle(Palette.mint).fontWeight(.bold) }
            }.padding(7)
        }.clickable()
            .accessibilityAddTraits(selected ? .isSelected : [])
            .help(selected ? "\(person.name) is the current profile" :
                "Open \(person.name)’s \(app.selectedPage.afterProfileSwitch.rawValue.lowercased())")
    }
}

struct AppTools: ToolbarContent {
    @Environment(Session.self) var app
    var body: some ToolbarContent {
        if app.columnVisibility == .detailOnly && app.selectedPage != .assistant {
            ToolbarItem(placement: .primaryAction) {
                Button { app.go(.assistant) } label: { Label("Ask Mendgrove",systemImage:"sparkles") }
                    .help("Ask about \(app.person.name)’s records (⌘J)")
            }
        }
        ToolbarItem(placement: .primaryAction) {
            Button { app.present(.search) } label: { Label("Search",systemImage:"magnifyingglass").labelStyle(.titleAndIcon) }
                .help("Search \(app.person.name)’s records (⌘K)")
        }
        if !app.previewOnly {
            ToolbarItem(placement: .primaryAction) {
                Button { app.chooseFiles() } label: { Label("Import",systemImage:"square.and.arrow.down").labelStyle(.titleAndIcon) }
                    .help("Import documents and data for \(app.person.name) (⌘I)")
            }
        }
        ToolbarItem(placement: .primaryAction) {
            Menu {
                Section(app.isFamilyCalendar ? "Add a record" : "For \(app.person.name)") {
                    ForEach([Kind.note, .visit, .appointment, .reminder, .medication, .symptom]) { kind in
                        add(kind)
                    }
                }
                Section {
                    add(.measurement)
                    Button { app.addLab() } label: { Label("Lab result",systemImage:SectionPage.labs.symbol) }
                    Menu {
                        Button { app.present(.group(.pressure,"")) } label: { Label("Blood pressure and pulse",systemImage:"heart.fill") }
                        Button { app.present(.group(.custom,"")) } label: { Label("Multiple measurements",systemImage:"tablecells") }
                        add(.labText)
                    } label: { Label("More readings",systemImage:"chart.xyaxis.line") }
                    Menu {
                        ForEach(Kind.health.filter { ![.note,.symptom,.visit].contains($0) }) { kind in add(kind) }
                    } label: { Label("Health details",systemImage:SectionPage.details.symbol) }
                }
                Divider()
                if !app.previewOnly {
                    Button { app.chooseFiles() } label: { Label("Import files…",systemImage:"square.and.arrow.down") }
                }
                Button { app.newPerson() } label: { Label("Family member…",systemImage:"person.badge.plus") }
            } label: { Label("Add",systemImage:"plus").labelStyle(.titleAndIcon) }
                .help(app.isFamilyCalendar ? "Choose a person for appointments and tasks. Other records go to \(app.person.name)." :
                      "Add to \(app.person.name)’s records")
        }
    }

    @ViewBuilder private func add(_ kind:Kind) -> some View {
        if kind.isPlanned && app.isFamilyCalendar {
            Menu {
                PlanOwners(profiles:app.profileChoices) { app.addPlan(kind,for:$0) }
            } label: { Label(kind.label,systemImage:kind.symbol) }
        } else {
            Button { app.addFromMenu(kind) } label: { Label(kind.label,systemImage:kind.symbol) }
        }
    }
}

struct ContentPage: View {
    @Environment(Session.self) var app
    @ViewBuilder var body: some View {
        switch app.selectedPage {
        case .home: Overview()
        case .timeline: TimelinePage()
        case .trends: TrendsPage()
        case .labs: LabResultsPage(first:app.firstReport,second:app.secondReport)
        case .watch: WatchPage(through:app.watchEnd)
        case .documents: DocumentsPage()
        case .medications: MedicationPage()
        case .details: HealthPage()
        case .planner: CarePage()
        case .family: FamilyPage()
        case .prep: VisitPage()
        case .assistant: AssistantPage()
        case .trash: TrashPage()
        case .storage: StoragePage()
        }
    }
}

struct PanelHost: View {
    @Environment(Session.self) var app
    var body: some View {
        Group {
            if let top = app.panels.last {
                panel(top.value).id(top.id)
                    .disabled(app.saving)
                    .interactiveDismissDisabled(app.saving)
                    .alert("Mendgrove", isPresented: Binding(get: { app.alert != nil },set:{ if !$0 { app.alert = nil } })) {
                        Button("OK") { app.alert = nil }
                    } message: { Text(app.alert ?? "") }
            }
        }
    }
    @ViewBuilder func panel(_ value: Panel) -> some View {
        switch value {
        case .start(let files): StartLibrary(pending:.files(files))
        case .person(let person): PersonEditor(person: person)
        case .edit(let record): RecordEditor(record: record)
        case .transfer(let id): TransferPanel(id:id)
        case .group(let preset,let source): ReadingSetEditor(preset:preset,source:source)
        case .detail(let id, let page):
            if let record = app.index.byID[id] {
                if let document = record.document, let study = document.study {
                    StudyViewer(record:record,document:document,info:study,initialPage:page)
                } else if record.document != nil { DocumentViewer(record: record, initialPage: page) }
                else { RecordDetail(record: record) }
            } else { Button("Close") { app.dismiss() }.padding() }
        case .search: SearchPanel()
        case .files(let urls): ImportPanel(inputs: urls.map(DocumentInput.file))
        case .folder(let urls): FolderRouter(urls:urls)
        case .studyFiles(let urls): StudyImportPanel(urls:urls)
        case .startStudy(let files): StartLibrary(pending:.study(files))
        case .capture(let items):
            if app.isSample { StartLibrary(pending:.captures(items)) }
            else { ImportPanel(inputs:items) }
        case .structured(let url): StructuredReview(url: url)
        case .watchFiles(let files): StructuredReview(url:nil,watchFiles:files)
        case .restore(let url): RestorePanel(url: url)
        case .backup: BackupPanel()
        case .help: HelpPanel()
        case .glossary: GlossaryPanel()
        case .watchHelp: HelpPanel(watches:true)
        case .shortcuts: HelpPanel(shortcuts:true)
        case .about: AboutPanel()
        case .updates: UpdatesPanel()
        case .changes: ChangesPanel()
        case .acknowledgments: CreditsPanel()
        case .workout(let workout): WorkoutPanel(workout:workout)
        case .selectReadings(let id, let candidates): ReadingReview(sourceID: id, candidates: candidates)
        case .report(let emergency): PrintPanel(emergency: emergency)
        }
    }
}
