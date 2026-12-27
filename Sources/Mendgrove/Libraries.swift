import SwiftUI
import MendgroveCore
import UniformTypeIdentifiers

enum LibraryFiles {
    static let type = UTType(exportedAs:"app.mendgrove.health-library", conformingTo:.data)
    static let readable = [type, UTType(filenameExtension:"linden")].compactMap { $0 }
    static func isBackup(_ url: URL) -> Bool {
        ["mendgrove","linden"].contains(url.pathExtension.lowercased())
    }
}
struct StoragePage: View {
    @Environment(Session.self) var app
    @State private var support: DeviceSupport?
    @State private var locations: [LibraryLocation] = []
    @State private var current: URL?
    @State private var listed = false
    @State private var verifying = false
    @State private var verification: String?
    @AppStorage("appearance") private var appearance = "System"

    var body: some View {
        PageFrame(spacing:19) {
            ScreenHeading("Library & backups","Keep your family’s information on this Mac or take a copy to another one.") {
                Button { app.present(.help) } label: { Label("Help",systemImage:"questionmark.circle") }.buttonStyle(ActionButtonStyle(filled:false))
            }
            VStack(alignment:.leading,spacing:16) {
                HStack(spacing:13) {
                    SymbolTile(name:app.isSample ? "person.2.fill":"externaldrive.fill",tint:Palette.mint,size:47)
                    VStack(alignment:.leading,spacing:5) {
                        Text(app.isSample ? "Sample family" : "Local library").font(.rounded(20,.bold))
                        Text(app.isSample ? "Fictional records for exploring Mendgrove. Changes are temporary." : "Available to this Mac login. No account, extra password or sync.")
                            .foregroundStyle(Palette.text).wrapText()
                    }
                    Spacer()
                    if app.previewOnly {
                        Badge("Preview",tint:Palette.mint)
                    } else if app.isSample {
                        if !listed {
                            ProgressView().controlSize(.small)
                        } else if let location = current {
                            Button("Open my library") { app.open(location) }.buttonStyle(ActionButtonStyle())
                        } else {
                            Button("Start my library") { app.present(.start([])) }.buttonStyle(ActionButtonStyle())
                        }
                    } else if let url = app.state.url {
                        TextAction("Show in Finder",symbol:"arrow.up.right") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    }
                }
                let family = app.state.family
                HStack(spacing:18) {
                    stat("Profiles",app.library.people.count.formatted())
                    stat("Records",app.library.records.count.formatted())
                    stat("Original files",family.originalCount.formatted())
                    let location = locations.first { $0.id == app.persistentID }
                    stat(location == nil ? "Original size" : "Library size",size(location?.bytes ?? family.originalBytes))
                }.padding(16).background(Palette.recessed,in:RoundedRectangle(cornerRadius:14))
                if let usage = app.state.metadataUsage { capacity(usage) }
                if let name = app.persistentID {
                    HStack {
                        Text(name).font(.system(size:12,design:.monospaced)).lineLimit(1).truncationMode(.middle).foregroundStyle(Palette.text)
                        Spacer()
                        if verifying { ProgressView().controlSize(.small) }
                        TextAction("Check library",symbol:"checkmark.shield") { verify() }.disabled(verifying)
                    }
                }
                if let verification { Label(verification,systemImage:"checkmark.circle").foregroundStyle(Palette.green) }
            }.surface()
            HStack(alignment:.top,spacing:15) {
                task("Export a copy", "Back up the whole library or give selected profiles a separate copy with their originals. Password protection is optional.", "square.and.arrow.up", Palette.blue) {
                    Button("Export library…") { app.present(.backup) }.buttonStyle(ActionButtonStyle(filled:!app.isSample)).disabled(app.isSample)
                        .help(app.isSample ? "Start a personal library to back it up." : "Save a complete .mendgrove file")
                }
                task("Restore from a file", "Choose a .mendgrove backup to check its contents and open it as a separate local library.", "square.and.arrow.down", Palette.mint) {
                    Button("Restore library…") { app.present(.restore(nil)) }.buttonStyle(ActionButtonStyle(filled:false)).disabled(app.previewOnly)
                }
            }
            if !locations.isEmpty {
                VStack(alignment:.leading,spacing:13) {
                    GroupTitle("Libraries on this Mac") { TextAction("New library",symbol:"plus") { app.present(.start([])) } }
                    ForEach(locations) { location in
                        HStack(spacing:11) {
                            SymbolTile(name:"externaldrive",tint:Palette.mint,size:33)
                            VStack(alignment:.leading,spacing:3) {
                                Text(location.display).font(.system(size:13.5,weight:.semibold)).lineLimit(1).truncationMode(.middle)
                                Text(location.created.fullDay + "  ·  " + size(location.bytes)).smallLabel()
                            }
                            Spacer()
                            if location.id == app.persistentID { Badge("Open",tint:Palette.mint,symbol:"checkmark") }
                            else { Button("Switch") { app.open(location.url) }.buttonStyle(ActionButtonStyle(filled:false,compact:true)) }
                        }
                    }
                    Divider()
                    Text("Each restored library is independent. Edits on another Mac do not merge into this one.").smallLabel()
                }.surface()
            }
            VStack(alignment:.leading,spacing:12) {
                GroupTitle("On this Mac")
                if let support {
                    capability("Text recognition",support.vision.isEmpty ? "Apple Vision" : support.vision.joined(separator:"  ·  "),"doc.viewfinder")
                    capability("Image processing",support.graphics.map { "\($0)  ·  Metal" } ?? "Core Image  ·  CPU","photo")
                    capability("Apple Intelligence",support.appleModel ?? "On-device model available","sparkles")
                    Text("macOS chooses which processors to use. You can turn automatic summaries on or off in Ask Mendgrove → Options.").smallLabel().wrapText()
                } else { ProgressView().controlSize(.small) }
                Divider()
                SearchCapability()
            }.surface()
            VStack(alignment:.leading,spacing:14) {
                GroupTitle("Preferences")
                HStack {
                    Button("About Mendgrove") { app.present(.about) }.buttonStyle(.link)
                    Text(AppBuild.current.label).smallLabel()
                    Spacer()
                    Button("Check for Updates…") { app.present(.updates) }
                }
                Divider()
                HStack {
                    Text("Appearance")
                    Spacer()
                    Picker("Appearance",selection:$appearance) {
                        ForEach(["System","Light","Dark"],id:\.self) { Text($0) }
                    }.labelsHidden().pickerStyle(.segmented).frame(width:229)
                }
                if !app.isSample {
                    Divider()
                    HStack {
                        Text("Explore the fictional sample family without changing your library.").foregroundStyle(Palette.text)
                        Spacer()
                        Button("Try sample") { app.useSample() }
                    }
                }
            }.surface()
        }
        .task(id:app.persistentID) {
            listed = false
            verification = nil
            do {
                let listing = try await app.repo.listing(includeCurrent: app.isSample)
                guard !Task.isCancelled else { return }
                locations = listing.files
                current = listing.current
            } catch {
                guard !Task.isCancelled else { return }
                locations = []
                current = nil
                app.fail(error)
            }
            listed = true
            support = await Task.detached(priority:.utility) { DeviceSupport.inspect() }.value
        }
    }
    private func capacity(_ usage: MetadataUsage) -> some View {
        let fraction = usage.fraction
        let percent = fraction < 0.01 ? "<1%" : fraction.formatted(.percent.precision(.fractionLength(0)).rounded(rule:.down))
        return DisclosureGroup {
            VStack(alignment:.leading,spacing:7) {
                usageRow("Record data",usage.plainBytes,MetadataUsage.plainLimit)
                usageRow("After compression",usage.packedBytes,MetadataUsage.packedLimit)
                Text("Record details, searchable text and previews count toward both limits. Original files are stored separately.")
                    .smallLabel().wrapText()
            }.padding(.top,5)
        } label: {
            HStack(spacing:10) {
                Text("Record capacity")
                Spacer()
                ProgressView(value:fraction).progressViewStyle(.linear).frame(width:88)
                    .tint(fraction >= 0.75 ? Palette.orange : Palette.mint).accessibilityHidden(true)
                Text("\(percent) used").monospacedDigit()
            }.smallLabel()
        }
    }
    private func usageRow(_ title: String, _ bytes: Int, _ limit: Int) -> some View {
        let mib = 1_048_576
        let value = Double(bytes) / Double(mib)
        let used = value < 0.1 ? "<0.1" : value.formatted(.number.precision(.fractionLength(0...1)))
        return HStack {
            Text(title)
            Spacer()
            Text("\(used) of \(limit / mib) MiB").monospacedDigit()
        }.font(.system(size:13)).help("\(bytes.formatted()) of \(limit.formatted()) bytes")
    }
    func size(_ bytes: Int) -> String { ByteCountFormatter.string(fromByteCount:Int64(bytes),countStyle:.file) }
    func stat(_ title: String, _ value: String) -> some View {
        VStack(alignment:.leading,spacing:4) {
            Text(value).font(.rounded(20,.semibold)).lineLimit(1).minimumScaleFactor(0.7)
            Text(title).smallLabel()
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
    func task<Content:View>(_ title: String,_ detail: String,_ symbol: String,_ tint: Color,@ViewBuilder action: () -> Content) -> some View {
        VStack(alignment:.leading,spacing:12) {
            HStack { SymbolTile(name:symbol,tint:tint,size:37); Text(title).font(.rounded(17,.bold)) }
            Text(detail).foregroundStyle(Palette.text).lineSpacing(2).wrapText().frame(minHeight:55,alignment:.topLeading)
            action()
        }.surface()
    }
    func capability(_ key: String,_ value: String,_ icon: String) -> some View {
        HStack(alignment:.top) {
            Label(key,systemImage:icon).fontWeight(.medium).frame(width:185,alignment:.leading)
            Spacer()
            Text(value).multilineTextAlignment(.trailing).foregroundStyle(Palette.text).wrapText()
        }
    }
    func verify() {
        guard let store = app.state.store,!verifying else { return }
        let revision = app.state.revision
        verifying = true; verification = nil
        Task {
            defer { verifying = false }
            do {
                let result = try await Repository.check(store)
                guard app.state.store === store, app.state.revision == revision else { return }
                verification = "Verified \(result.recordCount.formatted()) records and \(result.originalCount.formatted()) original files."
            } catch {
                guard app.state.store === store, app.state.revision == revision else { return }
                app.fail(error)
            }
        }
    }
}

struct BackupPanel: View {
    @Environment(Session.self) var app
    @State private var selectedOnly = false
    @State private var selected: Set<UUID> = []
    @State private var deleted = false
    private enum Phase {
        case choosing
        case planning
        case ready(LibraryBackup)
        case reviewing(LibraryBackup)
        case writing(LibraryBackup,Task<Void,Never>)
        case verified(LibraryBackup,URL)
        case failed(LibraryBackup?,String)

        var preview: LibraryBackup? {
            switch self {
            case .choosing, .planning: nil
            case .ready(let plan), .reviewing(let plan), .writing(let plan,_), .verified(let plan,_): plan
            case .failed(let plan,_): plan
            }
        }
    }
    @State private var phase = Phase.choosing
    @State private var protect = false
    @State private var password = ""
    @State private var again = ""
    private var writer: Task<Void,Never>? { if case .writing(_,let task) = phase { task } else { nil } }
    private var result: URL? { if case .verified(_,let url) = phase { url } else { nil } }
    private var error: String? { if case .failed(_,let issue) = phase { issue } else { nil } }
    private var reviewing: Bool {
        switch phase {
        case .reviewing: true
        case .writing: selectedOnly
        default: false
        }
    }

    private struct Request: Equatable {
        let scope: LibraryBackup.Scope
        let revision: UUID?
    }
    private var request: Request {
        Request(scope: selectedOnly ? .selected(selected, includeDeleted: deleted) : .all,
                revision: app.state.revision)
    }
    private var plan: LibraryBackup? {
        guard let preview = phase.preview, preview.scope == request.scope, preview.revision == request.revision else { return nil }
        return preview
    }
    private var ready: Bool {
        guard plan != nil, !app.isSample, writer == nil, result == nil else { return false }
        let canonical = password.precomposedStringWithCanonicalMapping
        return !protect || (canonical.count >= VaultStore.minimumPasswordLength &&
            canonical.utf8.count <= VaultStore.maximumPasswordBytes && !canonical.trim.isEmpty && password == again)
    }
    private var height: CGFloat {
        if result != nil { return 412 }
        if reviewing { return 506 }
        return (selectedOnly ? 565 : 434) + (protect ? 111 : 0)
    }

    var body: some View {
        VStack(spacing:0) {
            PanelHeader(title:reviewing && result == nil ? "Review profile copy" : "Export library",
                        context:"Restore this file as a separate library on a Mac with Mendgrove.")
                .disabled(writer != nil)
            ScrollView {
                VStack(alignment:.leading,spacing:15) {
                    if case let .verified(preview,result) = phase {
                        HStack(spacing:14) {
                            SymbolTile(name:"checkmark.shield.fill",tint:Palette.green,size:49)
                            VStack(alignment:.leading,spacing:5) {
                                Text("Backup verified").font(.rounded(18,.bold))
                                Text(result.lastPathComponent).foregroundStyle(Palette.text).lineLimit(2).textSelection(.enabled)
                            }
                        }
                        summary(preview, names:true)
                        Text(protect ? "Keep the password safe. You’ll need it to restore this copy." : "Anyone with this file can open it. Keep it somewhere you trust.").wrapText()
                    } else if reviewing, let plan {
                        summary(plan, names:false)
                        VStack(alignment:.leading,spacing:9) {
                            Text("Only these profiles").font(.headline)
                            ForEach(plan.people) { person in
                                HStack(spacing:10) { profile(person) }
                            }
                        }
                        Label(protect ? "Password protected" : "Anyone with this file can open it.",
                              systemImage:protect ? "lock.fill" : "lock.open").foregroundStyle(Palette.text)
                        Text("Selected profiles include their full notes, contacts and original files. These may mention other people. Review the contents before sharing.").smallLabel().wrapText()
                    } else {
                        Picker("Contents",selection:$selectedOnly) {
                            Text("Entire library").tag(false)
                            Text("Selected profiles").tag(true)
                        }.labelsHidden().pickerStyle(.segmented).accessibilityLabel("Profiles to export")
                        if selectedOnly { profilePicker }
                        if let plan { summary(plan, names:!selectedOnly) }
                        else if selectedOnly && selected.isEmpty { Text("Choose at least one profile.").smallLabel() }
                        else if error == nil { ProgressView().controlSize(.small) }
                        else { Button("Try again") { Task { await prepare(request) } } }
                        if !selectedOnly {
                            Text("For a doctor visit, use Visit prep to share individual records.").smallLabel().wrapText()
                        }
                        Divider()
                        protection
                    }
                    if let error { Text(error).foregroundStyle(Palette.coral).wrapText() }
                }.frame(maxWidth:.infinity,alignment:.leading).padding(22)
            }.scrollBounceBehavior(.basedOnSize).disabled(writer != nil)
            footer
        }
        .frame(width:min(sheetWidth,536),height:min(sheetHeight,height))
        .interactiveDismissDisabled(writer != nil)
        .task(id:request) { await prepare(request) }
        .onDisappear { writer?.cancel() }
    }

    private var profilePicker: some View {
        VStack(alignment:.leading,spacing:11) {
            HStack {
                Text("\(selected.count) of \(app.library.people.count) selected").font(.headline)
                Spacer()
                TextAction("Current profile only") { selected = [app.person.id] }
            }
            ScrollView {
                LazyVStack(alignment:.leading,spacing:9) {
                    ForEach(app.library.people) { person in
                        Toggle(isOn:Binding(get:{ selected.contains(person.id) },set:{ include in
                            if include { selected.insert(person.id) } else { selected.remove(person.id) }
                        })) {
                            HStack(spacing:10) { profile(person) }.contentShape(Rectangle())
                        }.toggleStyle(.checkbox)
                    }
                }.padding(.horizontal,12).padding(.vertical,9)
            }.frame(height:min(146,CGFloat(app.library.people.count)*44 + 11))
                .background(Palette.recessed,in:RoundedRectangle(cornerRadius:12))
            Toggle("Include Recently deleted",isOn:$deleted).toggleStyle(.checkbox)
        }
    }

    @ViewBuilder private func profile(_ person: Person) -> some View {
        Avatar(person:person,size:29)
        VStack(alignment:.leading,spacing:1) {
            Text(person.name).font(.system(size:13,weight:.medium)).wrapText()
            Text([person.relationship,person.birth].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator:"  ·  ")).smallLabel()
        }
        Spacer()
        if person.archived { Text("Archived").smallLabel() }
    }

    private func summary(_ plan: LibraryBackup, names: Bool) -> some View {
        let people = plan.people.count
        let files = plan.originalCount
        let size = ByteCountFormatter.string(fromByteCount:Int64(plan.originalBytes),countStyle:.file)
        let includesTrash = plan.scope.includesDeleted
        return VStack(alignment:.leading,spacing:6) {
            HStack(spacing:11) {
                SymbolTile(name:selectedOnly ? "person.2.fill" : "externaldrive.fill",tint:Palette.mint,size:41)
                VStack(alignment:.leading,spacing:4) {
                    Text("\(people) \(people == 1 ? "profile" : "profiles")  ·  \(plan.recordCount.formatted()) \(plan.recordCount == 1 ? "record" : "records")").font(.headline)
                    Text("\(files.formatted()) \(files == 1 ? "original file" : "original files")  ·  \(size)").smallLabel()
                }
                Spacer()
            }
            if names {
                Text(plan.people.map { $0.archived ? "\($0.name) (archived)" : $0.name }
                    .joined(separator:"  ·  ")).wrapText()
            }
            Text(includesTrash ? "Includes Recently deleted." : "Excludes Recently deleted.").smallLabel()
            if let first = plan.activatedName { Text("\(first) will be active in the copy so you can open it.").smallLabel().wrapText() }
            if plan.detachedLinks > 0 {
                Text("Links to omitted records will be removed. The remaining records stay in the copy.").smallLabel().wrapText()
            }
        }.surface(13,radius:13)
    }

    @ViewBuilder private var protection: some View {
        Toggle("Protect this copy with a password",isOn:$protect).toggleStyle(.switch)
        if protect {
            SecureField("At least 12 characters",text:$password).fieldStyle()
            SecureField("Repeat password",text:$again).fieldStyle()
            if !again.isEmpty && password != again { Text("Passwords don’t match.").foregroundStyle(Palette.orange) }
            Text("There’s no password recovery. Your local library will still open normally.").smallLabel().wrapText()
        } else { Text("Anyone with the file can open it.").smallLabel() }
    }

    private var footer: some View {
        PanelFooter(cancel:writer != nil || reviewing && result == nil ? "" : result == nil ? "Cancel" : "Done") {
            if let writer {
                ProgressView().controlSize(.small)
                Text("Writing and verifying…").foregroundStyle(Palette.text)
                Spacer()
                Button("Stop") { writer.cancel() }.keyboardShortcut(.cancelAction)
            } else if let result {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([result]) }
            } else {
                if reviewing, let plan {
                    Button("Back") { phase = .ready(plan) }.keyboardShortcut(.cancelAction)
                }
                Button(selectedOnly && !reviewing ? "Review copy" : "Choose destination…") {
                    if selectedOnly && !reviewing, let plan { phase = .reviewing(plan) }
                    else { save() }
                }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).disabled(!ready)
            }
        }
    }

    private func prepare(_ key: Request) async {
        guard result == nil, writer == nil, key == request else { return }
        if case .selected(let ids, _) = key.scope, ids.isEmpty { phase = .choosing; return }
        phase = .planning
        do {
            let plan = try await app.state.backupPlan(key.scope)
            guard !Task.isCancelled, request == key else { return }
            guard case .planning = phase else { return }
            phase = .ready(plan)
        } catch is CancellationError {} catch {
            if !Task.isCancelled, request == key, case .planning = phase { phase = .failed(nil,error.localizedDescription) }
        }
    }

    private func save() {
        guard ready, let plan, !selectedOnly || reviewing else { return }
        let name = "Mendgrove \(Day.key(.now)) \(Int(Date.now.timeIntervalSince1970) % 86_400).mendgrove"
        guard let url = Panels.save(name,type:LibraryFiles.type,title:"Export") else { return }
        let destination = url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        let folder = app.repo.directory.resolvingSymlinksInPath().standardizedFileURL
        guard destination.path.lowercased() != folder.path.lowercased() else {
            phase = .failed(plan,"Save the backup outside the app’s local library folder.")
            return
        }
        guard app.state.revision == plan.revision, plan.scope == request.scope else {
            phase = .failed(nil,LibraryError.stale.localizedDescription)
            return
        }
        let value = protect ? password : ""
        let task = Task {
            defer { password = ""; again = "" }
            do {
                try await plan.write(to:url,password:value)
                phase = .verified(plan,url)
            } catch is CancellationError {
                phase = .ready(plan)
            } catch {
                phase = .failed(plan,error.localizedDescription)
            }
        }
        phase = .writing(plan,task)
    }
}

