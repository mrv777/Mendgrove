import SwiftUI
import MendgroveCore
import UniformTypeIdentifiers

enum SectionPage: String, Identifiable, CaseIterable, Hashable {
    case home = "Overview", timeline = "Timeline", labs = "Lab results", trends = "Measurements", watch = "Watch data", documents = "Documents"
    case medications = "Medications", details = "Health details", planner = "Care calendar", family = "Family"
    case prep = "Visit prep", assistant = "Ask Mendgrove", trash = "Recently deleted", storage = "Library & backups"
    var id: Self { self }
    var symbol: String {
        switch self {
        case .home: "rectangle.grid.2x2.fill"
        case .timeline: "clock.arrow.circlepath"
        case .labs: "testtube.2"
        case .trends: "chart.xyaxis.line"
        case .watch: "applewatch"
        case .documents: "doc.on.doc.fill"
        case .medications: "pills.fill"
        case .details: "heart.text.square.fill"
        case .planner: "calendar"
        case .family: "person.2.fill"
        case .prep: "list.clipboard.fill"
        case .assistant: "sparkles"
        case .trash: "trash"
        case .storage: "externaldrive.fill"
        }
    }
    var color: Color {
        switch self {
        case .home, .trends: Palette.mint
        case .watch: Palette.green
        case .timeline, .documents, .labs: Palette.blue
        case .medications, .family: Palette.violet
        case .details, .planner: Palette.coral
        case .prep: Palette.orange
        case .assistant: Palette.indigo
        case .trash, .storage: .secondary
        }
    }
    static let primary: [Self] = [.home, .assistant, .family]
    static let records: [Self] = [.timeline, .documents, .labs, .trends, .watch]
    static let care: [Self] = [.medications, .details, .planner, .prep]

    /// Stay in the same collection, with a fresh selection for the new person.
    /// Library-wide pages, deleted items and drafts are not browsing contexts.
    var afterProfileSwitch: Self {
        switch self {
        case .timeline, .documents, .labs, .trends, .watch, .medications, .details, .planner: self
        case .home, .assistant, .family, .storage, .trash, .prep: .home
        }
    }
}

enum Panel {
    case start([URL])
    case startStudy([URL])
    case person(Person)
    case edit(Record)
    case detail(UUID, Int)
    case transfer(UUID)
    case group(ReadingSetPreset, String)
    case search
    case files([URL])
    case capture([DocumentInput])
    case folder([URL])
    case structured(URL?)
    case watchFiles([URL])
    case studyFiles([URL])
    case restore(URL?)
    case backup
    case help, glossary
    case watchHelp, shortcuts, about, updates, changes, acknowledgments
    case workout(WatchWorkout)
    case selectReadings(UUID, [ScanCandidate])
    case report(Bool)
}

struct PresentedPanel: Identifiable {
    let id = UUID()
    let value: Panel
}

struct Notice: Identifiable {
    let id = UUID()
    var message: String
    var symbol = "checkmark.circle.fill"
}

@MainActor @Observable
final class Session {
    let repo: Repository
    let previewOnly: Bool
    var state: LoadedLibrary
    // A library can have only one writer. Selecting another person may
    // supersede a selection but can never race an open, save, or restore.
    enum Phase: Equatable {
        case notStarted, starting, unavailable(String), ready
        case selecting(UUID), committing, replacing(LibraryChange)
        enum LibraryChange: Equatable { case opening, creating, sample, restoring }
    }
    private(set) var phase: Phase = .notStarted
    var loading: Bool { phase == .notStarted || phase == .starting }
    var startupDone: Bool { phase != .notStarted }
    var startupError: String? {
        if case .unavailable(let reason) = phase { return reason }
        return nil
    }
    var changingProfile: Bool {
        if case .selecting = phase { return true }
        return false
    }
    var saving: Bool {
        switch phase {
        case .committing, .replacing: true
        default: false
        }
    }
    var selectedPage = SectionPage.home
    var columnVisibility: NavigationSplitViewVisibility = .all
    var focusLab: UUID?
    var firstReport: UUID?
    var secondReport: UUID?
    var watchEnd: Date?
    var focusMetric: MetricKey?
    var timelineFilter: Kind?
    var calendarView = CalendarViewState()
    var assistantSources: Set<UUID> = []
    var askLaunch: AskLaunch?
    var pageToken = UUID()
    var panels: [PresentedPanel] = []
    var notice: Notice?
    var alert: String?
    private var queuedFiles: [URL] = []
    var now = Date.now
    @ObservationIgnored var drafts = WorkingDrafts()
    @ObservationIgnored let overviewAssistant: OverviewAssistant
    @ObservationIgnored var previewCache = PreviewCache()
    @ObservationIgnored private var clearNotice: Task<Void, Never>?
    @ObservationIgnored private var selections: Task<Void, Never>?

