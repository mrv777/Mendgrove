import AppKit
import SwiftUI
import MendgroveCore

extension SectionPage {
    /// Explicit assignments keep shortcuts stable when a sidebar section moves.
    var shortcut: KeyboardShortcut? {
        switch self {
        case .home: KeyboardShortcut("1")
        case .timeline: KeyboardShortcut("2")
        case .trends: KeyboardShortcut("3")
        case .documents: KeyboardShortcut("4")
        case .medications: KeyboardShortcut("5")
        case .details: KeyboardShortcut("6")
        case .planner: KeyboardShortcut("7")
        case .family: KeyboardShortcut("8")
        case .prep: KeyboardShortcut("9")
        case .watch: KeyboardShortcut("0")
        case .labs: KeyboardShortcut("l",modifiers:[.command,.option])
        case .assistant: KeyboardShortcut("j")
        default: nil
        }
    }
}

// Commands need the last visible window's selection even when no window is
// key, for example on launch, while switching apps or after closing a window.
@MainActor final class MenuState:ObservableObject {
    @Published var snapshot:CommandStatus?
    func publish(_ next:CommandStatus) {
        if next != snapshot { snapshot = next }
    }
}

/// A menu needs a name and stable identity. Leave profile photos and
/// health details out of the snapshot compared on each window update.
struct ProfileChoice: Identifiable, Equatable {
    let id:UUID
    let title:String
    init(_ person:Person) {
        id = person.id
        let role = person.relationship.trim
        title = role.isEmpty ? person.name : person.name + "  ·  " + role
    }
}

extension Session {
    var profileChoices:[ProfileChoice] { library.active.map(ProfileChoice.init) }
}

struct CommandStatus: Equatable {
    let disabled:Bool
    let sample:Bool
    let trash:Bool
    let active:[ProfileChoice]
    let familyCalendar:Bool
    let page:SectionPage
    let person:UUID
    @MainActor init(_ app:Session) {
        disabled = app.commandsDisabled
        sample = app.isSample
        trash = !app.index.trash.isEmpty
        active = app.profileChoices
        familyCalendar = app.isFamilyCalendar
        page = app.selectedPage
        person = app.person.id
    }
}

struct MendgroveCommands: Commands {
    @Environment(\.openWindow) private var openWindow
    let app: Session
    @ObservedObject var menus:MenuState
    private var status:CommandStatus { menus.snapshot ?? CommandStatus(app) }

    private func show(_ action: () -> Void) {
        guard !app.commandsDisabled else { return }
        openWindow(id: "main")
        action()
    }

    var body: some Commands {
        CommandGroup(replacing:.appInfo) {
            Button("About " + AppBuild.name) { show { app.present(.about) } }.disabled(status.disabled)
            Button("Check for Updates…") { show { app.present(.updates) } }.disabled(status.disabled)
        }
        CommandGroup(replacing:.appSettings) {
            Button("Library & Settings…") { show { app.go(.storage) } }.keyboardShortcut(",")
                .disabled(status.disabled)
        }
        CommandGroup(before:.windowArrangement) {
            Button("Show " + AppBuild.name) { openWindow(id:"main") }.keyboardShortcut("1",modifiers:[.option,.command])
            Divider()
        }
        CommandGroup(replacing:.newItem) {
            Group {
                Button("New Note…") { show { app.new(.note) } }.keyboardShortcut("n")
                Button("New Measurement…") { show { app.new(.measurement) } }.keyboardShortcut("m",modifiers:[.command,.shift])
                Button("Log Multiple Measurements…") { show { app.present(.group(.custom,"")) } }.keyboardShortcut("l",modifiers:[.command,.shift])
                Button("New Lab Result…") { show { app.addLab() } }
                Button("New Visit…") { show { app.new(.visit) } }
                Menu("More Records") {
                    ForEach(Kind.allCases.filter { ![.note,.measurement,.visit,.document].contains($0) }) { kind in
                        recordItem(kind)
                    }
                }
                Button("New Family Member…") { show { app.newPerson() } }.keyboardShortcut("n",modifiers:[.command,.shift])
                Divider()
                Button("Import…") { show { app.chooseFiles() } }.keyboardShortcut("i").disabled(app.previewOnly)
                Button("Import CT Study…") { show { app.chooseStudy() } }.disabled(app.previewOnly)
                Button("Paste Scan or Photo") { show { CaptureReader.paste(app) } }.keyboardShortcut("v",modifiers:[.command,.shift]).disabled(app.previewOnly)
                Divider()
                Button("Export Library…") { show { app.present(.backup) } }.disabled(status.sample)
                Button("Restore Library…") { show { app.present(.restore(nil)) } }.disabled(app.previewOnly)
            }.disabled(status.disabled)
        }
        CommandGroup(after:.textEditing) {
            Button("Search Records…") { show { app.present(.search) } }.keyboardShortcut("k")
                .disabled(status.disabled)
        }
        CommandMenu("Go") {
            Group {
                ForEach(SectionPage.primary) { page in pageItem(page) }
                Divider()
                ForEach(SectionPage.records) { page in pageItem(page) }
                Divider()
                ForEach(SectionPage.care) { page in pageItem(page) }
                if status.trash { pageItem(.trash) }
                Divider()
                Menu("Switch Profile") {
                    ForEach(status.active) { person in
                        Toggle(person.title,isOn:Binding(get:{ status.person == person.id },set:{ _ in
                            show { app.switchProfile(person.id) }
                        }))
                    }
                    Divider()
                    Button("Manage Family") { show { app.go(.family) } }
                }
            }.disabled(status.disabled)
        }
        CommandGroup(replacing:.help) {
            Group {
                Button("Mendgrove Help") { show { app.present(.help) } }.keyboardShortcut("?",modifiers:[.command])
                Button("Keyboard Shortcuts") { show { app.present(.shortcuts) } }
                Divider()
                Button("Tests & Terms") { show { app.present(.glossary) } }
                Button("Watch Import Guide") { show { app.present(.watchHelp) } }
                Button("What’s New") { show { app.present(.changes) } }
            }.disabled(status.disabled)
        }
    }

    @ViewBuilder private func recordItem(_ kind:Kind) -> some View {
        if kind.isPlanned && status.familyCalendar {
            Menu {
                PlanOwners(profiles:status.active) { owner in
                    show { app.addPlan(kind,for:owner) }
                }
            } label: { Label(kind.label,systemImage:kind.symbol) }
        } else {
            Button { show { app.addFromMenu(kind) } } label: { Label(kind.label+"…",systemImage:kind.symbol) }
        }
    }

    private func pageItem(_ page:SectionPage) -> some View {
        Toggle(isOn:Binding(get:{ status.page == page },set:{ _ in
            show { app.go(page) }
        })) { Label(page.rawValue,systemImage:page.symbol) }
            .keyboardShortcut(page.shortcut)
    }
}
