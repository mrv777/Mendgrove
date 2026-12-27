import SwiftUI
import MendgroveCore

/// Keep ordinary mixed folders in the file chooser. A directory made up
/// entirely of DICOM slices is easier to review as a single study.
struct FolderRouter: View {
    let urls: [URL]
    @State private var singleStudy: Bool?
    var body: some View {
        Group {
            if let singleStudy {
                if singleStudy { StudyImportPanel(urls:urls) }
                else { FolderImportPanel(urls:urls) }
            } else {
                ProgressView("Checking folder…").padding(70)
            }
        }.task {
            guard singleStudy == nil else { return }
            let urls = urls
            let job = Task.detached(priority:.userInitiated) { () -> Bool in
                guard urls.count == 1, let folder = urls.first,
                      let info = try? folder.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey,.isPackageKey]),
                      info.isDirectory == true, info.isPackage != true, info.isSymbolicLink != true,
                      let names = try? FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil,options:.skipsHiddenFiles)
                else { return false }
                var slices = 0
                for file in names where file.lastPathComponent.uppercased() != "DICOMDIR" {
                    guard !Task.isCancelled, StudyImport.isSlice(file) else { return false }
                    slices += 1
                }
                return slices > 1
            }
            let result = await withTaskCancellationHandler { await job.value } onCancel: { job.cancel() }
            if !Task.isCancelled { singleStudy = result }
        }
    }
}