    let preferences: UserDefaults?
    init(repo: Repository = Repository(), preferences:UserDefaults? = .standard, initial:LoadedLibrary? = nil, previewOnly:Bool = false) {
        self.previewOnly = previewOnly
        // The preview never enumerates, opens or stores personal libraries.
        // Its bundle also has a separate UserDefaults domain and no document types.
        self.repo = previewOnly ? Repository(directory:FileManager.default.temporaryDirectory
            .appendingPathComponent("MendgrovePreview-\(UUID())",isDirectory:true)) : repo
        self.preferences = preferences
        self.overviewAssistant = OverviewAssistant(preferences:preferences)
        let start = previewOnly ? nil : initial
        state = start ?? LoadedLibrary(library: Library(people: [Person("New profile")]))
        if start != nil { phase = .ready }
    }

    var person: Person { state.selected }
    var library: Library { state.library }
    var index: RecordsIndex { state.index }
    var isSample: Bool { state.isSample }
    var showSheet: Bool { !panels.isEmpty }
    var sheetWindows: Set<ObjectIdentifier> = []
    var commandsDisabled: Bool {
        phase != .ready || showSheet || alert != nil || !sheetWindows.isEmpty
    }
    func go(_ page: SectionPage) {
        guard selectedPage != page else { return }
        navigate(page)
    }
    func switchProfile(_ id: UUID) {
        guard !showSheet, sheetWindows.isEmpty, person.id != id || changingProfile else { return }
        choose(id, page:selectedPage.afterProfileSwitch)
    }
    var persistentID: String? { state.url?.lastPathComponent }
    var hasUserLibrary: Bool { !previewOnly && (try? repo.locations().isEmpty) == false }

    func start() async {
        guard phase == .notStarted else { return }
        phase = .starting
        do {
            let forceSample = previewOnly || CommandLine.arguments.contains("--sample")
            if !forceSample, let url = try repo.current() {
                let selected = preferences?.string(forKey: "profile-" + url.lastPathComponent).flatMap(UUID.init(uuidString:))
                state = try await repo.open(url, selectedID: selected)
            } else {
                state = await Task.detached(priority: .userInitiated) { Samples.family() }.value
            }
            phase = .ready
        } catch { phase = .unavailable(error.localizedDescription) }
        // A backup opened in Finder may be the way out of a failed startup.
        if !queuedFiles.isEmpty {
            let urls = queuedFiles
            queuedFiles = []
            receive(urls)
        }
    }