struct RestorePanel: View {
    @Environment(Session.self) private var app
    let url:URL?
    @State private var flow = RestoreFlow()
    private var busy:Bool { flow.busy }
    private var restoring:Bool { flow.restoring }
    private var locked:Bool { flow.locked }
    private var summary:BackupOverview? { flow.summary }
    private var issue:String? { flow.issue }
    var body: some View {
        VStack(spacing:0) {
            PanelHeader(title:"Restore a library",context:"Open a verified copy without replacing your current library.")
            VStack(alignment:.leading,spacing:16) {
                HStack(spacing:12) {
                    SymbolTile(name:"externaldrive",tint:Palette.mint,size:43)
                    Text(flow.url?.lastPathComponent ?? "Choose a .mendgrove file").font(.headline).lineLimit(2)
                    Spacer()
                    Button(flow.url == nil ? "Choose file…" : "Change…") { pick() }.disabled(busy)
                }.surface(15,radius:14)
                if busy {
                    VStack(spacing:11) {
                        ProgressView().controlSize(.regular)
                        Text(restoring ? "Creating your local copy…" : "Checking records and original files…").foregroundStyle(Palette.text)
                    }.frame(maxWidth:.infinity).padding(.vertical,18)
                } else if let summary {
                    Label("Verified  ·  \(summary.recordCount.formatted()) records  ·  \(summary.originalCount.formatted()) original files",systemImage:"checkmark.circle.fill")
                        .foregroundStyle(Palette.mint).fontWeight(.medium)
                    ScrollView {
                        VStack(spacing:8) {
                            ForEach(summary.people) { person in
                                HStack(spacing:10) {
                                    Avatar(person:person,size:32)
                                    Text(person.name).lineLimit(1)
                                    Spacer()
                                    Text(person.archived ? "Archived":person.relationship).smallLabel()
                                }
                            }
                        }
                    }.frame(height:min(169,CGFloat(summary.people.count)*41))
                    Divider()
                    Text("Restoring makes a separate library on this Mac without a password. Your original backup stays unchanged. You can switch libraries in Library & backups.").wrapText()
                } else if locked {
                    SecureField("Backup password",text:$flow.password).fieldStyle()
                    Text("Only the exported copy needs a password.").smallLabel()
                } else {
                    Text("On the other Mac, open Library & backups and choose Export library. Move the resulting file here, then choose it above.").lineSpacing(2).foregroundStyle(Palette.text).wrapText()
                }
                if let issue { Text(issue).foregroundStyle(Palette.coral).wrapText() }
            }.padding(22)
            PanelFooter {
                if summary != nil {
                    Button("Restore as new library") { flow.restore(in:app) }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                } else if locked && !busy {
                    Button("Verify backup") { flow.unlock() }.disabled(flow.password.isEmpty).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                } else if busy && !restoring {
                    Text("You can cancel this check.").smallLabel()
                }
            }
        }.frame(width:513).disabled(restoring).interactiveDismissDisabled(restoring)
            .onAppear { if let url, case .choosing = flow.phase { flow.choose(url) } }
            .onDisappear { flow.cancel() }
    }
    private func pick() {
        if let selected = Panels.open("Choose a Mendgrove backup",types:LibraryFiles.readable).first {
            flow.choose(selected)
        }
    }
}
