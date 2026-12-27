import SwiftUI
import AppKit
import MendgroveCore

enum AppBuild {
    static let current = AppRelease(
        version: Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "1.2.2",
        build: Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") as? String ?? "5"
    ) ?? AppRelease(version:"1.2.2",build:"5")!
    static let identifier = Bundle.main.bundleIdentifier ?? "app.mendgrove.familyhealth"
    static let previewOnly = identifier == "app.mendgrove.familyhealth.preview"
    static let name = previewOnly ? "Mendgrove Preview" : "Mendgrove"
    static var description: String {
        "\(name) \(current.label) · Apple silicon · \(ProcessInfo.processInfo.operatingSystemVersionString)"
    }
}

private struct BrandIcon:View {
    let size:CGFloat
    var body:some View {
        Group {
            if Bundle.main.bundleURL.pathExtension == "app",
               let image = NSApp.applicationIconImage {
                Image(nsImage:image).resizable().interpolation(.high).scaledToFit()
            } else {
                MendgroveLogo(side:size * 0.6)
                    .frame(width:size*0.82,height:size*0.82)
                    .background(Color.white, in:RoundedRectangle(cornerRadius:size*0.20,style:.continuous))
            }
        }.frame(width:size,height:size).accessibilityHidden(true)
    }
}

struct AboutPanel:View {
    @Environment(Session.self) private var app
    @State private var copied = false
    var body:some View {
        VStack(spacing:0) {
            Lake().frame(height:135)
                .overlay(alignment:.topTrailing) {
                    Button { app.back() } label: {
                        Image(systemName: app.panels.count > 1 ? "chevron.left":"xmark")
                            .font(.system(size:12,weight:.bold)).frame(width:28,height:28)
                            .background(.regularMaterial,in:Circle())
                    }.buttonStyle(.plain).accessibilityLabel(app.panels.count > 1 ? "Back":"Close")
                        .help(app.panels.count > 1 ? "Back":"Close").padding(14)
                }
            BrandIcon(size:98).shadow(color:.black.opacity(0.12),radius:8,y:3).padding(.top,-57)
            Text(AppBuild.name).font(.rounded(32,.bold)).tracking(-0.6).foregroundStyle(Palette.ink)
                .accessibilityAddTraits(.isHeader)
            Text(app.previewOnly ? "Fictional profiles · Changes disappear when you quit." : "Your family’s health records, together on this Mac.")
                .foregroundStyle(Palette.text).padding(.top,5)
            HStack(spacing:6) {
                Text("Version \(AppBuild.current.label)  ·  Apple silicon").font(.system(size:12,weight:.medium)).textSelection(.enabled)
                Button {
                    Panels.copy(AppBuild.description)
                    copied = true
                } label: {
                    Image(systemName:copied ? "checkmark":"doc.on.doc").frame(width:20,height:20)
                }.buttonStyle(.plain).foregroundStyle(Palette.mint).help(copied ? "Copied":"Copy app and macOS versions")
                    .accessibilityLabel(copied ? "Copied":"Copy app and macOS versions")
                    .task(id:copied) {
                        if copied { do { try await Task.sleep(for:.seconds(2)); copied = false } catch {} }
                    }
            }.foregroundStyle(Palette.text).padding(.top,12)
            HStack(spacing:10) {
                Button("What’s New") { app.push(.changes) }.buttonStyle(ActionButtonStyle(filled:false))
                Button("Check for Updates…") { app.push(.updates) }.buttonStyle(ActionButtonStyle())
            }.padding(.vertical,20)
            Divider()
            HStack {
                TextAction("Licenses & Credits") { app.push(.acknowledgments) }
                Spacer()
                TextAction("Mendgrove Help",symbol:"questionmark.circle") { app.push(.help) }
            }.padding(.vertical,15).padding(.horizontal,22)
        }.frame(width:475).background(Palette.panel).onExitCommand { app.back() }
    }
}