    func navigate(_ page: SectionPage, metric: MetricKey? = nil, filter: Kind? = nil, assistant: Set<UUID> = [], lab: UUID? = nil) {
        selectedPage = page; focusLab = lab; focusMetric = metric; timelineFilter = filter
        firstReport = nil; secondReport = nil; watchEnd = nil
        calendarView = CalendarViewState()
        assistantSources = assistant; askLaunch = nil
        pageToken = UUID()
    }
    func ask(_ question:String = "", records:Set<UUID> = [],page:Int? = nil, submit:Bool = false, draft:Bool = false) {
        dismiss()
        navigate(.assistant,assistant:records)
        askLaunch = AskLaunch(question:question,page:page,submit:submit,draft:draft)
    }
    func askLabs(_ report:LabReport,comparison:LabReport? = nil) {
        dismiss()
        navigate(.assistant)
        let scope = AskScope(report:report,comparison:comparison)
        askLaunch = AskLaunch(question:comparison == nil ? "Summarize this lab report." : "What changed between these two lab reports?",
                              submit:true,report:scope)
    }
    func openLabs(_ primary:UUID, comparing other:UUID? = nil) {
        navigate(.labs); firstReport = primary; secondReport = other
    }
    func openFamilyCalendar() {
        navigate(.planner)
        if library.active.count > 1 { calendarView.scope = .family }
    }
    func openWatch(through date:Date) {
        navigate(.watch); watchEnd = date
    }
    private func previewNotice() {
        alert = "This preview uses fictional records. Open Mendgrove to import files or manage your library."
    }
    private func canPresent(_ value:Panel) -> Bool {
        guard previewOnly else { return true }
        switch value {
        case .start, .startStudy, .files, .folder, .studyFiles, .watchFiles, .structured, .capture, .restore, .backup:
            previewNotice()
            return false
        default: return true
        }
    }
    func present(_ value: Panel) {
        if canPresent(value) { panels = [PresentedPanel(value:value)] }
    }
    func push(_ value: Panel) {
        if canPresent(value) { panels.append(PresentedPanel(value:value)) }
    }
    func back() { if !panels.isEmpty { panels.removeLast() } }
    func dismiss() { panels = [] }
    func show(_ row: Record, page: Int? = nil) {
        let page = page ?? row.startingPage
        if row.personID == person.id { present(.detail(row.id, page)) }
        else {
            let origin: SectionPage = selectedPage == .family || selectedPage == .planner ? selectedPage : .home
            choose(row.personID, page:origin, panel:.detail(row.id, page))
        }
    }
    func new(_ kind: Kind, date: Date = .now, source: Record? = nil, page: Int? = nil, metric: Record? = nil) {
        if kind == .document { chooseFiles(); return }
        var row = Record(kind, person: person.id, date: date)
        if let source { row.sourceID = source.id; row.sourcePage = page; row.source = source.source; row.date = source.date }
        if let source, source.detail == "Lab report", kind == .measurement || kind == .labText { row.lab = LabInfo(source.title) }
        if let metric {
            row.title = metric.title; row.source = metric.source
            if let lab = metric.lab { row.lab = LabInfo(lab.panel,calculated:lab.calculated,method:lab.method) }
            if let reading = metric.reading { row.reading = Reading(.nan, reading.unit) }
        }
        if showSheet { push(.edit(row)) } else { present(.edit(row)) }
    }
    func addLab() {
        var result = Record(.measurement,person:person.id)
        result.lab = LabInfo("Lab results")
        present(.edit(result))
    }
    func newPerson() {
        if isSample && !previewOnly { present(.start([])) }
        else { present(.person(Person(relationship: "", color: library.people.count % Palette.colors.count))) }
    }

