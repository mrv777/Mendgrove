#if DEBUG
import SwiftUI
import AppKit
import MendgroveCore

/// Exercise the real scene, commands and sheets. Runs only in the debug
/// executable with both --sample and --window-check. No desktop input.
@MainActor enum WindowCheck {
    private static var begin = ContinuousClock.now
    private static var started = false
    static func arm() {
        begin = .now
        DispatchQueue.main.asyncAfter(deadline:.now()+30) {
            print("Native window test timed out · \(NSApp.windows.count) windows, started = \(started)")
            exit(2)
        }
    }
    static func run(_ session:Session) async {
        guard !started else { return }
        started = true
        guard session.isSample,session.startupError == nil,session.library.people.count == 4 else { exit(3) }
        let args = CommandLine.arguments
        func ensure(_ valid:Bool,_ message:String) throws {
            guard valid else { throw LibraryError.invalid(message) }
        }
        func pause(_ ms:Int) async throws { try await Task.sleep(for:.milliseconds(ms)) }
        func mainMenuUpdate() {
            if let bar = NSApp.mainMenu {
                bar.delegate?.menuNeedsUpdate?(bar)
                for m in bar.items.compactMap(\.submenu) where ["Go","Help","File","Mendgrove","qaTest"].contains(m.title) || m.items.contains(where:{ $0.title == "About Mendgrove" }) {
                    m.delegate?.menuNeedsUpdate?(m)
                    m.update()
                }
            }
        }
        func menuItem(_ title:String) -> NSMenuItem? {
            NSApp.mainMenu?.items.compactMap(\.submenu).flatMap(\.items).first { $0.title == title }
        }
        do {
            let ready = begin.duration(to:.now)
            try await pause(600)
            mainMenuUpdate()
            let candidates = NSApp.windows.filter { $0.contentView != nil && $0.frame.width >= 900 }
            guard let main = candidates.first,let content = main.contentView else { throw LibraryError.invalid("No native main window") }
            try ensure(candidates.count == 1 && main.isVisible, "Expected one visible main window")
            print("Ready",ready,"Window",main.frame.size,"Toolbar",main.toolbar?.items.count ?? 0,"Visible",main.isVisible,"Key",main.isKeyWindow,"Active",NSApp.isActive)
            try ensure(main.toolbar?.items.isEmpty == false,"No native toolbar")
            func save(_ name:String,_ view:NSView) throws {
                guard let i = args.firstIndex(of:"--window-check"),args.count > i+1 else { return }
                let dir = URL(fileURLWithPath:args[i+1],isDirectory:true)
                try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
                view.layoutSubtreeIfNeeded()
                view.display()
                CATransaction.flush()
                if let image = view.bitmapImageRepForCachingDisplay(in:view.bounds) {
                    view.cacheDisplay(in:view.bounds,to:image)
                    try ReviewRunner.screenshot(image).write(to:dir.appendingPathComponent(name + ".png"),options:.withoutOverwriting)
                }
            }
            try save("overview",content)
            try await HoverWindow.check(session)
            main.makeKeyAndOrderFront(nil)
            try await pause(200)
            func runCommand(_ name:String) throws {
                mainMenuUpdate()
                guard let action = menuItem(name),let menu = action.menu,let index = menu.items.firstIndex(of:action),action.isEnabled
                else { throw LibraryError.invalid("Unavailable menu command \(name)") }
                menu.performActionForItem(at:index)
            }
            try ensure(menuItem("Watch data")?.keyEquivalent == "0","Check the Watch shortcut")
            try ensure(menuItem("Overview")?.state == .on,"The current page must have a checkmark")
            try ensure(menuItem("New Note…")?.isEnabled == true,"File menu not ready")
            try ensure(menuItem("Export Library…")?.isEnabled == false,"Export enabled for sample")
            let profile = menuItem("Switch Profile")?.submenu
            if let profile { profile.delegate?.menuNeedsUpdate?(profile); profile.update() }
            try ensure(profile?.items.filter { $0.state == .on }.count == 1,"Expected one active profile")
            try ensure(profile?.items.count == session.library.active.count + 2,"Family menu should track the open library")
            try runCommand("Watch data")
            try await pause(400)
            try ensure(session.selectedPage == .watch,"Watch menu action did not navigate")
            mainMenuUpdate()
            try ensure(menuItem("Watch data")?.state == .on && menuItem("Overview")?.state == .off,"New page checkmark missing")
            try save("watch",content)
            let token = session.pageToken
            try runCommand("Watch data")
            try await pause(130)
            try ensure(token == session.pageToken,"Same-page command reset content")
            try runCommand("Watch Import Guide")
            try await pause(530)
            try ensure(session.showSheet && main.attachedSheet != nil,"Guide should be a native sheet")
            mainMenuUpdate()
            try ensure(!session.sheetWindows.isEmpty && menuItem("New Note…")?.isEnabled == false,"File menu changed an active sheet")
            if let view = main.attachedSheet?.contentView { try save("help",view) }
            session.dismiss()
            try await pause(490)
            try ensure(!session.commandsDisabled,"Commands should be enabled after closing the guide")
            try runCommand("Tests & Terms")
            try await pause(460)
            try ensure(session.showSheet && main.attachedSheet != nil,"Terms sheet missing")
            session.dismiss()
            try await pause(470)
            try runCommand("About Mendgrove")
            try await pause(450)
            try ensure(session.showSheet && main.attachedSheet != nil,"About sheet missing")
            if let view = main.attachedSheet?.contentView { try save("about",view) }
            session.push(.acknowledgments)
            try await pause(360)
            try ensure(CreditsPanel.Notice.project.text.contains("MIT License"),"Missing project license")
            try ensure(CreditsPanel.Notice.group.text.contains("Independent JPEG Group"),"Missing imaging notice")
            if let view = main.attachedSheet?.contentView { try save("credits",view) }
            session.back()
            try await pause(300)
            session.push(.updates)
            try await pause(360)
            try ensure(session.panels.count == 2,"Can't push updates from About")
            session.dismiss()
            try await pause(530)
            let child = session.library.people[2].id
            mainMenuUpdate()
            guard let chooser = menuItem("Switch Profile")?.submenu else { throw LibraryError.invalid("Missing profiles") }
            chooser.delegate?.menuNeedsUpdate?(chooser)
            chooser.update()
            chooser.performActionForItem(at:2)
            try await pause(300)
            try ensure(session.person.id == child && session.index.records.allSatisfy { $0.personID == child },"Unexpected profile")
            try ensure(session.selectedPage == .watch,"Switching profiles lost the current collection")
            try runCommand("Family")
            try await pause(240)
            session.openFamilyCalendar()
            try await pause(240)
            guard let other = session.state.family.upcoming.first(where:{ $0.personID != child }) else {
                throw LibraryError.invalid("Expected another family member’s plan")
            }
            session.show(other)
            try await pause(460)
            try ensure(session.person.id == other.personID && session.calendarView.scope == .family &&
                       main.attachedSheet != nil,"Shared agenda failed to follow the selected record")
            session.dismiss()
            try await pause(480)
            try ensure(session.selectedPage == .planner && session.calendarView.scope == .family,"Family calendar was lost")
            let chosenDate = session.now.addingTimeInterval(5*86400)
            session.calendarView.day = chosenDate
            try await pause(170)
            mainMenuUpdate()
            guard let more = menuItem("More Records")?.submenu else { throw LibraryError.invalid("No File records submenu") }
            more.delegate?.menuNeedsUpdate?(more); more.update()
            guard let owners = more.items.first(where:{ $0.title == Kind.appointment.label })?.submenu else {
                throw LibraryError.invalid("Missing appointment profile menu")
            }
            owners.delegate?.menuNeedsUpdate?(owners); owners.update()
            let owner = ProfileChoice(session.library.people[2])
            guard let item = owners.items.firstIndex(where:{ $0.title == owner.title && $0.isEnabled }) else {
                throw LibraryError.invalid("Missing appointment profile")
            }
            owners.performActionForItem(at:item)
            try await pause(490)
            guard case .edit(let plan) = session.panels.last?.value else { throw LibraryError.invalid("No appointment sheet") }
            try ensure(plan.personID == child && Day.key(plan.date) == Day.key(chosenDate) && plan.kind == .appointment,
                       "File menu ignored the chosen profile or day")
            session.dismiss()
            try await pause(490)
            try ensure(session.calendarView.day == chosenDate && session.isFamilyCalendar,"New plan lost shared date")
            print("Passed File menu · family appointment owner and selected date")
            session.switchProfile(other.personID)
            try await pause(290)
            try ensure(session.person.id == other.personID && session.calendarView.scope == .person,"Personal calendar was not reset")
            session.switchProfile(child)
            try await pause(290)
            try runCommand("New Note…")
            try await pause(450)
            guard case .edit(var note) = session.panels.last?.value else { throw LibraryError.invalid("Record sheet did not open") }
            note.title = "Fictional follow-up"
            session.save(note,close:true)
            try await pause(550)
            try ensure(!session.showSheet && session.index.byID[note.id] != nil,"Save did not publish")
            session.show(note)
            try await pause(480)
            try ensure(main.attachedSheet != nil,"Detail lost")
            session.push(.edit(note))
            try await pause(310)
            try ensure(session.panels.count == 2 && main.attachedSheet != nil,"Editing lost its parent")
            session.back()
            try await pause(300)
            try ensure(session.panels.count == 1 && main.attachedSheet != nil,"Back did not restore detail")
            session.trash(note)
            try await pause(430)
            try ensure(!session.showSheet && session.index.trash.contains(where:{ $0.id == note.id }),"Recently deleted did not update")
            try ensure(session.alert == nil,"Unexpected alert")
            try save("child",content)
            try runCommand("Library & Settings…")
            try await pause(410)
            try ensure(session.selectedPage == .storage,"The settings menu did not navigate")
            let draft = VisitDraft(selected:[],priority:[],questions:"Keep these questions",notes:false,birth:true,contacts:false)
            session.drafts.visits[child] = draft
            try runCommand("Visit prep")
            try await pause(410)
            session.drafts.visits[child] = nil
            try runCommand("Health details")
            try await pause(450)
            try ensure(session.drafts.visits[child]?.questions == draft.questions,"Visit questions lost when checking a source")
            try runCommand("Ask Mendgrove")
            try await pause(410)
            try ensure(session.selectedPage == .assistant,"Assistant shortcut did not navigate")
            try ensure(menuItem("Ask Mendgrove")?.keyEquivalent == "j","Check the Assistant shortcut")
            session.ask("What’s coming up on my calendar?",submit:true)
            try await pause(720)
            try save("ask",content)
            try runCommand("Overview")
            try await pause(450)
            try ensure(session.drafts.queries[child]?.turns.first?.answer.personID == child,"Wrong profile for question history")
            session.ask(draft:true)
            try await pause(420)
            try runCommand("Overview")
            try await pause(400)
            try ensure(session.drafts.assistants[child]?.selected == [],"Assistant didn’t retain the selection for that profile")
            print("Passed native window, toolbar, menus, checkmarks, modal exclusions, profile, navigation, editing, trash and drafts")
            exit(0)
        } catch {
            print("Window check failed",error.localizedDescription)
            exit(4)
        }
    }
}
#endif
