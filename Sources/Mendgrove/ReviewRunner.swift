#if DEBUG
import AppKit
import SwiftUI
import MendgroveCore

/// Development-only, deterministic rendering of the in-memory sample. No user data.
@MainActor enum ReviewRunner {
    static var host: NSWindow?

    /// A review never lists real library filenames or saved repository names.
    /// Nothing in this session needs a persistent store.
    static func sampleSession() -> Session {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("MendgroveReview-\(UUID())", isDirectory: true)
        guard let preferences = UserDefaults(suiteName: "MendgroveReview-\(UUID())") else {
            fatalError("An isolated settings domain is required for sample rendering.")
        }
        return Session(repo:Repository(directory:directory),preferences:preferences,previewOnly:CommandLine.arguments.contains("--preview"))
    }

    /// Keep only color, geometry and image data from the rendered bitmap.
    static func screenshot(_ image: NSBitmapImageRep) throws -> Data {
        guard let raw = image.representation(using: .png, properties: [:]), raw.count > 8 else {
            throw LibraryError.invalid("Could not render the sample image.")
        }
        let allowed: Set<String> = ["IHDR","IDAT","IEND","pHYs","cICP","sRGB","iCCP","gAMA","cHRM"]
        var clean = Data(raw.prefix(8))
        var cursor = 8
        while cursor + 12 <= raw.count {
            let length = raw[cursor..<(cursor + 4)].reduce(0) { ($0 << 8) | Int($1) }
            let end = cursor + length + 12
            guard end <= raw.count else { break }
            let kind = String(decoding: raw[(cursor + 4)..<(cursor + 8)], as: UTF8.self)
            if allowed.contains(kind) { clean.append(raw[cursor..<end]) }
            if kind == "IEND" { return clean }
            cursor = end
        }
        throw LibraryError.invalid("Incomplete sample image.")
    }
    static func start() {
        let native = NSApplication.shared
        native.setActivationPolicy(.accessory)
        Task { @MainActor in
            let session = sampleSession()
            await run(session)
            exit(0)
        }
        native.run()
    }
    static func run(_ app: Session) async {
        let args = CommandLine.arguments
        guard args.contains("--sample"), let i = args.firstIndex(of: "--review"), args.count > i + 1 else { exit(2) }
        let root = URL(fileURLWithPath: args[i+1], isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            guard try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty else {
                throw LibraryError.invalid("Use an empty folder for sample images.")
            }
            await app.start()
            guard app.isSample, let preferences = app.preferences else { exit(3) }
            try await Task.sleep(for: .milliseconds(350))
            let narrow = args.contains("--narrow")
            var isDark = args.contains("--dark")
            let pages = args.dropFirst(i+2).filter { !$0.hasPrefix("-") }
            for name in pages.isEmpty ? ["overview"] : Array(pages) {
                guard !name.isEmpty, name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == " " || $0 == "&" || $0 == "-" }) else {
                    throw LibraryError.invalid("Use a page name from the review guide.")
                }
                if app.showSheet { app.dismiss(); try await Task.sleep(for: .milliseconds(440)) }
                if let destination = SectionPage.allCases.first(where: { String(describing:$0) == name || $0.rawValue.lowercased() == name.lowercased() }) {
                    app.navigate(destination)
                } else {
                    switch name {
                    case "labsbrief":
                        if let report = LabReportIndex(index:app.index).reports.first { app.askLabs(report) }
                    case "asklabs": app.ask("What changed between my last two lab reports?",submit:true)
                    case "askmetric": app.ask("What was my last LDL?",submit:true)
                    case "askvisit": app.ask("Summarize my latest visit.",submit:true)
                    case "asksteps": app.ask("What was my average sleep in the past 7 days?",submit:true)
                    case "askempty": app.ask("Find garbanzo trees in the Arctic",submit:true)
                    case "asktext":
                        if let row = app.index.documents.first(where:{ $0.document?.isMarkdown == true }) { app.ask("Summarize this file in plain English.",records:[row.id],submit:true) }
                    case "askreport":
                        if let row = app.index.documents.first { app.ask("Summarize this file in plain English.",records:[row.id],submit:true) }
                    case "write": app.ask(draft:true)
                    case "options", "missing", "sleep": break
                    case "sameday":
                        app.state = try ReviewExamples.oneDay()
                        app.navigate(.home)
                    case "archive":
                        app.state = try await Task.detached { try ReviewExamples.imagingAndLabs(root:root) }.value
                        app.navigate(.home)
                    case "study","studyadd":
                        if !app.index.documents.contains(where:{ $0.document?.study != nil }) {
                            app.state = try await Task.detached { try ReviewExamples.imagingAndLabs(root:root) }.value
                        }
                        guard let row = app.index.documents.first(where:{ $0.document?.study != nil }) else {
                            throw LibraryError.invalid("No fictional calibration study.")
                        }
                        if name == "study" { app.show(row) }
                        else if let doc = row.document,let bytes = app.state.demoData[doc.id] {
                            let url = root.appendingPathComponent("Phantom.zip")
                            try bytes.write(to:url)
                            app.present(.studyFiles([url]))
                        }
                    case "compare":
                        let reports = LabReportIndex(index:app.index).reports
                        if reports.count > 1 { app.openLabs(reports[0].id,comparing:reports[1].id) }
                    case "newlab": app.addLab()
                    case "chart": app.navigate(.trends, metric: app.index.series.first(where:{ $0.title == "LDL cholesterol" })?.id)
                    case "document": if let doc = app.index.documents.first(where:{ $0.title == "Lipid panel" }) ?? app.index.documents.first { app.show(doc) }
                    case "record": if let row = app.index.series.first(where:{ $0.title == "LDL cholesterol" })?.latest { app.show(row) }
                    case "new": app.new(.measurement)
                    case "pressure": app.present(.group(.pressure,"Home cuff"))
                    case "group": app.present(.group(.custom,""))
                    case "bpchart": app.navigate(.trends,metric:app.index.series.first { $0.title == "Systolic blood pressure" }?.id)
                    case "transfer": if let doc = app.index.documents.first { app.present(.transfer(doc.id)) }
                    case "transferlinked":
                        if let row = app.index.records.first(where: { $0.sourceID != nil && $0.reading != nil }) {
                            app.present(.transfer(row.id))
                        }
                    case "first": app.present(.start([]))
                    case "person": app.present(.person(app.person))
                    case "pair":
                        let sample = Samples.family()
                        var people = Array(sample.library.active.prefix(2))
                        people[0].name = "Cameron Riley Pérez-Johansson"
                        people[1].name = "Parker González de la Cruz"
                        people[1].relationship = "Partner"
                        let owners = Set(people.map(\.id))
                        let records = sample.library.records.filter { owners.contains($0.personID) }
                        app.state = LoadedLibrary(library:Library(people:people,records:records),demoData:sample.demoData)
                        app.navigate(.family)
                    case "extended":
                        var household = app.library
                        for (offset,label) in ["Grandparent","Son","Daughter","Sibling","Cousin"].enumerated() {
                            household.people.append(Person("Sample Member \(offset + 1)",relationship:label,color:offset+1))
                        }
                        app.state = LoadedLibrary(library:household,demoData:app.state.demoData)
                        app.navigate(.family)
                    case "newmember": app.present(.person(Person(relationship:"",color:2)))
                    case "shared": app.openFamilyCalendar()
                    case "profiles": break
                    case "medication": app.new(.medication)
                    case "search": app.present(.search)
                    case "report": app.present(.report(false))
                    case "glossary": app.present(.glossary)
                    case "definition": app.ask("What does eGFR mean?",submit:true)
                    case "help": app.present(.help)
                    case "watchhelp": app.present(.watchHelp)
                    case "shortcuts": app.present(.shortcuts)
                    case "about": app.present(.about)
                    case "updates": app.present(.updates)
                    case "changes": app.present(.changes)
                    case "credits": app.present(.acknowledgments)
                    case "markdown": if let row = app.index.documents.first(where: { $0.document?.isMarkdown == true }) { app.show(row) }
                    case "workout":
                        let report = try WatchReport(index:app.index)
                        if let workout = report.workouts.first { app.present(.workout(workout)) }
                    case "backup": app.present(.backup)
                    case "restore": app.present(.restore(nil))
                    case "structured": app.present(.structured(nil))
                    case "readings":
                        if let doc = app.index.documents.first, let pages = doc.document?.pages { app.present(.selectReadings(doc.id, ScanReader.candidates(in:pages))) }
                    case "folder":
                        if let source = app.index.documents.first?.document, let data = app.state.demoData[source.id] {
                            let sampleFolder = root.appendingPathComponent("Fictional reports",isDirectory:true)
                            try FileManager.default.createDirectory(at:sampleFolder,withIntermediateDirectories:true)
                            for label in ["Routine visit","Intake form","Lab results","Visit summary","2024-08-15 Immunizations"] {
                                try data.write(to:sampleFolder.appendingPathComponent(label + ".pdf"))
                            }
                            try Data("Date,Name,Value,Unit\n2026-01-02,Weight,150,lb\n".utf8).write(to:sampleFolder.appendingPathComponent("Home readings.csv"))
                            app.present(.folder([sampleFolder]))
                        }
                    case "importer":
                        if let source = app.index.documents.first?.document, var data = app.state.demoData[source.id] {
                            data.append(Data("\n% separate test copy".utf8))
                            let url = root.appendingPathComponent("Example.pdf")
                            try data.write(to: url)
                            app.present(.files([url]))
                        }
                    case "dark": isDark = true; app.navigate(.home)
                    case "light": isDark = false; app.navigate(.home)
                    case "blank": app.state = LoadedLibrary(library: Library(people:[Person("Sam Patel")])); app.navigate(.home)
                    case "child":
                        guard let child = app.library.active.first(where: { $0.relationship == "Child" }) else {
                            throw LibraryError.invalid("Open the built-in sample family to preview the child profile.")
                        }
                        app.choose(child.id)
                    default: throw LibraryError.invalid("Unknown review page. Check the review guide.")
                    }
                }
                try await Task.sleep(for:.milliseconds(130))
                let window = NSWindow(contentRect: CGRect(x:0,y:0,width:400,height:300),styleMask:[.titled],backing:.buffered,defer:false)
                self.host = window
                window.isReleasedWhenClosed = false
                window.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
                let width: CGFloat = narrow ? 966 : 1290
                let height: CGFloat = narrow ? 610 : 805
                let sleep = name == "sleep" ? try SleepStages.groups(WatchReport(index:app.index)) : []
                let settingsDesk = AskController()
                if name == "missing" { settingsDesk.appleIssue = "Turn on Apple Intelligence in System Settings, or choose another model." }
                let context = Group {
                    if name == "profiles" {
                        ProfileMenu(isPresented:.constant(true))
                    } else if name == "options" || name == "missing" {
                        AskSettings(desk:settingsDesk)
                            .environment(\.previewModelStatus,name == "missing" ? .missing:.ready)
                    } else if name == "sleep" {
                        SleepStageChart(groups:sleep).padding(25).frame(width:width,height:height)
                    } else if app.showSheet {
                        PanelHost()
                    } else if args.contains("--split") {
                        AppRoot().frame(width: width,height: height)
                    } else {
                        HStack(spacing:0) {
                            Sidebar().frame(width: 230).background(Color(nsColor:.windowBackgroundColor))
                            Divider()
                            ContentPage().frame(width:width-231).background(Palette.canvas)
                        }.frame(width: width,height: height)
                    }
                }.background(Palette.canvas).environment(app).defaultAppStorage(preferences).tint(Palette.mint)
                let probe:CGPoint? = args.contains("--peek-left") ? CGPoint(x:0.02,y:0.55) :
                    args.contains("--peek-right") ? CGPoint(x:0.98,y:0.28) :
                    args.contains("--peek") ? CGPoint(x:0.48,y:0.33) : nil
                let view = NSHostingView(rootView: context.environment(\.chartProbe,probe))
                let size = (app.showSheet || name == "profiles" || name == "options" || name == "missing") ? view.fittingSize : CGSize(width:width,height:height)
                view.frame = CGRect(origin:.zero,size:size)
                window.setContentSize(size)
                window.contentView = view
                window.center()
                window.orderBack(nil)
                window.displayIfNeeded()
                view.layoutSubtreeIfNeeded()
                view.display()
                CATransaction.flush()
                try await Task.sleep(for: .milliseconds(name == "asktext" || name == "askvisit" ? 38_000 : name.hasPrefix("ask") || name == "assistant" || name == "labsbrief" || name == "definition" ? 900 : app.showSheet ? 700 : 250))
                if (args.contains("--summary-ai") || args.contains("--summary-unavailable")) && !args.contains("--busy") {
                    let until = ContinuousClock.now.advanced(by:.seconds(40))
                    while app.overviewAssistant.running != nil && ContinuousClock.now < until {
                        try await Task.sleep(for:.milliseconds(100))
                    }
                    try await Task.sleep(for:.milliseconds(120))
                }
                view.layoutSubtreeIfNeeded()
                view.display()
                CATransaction.flush()
                let bounds = view.bounds
                guard let bmp = view.bitmapImageRepForCachingDisplay(in: bounds) else {
                    throw LibraryError.invalid("Could not capture the sample window.")
                }
                view.cacheDisplay(in: bounds, to: bmp)
                let data = try screenshot(bmp)
                try data.write(to: root.appendingPathComponent("\(name).png"), options: .withoutOverwriting)
                print(name, bounds, data.count)
                window.orderOut(nil)
                window.contentView = nil
                window.close()
            }
        } catch { print("Review error: \(error)"); exit(4) }
    }
}
#endif