    func celebrate(_ message: String, icon: String = "checkmark.circle.fill") {
        clearNotice?.cancel()
        notice = Notice(message: message, symbol: icon)
        clearNotice = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(3.5)); self?.notice = nil } catch {}
        }
    }
    func fail(_ error: Error) {
        guard !(error is CancellationError) else { return }
        alert = error.localizedDescription
    }

    func choose(_ id: UUID, page: SectionPage = .home, panel: Panel? = nil, question:String? = nil) {
        guard phase == .ready || changingProfile, let target = library.person(id), !target.archived else { return }
        dismiss()
        selections?.cancel()
        phase = .selecting(id)
        // A shared agenda remains shared when opening another member’s item.
        // Switching via the profile picker always starts a personal view.
        let sharedCalendar = selectedPage == .planner && page == .planner &&
            calendarView.scope == .family && panel != nil ? calendarView : nil
        let snapshot = state
        selections = Task {
            let next = await snapshot.selecting(id)
            guard !Task.isCancelled, phase == .selecting(id) else { return }
            state = next
            if let name = persistentID { preferences?.set(id.uuidString, forKey: "profile-" + name) }
            navigate(page)
            if let sharedCalendar { calendarView = sharedCalendar }
            if page == .assistant,let question { askLaunch = AskLaunch(question:question) }
            phase = .ready
            selections = nil
            if let panel { present(panel) }
        }
    }

    /// Only publish a new snapshot after the entire write succeeds.
    @discardableResult
    func commit(_ library: Library, adding: [UUID: Data] = [:], selecting id: UUID? = nil, toast: String? = nil, expected:UUID? = nil) async -> Bool {
        guard phase == .ready else { return false }
        if let expected, expected != state.index.id { fail(LibraryError.stale); return false }
        phase = .committing
        defer { phase = .ready }
        do {
            let prev = person.id
            state = try await state.replacing(library, selecting: id, adding: adding)
            overviewAssistant.clear()
            if prev != person.id {
                if let name = persistentID { preferences?.set(person.id.uuidString, forKey: "profile-" + name) }
                navigate(.home)
            }
            if let toast { celebrate(isSample ? toast + " · Sample only" : toast) }
            return true
        } catch { fail(error); return false }
    }
    func save(_ row: Record, close: Bool = false, toast: String? = nil) {
        guard !saving else { return }
        var data = library
        data.upsert(row)
        let identity = index.id
        Task { if await commit(data, toast: toast, expected:identity), close { back() } }
    }
    func complete(_ row: Record) {
        var data = library
        do { try data.setCompleted(row.id, done: row.completed == nil) } catch { fail(error); return }
        let identity = index.id
        let message: String
        if row.kind.isPlanned {
            if row.completed == nil { message = row.nextID == nil && data.record(row.id)?.nextID != nil ? "Completed · Next occurrence added" : "Completed" }
            else { message = row.nextID == nil ? "Reopened" : "Reopened · Next occurrence kept" }
        } else { message = row.completed == nil ? "Marked inactive" : "Marked active" }
        Task { await commit(data, toast:message,expected:identity) }
    }
    func trash(_ row: Record) {
        var changed = row
        changed.deleted = .now
        var data = library
        data.upsert(changed)
        let identity = index.id
        Task { if await commit(data, toast: "Moved to Recently deleted",expected:identity) { dismiss() } }
    }
    func pin(_ key: MetricKey) {
        var data = library
        guard let i = data.people.firstIndex(where: { $0.id == person.id }) else { return }
        data.people[i].pins = index.pins
        let pinned = data.people[i].pins.contains(key)
        data.people[i].pins.removeAll { $0 == key }
        if !pinned { data.people[i].pins.insert(key, at: 0) }
        let identity = index.id
        Task { await commit(data, toast: pinned ? "Unpinned" : "Pinned to overview",expected:identity) }
    }

    /// Replace the contents of an open sheet in the very same update that
    /// installs its destination. No timer, dismiss/reopen gap or lost captures.
    func activate(_ next: LoadedLibrary, reviewing panel: Panel? = nil) async {
        selections?.cancel()
        selections = nil
        let previous = state.store
        overviewAssistant.clear()
        previewCache = PreviewCache()
        drafts = WorkingDrafts()
        state = next
        navigate(.home)
        panels = panel.map { [PresentedPanel(value:$0)] } ?? []
        phase = .ready
        if let previous, previous !== next.store { await previous.close() }
    }

    private func replaceLibrary(_ change: Phase.LibraryChange, review: Panel? = nil, notice: String? = nil,
                                load: @escaping @MainActor () async throws -> LoadedLibrary) {
        guard phase == .ready || startupError != nil else { return }
        if previewOnly, change != .sample { return }
        let before = phase
        phase = .replacing(change)
        Task {
            do {
                let next = try await load()
                await activate(next,reviewing:review)
                if let notice, state.index.id == next.index.id { celebrate(notice) }
            } catch {
                phase = before
                fail(error)
            }
        }
    }
    func createLibrary(_ first: Person, pending: IncomingRecords) {
        let review = pending.review
        replaceLibrary(.creating,review:review,notice:review == nil ? "Your library is ready":nil) { [repo] in
            try await repo.create(first)
        }
    }
    func open(_ url: URL) {
        let selected = preferences?.string(forKey:"profile-" + url.lastPathComponent).flatMap(UUID.init(uuidString:))
        replaceLibrary(.opening,notice:"Library opened") { [repo] in try await repo.open(url,selectedID:selected) }
    }
    func useSample() {
        replaceLibrary(.sample) {
            await Task.detached(priority:.userInitiated) { Samples.family() }.value
        }
    }
    func restore(_ verified:VaultStore) async throws {
        guard !previewOnly, phase == .ready || startupError != nil else { throw LibraryError.stale }
        let before = phase
        phase = .replacing(.restoring)
        do {
            let next = try await repo.restore(verified:verified)
            await activate(next)
            if state.index.id == next.index.id { celebrate("Library restored") }
        } catch {
            phase = before
            throw error
        }
    }
    func receiveCapture(_ inputs:[DocumentInput]) {
        guard !inputs.isEmpty, !commandsDisabled else { return }
        present(.capture(inputs))
    }
    func chooseStudy() {
        guard !previewOnly else { previewNotice(); return }
        let files = Panels.open("Select a CT folder, DICOM slices or a Mendgrove study ZIP",multiple:true,folders:true)
        if !files.isEmpty { present(isSample ? .startStudy(files) : .studyFiles(files)) }
    }
    func chooseFiles() {
        guard !previewOnly else { previewNotice(); return }
        let files = Panels.open("Import records", multiple:true,folders:true)
        if !files.isEmpty { receive(files) }
    }
    func receive(_ files: [URL]) {
        guard !files.isEmpty else { return }
        if previewOnly { previewNotice(); return }
        if loading { queuedFiles += files; return }
        guard !showSheet && !saving && !changingProfile && sheetWindows.isEmpty else {
            alert = "Finish the current change before importing files."
            return
        }
        if files.contains(where: LibraryFiles.isBackup) {
            guard files.count == 1 else { alert = "Restore one Mendgrove backup at a time."; return }
            present(.restore(files[0]))
        } else if isSample {
            present(.start(files))
        } else if let review = IncomingRecords.files(files).review {
            present(review)
        }
    }
}