struct ChangesPanel:View {
    @Environment(Session.self) private var app
    var body:some View {
        VStack(spacing:0) {
            PanelHeader(title:"What’s new",context:"Mendgrove \(AppBuild.current.version)  ·  People and records")
            ScrollView {
                VStack(alignment:.leading,spacing:20) {
                    feature(.home,"Go straight to a source","Select a highlight in Health summary to open its record, lab report or chart. Choose Sources to see the details together.")
                    feature(.family,"Choose a person","Click a card in Family for that person’s overview. You can add someone with just their name and relationship.")
                    feature(.documents,"Keep your place","Switch profiles in the sidebar while browsing documents, measurements or lab results. The same section opens for the new person.")
                    feature(.planner,"See everyone’s plans","Open Family calendar from the agenda. Choose who an appointment or task is for as you add it.")
                }.padding(24)
            }.frame(height:385)
            PanelFooter(cancel:app.panels.count > 1 ? "Back" : "Done") {
                Button("Open Help") { app.push(.help) }
            }
        }.frame(width:535).background(Palette.panel)
    }
    private func feature(_ page:SectionPage,_ title:String,_ subtitle:String)->some View {
        HStack(alignment:.top,spacing:14) {
            SymbolTile(name:page.symbol,tint:page.color,size:40)
            VStack(alignment:.leading,spacing:4) {
                Text(title).font(.rounded(15,.semibold)).foregroundStyle(Palette.ink).accessibilityAddTraits(.isHeader)
                Text(subtitle).foregroundStyle(Palette.text).lineSpacing(2).wrapText()
            }
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
}

struct CreditsPanel:View {
    @Environment(Session.self) private var app
    enum Notice:String,CaseIterable {
        case project = "Mendgrove"
        case attribution = "Imaging"
        case turbo = "JPEG license"
        case group = "IJG notice"
        var path:String {
            switch self {
            case .project: "LICENSE"
            case .attribution: "JPEG/Attribution.txt"
            case .turbo: "JPEG/LICENSE.md"
            case .group: "JPEG/README.ijg"
            }
        }
        var context:String {
            self == .project ? "Mendgrove  ·  MIT License" : "Imaging  ·  libjpeg-turbo 3.2.1"
        }
        var displayText:String {
            guard self == .project else { return text }
            return text.components(separatedBy:"\n\n").map { $0.trim.replacingOccurrences(of:"\n",with:" ") }.joined(separator:"\n\n")
        }
        var text:String {
            if let file = Bundle.main.resourceURL?.appendingPathComponent(path),
               let contents = try? String(contentsOf:file,encoding:.utf8) { return contents }
            #if DEBUG
            let root = URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            let folder = self == .project ? root : root.appendingPathComponent("Design")
            if let contents = try? String(contentsOf:folder.appendingPathComponent(path),encoding:.utf8) { return contents }
            #endif
            return self == .project ? "Mendgrove uses the MIT License. See Resources/LICENSE in the application bundle." :
                "This software is based in part on the work of the Independent JPEG Group. See Resources/JPEG in the application bundle."
        }
    }
    @State private var file = Notice.project
    var body:some View {
        VStack(spacing:0) {
            PanelHeader(title:"Licenses & Credits",context:file.context)
            Picker("License or notice",selection:$file) {
                ForEach(Notice.allCases,id:\.self) { item in Text(item.rawValue).tag(item) }
            }.labelsHidden().pickerStyle(.segmented).padding()
            ScrollView {
                Text(verbatim:file.displayText).font(.system(size:file == .project ? 13:12,design:file == .project ? .default:.monospaced))
                    .lineSpacing(3).textSelection(.enabled)
                    .wrapText().frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,20).padding(.bottom,18)
            }.frame(height:335).id(file)
            PanelFooter(cancel:app.panels.count > 1 ? "Back" : "Done") { EmptyView() }
        }.frame(width:615).background(Palette.panel)
    }
}

struct UpdatesPanel:View {
    @Environment(Session.self) private var app
    @AppStorage("releaseRepository") private var saved = ""
    @State private var entry = ""
    private enum Phase {
        case idle, checking(ReleaseRepository), compared(AppRelease,ReleaseRepository?), failed(String)
    }
    @State private var phase = Phase.idle
    private var checking:Bool { if case .checking = phase { true } else { false } }
    @State private var operation: Task<Void,Never>?
    private var repo: ReleaseRepository? { ReleaseRepository(entry) }