struct StudyImportPanel: View {
    @Environment(Session.self) private var app
    let urls:[URL]
    private struct StudyReview {
        let item:StudyImport
        let document:Document
        let duplicate:Record?
        let alternate:Bool
        let profile, index:UUID
    }
    private enum Phase {
        case reading, ready(StudyReview), saving(StudyReview), failed(String)
    }
    @State private var phase = Phase.reading
    private var review:StudyReview? {
        switch phase {
        case .ready(let review),.saving(let review): review
        default: nil
        }
    }
    private var canSave:Bool {
        guard case .ready(let review) = phase, review.duplicate == nil, !app.isSample, !app.saving,
              !title.trim.isEmpty, confirmed, !review.alternate || allowMixed else { return false }
        return true
    }
    @State private var progress = 0
    @State private var total = 0
    @State private var title = ""
    @State private var facility = ""
    @State private var date = Date()
    @State private var confirmed = false
    @State private var allowMixed = false
    var body: some View {
        VStack(spacing:0) {
            PanelHeader(title:"Import CT study",context:"For \(app.person.name)",person:app.person)
            if let review {
                ScrollView {
                    VStack(alignment:.leading,spacing:16) {
                        preview(review.item,review.document)
                        if let duplicate = review.duplicate {
                            Label("An identical study is \(duplicate.deleted == nil ? "already in this profile" : "in Recently deleted").",systemImage:"doc.on.doc").foregroundStyle(Palette.orange).wrapText()
                            Button(duplicate.deleted == nil ? "Open saved study" : "Show Recently deleted") {
                                app.dismiss()
                                if duplicate.deleted == nil { app.show(duplicate) } else { app.navigate(.trash) }
                            }
                        } else {
                            fields(review.item)
                        }
                    }.padding(22)
                }
            } else if case .failed(let problem) = phase {
                EmptyMessage("exclamationmark.triangle","Couldn’t group this study",problem) {
                    if urls.count < 301 && urls.allSatisfy(StudyImport.isSlice) {
                        Button("Keep as separate files…") { app.present(.files(urls)) }
                    }
                }.padding(24).frame(maxWidth:.infinity,maxHeight:.infinity)
            } else {
                VStack(spacing:16) {
                    SymbolTile(name:"square.3.layers.3d",tint:Palette.indigo,size:55)
                    Text(progress > 0 ? "Checking each slice" : "Reading selected files").font(.headline)
                    if total > 0 {
                        ProgressView(value:Double(progress),total:Double(max(1,total))).frame(width:304)
                        Text("\(progress) of \(total) slices").monospacedDigit().smallLabel()
                    } else { ProgressView().controlSize(.small) }
                    Text("Files stay on this Mac. You can cancel before saving.").smallLabel()
                }.padding().frame(maxWidth:.infinity,maxHeight:.infinity)
            }
            PanelFooter {
                Button("Save study") { save() }
                    .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                    .disabled(!canSave)
            }
        }.frame(width:570,height:min(682,sheetHeight))
          .task { await prepare() }
    }
    private func preview(_ item:StudyImport,_ doc:Document) -> some View {
        HStack(spacing:16) {
            FileImage(file:doc,side:142).frame(width:138,height:140).background(.black,in:RoundedRectangle(cornerRadius:12)).clipShape(RoundedRectangle(cornerRadius:12))
            VStack(alignment:.leading,spacing:8) {
                Label("\(item.info.count) slices",systemImage:"square.3.layers.3d").font(.rounded(18,.semibold))
                Text("\(item.info.modality)  ·  \(item.info.dimensions)").font(.system(.body,design:.monospaced))
                if let spacing = item.info.spacing { Text(spacing).smallLabel() }
                Text("\(doc.sizeLabel)  ·  Original DICOM files in one ZIP").smallLabel().wrapText()
                if item.skipped > 0 { Text("\(item.skipped) other items excluded").smallLabel() }
            }
            Spacer()
        }.surface(14,radius:14)
    }
    private func fields(_ item:StudyImport) -> some View {
        VStack(alignment:.leading,spacing:15) {
            LabeledField("Study name") { TextField("CT study",text:$title).fieldStyle() }
            HStack(alignment:.top,spacing:12) {
                LabeledField("Imaging center") { TextField("Optional",text:$facility).fieldStyle() }
                LabeledField("Study date") { DatePicker("Study date",selection:$date,displayedComponents:.date).labelsHidden().controlSize(.large) }.frame(width:170)
            }
            if item.date == nil { Label("Set the study date. The file doesn’t specify one.",systemImage:"calendar").smallLabel().wrapText() }
            VStack(alignment:.leading,spacing:8) {
                Label("Patient in the file",systemImage:"person.text.rectangle").font(.headline)
                Text([item.patientName.or("No name"), Day.date(item.birth)?.fullDay ?? "No date of birth"].joined(separator:" · ")).textSelection(.enabled)
                if let dob = app.person.birth, !dob.isEmpty, !item.birth.isEmpty && item.birth != dob {
                    Label("Birth dates differ. Check the profile before saving.",systemImage:"exclamationmark.triangle").foregroundStyle(Palette.coral).wrapText()
                }
                ForEach(item.warnings,id:\.self) { note in Text(note).smallLabel().wrapText() }
                Toggle("This is \(app.person.name)’s study",isOn:$confirmed)
            }.surface(14,radius:12)
            if review?.alternate == true {
                Toggle("Save another copy of this series with different files",isOn:$allowMixed)
                Text("A study with this series identifier is already in the library. Compare the source sets before keeping both.").smallLabel().wrapText()
            }
        }
    }
    private func prepare() async {
        guard case .reading = phase else { return }
        let profile = app.person.id, generation = app.index.id
        let urls = urls
        let report: @Sendable (Int,Int)->Void = { value,count in
            guard value == count || value % max(1,count / 100) == 0 else { return }
            Task { @MainActor in
                guard case .reading = phase else { return }
                progress = max(progress,value)
                total = count
            }
        }
        let task = Task.detached(priority:.userInitiated) {
            let item = try StudyImport.prepare(files:urls,progress:report)
            let day = item.date.map(Day.key) ?? "DICOM"
            let doc = try item.document(thumbnail:item.thumbnail(),filename:"CT study \(day).zip")
            return (item,doc)
        }
        do {
            let (item,doc) = try await withTaskCancellationHandler(operation:{ try await task.value },onCancel:{ task.cancel() })
            try Task.checkCancellation()
            guard profile == app.person.id, generation == app.index.id else { throw LibraryError.stale }
            let docs = [app.index.documents,app.index.trash].joined()
            let duplicate = docs.first(where:{ $0.document?.digest == doc.digest })
            let alternate = docs.contains(where:{ $0.document?.study?.seriesKey == item.info.seriesKey })
            title = item.name
            date = item.date ?? Date()
            phase = .ready(StudyReview(item:item,document:doc,duplicate:duplicate,alternate:alternate,profile:profile,index:generation))
        } catch { if !Task.isCancelled { phase = .failed(error.localizedDescription) } }
    }
    private func save() {
        guard canSave, case let .ready(review) = phase else { return }
        guard app.person.id == review.profile,app.index.id == review.index else { app.fail(LibraryError.stale); return }
        let document = review.document, panel = app.panels.last?.id
        phase = .saving(review)
        var row = Record(.document,title.trim,person:app.person.id,date:date,detail:"Imaging",source:facility.trim.isEmpty ? nil : facility.trim)
        row.document = document
        row.tags = ["CT","DICOM"]
        var library = app.library
        library.records.append(row)
        Task {
            guard app.panels.last?.id == panel else { return }
            if await app.commit(library,adding:[document.id:review.item.data],toast:"CT study saved",expected:review.index) {
                app.dismiss()
                app.navigate(.documents)
                app.show(row)
            } else { phase = .ready(review) }
        }
    }
}