extension Record {
    var startingPage:Int { (document?.study?.count ?? 0) / 2 + 1 }
}

@MainActor enum Panels {
    static func open(_ title: String, multiple: Bool = false, types: [UTType] = [], folders:Bool = false) -> [URL] {
        let panel = NSOpenPanel()
        panel.title = title; panel.canChooseDirectories = folders; panel.allowsMultipleSelection = multiple
        if !types.isEmpty { panel.allowedContentTypes = types }
        return panel.runModal() == .OK ? panel.urls : []
    }
    static func save(_ name: String, type: UTType? = nil, title: String = "Export") -> URL? {
        let panel = NSSavePanel()
        panel.title = title; panel.prompt = title; panel.nameFieldStringValue = (name as NSString).lastPathComponent
        if let type { panel.allowedContentTypes = [type] }
        panel.canCreateDirectories = true
        return panel.runModal() == .OK ? panel.url : nil
    }
    static func copy(_ value: String) {
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(value, forType: .string)
    }
    static func export(_ data: Data, name: String, type: UTType? = nil, app: Session) {
        guard let url = save(name, type: type) else { return }
        Task {
            do {
                try await OriginalExport.write(data, to:url, libraries:app.repo.directory, active:app.state.url)
                app.celebrate("Exported \(url.lastPathComponent)")
            } catch { app.fail(error) }
        }
    }
}

@MainActor enum CalendarExport {
    static func save(_ row: Record, app: Session) {
        Panels.export(CalendarEvent.data(row), name:"Event.ics", type: UTType(filenameExtension:"ics"), app:app)
    }
}