    var body:some View {
        VStack(spacing:0) {
            PanelHeader(title:"Check for updates",context:"Mendgrove \(AppBuild.current.label)  ·  Apple silicon")
            VStack(alignment:.leading,spacing:17) {
                HStack(spacing:14) {
                    SymbolTile(name:"macwindow",tint:Palette.mint,size:41)
                    VStack(alignment:.leading,spacing:5) {
                        Text("Compare a copy on this Mac").font(.headline)
                        Text("Choose another Mendgrove app to read its version without opening it.").smallLabel().wrapText()
                    }
                    Spacer(minLength:3)
                    Button("Choose App…") { compareLocal() }
                }
                Divider()
                HStack {
                    GroupTitle("GitHub releases") { Badge("Optional") }
                }
                VStack(alignment:.leading,spacing:9) {
                    Text("Enter a public repository you trust. Mendgrove asks GitHub for the latest release when you click Check. Your records stay on this Mac.").foregroundStyle(Palette.text).wrapText()
                    HStack(spacing:10) {
                        TextField("owner/repository",text:$entry).fieldStyle()
                            .accessibilityLabel("GitHub owner and repository").autocorrectionDisabled()
                            .disabled(checking)
                            .onSubmit { if let repo, !checking { check(repo) } }
                            .onChange(of:entry) { _,_ in
                                if !checking { phase = .idle }
                            }
                        if checking {
                            ProgressView().controlSize(.small)
                            Button("Cancel") { stop() }
                        } else {
                            Button("Check") { if let repo { check(repo) } }
                                .buttonStyle(ActionButtonStyle()).disabled(repo == nil)
                        }
                    }
                    if !entry.trim.isEmpty && repo == nil {
                        Text("Use owner/repository or a public github.com repository URL.").foregroundStyle(Palette.orange).font(.callout)
                    } else if !saved.isEmpty {
                        HStack {
                            Text("Saved on this Mac").smallLabel()
                            Spacer()
                            TextAction("Forget repository") { stop(); saved = ""; entry = "" }
                        }
                    }
                }
                if case .failed(let error) = phase {
                    Label(error,systemImage:"exclamationmark.circle").foregroundStyle(Palette.orange).wrapText()
                } else if case .compared(let other,let checkedRepo) = phase {
                    let comparison = other.compare(to:AppBuild.current)
                    HStack(spacing:12) {
                        SymbolTile(name:comparison == .orderedDescending ? "arrow.up.circle.fill":"checkmark.circle.fill",tint:Palette.mint)
                        VStack(alignment:.leading,spacing:3) {
                            Text(status(comparison)).font(.headline)
                            Text((checkedRepo != nil ? "GitHub release " : "Selected app ") + other.label).smallLabel()
                        }
                        Spacer()
                        if let checkedRepo {
                            Link("View Release",destination:checkedRepo.releases)
                                .help("Open this release on GitHub in your browser")
                        }
                    }.surface(12,radius:12)
                }
                Text("Updates are manual. Export a backup before replacing the app. Your library stays in Application Support.").smallLabel().wrapText()
            }.padding(23)
            PanelFooter(cancel: app.panels.count > 1 ? "Back" : "Done") { EmptyView() }
        }.frame(width:530).background(Palette.panel)
            .onAppear { entry = saved }
            .onDisappear { stop() }
    }

    private func status(_ comparison:ComparisonResult)->String {
        switch comparison {
        case .orderedAscending: "Your installed version is newer"
        case .orderedSame: "Versions match"
        case .orderedDescending: "A newer version is available"
        }
    }
    private func stop() {
        operation?.cancel()
        operation = nil
        phase = .idle
    }
    private func compareLocal() {
        guard let url = Panels.open("Choose a copy of Mendgrove",types:[.applicationBundle]).first else { return }
        stop()
        do { phase = .compared(try AppRelease.readCopy(at:url,bundleID:AppBuild.identifier),nil) }
        catch { phase = .failed(error.localizedDescription) }
    }
    private func check(_ config: ReleaseRepository) {
        stop()
        phase = .checking(config)
        operation = Task {
            do {
                let release = try await config.latest()
                guard !Task.isCancelled, case .checking(config) = phase else { return }
                saved = config.name
                phase = .compared(release,config)
            } catch {
                guard !Task.isCancelled, case .checking(config) = phase else { return }
                phase = .failed(error.localizedDescription)
            }
            operation = nil
        }
    }
}
